import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

/** 一台同步服务器配置 */
export interface ServerEntry {
  /**
   * 稳定唯一标识。
   *
   * 列表用 ForEach 渲染，key 必须稳定：曾经用「index + version」当 key，
   * 每次输入都 version++ 导致整列卡片销毁重建，输入框反复失焦（表现为卡死）。
   * 增删服务器时 index 会整体位移，只有 uid 能保证组件与数据一一对应。
   */
  uid: string;
  url: string;
  key: string;
  alias: string;
  /** 是否局域网地址（自动识别：192.168./10./172.16-31./127./localhost） */
  isLan: boolean;
}

/**
 * 同步配置持久化（单例）
 *
 * 支持多台服务器：地址与 API Key 都可配置，运行时增删不用重新编译。
 * 选路（局域网优先 + 延迟低 + 故障切换）由 ServerSelector 负责，
 * 这里只维护列表与「当前选中的服务器」。
 */
export class SyncConfig {
  private static instance: SyncConfig | null = null;
  private store: preferences.Preferences | null = null;
  /** 缓存初始化任务：所有调用方 await 同一个 Promise，消除异步竞态 */
  private initTask: Promise<void> | null = null;
  private loaded: boolean = false;

  private static readonly STORE_NAME: string = 'sync_settings';
  private static readonly K_URL: string = 'server_url';
  private static readonly K_KEY: string = 'api_key';
  private static readonly K_AUTO: string = 'auto_sync';
  private static readonly K_LAST_AT: string = 'last_sync_at';
  private static readonly K_LAST_MSG: string = 'last_sync_msg';
  private static readonly K_REV: string = 'last_rev';
  /** v13：rev 按服务器 uid 分开存（键 last_rev_<uid>），不再用全局单键 */
  private static readonly K_REV_PREFIX: string = 'last_rev_';
  /** v13：上次成功同步时服务端内容指纹（uuid -> hash），冲突三方比对基准 */
  private static readonly K_BASELINE: string = 'sync_baseline';
  private static readonly K_SERVERS: string = 'servers';
  private static readonly K_ACTIVE_INDEX: string = 'active_index';

  private servers: ServerEntry[] = [];
  private activeIndex: number = 0;
  private cachedAuto: boolean = true;

  private constructor() {
  }

  static getInstance(): SyncConfig {
    if (!SyncConfig.instance) {
      SyncConfig.instance = new SyncConfig();
    }
    return SyncConfig.instance;
  }

  /** 是否已完成初始化（页面可据此主动补一次 init，避免异步竞态读到空缓存） */
  isInitialized(): boolean {
    return this.loaded;
  }

  /** 生成一台服务器的稳定标识 */
  static newUid(): string {
    return 's' + Date.now().toString(36) + Math.random().toString(36).substring(2, 8);
  }

  async init(context: common.Context): Promise<void> {
    if (this.initTask !== null) {
      await this.initTask;
      return;
    }
    this.initTask = this.doInit(context);
    try {
      await this.initTask;
    } catch (e) {
      // 初始化失败时清掉缓存任务，下次 init() 可以重试（否则永远卡在失败的 Promise 上）
      this.initTask = null;
      throw new Error(`SyncConfig init failed: ${String(e)}`);
    }
  }

