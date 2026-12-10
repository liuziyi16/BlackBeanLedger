import { common } from '@kit.AbilityKit';
import { RecordDatabase } from '../database/RecordDatabase';
import { InsertRecord, Record, PendingDelete } from '../model/RecordModel';
import { SyncConfig } from './SyncConfig';
import { NocoClient, ListResult, PushItem, PushResult, RemoteRecord, PushItemResult, CatsDetail, RevInfo } from './NocoClient';
import { CategoryStore } from './CategoryStore';
import { ServerSelector } from './ServerSelector';
import { normalizeCategory } from '../constants/CategoryConstants';
import { DateUtil } from '../utils/DateUtil';

/** 一次同步的结果 */
export interface SyncResult {
  ok: boolean;
  pushed: number;
  pulled: number;
  skipped: number;
  message: string;
}

/** 远端合并结果（ArkTS 要求具名接口，不能用内联对象字面量类型） */
export interface PullResult {
  pulled: number;
  skipped: number;
}

/**
 * 同步编排：本地为主 + 推拉
 *
 * 顺序很关键：先推删除 → 再推新增/修改 → 最后拉取。
 * 这样拉取时服务端已经包含本地刚推的数据，不会把本地新记录判成"远端缺失"。
 *
 * 冲突策略：本地 dirty=1 的记录永不被远端覆盖（用户刚记的不能丢）。
 */
export class SyncService {
  private static instance: SyncService | null = null;
  private db: RecordDatabase = RecordDatabase.getInstance();
  private config: SyncConfig = SyncConfig.getInstance();
  private selector: ServerSelector = ServerSelector.getInstance();
  private categoryStore: CategoryStore = CategoryStore.getInstance();
  private running: boolean = false;

  private constructor() {
  }

  static getInstance(): SyncService {
    if (!SyncService.instance) {
      SyncService.instance = new SyncService();
    }
    return SyncService.instance;
  }

  isRunning(): boolean {
    return this.running;
  }

  /** 暴露选路服务给设置页（探活状态展示 / 手动测试 / 主动选路） */
  getSelector(): ServerSelector {
    return this.selector;
  }

  /** 按月份键 'YYYY-MM' 取上月 */
  private prevMonth(year: number, month: number): string {
    if (month === 1) {
      return `${year - 1}-12`;
    }
    return `${year}-${String(month - 1).padStart(2, '0')}`;
  }

  private nowKey(): string[] {
    const d: Date = new Date();
    const y: number = d.getFullYear();
    const m: number = d.getMonth() + 1;
    return [`${y}-${String(m).padStart(2, '0')}`, this.prevMonth(y, m)];
  }

