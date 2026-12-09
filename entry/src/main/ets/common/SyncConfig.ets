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
  private static readonly K_SERVERS: string = 'servers';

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
    await this.initTask;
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

  /** 当前选中的服务器（ServerSelector 通过 setActiveIndex 切换） */
  getServerUrl(): string {
    return this.activeIndex < this.servers.length ? this.servers[this.activeIndex].url : '';
  }

  getApiKey(): string {
    return this.activeIndex < this.servers.length ? this.servers[this.activeIndex].key : '';
  }

  getServers(): ServerEntry[] {
    return this.servers;
  }

  getActiveIndex(): number {
    return this.activeIndex;
  }

  /** 由选路服务设置当前使用的服务器索引 */
  setActiveIndex(index: number): void {
    if (index >= 0 && index < this.servers.length) {
      this.activeIndex = index;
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
    this.servers = servers.map((s: ServerEntry): ServerEntry => ({
      uid: s.uid !== undefined && s.uid.length > 0 ? s.uid : SyncConfig.newUid(),
      url: SyncConfig.normalizeUrl(s.url),
      key: s.key.trim(),
      alias: s.alias.trim(),
      isLan: SyncConfig.detectLan(s.url)
    }));
    if (this.activeIndex >= this.servers.length) {
      this.activeIndex = 0;
    }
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
      this.servers.splice(index, 1);
      if (this.activeIndex >= this.servers.length) {
        this.activeIndex = 0;
      }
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

  /** 上次同步时服务端的版本号，用于轮询判重 */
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

  async recordSync(ok: boolean, msg: string): Promise<void> {
    if (!this.store) {
      return;
    }
    await this.store.put(SyncConfig.K_LAST_AT, Date.now());
    await this.store.put(SyncConfig.K_LAST_MSG, (ok ? '✓ ' : '✗ ') + msg);
    await this.store.flush();
  }
}