  private async doInit(context: common.Context): Promise<void> {
    this.store = await preferences.getPreferences(context, SyncConfig.STORE_NAME);
    this.cachedAuto = (await this.store.get(SyncConfig.K_AUTO, true)) as boolean;
    // 优先读多服务器列表；没有则兼容旧的单服务器配置
    const raw: string = (await this.store.get(SyncConfig.K_SERVERS, '')) as string;
    if (raw.length > 0) {
      try {
        const arr: Object[] = JSON.parse(raw) as Object[];
        this.servers = arr.map((o: Object): ServerEntry => {
          const rec: Record<string, Object> = o as Record<string, Object>;
          const url: string = (rec['url'] as string) ?? '';
          const uid: string = (rec['uid'] as string) ?? '';
          return {
            uid: uid.length > 0 ? uid : SyncConfig.newUid(),
            url: url,
            key: (rec['key'] as string) ?? '',
            alias: (rec['alias'] as string) ?? '',
            isLan: SyncConfig.detectLan(url)
          };
        });
      } catch (e) {
        this.servers = [];
      }
    }
    if (this.servers.length === 0) {
      const oldUrl: string = (await this.store.get(SyncConfig.K_URL, '')) as string;
      const oldKey: string = (await this.store.get(SyncConfig.K_KEY, '')) as string;
      if (oldUrl.length > 0) {
        this.servers = [{
          uid: SyncConfig.newUid(),
          url: oldUrl, key: oldKey, alias: '', isLan: SyncConfig.detectLan(oldUrl)
        }];
      }
    }
    // 恢复上次选中的服务器（越界时回落到 0）
    const savedIndex: number = (await this.store.get(SyncConfig.K_ACTIVE_INDEX, 0)) as number;
    this.activeIndex = savedIndex >= 0 && savedIndex < this.servers.length ? savedIndex : 0;
    this.loaded = true;
  }

  /** 自动识别局域网地址 */
  static detectLan(url: string): boolean {
    const u: string = url.trim().toLowerCase();
    if (u.startsWith('http://192.168.') || u.startsWith('https://192.168.')) {
      return true;
    }
    if (u.startsWith('http://10.') || u.startsWith('https://10.')) {
      return true;
    }
    if (u.startsWith('http://127.') || u.startsWith('https://127.') ||
      u.startsWith('http://localhost') || u.startsWith('https://localhost')) {
      return true;
    }
    // 172.16.0.0 ~ 172.31.255.255
    const m: RegExpMatchArray | null = u.match(/^https?:\/\/172\.(\d+)\./);
    if (m !== null) {
      const n: number = parseInt(m[1], 10);
      return n >= 16 && n <= 31;
    }
    return false;
  }

  /**
   * 当前选中的服务器；选中项没配好（地址/key 为空）时退回第一台配好的，
   * 避免选路切到一台空配置后所有请求都拿空地址去建 client。
   * isReady 的含义不变：仍以「至少一台配好」为准。
   */
  private getActiveServer(): ServerEntry | null {
    if (this.activeIndex >= 0 && this.activeIndex < this.servers.length) {
      const cur: ServerEntry = this.servers[this.activeIndex];
      if (cur.url.length > 0 && cur.key.length > 0) {
        return cur;
      }
    }
    for (const s of this.servers) {
      if (s.url.length > 0 && s.key.length > 0) {
        return s;
      }
    }
    return this.activeIndex >= 0 && this.activeIndex < this.servers.length ?
      this.servers[this.activeIndex] : null;
  }

  /** 当前选中的服务器（ServerSelector 通过 setActiveIndex 切换） */
  getServerUrl(): string {
    const s: ServerEntry | null = this.getActiveServer();
    return s !== null ? s.url : '';
  }

  getApiKey(): string {
    const s: ServerEntry | null = this.getActiveServer();
    return s !== null ? s.key : '';
  }

  /** 当前实际使用服务器的 uid（rev 按它分开记账，避免记错服务器） */
  getActiveUid(): string {
    const s: ServerEntry | null = this.getActiveServer();
    return s !== null ? s.uid : '';
  }

  /** 返回副本（数组与条目都复制）：调用方改动/探活期间的快照不会回写内部列表，
   *  删行移位也不会让已拿到的引用悄悄指向另一台。现有调用方（设置页 map 复制、
   *  ServerSelector 只读）均兼容。 */
  getServers(): ServerEntry[] {
    return this.servers.map((s: ServerEntry): ServerEntry => ({
      uid: s.uid, url: s.url, key: s.key, alias: s.alias, isLan: s.isLan
    }));
  }

  /** 按 uid 找当前下标；不存在返回 -1（探活/选路异步完成后重定位用） */
  indexOfUid(uid: string): number {
    for (let i: number = 0; i < this.servers.length; i++) {
      if (this.servers[i].uid === uid) {
        return i;
      }
    }
    return -1;
  }

  /** 当前 active 的 uid（原始下标口径，不做 getActiveServer 的兜底回退） */
  private activeUidRaw(): string {
    return this.activeIndex >= 0 && this.activeIndex < this.servers.length ?
      this.servers[this.activeIndex].uid : '';
  }