  /**
   * 执行同步
   * @param full 首次同步传 true，会拉取全部历史
   */
  async sync(full: boolean): Promise<SyncResult> {
    if (this.running) {
      return { ok: false, pushed: 0, pulled: 0, skipped: 0, message: '同步进行中' };
    }
    if (!this.config.isReady()) {
      return { ok: false, pushed: 0, pulled: 0, skipped: 0, message: '请先在设置里填写服务器地址和 API Key' };
    }
    this.running = true;
    // 选路：同步前复测最优候选，局域网优先 + 延迟低；结果写入 config 供下面所有 client 使用
    await this.selector.selectBest();
    const client: NocoClient = new NocoClient(this.config.getServerUrl(), this.config.getApiKey());
    let pushed: number = 0;
    let pulled: number = 0;
    let skipped: number = 0;
    const problems: string[] = [];
    try {
      // ---------- 0. 刷新分类（NocoDB 里加了分类，App 不用重编就能选到） ----------
      await this.refreshCategories();

      // ---------- 1. 推删除 ----------
      const delItems: PushItem[] = [];
      const dels: PendingDelete[] = await this.db.getPendingDeletes();
      for (const d of dels) {
        delItems.push({
          client_uuid: d.clientUuid,
        remote_id: d.remoteId,
          amount: 0,
          type: 'expense',
          category: '',
          note: '',
          detail: '',
          date: '',
          deleted: true
        });
      }
      if (delItems.length > 0) {
        const pr: PushResult = await client.push(delItems);
        const seen: string[] = [];
        for (const r of pr.results) {
          seen.push(r.client_uuid);
          if (r.action === 'deleted' || r.action === 'noop') {
            await this.db.clearPendingDelete(r.client_uuid);
            pushed++;
          } else {
            problems.push(`删除 ${r.client_uuid} 失败`);
          }
        }
        // 对账：服务端没回执的删除项不清除待删标记（下次再推），并计入问题
        for (const item of delItems) {
          if (seen.indexOf(item.client_uuid) < 0) {
            problems.push(`删除 ${item.client_uuid} 无回执`);
            skipped++;
          }
        }
      }

      // ---------- 2. 推新增/修改 ----------
      const dirty: Record[] = await this.db.getDirtyRecords();
      if (dirty.length > 0) {
        // 服务端单次上限 300，分批
        const batchSize: number = 100;
        for (let i = 0; i < dirty.length; i += batchSize) {
          const slice: Record[] = dirty.slice(i, i + batchSize);
          const items: PushItem[] = [];
          for (const r of slice) {
            items.push({
              client_uuid: r.clientUuid !== undefined && r.clientUuid !== null ? r.clientUuid : '',
              remote_id: r.remoteId !== undefined && r.remoteId !== null ? r.remoteId : 0,
              amount: r.amount,
              type: r.type,
              category: r.category,
              note: r.note !== undefined && r.note !== null ? r.note : '',
              detail: r.detail !== undefined && r.detail !== null ? r.detail : '',
              date: r.date
            });
          }
          const pr: PushResult = await client.push(items);
          // 按 uuid 回查本地 id
          const seen: string[] = [];
          for (const res of pr.results as PushItemResult[]) {
            seen.push(res.client_uuid);
            if (res.action === 'inserted' || res.action === 'updated') {
              const remoteId: number = res.remote_id !== undefined ? res.remote_id : 0;
              const local: Record | null = await this.db.getRecordByUuid(res.client_uuid);
              if (local && remoteId > 0) {
                await this.db.markSynced(local.id, remoteId);
                pushed++;
              }
            } else {
              skipped++;
              if (res.error !== undefined && res.error.length > 0) {
                problems.push(res.error);
              }
            }
          }
          // 对账：服务端没回执的项不算推送成功，下次还会再推
          for (const item of items) {
            if (seen.indexOf(item.client_uuid) < 0) {
              problems.push(`推送 ${item.client_uuid} 无回执`);
              skipped++;
            }
          }
        }
      }

      // ---------- 3. 拉取 ----------
      const months: string[] = full ? [] : this.nowKey();
      if (full) {
        const all: ListResult = await client.list('');
        const res = await this.applyRemote(all.records);
        pulled += res.pulled;
        skipped += res.skipped;
      } else {
        for (const m of months) {
          const one: ListResult = await client.list(m);
          const res = await this.applyRemote(one.records);
          pulled += res.pulled;
          skipped += res.skipped;
        }
      }

      const ok: boolean = problems.length === 0;
      // 把具体失败原因拼进 message，手动同步页 toast/状态栏直接可见
      const reasons: string[] = [];
      for (const p of problems) {
        const short: string = p.length > 60 ? p.substring(0, 60) + '…' : p;
        if (reasons.indexOf(short) < 0) {
          reasons.push(short);
        }
      }
      const reasonText: string = reasons.length > 0
        ? '：' + reasons.slice(0, 3).join('；') + (reasons.length > 3 ? ` 等${reasons.length}条` : '')
        : '';
      const msg: string = `推送 ${pushed} 条，拉取 ${pulled} 条` +
        (problems.length > 0 ? `，${problems.length} 条失败${reasonText}` : '');
      await this.config.recordSync(ok, msg);
      return { ok: ok, pushed: pushed, pulled: pulled, skipped: skipped, message: msg };
    } catch (e) {
      const err = e as Error;
      // 当前服务器请求失败，降权；下次同步选路会自动换一台
      this.selector.reportFailure();
      const msg: string = `同步失败：${err.message}`;
      await this.config.recordSync(false, msg);
      console.error(`SyncService: ${msg}`);
      return { ok: false, pushed: pushed, pulled: pulled, skipped: skipped, message: msg };
    } finally {
      this.running = false;
    }
  }

  /**
   * 刷新全局分类缓存（CategoryStore）。
   *
   * 抽成公开方法，除了同步流程调用，分类维护页 CRUD 成功后来一发，
   * 记账页的「分类 / 明细」下拉立刻就能选到新加的项 / 新改的名。
   * 失败只返回 false，不抛 —— 分类刷新失败不该阻断记账与同步。
   */
  async refreshCategories(): Promise<boolean> {
    if (!this.config.isReady()) {
      return false;
    }
    const client: NocoClient = new NocoClient(this.config.getServerUrl(), this.config.getApiKey());
    try {
      const detail: CatsDetail = await client.catsDetail();
      const expCats: string[] = detail.expense !== undefined && detail.expense !== null ? detail.expense : [];
      const incCats: string[] = detail.income !== undefined && detail.income !== null ? detail.income : [];
      const detCats: string[] = detail.detail !== undefined && detail.detail !== null ? detail.detail : [];
      const allCats: string[] = detail.full !== undefined && detail.full !== null ? detail.full : [];
      // 颜色是旁路字段：老服务端不返回时是 undefined，apply 内部按「空即保留」处理
      // detail_map 同理：项目 -> 明细 分组，缺省时记账页退回全局明细（老服务端兼容）
      await this.categoryStore.apply(expCats, incCats, detCats, allCats,
        detail.color_detail, detail.color_cat, detail.color_flag, detail.detail_map);
      return true;
    } catch (e) {
      return false;
    }
  }

