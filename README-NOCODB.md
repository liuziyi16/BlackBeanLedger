# 黑豆记账 · NocoDB 同步版

在原版 [BlackBeanLedger](https://github.com/heidouya/BlackBeanLedger) 基础上做的最小改动版本：
**本地优先记账 + 与 NocoDB 双向推拉同步**，服务器地址和 API Key 全部运行时配置，换服务器不用重新编译。

---

## 一、改了什么

只动了数据层和配置，**9 个页面的 UI 一行没改**（全部通过 `RecordDatabase` 单例访问，接口签名保持不变）。

| 文件 | 动作 | 说明 |
|---|---|---|
| `entry/src/main/module.json5` | 改 | 加 `ohos.permission.INTERNET` |
| `constants/CategoryConstants.ets` | 改 | 10 个分类 → NocoDB 的 13 个 emoji 分类 |
| `model/RecordModel.ets` | 改 | 加 `clientUuid` / `remoteId` / `dirty` 三个字段 |
| `database/RecordDatabase.ets` | 重写 | 加同步元数据、待删队列、upsert，原 9 个方法签名不变 |
| `common/SyncConfig.ets` | 新增 | 服务器地址 / Key / 自动同步开关（preferences 持久化） |
| `common/NocoClient.ets` | 新增 | REST 客户端（`@kit.NetworkKit`） |
| `common/SyncService.ets` | 新增 | 推拉编排 + 冲突处理 |
| `pages/SyncSettingsPage.ets` | 新增 | 同步设置页（地址 / Key / 测试连接 / 立即同步） |
| `pages/SettingsPage.ets` | 改 | 加「数据同步」入口 |
| `entryability/EntryAbility.ets` | 改 | 启动后按配置自动同步一次 |
| `pages/Index.ets` / `StatsPage.ets` / `RecordDetailPage.ets` | 微调 | 分类名去 emoji 前缀显示，避免和图标重复 |

---

## 二、同步机制

### 本地优先
记账**永远先写本机 SQLite**，界面立刻可见，断网、地铁里、飞行模式全都正常用。网络只负责在后台把本机和服务器对齐。

### 推送（本地 → 服务端）
- 每条记录生成一个 `client_uuid`（UUID v4），存在本地库
- 推送时带上它，服务端按 `client_uuid` 幂等去重 —— **同一条推十次也只入账一次**
- 推送成功回写 `remote_id` 并清 `dirty` 标记

### 拉取（服务端 → 本地）
- 首次全量拉，之后每次拉**本月 + 上月**
- 按 `client_uuid` 合并：
  - 服务器有、本地没有 → 插入
  - 本地 `dirty=1`（用户刚改过）→ **保留本地**，不覆盖
  - 否则 → 用服务器值更新

### 删除
本地立刻删，同时在 `pending_deletes` 记一笔，下次同步时通知服务端删除。远端本来就没有的记录（纯本地新增）不用记。

### 分类与明细（跟着 NocoDB 走）

App 的分类不再写死在代码里，而是同步时向服务端拉一份，缓存到本地：

- 你在 NocoDB 的 `新项目` 单选字段里**加一个分类**，最多 5 分钟后 App 就能选到（服务端有 5 分钟缓存，客户端下次同步生效）。
- `新明细` 的选项也一样会下发（服务端 `/cats` 的 `detail` 字段），
  在记账弹窗的分类宫格下方以一排横向滚动胶囊呈现，首项「无」默认选中；
  没有下发到选项时整块隐藏，不留空白。
- 拉不到（没网、没配服务器、服务端异常）时，退回内置的 13 个分类，App 不会白屏。
- 分类存的是 emoji 全名（`🍭美食`），本地库 / 同步 / NocoDB 三处完全一致，不做映射。
- 收入类判定规则（按优先级）：
  1. 显式名单：💰工资 / 💴公积金 / 💳奖金 / 🧧红包
  2. 环境变量 `INCOME_EXTRA` 逗号分隔追加，例如 `INCOME_EXTRA=💵兼职,🏦理财`
  3. 名称关键词兜底：含「收入 / 工资 / 奖金 / 红包 / 公积金 / 分红 / 利息 / 退款 / 报销 / 兼职 / 理财 / 补贴 / 中奖 / 提现 / 佣金 / 外快 / 稿费 / 收益 / 返现」之一即判为收入
  其余一律按支出处理。所以你在 NocoDB 里新建 `💵兼职收入` 这种名字，服务端会自动认成收入，不用改代码。

### 什么时候会同步

| 时机 | 动作 | 压力 |
|---|---|---|
| 本地改一笔（手动记账/改/删） | 立刻标脏，不等网络 | 0 |
| App 在前台 | 每 30 秒问一次服务端「版本号变了没」 | 每次几十字节 |
| 版本号变了 | 才真正拉数据 + 刷新界面 | 只在有变动时发生 |
| App 启动 / 切回前台 | 立即同步一次 | 1 次 |
| 切到后台 | 定时器立刻停 | 0 |
| 设置页「立即同步」 | 强制全量推拉 | 手动 |

版本号探针是这轮加的核心：`GET /add/rev` 只返回 `{rev, count}` 几个字节，
客户端拿到的 `rev` 和上次一样就什么都不做。所以 30 秒一次的轮询在服务端看来
只是每小时 120 次极轻查询，不会反复拉整月账单。

「实时」的边界：不是 WebSocket 那种毫秒级。App 在前台时最迟 30 秒看到别处（快捷指令/网页）记的账；
在后台时不主动查，等你打开 App 立刻同步。对记账这个场景够用，也不烧电。

### 来源标记与幂等键（重要）

表里有两列，职责不同，不要混：

| 列 | 语义 | 值 |
|---|---|---|
| `来源` | 谁记的（可共享） | `ios-shortcut` / `harmony-app` |
| `客户端ID` | 同步幂等键（**每条必须唯一**） | 快捷指令 `ios-<随机>`、鸿蒙 App 生成的 UUID、历史数据 `srv-<Id>` |

为什么不能都共用一个 ID：如果 181 条历史记录全都叫 `ios-shortcut`，App 拉下来按 ID 去重会互相覆盖，最后只剩一条。所以「来源」做标记，「客户端ID」做唯一键。

更新已存在记录时，App 传 `remote_id` 定位原行（不是靠 `客户端ID`），服务端不会覆盖它原来的「来源」。

---

## 三、服务端（已就绪）

NocoDB 旁路服务 `26ncapi` 上已加好这些接口，App 直接用：

| 接口 | 用途 |
|---|---|
| `GET /list?k=<key>&month=2026-12` | 按月拉记录（不带 month 拉全部） |
| `GET /stats?k=<key>&year=2026` | 按年拉月度汇总 |
| `GET /cats` | 拉分类列表 |
| `POST /sync/push?k=<key>` | 批量推送（带 `client_uuid` 幂等） |

推送 body：

```json
{
  "records": [
    {
      "client_uuid": "550e8400-e29b-41d4-a716-446655440000",
      "remote_id": 0,
      "amount": 32.5,
      "type": "expense",
      "category": "🍭美食",
      "detail": "",
      "note": "午饭",
      "date": "2026-12-04 12:30"
    }
  ]
}
```

删除则多一个 `"deleted": true` 字段，其余可省。

返回：

```json
{"ok": true, "inserted": 1, "updated": 0, "deleted": 0, "skipped": 0, "retry": [], "results": [...]}
```

`retry` 里的 `client_uuid` 是服务端临时失败（网络、SQLITE_BUSY）的，App 下一轮会自动重推。

---

## 四、编译

**编译和签名由你来做**，代码这边已经改完。

1. 用 **DevEco Studio** 打开项目根目录（`build-profile.json5` 所在层）
2. `File → Project Structure → Signing Configs` → 勾 `Automatically generate signature`（需登录华为开发者账号）
3. 连手机，`Run 'entry'`

项目当前配置：

```
compatibleSdkVersion: 6.0.0(20)
targetSdkVersion:     6.1.0(23)
modelVersion:         6.1.0
```

**鸿蒙 7 直接装，不用改。** 鸿蒙 7（API 26 左右）向下兼容 API 20 应用，这套配置保持不动反而最稳——不依赖任何新系统特性。只需确保 DevEco Studio 是 6.0 以上（能识别 `modelVersion: 6.1.0` 就行）。

如果哪天想升到 API 26 targetSdk，改 `build-profile.json5` 里 `targetSdkVersion` 即可，`compatibleSdkVersion` 建议留在 20。

---

## 五、首次使用

1. 装好打开 App → 底部「我的」→「数据同步」
2. 填 **服务器地址**：`https://tab.lzylj.kdns.fr`（不要带 `/add`）
3. 填 **API Key**：服务端 `ncapi.env` 里的 `API_KEY`
4. 点「测试连接」，看到分类数量和记录数就成了
5. 点「立即同步」把服务端 181 条历史记录拉下来
6. 之后每次记账本机秒存，App 启动时自动同步一次

---

## 六、已知限制

- **明细只在支出页可选**：18 个明细项（房贷/电费/车险/看病/装修等）都是支出语义，
  所以收入页不显示明细区块。收入记录若已带明细，编辑保存时不会被清掉。
- **分类缓存 5 分钟**：NocoDB 里改完分类，服务端最多 5 分钟后才反映出来；急着看可以重启 sidecar。

- **不处理多设备并发编辑**：两台手机同时改同一条，后同步的会被前者的 `dirty` 挡住（本地优先）。目前单设备使用无影响。
- **删除不可撤销**：本地删了会同步删服务器，没有回收站。
- **明细字段**：App 只记「分类 + 备注」，服务端的 `新明细` 只有从服务端拉下来、且恰好匹配 18 个固定选项时才带回来。
- **首次同步 181 条**会写 181 次 SQL，大约 3~8 秒，只发生一次。
