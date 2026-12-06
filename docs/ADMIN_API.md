# 分类维护 API 契约（v1）

> 目标：让鸿蒙 App 能维护「项目 / 明细」的增删改查。
> 已实测确认的 NocoDB 机制，**不要**再用别的方式实现。

## 一、数据模型（现网实况，2026-12-06 取证）

NocoDB base `pegvs4ue0oedrr8` 下三张表：

| 表 id | 表名 | 角色 |
|---|---|---|
| `mkisjw7d79fbv4v` | 记账 | 主表，每条记账记录 |
| `m4vmbcsrzhrsiyo` | 结余统计 | 月度汇总 |
| `mpwbjib2rx1xzlr` | 项目类别明细 | **词库表，39 行**，层级关系的唯一来源 |

### 词库表 `mpwbjib2rx1xzlr` 字段

```
Id          ID
项目一级     SingleSelect  13 选项     ← 项目（一级）
明细二级     SingleSelect  34 选项     ← 明细（二级），收入项目为 null
收支         SingleSelect   2 选项     ← 收入 / 支出
说明         LongText
```

39 行的形态：每个「项目+明细」组合一行；收入项目（工资/公积金/奖金/红包）的 `明细二级` 为 null，即**没有明细的项目**。

### 主表 `mkisjw7d79fbv4v` 的三个下拉列

```
新项目   SingleSelect  13 选項    ← 与词库「项目一级」同名同集合
新明细   SingleSelect  34 选项    ← 与词库「明细二级」同名同集合（全局扁平，不带层级）
收支     SingleSelect   2 选项
```

**关键：主表「新明细」是扁平的**，`超市` 属于哪个项目，只能从词库表查。所以所有 CRUD 都以词库表为主，主表选项要保持同步。

### 列 id（省一次查询）

| 表 | 列名 | 列 id |
|---|---|---|
| 词库 | 项目一级 | `c7crw02hqv4x7hd` |
| 词库 | 明细二级 | 见 `fetch_cats()` 动态读取，不要硬编码 |
| 词库 | 收支 | 同上 |
| 主表 | 新项目 / 新明细 / 收支 | 同上（`CAT_COL`/`DETAIL_COL`/`FLAG_COL`） |

## 二、两条硬机制（已实测，结论确定）

1. **写入不存在的 SingleSelect 值 → 422 `ERR_INVALID_VALUE_FOR_FIELD`。**
   NocoDB **不会**自动补选项。→ 任何「新建」必须先 `PATCH /api/v2/meta/columns/{colId}` 把选项追加到列上，再写值。

2. **`PATCH` 选项 title（保持同一 option id）→ 已存记录自动跟着显示新名。**
   记录内部存 option id。→ **改名只需改列元数据**，不必批量 UPDATE 记录。这是本方案能安全支持改名的根本原因。

3. 库常抛 `SQLITE_BUSY`，所有写操作必须带重试（≥3 次，间隔 1.2s 递增）。已有实现见 `app.py` 的 `_api()`。

4. 选项 PATCH 必须回传**完整 options 数组**（含未修改项的 `id`/`title`/`color`），只传增量会丢选项。

## 三、API 契约

全部路径同时挂两个前缀（与现有 `/cats`、`/add/cats` 的双前缀机制一致）：
- 内部：`/admin/xxx`
- 公网：`/add/admin/xxx`（复用现有 CF Tunnel `tab/add*` → 8091 规则，**不需要改隧道**）

鉴权：沿用现有 `API_KEY`（`k` query 参数或 `X-API-Key` 头，与 `/add` 一致）。

### 1) GET `/admin/tree`

返回完整树 + 元数据，一次拿全，App 本地缓存。

```json
{
  "ok": true,
  "rev": "20261206_143012",
  "projects": [
    {
      "id": 1,
      "name": "🍭美食",
      "flag": "支出",
      "color": "#e0f7fa",
      "details": []
    },
    {
      "id": 2,
      "name": "🛒购物日用",
      "flag": "支出",
      "color": "#d1f7c4",
      "details": [
        { "id": 3, "name": "超市", "color": "#d1f7c4" },
        { "id": 4, "name": "商场", "color": "#d1f7c4" }
      ]
    }
  ],
  "stats": { "projects": 13, "details": 34, "income": 4, "expense": 9 }
}
```

