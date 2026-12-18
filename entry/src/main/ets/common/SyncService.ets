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
  /** 推送拆分（v17 状态栏报数）：新增 / 更新 / 删除（删除含墓碑推送成功） */
  pushedNew: number;
  pushedUpdated: number;
  pushedDeleted: number;
  pulled: number;
  /** 拉取拆分（v17）：远端新增进本地 / 远端更新覆盖本地 */
  pulledNew: number;
  pulledUpdated: number;
  skipped: number;
  /** 本轮因远端已删除而对账删掉的本地记录数 */
  removed: number;
  /** 本轮两边都改过的冲突条数（本地版本已另存为冲突副本） */
  conflicts: number;
  message: string;
  /** true = 本轮没跑成是因为已有同步/轮询在进行（不是失败）。
   *  message 仍是「同步进行中」，Index 现有文案匹配不受影响。 */
  busy: boolean;
}

/**
 * v20 同步进度事件（纯观察，不改变同步顺序/冲突规则）：
 * stage 1=连接 2=拉取 3=推送 4=合并 5=完成 6=失败；
 * percent 为阶段里程碑（8/24/46/62/86/100），界面侧再平滑动画；
 * pushed/pulled 为截至当前阶段的累计条数；detail 为副文案；
 * updatedAt 供界面从路由页返回时判断快照是否还新鲜。
 * 只有用户可感知的同步（下拉/保存/删除/设置页手动）发事件，
 * 30 秒轮询的静默同步不发，避免进度卡无故弹出。
 */
export interface SyncProgress {
  stage: number;
  percent: number;
  pushed: number;
  pulled: number;
  detail: string;
  /** 标题覆盖（空串=按阶段取默认标题）；仅界面本地提示帧用 */
  title: string;
  updatedAt: number;
}

/** 分类刷新结果：ok=拉取成功，changed=缓存真有变化（界面才需刷新） */
export interface CategoryRefreshOutcome {
  ok: boolean;
  changed: boolean;
}

/** 远端合并结果（ArkTS 要求具名接口，不能用内联对象字面量类型） */
export interface PullResult {
  pulled: number;
  pulledNew: number;
  pulledUpdated: number;
  skipped: number;
}

/**
 * 同步编排：本地为主 + 推拉（v13 全量对账版）
 *
 * 一轮同步的顺序：
 *   0. 选路 + 刷新分类 + 拉全量远端快照（先校验完整性，不完整整轮中止）
 *   1. 推删除墓碑
 *   2. 推新增/修改（推送前用快照 + 上次同步指纹做冲突三方比对）
 *   3. 把快照合并进本地（跳过待删/刚推送/已删除的，内容没变的不写库）
 *   4. 删除对账：本地干净的已同步记录不在快照里 = 远端已删，本地跟着删
 *
 * 为什么每轮全量拉：旧版增量只拉当月+上月，旧月份的远端增/改/删
 * 永久漏同步，远端删除也永远拉不回来。个人账本量级全量拉取可接受，
 * 且合并时做内容比对，没变的记录不写库。全量快照同时是冲突判断
 * 和删除对账的基准，一份数据三处用。
 *
 * 冲突策略（v13）：上次同步结束时存一份服务端内容指纹（baseline）。
 * 本地 dirty 且远端相对 baseline 也变了、且两边内容不同 = 两边都改过。
 * 此时原记录接受远端版本，本地版本另存一条新记录（备注加「冲突副本」）
 * 并在结果文案里报数 —— 任何一边的数据都不丢，由用户事后删掉不要的那条。
 * 只有本地改了则正常推送覆盖；只有远端改了则拉取覆盖本地干净记录。
 *
 * 安全原则：快照不完整（ok 不为 true / count 与条数对不上）整轮中止，
 * 不对账、不推进 rev 与上次同步时间；服务端返回空列表而本地有已同步
 * 记录时跳过删除对账并报失败，防冷缓存/故障空响应误删本地账。
 */
export class SyncService {
  private static instance: SyncService | null = null;
  private db: RecordDatabase = RecordDatabase.getInstance();
  private config: SyncConfig = SyncConfig.getInstance();
  private selector: ServerSelector = ServerSelector.getInstance();
  private categoryStore: CategoryStore = CategoryStore.getInstance();
  private running: boolean = false;
  /**
   * v15（area3 H4）：同步完成监听者。同步 ok 且本地真有变化
   * （拉取/远端删除对账/冲突副本/分类刷新）时通知界面刷新；
   * 失败或无变化不通知。rev 已被本轮消费，轮询事后发现不了，
   * 没有这个通知拉到的数据会永久不可见直到手动操作。
   */
  private syncListeners: (() => void)[] = [];
  /** v20：同步进度监听者 + 最近一次进度快照（界面返回时补读） */
  private progressListeners: ((p: SyncProgress) => void)[] = [];
  private lastProgress: SyncProgress | null = null;
  /** 轮询选路/问 rev 进行中标记：探活慢时防 30 秒定时器叠加并发轮询 */
  private polling: boolean = false;
  /** 分类刷新在途任务（同 uid 合并共用一份）与其 uid / 代次 */
  private catRefreshTask: Promise<CategoryRefreshOutcome> | null = null;
  private catRefreshUid: string = '';
  private catRefreshUrl: string = '';
  private catRefreshGen: number = 0;
  /** 上一轮同步尝试的结束时刻与成败（轮询补推失败退避用，内存态即可） */
  private lastAttemptAt: number = 0;
  private lastAttemptOk: boolean = true;
  /** 本地有待推送但上一轮刚失败时，轮询至少隔这么久再重试 */
  private static readonly RETRY_BACKOFF_MS: number = 120 * 1000;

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