  /** 把远端记录合并进本地，返回写入条数与跳过条数 */
  private async applyRemote(recs: RemoteRecord[]): Promise<PullResult> {
    let pulled: number = 0;
    let skipped: number = 0;
    if (recs === undefined || recs === null) {
      const empty: PullResult = { pulled: pulled, skipped: skipped };
      return empty;
    }
    for (const r of recs) {
      const uuid: string = r.client_uuid !== undefined && r.client_uuid !== null ? r.client_uuid : '';
      const rid: number = r.remote_id !== undefined && r.remote_id !== null ? r.remote_id : 0;
      if (uuid.length === 0 && rid <= 0) {
        // 既无幂等键又无远端 ID，无法定位，跳过
        skipped++;
        continue;
      }
      // 远端脏数据直接跳过，不入库、不把坏类型强行转成支出
      if (r.type !== 'income' && r.type !== 'expense') {
        skipped++;
        continue;
      }
      if (typeof r.amount !== 'number' || !Number.isFinite(r.amount)) {
        skipped++;
        continue;
      }
      if (typeof r.timestamp !== 'number' || !Number.isFinite(r.timestamp)) {
        skipped++;
        continue;
      }
      if (r.date === undefined || r.date === null || !DateUtil.isValidDateTime(r.date)) {
        skipped++;
        continue;
      }
      const type: 'income' | 'expense' = r.type;
      const payload: InsertRecord = new InsertRecord();
      payload.amount = r.amount;
      payload.type = type;
      /**
       * 服务端下发的分类一律原样保留 —— NocoDB 里新增的分类不能在这里被改写成
       * 内置的 🧧红包 / 🛒购物日用（否则拉下来的记录是错的，编辑后还会推回服务端覆盖）。
       * 只有分类为空（老数据 / 脏数据）时才走兜底猜测。
       */
      const remoteCat: string = r.category !== undefined && r.category !== null ? r.category : '';
      payload.category = remoteCat.trim().length > 0 ? remoteCat : normalizeCategory(remoteCat, type);
      payload.note = r.note !== undefined && r.note !== null ? r.note : '';
      payload.detail = r.detail !== undefined && r.detail !== null ? r.detail : '';
      payload.date = r.date;
      payload.timestamp = r.timestamp;
      payload.dirty = false;
      const action: string = await this.db.upsertFromRemote(uuid, r.remote_id, payload);
      if (action !== 'skipped') {
        pulled++;
      } else {
        skipped++;
      }
    }
    const result: PullResult = { pulled: pulled, skipped: skipped };
    return result;
  }

  /** 首次配置好之后的全量同步 */
  async firstSync(): Promise<SyncResult> {
    return this.sync(true);
  }

  /** 启动/下拉时的增量同步 */
  async quickSync(): Promise<SyncResult> {
    const last: number = await this.config.getLastSyncAt();
    return this.sync(last === 0);
  }

  /**
   * 前台轮询用：只问一个几十字节的版本号，变了才真正同步。
   * 建议 30 秒一次 —— 一小时 120 次极轻请求，NocoDB 完全无感。
   */
  async syncIfChanged(): Promise<boolean> {
    if (this.running || !this.config.isReady()) {
      return false;
    }
    let revStr: string = '';
    try {
      const client: NocoClient = new NocoClient(this.config.getServerUrl(), this.config.getApiKey());
      const info: RevInfo = await client.rev();
      revStr = info.rev;
      const last: string = await this.config.getLastRev();
      if (revStr === last) {
        return false;
      }
    } catch (e) {
      return false;
    }
    const r: SyncResult = await this.sync(false);
    if (r.ok && revStr.length > 0) {
      await this.config.setLastRev(revStr);
    }
    return r.ok;
  }

  /**
   * 只校验配置是否可用（设置页"测试连接"用）
   *
   * 不要用 /health 探针：CF Tunnel 只把 /add* 转发给本服务，裸 /health 会落到
   * NocoDB 上返回 404，导致"立即同步能通、测试连接必失败"。
   * 这里直接用 /add/cats —— 一次请求同时验证 域名可达 + API Key 正确 + 服务端就绪。
   */
  async testConnection(context: common.Context): Promise<string> {
    await this.config.init(context);
    if (!this.config.isReady()) {
      return '请先填写服务器地址和 API Key';
    }
    const client: NocoClient = new NocoClient(this.config.getServerUrl(), this.config.getApiKey());
    try {
      const cats: string[] = await client.cats();
      if (cats.length > 0) {
        return `连接成功，服务端 ${cats.length} 个分类`;
      }
      return '连接成功（服务端未下发分类，检查 /cats 是否正常）';
    } catch (e) {
      const err = e as Error;
      const msg: string = err.message !== undefined && err.message !== null ? err.message : '';
      if (msg.indexOf('HTTP 401') >= 0 || msg.indexOf('HTTP 403') >= 0) {
        return '地址通了，但 API Key 不对（服务端拒绝访问）';
      }
      if (msg.indexOf('HTTP 404') >= 0) {
        return '连上了，但路径不对：确认地址填的是旁路服务域名（不要带 /add 后缀）';
      }
      return `连接失败：${msg}。请检查服务器地址与网络`;
    }
  }
}