规则：
- 项目按词库出现顺序（`nc_order` 或 Id 升序），收入项目排在支出项目之后
- `color` 取该选项在列元数据里的 color，没有则 null（App 自行兜底）
- `id` 用词库行的 `Id`（**列表项的稳定标识**，改名不改 id）
- 明细 id 也是词库行 Id

### 2) POST `/admin/project`

```json
请求 {"name": "🧪新项目", "flag": "支出"}
成功 {"ok": true, "id": 40, "name": "🧪新项目", "flag": "支出"}
```

校验：
- `name` 去掉首尾空格后非空，字符数 ≤ 12（emoji 记 1 个码位，用 `len()` 即可）
- 不允许与现有项目重名（去空格后精确比较）
- `flag` ∈ {收入, 支出}，默认「支出」

动作（顺序不能换）：
1. 主表「新项目」列：追加选项 `{title: name, color: 分配的色}`
2. 词库「项目一级」列：追加同一选项
3. 词库表插行 `{项目一级: name, 收支: flag, 说明: "App 新建"}`（`明细二级` 留空 = **允许新建无明细的项目**）

返回 `id` = 步骤 3 的新行 Id。

### 3) POST `/admin/detail`

```json
请求 {"project": "🛒购物日用", "name": "新明细"}
成功 {"ok": true, "id": 41, "project": "🛒购物日用", "name": "新明细"}
```

校验：
- **`project` 必须已存在**于「项目一级」选项里，否则 `400 {"ok":false,"error":"明细必须选择已有项目"}` —— 这是用户明确要求的约束
- `name` 非空、≤ 12 字
- **唯一性口径 = `项目 + 明细` 组合**：同一项目下不能重名（`400 项目「🛒购物日用」下已有明细「线上」`），**不同项目下可以同名**
- 项目如果属于收入类，创建明细也允许（不强制禁止）

动作：
1. **明细名若在其他项目下已存在 → 不再追加 SingleSelect 选项**（全局只有 one 个「线上」，两行共用），直接跳到步骤 3
2. 否则：主表「新明细」列追加选项 + 词库「明细二级」列追加选项
3. 词库插行 `{项目一级: project, 明细二级: name, 收支: 该项目的 flag}`

> **为什么这样设计**：NocoDB 的 SingleSelect 选项是全局唯一的（同名 option 只能有一个），但词库表每行是 `(项目一级, 明细二级, 收支)` 的组合，所以「购物/线上」和「居家/线上」天然可以存成两行、共用一个「线上」选项。唯一性由词库表的行组合保证，不靠选项名。

### 4) PATCH `/admin/project`

```json
请求 {"id": 1, "name": "新名", "flag": "收入"}   // 两个字段都可选，至少给一个
成功 {"ok": true, "id": 1, "name": "新名", "flag": "收入"}
```

改名：
1. 主表「新项目」+ 词库「项目一级」两列，把该选项 title 改为新名（**保持 option id**）
2. 词库该行 `项目一级` 更新（若记录没自动跟随再补这一步；实测会自动跟随，但幂等补一次无害）
3. 新名同样要做重名校验

改 flag：
1. 词库该行 `收支` 更新
2. 该项目的所有明细行 `收支` 一并更新（保持一致）

### 5) PATCH `/admin/detail`

```json
请求 {"id": 3, "name": "新名", "project": "🎁人情社交"}
成功 {"ok": true, "id": 3, "name": "新名", "project": "🎁人情社交"}
```

- 改名：按「目标项目内唯一」校验（排除自己），作用于词库该行；SingleSelect 选项的 rename 只在「旧名只剩这一行引用」时执行
- 换项目：只改词库该行 `项目一级`，同样按「目标项目内唯一」校验
- `project` 变更时校验目标项目存在
- 旧名若被多个项目共用 → **禁止 rename option**（会连带改掉别的项目），改为给新名追加选项或复用已有选项

### 6) DELETE `/admin/project`

```json
请求 {"id": 1, "force": false}
未确认且有明细 → 400 {"ok": false, "need_cascade": true, "details": 2,
                     "error": "该项目下有 2 个明细，确认后连同明细一起删除"}
成功 force=true → {"ok": true, "deleted_projects": 1, "deleted_details": 2}
```

删除动作：
1. 删词库该项目行 + 其下所有明细行
2. 从两表对应列的 options 里移除这些选项
3. **历史记账记录不动**（记录里存的是 option id，选项删除后旧记录值会变成空/孤儿，这是可接受的；但要在返回里告知 `records_affected` 计数，供 App 提示）