  /**
   * 列表整体替换/删行后按「之前的 active uid」重映射 activeIndex：
   * 还在就跟到新下标；已被删则夹到原位置附近（不越界），
   * 不再出现删掉 active 前面的行后 active 悄悄换台。
   */
  private remapActive(prevUid: string, prevIndex: number): void {
    if (this.servers.length === 0) {
      this.activeIndex = 0;
      return;
    }
    const idx: number = prevUid.length > 0 ? this.indexOfUid(prevUid) : -1;
    if (idx >= 0) {
      this.activeIndex = idx;
      return;
    }
    this.activeIndex = prevIndex >= 0 && prevIndex < this.servers.length ?
      prevIndex : this.servers.length - 1;
  }

  getActiveIndex(): number {
    return this.activeIndex;
  }

  /** 由选路服务设置当前使用的服务器索引（切换后立即持久化，下次启动恢复） */
  setActiveIndex(index: number): void {
    if (index >= 0 && index < this.servers.length) {
      this.activeIndex = index;
      // fire-and-forget：写失败不影响本次使用，下次 saveServers 还会再写一次
      if (this.store) {
        const store: preferences.Preferences = this.store;
        store.put(SyncConfig.K_ACTIVE_INDEX, index).then(() => {
          return store.flush();
        }).catch(() => {
          // 持久化失败忽略
        });
      }
    }
  }

  isAutoSync(): boolean {
    return this.cachedAuto;
  }

  /** 至少有一台配置了地址+key 的服务器 */
  isReady(): boolean {
    return this.servers.some((s: ServerEntry): boolean => s.url.length > 0 && s.key.length > 0);
  }

  private async persistServers(): Promise<void> {
    if (this.activeIndex >= this.servers.length) {
      this.activeIndex = 0;
    }
    if (!this.store) {
      return;
    }
    await this.store.put(SyncConfig.K_SERVERS, JSON.stringify(this.servers));
    await this.store.put(SyncConfig.K_ACTIVE_INDEX, this.activeIndex);
    await this.store.flush();
  }

  /** 兼容旧接口：用单服务器覆盖整个列表（设置页旧保存路径） */
  async save(serverUrl: string, apiKey: string, autoSync: boolean): Promise<void> {
    const url: string = SyncConfig.normalizeUrl(serverUrl);
    this.servers = [{
      uid: SyncConfig.newUid(),
      url: url, key: apiKey.trim(), alias: '', isLan: SyncConfig.detectLan(url)
    }];
    this.activeIndex = 0;
    this.cachedAuto = autoSync;
    if (!this.store) {
      return;
    }
    await this.store.put(SyncConfig.K_AUTO, autoSync);
    await this.store.put(SyncConfig.K_URL, url);
    await this.store.put(SyncConfig.K_KEY, apiKey.trim());
    await this.persistServers();
  }

  /** 保存整个服务器列表 */
  async saveServers(servers: ServerEntry[], autoSync?: boolean): Promise<void> {
    const prevActiveUid: string = this.activeUidRaw();
    const prevActiveIndex: number = this.activeIndex;
    this.servers = servers.map((s: ServerEntry): ServerEntry => ({
      uid: s.uid !== undefined && s.uid.length > 0 ? s.uid : SyncConfig.newUid(),
      url: SyncConfig.normalizeUrl(s.url),
      key: s.key.trim(),
      alias: s.alias.trim(),
      isLan: SyncConfig.detectLan(s.url)
    }));
    this.remapActive(prevActiveUid, prevActiveIndex);
    if (autoSync !== undefined) {
      this.cachedAuto = autoSync;
    }
    if (!this.store) {
      return;
    }
    if (autoSync !== undefined) {
      await this.store.put(SyncConfig.K_AUTO, autoSync);
    }
    await this.persistServers();
  }

  addServer(server: ServerEntry): void {
    this.servers.push({
      uid: SyncConfig.newUid(),
      url: SyncConfig.normalizeUrl(server.url),
      key: server.key.trim(),
      alias: server.alias.trim(),
      isLan: SyncConfig.detectLan(server.url)
    });
  }