  /** v15：注册同步完成监听（同一函数重复注册只保留一份） */
  addSyncListener(fn: () => void): void {
    if (this.syncListeners.indexOf(fn) < 0) {
      this.syncListeners.push(fn);
    }
  }

  /** v15：注销同步完成监听（页面销毁时调用，防写已销毁组件） */
  removeSyncListener(fn: () => void): void {
    this.syncListeners = this.syncListeners.filter((one: () => void): boolean => one !== fn);
  }

  /** v20：注册同步进度监听（同一函数重复注册只保留一份） */
  addProgressListener(fn: (p: SyncProgress) => void): void {
    if (this.progressListeners.indexOf(fn) < 0) {
      this.progressListeners.push(fn);
    }
  }

  /** v20：注销同步进度监听（页面销毁时调用，防写已销毁组件） */
  removeProgressListener(fn: (p: SyncProgress) => void): void {
    this.progressListeners =
      this.progressListeners.filter((one: (p: SyncProgress) => void): boolean => one !== fn);
  }

  /** v20：最近一次进度快照；从编辑/详情页返回时界面据此补显（可能已完成） */
  getLastProgress(): SyncProgress | null {
    return this.lastProgress;
  }

  /**
   * v20：发一帧进度。show=false（轮询静默同步）时完全不发、也不动快照，
   * 免得把用户正在看的下拉/保存进度冲掉。监听者抛错不影响同步本身。
   */
  private emitProgress(show: boolean, stage: number, percent: number,
    pushed: number, pulled: number, detail: string): void {
    if (!show) {
      return;
    }
    const p: SyncProgress = {
      stage: stage, percent: percent, pushed: pushed, pulled: pulled,
      detail: detail, title: '', updatedAt: Date.now()
    };
    this.lastProgress = p;
    const listeners: ((p: SyncProgress) => void)[] = this.progressListeners.slice();
    for (const fn of listeners) {
      try {
        fn(p);
      } catch (e) {
        console.error('SyncService: 进度监听者执行失败');
      }
    }
  }

  /** 逐个通知监听者；单个监听者抛错不影响同步结论与其余监听者 */
  private notifySyncListeners(): void {
    const listeners: (() => void)[] = this.syncListeners.slice();
    for (const fn of listeners) {
      try {
        fn();
      } catch (e) {
        console.error('SyncService: 同步监听者执行失败');
      }
    }
  }

  /** 暴露选路服务给设置页（探活状态展示 / 手动测试 / 主动选路） */
  getSelector(): ServerSelector {
    return this.selector;
  }

  private emptyResult(ok: boolean, message: string, busy: boolean = false): SyncResult {
    const r: SyncResult = {
      ok: ok, pushed: 0, pushedNew: 0, pushedUpdated: 0, pushedDeleted: 0,
      pulled: 0, pulledNew: 0, pulledUpdated: 0, skipped: 0, removed: 0,
      conflicts: 0, message: message, busy: busy
    };
    return r;
  }

  /** 内容指纹：只比用户可见字段，金额按分取整避免浮点尾差 */
  private contentHash(amount: number, type: string, category: string,
    detail: string, note: string, date: string): string {
    const src: string = `${Math.round(amount * 100)}|${type}|${category}|${detail}|${note}|${date}`;
    let h: number = 5381;
    for (let i: number = 0; i < src.length; i++) {
      h = ((h << 5) + h + src.charCodeAt(i)) | 0;
    }
    return `h${(h >>> 0).toString(36)}`;
  }

  private localHash(r: Record): string {
    return this.contentHash(r.amount, r.type, r.category,
      r.detail !== undefined && r.detail !== null ? r.detail : '',
      r.note !== undefined && r.note !== null ? r.note : '', r.date);
  }

  private remoteHash(r: RemoteRecord): string {
    const cat: string = r.category !== undefined && r.category !== null ? r.category : '';
    const type: string = r.type;
    return this.contentHash(r.amount, type,
      cat.trim().length > 0 ? cat : normalizeCategory(cat, type === 'income' ? 'income' : 'expense'),
      r.detail !== undefined && r.detail !== null ? r.detail : '',
      r.note !== undefined && r.note !== null ? r.note : '',
      r.date !== undefined && r.date !== null ? r.date : '');
  }

  /** 远端 updated_at 解析成毫秒；格式不明/缺失返回 0 */
  private parseUpdatedAt(r: RemoteRecord): number {
    if (r.updated_at === undefined || r.updated_at === null || r.updated_at.length === 0) {
      return 0;
    }
    const t: number = Date.parse(r.updated_at);
    return Number.isFinite(t) ? t : 0;
  }

  /**
   * 拉取完整性校验（v13）：ok 不为 true、records 缺失、
   * count 与实际条数对不上，一律整轮中止。
   * 旧版不校验，残缺/空响应会被当成功，首次全量机会被消费掉，
   * 之后只走增量窗口，历史账永远拉不下来。
   */
  private validateList(result: ListResult): void {
    if (result === undefined || result === null || result.ok !== true) {
      throw new Error('服务端列表返回异常，已中止同步（本地数据未改动）');
    }
    if (result.records === undefined || result.records === null) {
      throw new Error('服务端列表缺少 records，已中止同步（本地数据未改动）');
    }
    if (typeof result.count !== 'number' || result.count !== result.records.length) {
      throw new Error('服务端列表不完整（条数对不上），已中止同步以防误删');
    }
  }