`records_affected` 计算：查主表 `新项目` = 该项目名 的记录数。

### 7) DELETE `/admin/detail`

```json
请求 {"id": 3, "force": false}
使用中且未确认 → 400 {"ok": false, "in_use": 7,
                    "error": "有 7 条记账记录使用了该明细，确认后仍要删除？"}
成功 → {"ok": true, "records_affected": 7}
```

- 删除对象是**这一行 `(项目, 明细)` 组合**，不影响别的项目的同名明细
- `in_use` 按 `(新项目 AND 新明细)` **双条件**统计（别的项目的同名明细不算）
- 删行后若该明细名**已无任何词库行引用**才回收 SingleSelect 选项；还有别的项目在用 → 保留

### 8) GET `/cats`（含明细分组）

```json
{"ok": true,
 "expense": [...], "income": [...], "detail": [...],   // 老字段，语义不变，detail 仍为全局去重列表
 "detail_map": {"🛒购物日用": ["超市","商场","线上",...],
                "🏠居家固定": ["房贷","电费",...,"线上"], ...},
 "color_cat": {...}, "color_detail": {...}, "color_flag": {...}}
```

`detail_map` 键 = 项目名（带 emoji，与「新项目」选项标题一致），值 = 该项目下明细名数组。
App 端据此实现「项目切换后明细下拉只列本项目明细」（无此字段时退回全局明细列表）。

### 错误格式统一

```json
{"ok": false, "error": "人类可读的中文原因"}
HTTP 400（校验失败）/ 404（id 不存在）/ 500（NocoDB 异常）
```

## 四、颜色分配

新建时按 `flag` 给默认色，保持与现有 7 组语义色不冲突：

- 支出新项目：`#ffeab6`（交通车辆色，通用暖黄）
- 收入新项目：`#d1f7c4`（收入绿）
- 明细：继承所属项目的颜色

可选改进（不强制）：检测同名关键词自动归到语义色（如含「费」→ `#cfdffe`）。

## 五、代码位置与边界

### 服务端
- 文件：`/opt/data/projects/nocodb/sidecar/app.py`（1145 行，追加，不改现有逻辑）
- 部署副本：`/volume1/docker/25nocodb/sidecar/app.py`（**由主代理部署，子代理不要碰容器**）
- 容器 `26ncapi`：**不要重启，不要 docker 任何命令**
- 现有 `fetch_cats()` 的 5 分钟缓存：CRUD 成功后必须 `_CM["at"] = 0` 让缓存失效
- 现有 30 分钟「明细同步」线程：保持不动，本 API 与它是并存关系（线程只增不删，不冲突）

### App
- 仓库：`/opt/data/projects/harmony-ledger`（已合并用户 commit `ccb86e7`）
- 新页面：`entry/src/main/ets/pages/CategoryAdminPage.ets`，导出 `CategoryAdminContent`（与 `StatsContent`/`SettingsContent` 同风格的结构体组件）
- 改 `entry/src/main/ets/pages/Index.ets`：只在 Tabs 里插入一个 TabContent，`tabBar('🏷️ 分类')`，**位置在统计(index 1)之后、设置(index 2)之前** → 新顺序：明细 0 / 统计 1 / 分类 2 / 设置 3
- 改 `entry/src/main/ets/common/NocoClient.ets`：加 6 个方法（tree/project/detail 的增删改）
- 现有 `CategoryStore` 只读缓存，**不要改它的存储格式**，CRUD 后调用现有刷新链路即可

### 绝对不要做
- 不要 `git push`（主代理统一推）
- 不要碰 docker / 容器 / 端口
- 不要改 NocoDB 的 base/表结构
- 不要把 `API_KEY`、密码写进源码或日志
- 不要动 `Index.ets` 里用户刚加的筛选/日期联动逻辑

## 六、验收标准

- [ ] `/admin/tree` 返回 13 项目 / 34 明细，与现网一致
- [ ] 新建项目（无明细）→ 主表「新项目」选项 +1、词库 +1 行、`/admin/tree` 可见
- [ ] 新建明细必须带 `project`，不带 → 400
- [ ] 新建明细 → 主表「新明细」选项 +1、词库 +1 行
- [ ] 改名 → 旧记录显示新名（自动跟随）
- [ ] 删除项目有明细 → 需 `force:true`
- [ ] 所有测试数据用 `🧪ZZ` 前缀，测完清理干净，词库回到 39 行、13/34 选项