  removeServer(index: number): void {
    if (index >= 0 && index < this.servers.length) {
      const prevActiveUid: string = this.activeUidRaw();
      const prevActiveIndex: number = this.activeIndex;
      this.servers.splice(index, 1);
      this.remapActive(prevActiveUid, prevActiveIndex);
    }
  }

  private static normalizeUrl(url: string): string {
    let u: string = url.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  async setAutoSync(on: boolean): Promise<void> {
    this.cachedAuto = on;
    if (!this.store) {
      return;
    }
    await this.store.put(SyncConfig.K_AUTO, on);
    await this.store.flush();
  }

  async getLastSyncAt(): Promise<number> {
    if (!this.store) {
      return 0;
    }
    return (await this.store.get(SyncConfig.K_LAST_AT, 0)) as number;
  }

  async getLastSyncMsg(): Promise<string> {
    if (!this.store) {
      return '';
    }
    return (await this.store.get(SyncConfig.K_LAST_MSG, '')) as string;
  }

  /** 上次同步时服务端的版本号，用于轮询判重（旧全局键，仅兼容保留） */
  async getLastRev(): Promise<string> {
    if (!this.store) {
      return '';
    }
    return await this.store.get(SyncConfig.K_REV, '') as string;
  }

  async setLastRev(rev: string): Promise<void> {
    if (!this.store) {
      return;
    }
    await this.store.put(SyncConfig.K_REV, rev);
    await this.store.flush();
  }

  /**
   * v13：某台服务器上次已消费的 rev。
   * 多台服务器（局域网/公网指向同一后端）各自记账，
   * 在一台上问到的 rev 不再写到另一台头上。
   * 升级后首次读不到返回空串，轮询会多同步一次，无害。
   */
  async getLastRevFor(uid: string): Promise<string> {
    if (!this.store || uid.length === 0) {
      return '';
    }
    return await this.store.get(SyncConfig.K_REV_PREFIX + uid, '') as string;
  }

  async setLastRevFor(uid: string, rev: string): Promise<void> {
    if (!this.store || uid.length === 0) {
      return;
    }
    await this.store.put(SyncConfig.K_REV_PREFIX + uid, rev);
    await this.store.flush();
  }

  /**
   * v13 冲突基准：上次同步结束时服务端每条记录的内容指纹。
   * 下次同步时拿它和当前远端、本地 dirty 三方比对，
   * 判断是只有本地改了、只有远端改了、还是两边都改了（冲突）。
   * 存 preferences，不改数据库结构。读不到/损坏返回空 Map，
   * 调用方退回 updated_at 与上次同步时间比对。
   */
  async getSyncBaseline(): Promise<Map<string, string>> {
    const out: Map<string, string> = new Map<string, string>();
    if (!this.store) {
      return out;
    }
    try {
      const raw: string = (await this.store.get(SyncConfig.K_BASELINE, '')) as string;
      if (raw.length === 0) {
        return out;
      }
      const obj: Record<string, string> = JSON.parse(raw) as Record<string, string>;
      const keys: string[] = Object.keys(obj);
      for (const k of keys) {
        const v: string = obj[k];
        if (k.length > 0 && v !== undefined && v !== null && v.length > 0) {
          out.set(k, v);
        }
      }
    } catch (e) {
      return new Map<string, string>();
    }
    return out;
  }

  async setSyncBaseline(baseline: Map<string, string>): Promise<void> {
    if (!this.store) {
      return;
    }
    const obj: Record<string, string> = {};
    baseline.forEach((v: string, k: string) => {
      obj[k] = v;
    });
    await this.store.put(SyncConfig.K_BASELINE, JSON.stringify(obj));
    await this.store.flush();
  }

  async recordSync(ok: boolean, msg: string): Promise<void> {
    if (!this.store) {
      return;
    }
    // 只有成功才更新上次同步时间；失败只写失败信息，
    // 否则「上次同步」会显示成失败时刻，quickSync 还可能误判成已同步过
    if (ok) {
      await this.store.put(SyncConfig.K_LAST_AT, Date.now());
    }
    await this.store.put(SyncConfig.K_LAST_MSG, (ok ? '✓ ' : '✗ ') + msg);
    await this.store.flush();
  }
}
