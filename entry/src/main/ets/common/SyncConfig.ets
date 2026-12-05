import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

/**
 * 同步配置持久化（单例）
 *
 * 服务器地址、API Key 全部可配置，不硬编码；
 * 换服务器只改这两项，不需要重新编译。
 */
export class SyncConfig {
  private static instance: SyncConfig | null = null;
  private store: preferences.Preferences | null = null;

  private static readonly STORE_NAME: string = 'sync_settings';
  private static readonly K_URL: string = 'server_url';
  private static readonly K_KEY: string = 'api_key';
  private static readonly K_AUTO: string = 'auto_sync';
  private static readonly K_LAST_AT: string = 'last_sync_at';
  private static readonly K_LAST_MSG: string = 'last_sync_msg';
  private static readonly K_REV: string = 'last_rev';

  private cachedUrl: string = '';
  private cachedKey: string = '';
  private cachedAuto: boolean = true;

  private constructor() {
  }

  static getInstance(): SyncConfig {
    if (!SyncConfig.instance) {
      SyncConfig.instance = new SyncConfig();
    }
    return SyncConfig.instance;
  }

  async init(context: common.Context): Promise<void> {
    if (this.store) {
      return;
    }
    this.store = await preferences.getPreferences(context, SyncConfig.STORE_NAME);
    this.cachedUrl = (await this.store.get(SyncConfig.K_URL, '')) as string;
    this.cachedKey = (await this.store.get(SyncConfig.K_KEY, '')) as string;
    this.cachedAuto = (await this.store.get(SyncConfig.K_AUTO, true)) as boolean;
  }

  /** 服务器地址，例如 https://tab.lzylj.kdns.fr（不带末尾斜杠） */
  getServerUrl(): string {
    return this.cachedUrl;
  }

  getApiKey(): string {
    return this.cachedKey;
  }

  isAutoSync(): boolean {
    return this.cachedAuto;
  }

  /** 配置是否完整，可以发起同步 */
  isReady(): boolean {
    return this.cachedUrl.length > 0 && this.cachedKey.length > 0;
  }

  async save(serverUrl: string, apiKey: string, autoSync: boolean): Promise<void> {
    let url: string = serverUrl.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    this.cachedUrl = url;
    this.cachedKey = apiKey.trim();
    this.cachedAuto = autoSync;
    if (!this.store) {
      return;
    }
    await this.store.put(SyncConfig.K_URL, this.cachedUrl);
    await this.store.put(SyncConfig.K_KEY, this.cachedKey);
    await this.store.put(SyncConfig.K_AUTO, this.cachedAuto);
    await this.store.flush();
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