  /** 推送回执完整性校验：没有 results 数组就不能当推送成功 */
  private validatePush(result: PushResult): void {
    if (result === undefined || result === null ||
      result.results === undefined || result.results === null) {
      throw new Error('服务端推送回执异常，本轮推送结果未知，将自动重试');
    }
    if (result.ok !== true && result.results.length === 0) {
      const reason: string = result.error !== undefined && result.error !== null &&
        result.error.length > 0 ? result.error : '服务端拒绝推送';
      throw new Error(reason);
    }
  }

  /**
   * 执行同步。v13 起每轮都全量拉取对账，full 参数保留兼容旧调用方，
   * 不再区分增量/全量窗口。
   */
  async sync(full: boolean): Promise<SyncResult> {
    // 与轮询互斥：轮询正在 selectBest/问 rev 时手动同步不并发跑，
    // 免得两边同时选路切 active、client 指向与记账 uid 对不上。
    // 返回 busy 标记（文案不变），调用方按「已有同步在进行」处理。
    if (this.running || this.polling) {
      return this.emptyResult(false, '同步进行中', true);
    }
    return this.syncInternal(full, true);
  }

  /**
   * 真正执行一轮同步；轮询路径已持有 polling 标记，走这里绕过上面的互斥检查。
   * showProgress=false 仅轮询静默同步用：不发进度事件（见 SyncProgress 注释）。
   */
  private async syncInternal(full: boolean, showProgress: boolean): Promise<SyncResult> {
    if (this.running) {
      return this.emptyResult(false, '同步进行中', true);
    }
    if (!this.config.isReady()) {
      this.emitProgress(showProgress, 6, 0, 0, 0, '请先在设置里填写服务器地址和 API Key');
      return this.emptyResult(false, '请先在设置里填写服务器地址和 API Key');
    }
    this.running = true;
    // v20：当前里程碑百分比，失败时进度条停在失败处而不是跳满格
    let progressPercent: number = 8;
    this.emitProgress(showProgress, 1, progressPercent, 0, 0, '正在连接服务器…');
    let pushed: number = 0;
    let pushedNew: number = 0;
    let pushedUpdated: number = 0;
    let pushedDeleted: number = 0;
    let pulled: number = 0;
    let pulledNew: number = 0;
    let pulledUpdated: number = 0;
    let skipped: number = 0;
    let removed: number = 0;
    let conflicts: number = 0;
    let ok: boolean = false;
    // v15：本轮分类是否刷新成功 / 是否需要在收尾通知 UI（见 syncListeners 注释）
    let categoriesRefreshed: boolean = false;
    let shouldNotify: boolean = false;
    const problems: string[] = [];
    const warnings: string[] = [];
    // 本轮实际使用的服务器 uid（选路后捕获）：失败降权只罚这一台
    let syncUid: string = '';
    try {
      // 选路在 try 内：选路抛错也走 finally 复位 running，
      // 不会让同步永久卡在「同步进行中」（旧版 selectBest 在 try 外）
      await this.selector.selectBest();
      const client: NocoClient = new NocoClient(this.config.getServerUrl(), this.config.getApiKey());
      const serverUid: string = this.config.getActiveUid();
      syncUid = serverUid;

      // 同步开始前先记下服务端 rev：成功后只消费到这个版本。
      // 同步途中到达的远端变更 rev 会再变，下一轮轮询能发现，不会被吞。
      let revBefore: string = '';
      try {
        const info: RevInfo = await client.rev();
        if (info.ok === true && info.rev !== undefined && info.rev !== null) {
          revBefore = info.rev;
        }
      } catch (e) {
        revBefore = '';
      }

      // ---------- 0. 刷新分类 + 拉全量快照 ----------
      progressPercent = 24;
      this.emitProgress(showProgress, 2, progressPercent, 0, 0, '正在拉取分类与远端数据…');
      // 用本轮捕获的 client/uid 刷分类，不在刷新途中重读 active（可能已被切走）；
      // 只有缓存真变化才算 categoriesRefreshed 触发界面通知
      const catOutcome: CategoryRefreshOutcome =
        await this.refreshCategoriesOutcome(client, serverUid);
      categoriesRefreshed = catOutcome.changed;
      if (!catOutcome.ok) {
        warnings.push('分类刷新失败');
      }
      const snapshot: ListResult = await client.list('');
      this.validateList(snapshot);
      const remoteByUuid: Map<string, RemoteRecord> = new Map<string, RemoteRecord>();
      const remoteByRid: Map<number, RemoteRecord> = new Map<number, RemoteRecord>();
      for (const r of snapshot.records) {
        const uuid: string = r.client_uuid !== undefined && r.client_uuid !== null ?
          r.client_uuid : '';
        const rid: number = r.remote_id !== undefined && r.remote_id !== null ? r.remote_id : 0;
        if (uuid.length > 0) {
          remoteByUuid.set(uuid, r);
        }
        if (rid > 0) {
          remoteByRid.set(rid, r);
        }
      }
      progressPercent = 46;
      this.emitProgress(showProgress, 2, progressPercent, 0, 0,
        `远端共 ${snapshot.records.length} 条，正在比对本地变更…`);
      const baseline: Map<string, string> = await this.config.getSyncBaseline();
      const lastSyncAt: number = await this.config.getLastSyncAt();

      // 本地 dirty 与待删墓碑同 uuid 共存，只可能是删除中途崩溃的残留：
      // 记录还在且被改过，说明用户保留了它，取消墓碑、按正常编辑推送，
      // 避免先删服务端再把本地推回去的来回折腾。数据保留优先。
      const dirtyBefore: Record[] = await this.db.getDirtyRecords();
      const dirtyUuids: string[] = [];
      for (const r of dirtyBefore) {
        const uuid: string = r.clientUuid !== undefined && r.clientUuid !== null ?
          r.clientUuid : '';
        if (uuid.length > 0) {
          dirtyUuids.push(uuid);
        }
      }
      let dels: PendingDelete[] = await this.db.getPendingDeletes();
      for (const d of dels) {
        if (dirtyUuids.indexOf(d.clientUuid) >= 0) {
          await this.db.clearPendingDelete(d.clientUuid);
        }
      }
      dels = await this.db.getPendingDeletes();

      // ---------- 1. 推删除 ----------
      progressPercent = 62;
      this.emitProgress(showProgress, 3, progressPercent, 0, 0,
        dels.length + dirtyBefore.length > 0 ?
          `正在推送本地变更（待推送 ${dels.length + dirtyBefore.length} 条）…` :
          '本地无待推送变更，正在确认…');
      const deletedUuids: string[] = [];
      if (dels.length > 0) {
        const delItems: PushItem[] = [];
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
        const pr: PushResult = await client.push(delItems);
        this.validatePush(pr);
        const seen: string[] = [];
        for (const r of pr.results) {
          seen.push(r.client_uuid);
          if (r.action === 'deleted' || r.action === 'noop') {
            await this.db.clearPendingDelete(r.client_uuid);
            deletedUuids.push(r.client_uuid);
            pushed++;
            pushedDeleted++;
          } else {
            problems.push(`删除 ${r.client_uuid} 失败`);
          }
        }
        // 对账：服务端没回执的删除项不清除墓碑（下次再推），并计入问题。
        // 墓碑还在的记录，合并阶段会跳过，不会被拉回来复活。
        for (const item of delItems) {
          if (seen.indexOf(item.client_uuid) < 0) {
            problems.push(`删除 ${item.client_uuid} 无回执`);
            skipped++;
          }
        }
      }

      // ---------- 2. 推新增/修改（先做冲突三方比对） ----------
      const dirty: Record[] = await this.db.getDirtyRecords();
      const toPush: Record[] = [];
      const conflictUuids: string[] = [];
      const alreadySameUuids: string[] = [];
      for (const r of dirty) {
        const uuid: string = r.clientUuid !== undefined && r.clientUuid !== null ?
          r.clientUuid : '';
        const rid: number = r.remoteId !== undefined && r.remoteId !== null ? r.remoteId : 0;
        let remote: RemoteRecord | undefined = uuid.length > 0 ?
          remoteByUuid.get(uuid) : undefined;
        if (remote === undefined && rid > 0) {
          remote = remoteByRid.get(rid);
        }
        if (remote !== undefined && rid > 0) {
          const rHash: string = this.remoteHash(remote);
          const lHash: string = this.localHash(r);
          if (rHash === lHash) {
            // 两边内容已经一致（多半是上次推送落库但回执丢了）：
            // 不用再推，清脏即可
            const clean: boolean = await this.db.markSyncedIfUnchanged(r.id, rid, r);
            if (clean) {
              alreadySameUuids.push(uuid);
              pushed++;
              pushedUpdated++;
              continue;
            }
          } else {
            const baseHash: string | undefined = uuid.length > 0 ?
              baseline.get(uuid) : undefined;
            let remoteChanged: boolean = false;
            if (baseHash !== undefined) {
              remoteChanged = rHash !== baseHash;
            } else {
              // 还没有基准（升级后首轮）：退回比对远端 updated_at
              // 与上次成功同步时间。时钟偏差可能误判，基准建立后即准确。
              remoteChanged = this.parseUpdatedAt(remote) > lastSyncAt && lastSyncAt > 0;
            }
            if (remoteChanged) {
              // 两边都改过：本地版本另存冲突副本，原记录接受远端版本。
              // 任何一边都不丢，文案报数，用户事后删掉不要的那条。
              // 上一轮冲突副本若已存在（同步中途失败重试），不重复建。
              let copyExists: boolean = false;
              const scanPool: Record[] = dirty.concat(toPush);
              for (const cand of scanPool) {
                const candNote: string = cand.note !== undefined && cand.note !== null ?
                  cand.note : '';
                const candDetail: string = cand.detail !== undefined && cand.detail !== null ?
                  cand.detail : '';
                const origDetail: string = r.detail !== undefined && r.detail !== null ?
                  r.detail : '';
                if (cand.id !== r.id && candNote.indexOf('冲突副本') >= 0 &&
                  Math.round(cand.amount * 100) === Math.round(r.amount * 100) &&
                  cand.type === r.type && cand.category === r.category &&
                  candDetail === origDetail && cand.date === r.date) {
                  copyExists = true;
                  break;
                }
              }
              if (!copyExists) {
                const copy: InsertRecord = new InsertRecord();
                copy.amount = r.amount;
                copy.type = r.type;
                copy.category = r.category;
                copy.detail = r.detail !== undefined && r.detail !== null ? r.detail : '';
                const note: string = r.note !== undefined && r.note !== null ? r.note : '';
                copy.note = note.indexOf('冲突副本') >= 0 ? note :
                  (note.length > 0 ? `${note}（冲突副本）` : '冲突副本');
                copy.date = r.date;
                copy.timestamp = r.timestamp;
                copy.dirty = true;
                const copyId: number = await this.db.insertRecord(copy);
                const copyRecord: Record | null = await this.db.getRecordById(copyId);
                if (copyRecord !== null) {
                  toPush.push(copyRecord);
                }
              }
              conflictUuids.push(uuid);
              conflicts++;
              continue;
            }
          }
        }
        toPush.push(r);
      }

      const pushedUuids: string[] = alreadySameUuids.slice();
      if (toPush.length > 0) {
        // 服务端单次上限 300，分批
        const batchSize: number = 100;
        for (let i = 0; i < toPush.length; i += batchSize) {
          const slice: Record[] = toPush.slice(i, i + batchSize);
          const items: PushItem[] = [];
          const snapshotByUuid: Map<string, Record> = new Map<string, Record>();
          for (const r of slice) {
            const uuid: string = r.clientUuid !== undefined && r.clientUuid !== null ?
              r.clientUuid : '';
            snapshotByUuid.set(uuid, r);
            items.push({
              client_uuid: uuid,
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
          this.validatePush(pr);
          const seen: string[] = [];
          for (const res of pr.results as PushItemResult[]) {
            seen.push(res.client_uuid);
            if (res.action === 'inserted' || res.action === 'updated') {
              const remoteId: number = res.remote_id !== undefined ? res.remote_id : 0;
              if (remoteId <= 0) {
                // 回执说落库却没给 remote_id：不能算成功，保持 dirty 下轮重试
                problems.push(`推送 ${res.client_uuid} 回执缺少 remote_id`);
                skipped++;
                continue;
              }
              const local: Record | null = await this.db.getRecordByUuid(res.client_uuid);
              if (local === null) {
                // 推送途中用户删了这条：服务端已落库，补写墓碑，
                // 下一轮推删除，合并阶段也会跳过它，不会复活
                await this.db.addPendingDelete(res.client_uuid, remoteId);
                pushedUuids.push(res.client_uuid);
                pushed++;
                if (res.action === 'inserted') { pushedNew++; } else { pushedUpdated++; }
              } else {
                const snap: Record | undefined = snapshotByUuid.get(res.client_uuid);
                const clean: boolean = snap !== undefined ?
                  await this.db.markSyncedIfUnchanged(local.id, remoteId, snap) : false;
                if (!clean) {
                  warnings.push('有记录在同步途中被修改，将在下一轮推送');
                }
                pushedUuids.push(res.client_uuid);
                pushed++;
                if (res.action === 'inserted') { pushedNew++; } else { pushedUpdated++; }
              }
            } else {
              skipped++;
              if (res.error !== undefined && res.error.length > 0) {
                problems.push(res.error);
              } else {
                problems.push(`推送 ${res.client_uuid} 未落库（${res.action}）`);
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

      // ---------- 3. 合并远端快照 ----------
      progressPercent = 86;
      this.emitProgress(showProgress, 4, progressPercent, pushed, 0, '正在合并远端变更…');
      const pendingNow: PendingDelete[] = await this.db.getPendingDeletes();
      const pendingUuids: string[] = [];
      const pendingRids: number[] = [];
      for (const p of pendingNow) {
        if (p.clientUuid.length > 0) {
          pendingUuids.push(p.clientUuid);
        }
        if (p.remoteId > 0) {
          pendingRids.push(p.remoteId);
        }
      }
      const pullRes: PullResult = await this.applyRemote(snapshot.records,
        pendingUuids, pendingRids, pushedUuids, deletedUuids, conflictUuids);
      pulled += pullRes.pulled;
      pulledNew += pullRes.pulledNew;
      pulledUpdated += pullRes.pulledUpdated;
      skipped += pullRes.skipped;

      // ---------- 4. 远端删除对账 ----------
      const localAll: Record[] = await this.db.getAllRecords();
      const candidates: Record[] = [];
      for (const r of localAll) {
        const uuid: string = r.clientUuid !== undefined && r.clientUuid !== null ?
          r.clientUuid : '';
        const rid: number = r.remoteId !== undefined && r.remoteId !== null ? r.remoteId : 0;
        if (r.dirty === true || rid <= 0) {
          continue;
        }
        if (uuid.length > 0 && remoteByUuid.has(uuid)) {
          continue;
        }
        if (remoteByRid.has(rid)) {
          continue;
        }
        if (pendingUuids.indexOf(uuid) >= 0 || pendingRids.indexOf(rid) >= 0) {
          continue;
        }
        if (pushedUuids.indexOf(uuid) >= 0 || conflictUuids.indexOf(uuid) >= 0) {
          continue;
        }
        candidates.push(r);
      }
      if (snapshot.count === 0 && candidates.length > 0) {
        // 服务端说一条都没有、本地却有已同步记录：可能是真删光，
        // 也可能是冷缓存/故障空响应。宁可报失败不删，防误删整本账；
        // 真删光时在 App 里删本地记录即可，墓碑会同步过去。
        problems.push('服务端返回空列表，已跳过删除对账以防误删');
      } else {
        for (const r of candidates) {
          // 删除前再确认仍是干净记录：拉取途中刚编辑过的不删
          const gone: boolean = await this.db.deleteSyncedIfClean(r.id);
          if (gone) {
            removed++;
          }
        }
      }

      // ---------- 5. 更新冲突基准 ----------
      // 基准 = 本轮结束时已知的服务端状态：快照 - 已删 + 已推送内容。
      // 只在本轮无失败时更新：中途失败保持旧基准，下一轮冲突能重新
      // 检出（副本有防重），不会把远端版本悄悄冲掉。
      if (problems.length === 0) {
        try {
          const nextBaseline: Map<string, string> = new Map<string, string>();
          for (const r of snapshot.records) {
            const uuid: string = r.client_uuid !== undefined && r.client_uuid !== null ?
              r.client_uuid : '';
            if (uuid.length > 0 && deletedUuids.indexOf(uuid) < 0) {
              nextBaseline.set(uuid, this.remoteHash(r));
            }
          }
          for (const r of toPush) {
            const uuid: string = r.clientUuid !== undefined && r.clientUuid !== null ?
              r.clientUuid : '';
            if (uuid.length > 0 && pushedUuids.indexOf(uuid) >= 0) {
              nextBaseline.set(uuid, this.localHash(r));
            }
          }
          await this.config.setSyncBaseline(nextBaseline);
        } catch (e) {
          warnings.push('冲突基准保存失败');
        }
      }

      ok = problems.length === 0;
      if (ok && revBefore.length > 0) {
        try {
          await this.config.setLastRevFor(serverUid, revBefore);
        } catch (e) {
          // rev 写失败只会让下一轮多同步一次，不影响本轮结论
        }
      }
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
      let msg: string = `推送 ${pushed} 条（新增 ${pushedNew}，更新 ${pushedUpdated}，删除 ${pushedDeleted}），` +
        `拉取 ${pulled} 条（新增 ${pulledNew}，更新 ${pulledUpdated}）`;
      if (removed > 0) {
        msg += `，远端已删同步移除 ${removed} 条`;
      }
      if (conflicts > 0) {
        msg += `，${conflicts} 条冲突已保留副本`;
      }
      if (skipped > 0) {
        msg += `，跳过 ${skipped} 条`;
      }
      if (warnings.length > 0) {
        msg += `（${warnings.join('；')}）`;
      }
      if (problems.length > 0) {
        msg += `，${problems.length} 条失败${reasonText}`;
      }
      try {
        await this.config.recordSync(ok, msg);
      } catch (e) {
        // 记录同步状态失败不改变本轮结论（旧版会把成功报成失败并降权服务器）
      }
      const result: SyncResult = {
        ok: ok, pushed: pushed, pushedNew: pushedNew, pushedUpdated: pushedUpdated,
        pushedDeleted: pushedDeleted, pulled: pulled, pulledNew: pulledNew,
        pulledUpdated: pulledUpdated, skipped: skipped,
        removed: removed, conflicts: conflicts, message: msg, busy: false
      };
      // v15：ok 且本地有变化才通知（分类刷新也算，即使记录没变）；
      // 实际通知放在 finally 里 running 复位之后，监听者里再触发
      // 同步/轮询不会被本轮 running 挡住。失败路径永不通知。
      shouldNotify = ok && (pulled > 0 || removed > 0 || conflicts > 0 || categoriesRefreshed);
      if (ok) {
        const doneDetail: string = pushed + pulled + removed > 0 ?
          `新增 ${pushedNew + pulledNew} 条 · 更新 ${pushedUpdated + pulledUpdated} 条 · 删除 ${pushedDeleted + removed} 条` +
          (conflicts > 0 ? ` · 冲突 ${conflicts} 条已保留副本` : '') :
          '已是最新，无变更';
        this.emitProgress(showProgress, 5, 100, pushed, pulled, doneDetail);
      } else {
        this.emitProgress(showProgress, 6, progressPercent, pushed, pulled,
          `${problems.length} 条未同步成功${reasonText}，稍后将自动重试`);
      }
      return result;
    } catch (e) {
      const err = e as Error;
      // 本轮那台服务器请求失败，降权；下次同步选路会自动换一台。
      // 按捕获的 uid 罚，同步途中 active 被切走也不误伤新台。
      this.selector.reportFailure(syncUid);
      const msg: string = `同步失败：${err.message}`;
      try {
        await this.config.recordSync(false, msg);
      } catch (e2) {
        // 同上，状态记录失败不掩盖原始错误
      }
      console.error(`SyncService: ${msg}`);
      const result: SyncResult = {
        ok: false, pushed: pushed, pushedNew: pushedNew, pushedUpdated: pushedUpdated,
        pushedDeleted: pushedDeleted, pulled: pulled, pulledNew: pulledNew,
        pulledUpdated: pulledUpdated, skipped: skipped,
        removed: removed, conflicts: conflicts, message: msg, busy: false
      };
      this.emitProgress(showProgress, 6, progressPercent, pushed, pulled,
        `${err.message}，本地数据已保存，稍后将自动重试`);
      return result;
    } finally {
      this.running = false;
      this.lastAttemptAt = Date.now();
      this.lastAttemptOk = ok;
      if (shouldNotify) {
        this.notifySyncListeners();
      }
    }
  }

  /**
   * 刷新全局分类缓存（CategoryStore）。
   *
   * 抽成公开方法，除了同步流程调用，分类维护页 CRUD 成功后来一发，
   * 记账页的「分类 / 明细」下拉立刻就能选到新加的项 / 新改的名。
   * 失败只返回 false，不抛 —— 分类刷新失败不该阻断记账与同步。
   * 返回值是「缓存是否真有变化」（CategoryStore.apply 的 changed），
   * 拉取成功但无变化也返回 false，界面据此决定要不要刷新。
   *
   * v13：校验 ok；字段缺失传 undefined（保留旧缓存），
   * 明确空数组原样传（删光就清空，不再复活已删分类）。
   */
  async refreshCategories(): Promise<boolean> {
    const outcome: CategoryRefreshOutcome = await this.refreshCategoriesOutcome();
    return outcome.changed;
  }

  /**
   * 分类刷新（带结果区分）：在途合并 + 代次 + uid 变化丢弃。
   *
   * - 同一 uid 已有刷新在途：直接共用同一任务，不并发打两份 /cats；
   * - 不同 uid 的新请求：代次递增使在途旧结果作废，排在旧任务后执行；
   * - 拉取途中 active uid 变了（切服务器/删台）：旧台的分类不落缓存。
   * capturedClient/capturedUid 由同步流程传入本轮捕获值，
   * 不传则在入口捕获当前 active，之后全程只用捕获值。
   */
  private refreshCategoriesOutcome(capturedClient?: NocoClient,
    capturedUid?: string): Promise<CategoryRefreshOutcome> {
    if (!this.config.isReady()) {
      const none: CategoryRefreshOutcome = { ok: false, changed: false };
      return Promise.resolve(none);
    }
    const uid: string = capturedUid !== undefined ? capturedUid : this.config.getActiveUid();
    const client: NocoClient = capturedClient !== undefined ? capturedClient :
      new NocoClient(this.config.getServerUrl(), this.config.getApiKey());
    if (this.catRefreshTask !== null && this.catRefreshUid === uid &&
      this.catRefreshUrl === client.getBaseUrl()) {
      return this.catRefreshTask;
    }
    if (this.catRefreshTask !== null) {
      // 换台刷新：作废在途旧代次，旧任务收尾后跑新台的
      const chainGen: number = ++this.catRefreshGen;
      const prev: Promise<CategoryRefreshOutcome> = this.catRefreshTask;
      const chained: Promise<CategoryRefreshOutcome> = prev.then(
        (_prev: CategoryRefreshOutcome): Promise<CategoryRefreshOutcome> => {
          // 排队期间又来了更新的请求：这一代直接跳过，不落缓存
          if (this.catRefreshGen !== chainGen) {
            const skipped: CategoryRefreshOutcome = { ok: false, changed: false };
            return Promise.resolve(skipped);
          }
          return this.startCategoryRefresh(client, uid);
        });
      this.catRefreshTask = chained;
      this.catRefreshUid = uid;
      this.catRefreshUrl = client.getBaseUrl();
      return chained;
    }
    return this.startCategoryRefresh(client, uid);
  }

  private startCategoryRefresh(client: NocoClient,
    uid: string): Promise<CategoryRefreshOutcome> {
    const gen: number = ++this.catRefreshGen;
    const task: Promise<CategoryRefreshOutcome> = this.doRefreshCategories(client, uid, gen);
    this.catRefreshTask = task;
    this.catRefreshUid = uid;
    this.catRefreshUrl = client.getBaseUrl();
    return task;
  }

  private async doRefreshCategories(client: NocoClient, uid: string,
    gen: number): Promise<CategoryRefreshOutcome> {
    try {
      const detail: CatsDetail = await client.catsDetail();
      // 代次被更新请求作废，或 active 已切到别的台：丢弃，不落缓存
      if (gen !== this.catRefreshGen || this.config.getActiveUid() !== uid ||
        this.config.getServerUrl() !== client.getBaseUrl()) {
        const dropped: CategoryRefreshOutcome = { ok: false, changed: false };
        return dropped;
      }
      if (detail === undefined || detail === null || detail.ok !== true) {
        const bad: CategoryRefreshOutcome = { ok: false, changed: false };
        return bad;
      }
      const expCats: string[] | undefined = detail.expense !== undefined &&
        detail.expense !== null ? detail.expense : undefined;
      const incCats: string[] | undefined = detail.income !== undefined &&
        detail.income !== null ? detail.income : undefined;
      const detCats: string[] | undefined = detail.detail !== undefined &&
        detail.detail !== null ? detail.detail : undefined;
      const allCats: string[] | undefined = detail.full !== undefined &&
        detail.full !== null ? detail.full : undefined;
      const changed: boolean = await this.categoryStore.apply(expCats, incCats, detCats, allCats,
        detail.color_detail, detail.color_cat, detail.color_flag, detail.detail_map);
      const done: CategoryRefreshOutcome = { ok: true, changed: changed };
      return done;
    } catch (e) {
      const failed: CategoryRefreshOutcome = { ok: false, changed: false };
      return failed;
    } finally {
      if (gen === this.catRefreshGen) {
        this.catRefreshTask = null;
        this.catRefreshUid = '';
        this.catRefreshUrl = '';
      }
    }
  }

  /**
   * 把远端快照合并进本地。
   * 跳过：仍在待删墓碑中的（防复活）、本轮刚推送的（内容已一致）、
   * 本轮已推删除的；冲突原记录强制接受远端版本（本地版已存副本）。
   * 本地干净且内容与远端一致的记录不写库（全量拉取的性能关键）。
   */
  private async applyRemote(recs: RemoteRecord[], pendingUuids: string[],
    pendingRids: number[], pushedUuids: string[], deletedUuids: string[],
    conflictUuids: string[]): Promise<PullResult> {
    let pulled: number = 0;
    let pulledNew: number = 0;
    let pulledUpdated: number = 0;
    let skipped: number = 0;
    const localAll: Record[] = await this.db.getAllRecords();
    const localByUuid: Map<string, Record> = new Map<string, Record>();
    const localByRid: Map<number, Record> = new Map<number, Record>();
    for (const r of localAll) {
      const uuid: string = r.clientUuid !== undefined && r.clientUuid !== null ?
        r.clientUuid : '';
      const rid: number = r.remoteId !== undefined && r.remoteId !== null ? r.remoteId : 0;
      if (uuid.length > 0) {
        localByUuid.set(uuid, r);
      }
      if (rid > 0) {
        localByRid.set(rid, r);
      }
    }
    for (const r of recs) {
      const uuid: string = r.client_uuid !== undefined && r.client_uuid !== null ?
        r.client_uuid : '';
      const rid: number = r.remote_id !== undefined && r.remote_id !== null ? r.remote_id : 0;
      if (uuid.length === 0 && rid <= 0) {
        // 既无幂等键又无远端 ID，无法定位，跳过
        skipped++;
        continue;
      }
      if ((uuid.length > 0 && pendingUuids.indexOf(uuid) >= 0) ||
        (rid > 0 && pendingRids.indexOf(rid) >= 0)) {
        // 本地已删、墓碑还没推成功：绝不拉回来复活
        continue;
      }
      if (uuid.length > 0 && deletedUuids.indexOf(uuid) >= 0) {
        continue;
      }
      if (uuid.length > 0 && pushedUuids.indexOf(uuid) >= 0) {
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
      // 内容没变且本地干净：不写库（全量快照里绝大多数是这种）
      let local: Record | undefined = uuid.length > 0 ? localByUuid.get(uuid) : undefined;
      if (local === undefined && rid > 0) {
        local = localByRid.get(rid);
      }
      const isConflict: boolean = uuid.length > 0 && conflictUuids.indexOf(uuid) >= 0;
      if (local !== undefined && local.dirty !== true && !isConflict &&
        this.localHash(local) === this.remoteHash(r) &&
        (local.remoteId !== undefined && local.remoteId !== null ? local.remoteId : 0) === rid) {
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
      const action: string = await this.db.upsertFromRemote(uuid, rid, payload, isConflict);
      if (action === 'inserted') {
        pulled++;
        pulledNew++;
      } else if (action === 'updated') {
        pulled++;
        pulledUpdated++;
      } else {
        skipped++;
      }
    }
    const result: PullResult = {
      pulled: pulled, pulledNew: pulledNew, pulledUpdated: pulledUpdated, skipped: skipped
    };
    return result;
  }

  /** 首次配置好之后的全量同步 */
  async firstSync(): Promise<SyncResult> {
    return this.sync(true);
  }

  /** 启动/下拉/保存后的同步（v13 每轮全量对账） */
  async quickSync(): Promise<SyncResult> {
    return this.sync(false);
  }

  /**
   * 前台轮询用（建议 30 秒一次）：
   * 先选路再问 rev（当前服务器连不上时自动换一台，不再永久停摆）；
   * rev 按服务器分别比对；本地有 dirty/待删时即使 rev 没变也补推
   * （离线记的账恢复网络后自动同步）。自动同步开关关掉时不跑。
   */
  async syncIfChanged(): Promise<boolean> {
    if (this.running || this.polling || !this.config.isReady() ||
      !this.config.isAutoSync()) {
      return false;
    }
    this.polling = true;
    try {
      return await this.pollOnce();
    } finally {
      this.polling = false;
    }
  }

  private async pollOnce(): Promise<boolean> {
    let revStr: string = '';
    let lastRev: string = '';
    try {
      await this.selector.selectBest();
      const client: NocoClient = new NocoClient(this.config.getServerUrl(), this.config.getApiKey());
      const pollUid: string = this.config.getActiveUid();
      const info: RevInfo = await client.rev();
      if (info.ok !== true || info.rev === undefined || info.rev === null) {
        return false;
      }
      revStr = info.rev;
      // rev 按问的那台记账：await 期间 active 被切走也不串台
      lastRev = await this.config.getLastRevFor(pollUid);
    } catch (e) {
      return false;
    }
    let localPending: number = 0;
    try {
      localPending = await this.db.countDirty() + await this.db.countPendingDeletes();
    } catch (e) {
      localPending = 0;
    }
    if (revStr === lastRev && localPending === 0) {
      return false;
    }
    if (revStr === lastRev && localPending > 0 && !this.lastAttemptOk &&
      Date.now() - this.lastAttemptAt < SyncService.RETRY_BACKOFF_MS) {
      // 上一轮刚失败（多半还没网）：别每 30 秒全量重试，退避两分钟。
      // rev 变化（远端有新数据）时不受退避限制。
      return false;
    }
    // 已持有 polling 标记，走内部入口（公开 sync 会被互斥检查挡回 busy）
    const r: SyncResult = await this.syncInternal(false, false);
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
