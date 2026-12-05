import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';

/** 服务端返回的一条记录 */
export interface RemoteRecord {
  remote_id: number;
  client_uuid: string;
  amount: number;
  type: string;
  category: string;
  detail: string;
  note: string;
  date: string;
  timestamp: number;
  source: string;
  updated_at: string;
}

/** GET /list 返回 */
export interface ListResult {
  ok: boolean;
  month: string;
  count: number;
  records: RemoteRecord[];
  stats: StatsBlock;
}

/** 汇总块 */
export interface StatsBlock {
  income: number;
  expense: number;
  balance: number;
}

/** 月度统计 */
export interface MonthStat {
  month: string;
  count: number;
  income: number;
  expense: number;
  balance: number;
}

/** GET /stats 返回 */
export interface StatsResult {
  ok: boolean;
  year: string;
  months: MonthStat[];
  total: MonthStat;
}

/** 推送的单条 */
export interface PushItem {
  client_uuid: string;
  remote_id: number;
  amount: number;
  type: string;
  category: string;
  note: string;
  detail: string;
  date: string;
  deleted?: boolean;
}

/** 推送单条结果 */
export interface PushItemResult {
  client_uuid: string;
  action: string;
  remote_id?: number;
  error?: string;
}

/** POST /sync/push 返回 */
/** 轻量版本探针返回 */
/** 分类清单（服务端下发） */
export interface CatsDetail {
  ok: boolean;
  cats: string[];
  full: string[];
  income: string[];
  expense: string[];
  /** 「新明细」单选字段的选项（服务端下发，App 不写死） */
  detail: string[];
}

/** 轻量版本探针返回 */
export interface RevInfo {
  ok: boolean;
  rev: string;
  count: number;
}

export interface PushResult {
  ok: boolean;
  inserted: number;
  updated: number;
  deleted: number;
  skipped: number;
  retry: string[];
  results: PushItemResult[];
  error?: string;
}

/** 通用错误体 */
interface ErrorBody {
  ok: boolean;
  error: string;
}

/**
 * NocoDB 旁路服务（ncquick）客户端
 *
 * 所有请求都带 ?k=<apiKey>，服务器地址和 key 来自 SyncConfig，可运行时修改。
 */
export class NocoClient {
  private baseUrl: string;
  private apiKey: string;

  constructor(baseUrl: string, apiKey: string) {
    let url: string = baseUrl.trim();
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    this.baseUrl = url;
    this.apiKey = apiKey;
  }

  /**
   * CF Tunnel 只把 /add* 转发给本服务，其余业务路径会落到 NocoDB 上变 404。
   * 所以同步接口在客户端统一改写成 /add/* 前缀，服务端两种路径都认。
   */
  private withKey(path: string): string {
    let p: string = path;
    if (p.startsWith('/sync/push')) {
      p = '/add/push' + p.substring('/sync/push'.length);
    } else if (p.startsWith('/sync/rev')) {
      p = '/add/rev' + p.substring('/sync/rev'.length);
    } else if (p.startsWith('/list') || p.startsWith('/stats') || p.startsWith('/cats')) {
      p = '/add' + p;
    }
    const sep: string = p.indexOf('?') >= 0 ? '&' : '?';
    return `${this.baseUrl}${p}${sep}k=${encodeURIComponent(this.apiKey)}`;
  }

  private async request(url: string, method: http.RequestMethod, body: string): Promise<string> {
    const req: http.HttpRequest = http.createHttp();
    try {
      const header: Record<string, string> = { 'Content-Type': 'application/json' };
      const options: http.HttpRequestOptions = {
        method: method,
        header: header,
        connectTimeout: 12000,
        readTimeout: 20000,
        expectDataType: http.HttpDataType.STRING
      };
      if (body.length > 0) {
        options.extraData = body;
      }
      const resp: http.HttpResponse = await req.request(url, options);
      const text: string = resp.result as string;
      if (resp.responseCode !== 200) {
        // 尽量把服务端的 error 抛出来，便于界面提示
        try {
          const err: ErrorBody = JSON.parse(text) as ErrorBody;
          throw new Error(`HTTP ${resp.responseCode}: ${err.error}`);
        } catch (e) {
          throw new Error(`HTTP ${resp.responseCode}`);
        }
      }
      return text;
    } finally {
      req.destroy();
    }
  }

  /** 健康检查 */
  async health(): Promise<boolean> {
    try {
      const text: string = await this.request(this.baseUrl + '/health', http.RequestMethod.GET, '');
      return text.indexOf('"ok": true') >= 0 || text.indexOf('"ok":true') >= 0;
    } catch (e) {
      const err = e as BusinessError;
      console.error(`NocoClient.health 失败: ${err.message}`);
      return false;
    }
  }

  /** 拉取某月记录；month 传空串表示全量 */
  async list(month: string): Promise<ListResult> {
    const path: string = month.length > 0 ? `/list?month=${encodeURIComponent(month)}` : '/list';
    const text: string = await this.request(this.withKey(path), http.RequestMethod.GET, '');
    return JSON.parse(text) as ListResult;
  }

  /** 拉取某年逐月汇总 */
  async stats(year: string): Promise<StatsResult> {
    const text: string = await this.request(this.withKey(`/stats?year=${encodeURIComponent(year)}`),
      http.RequestMethod.GET, '');
    return JSON.parse(text) as StatsResult;
  }

  /** 分类短名列表（用于校验配置是否正确） */
  async cats(): Promise<string[]> {
    const text: string = await this.request(this.withKey('/cats'), http.RequestMethod.GET, '');
    const obj: Record<string, Object> = JSON.parse(text) as Record<string, Object>;
    const full: string[] = obj['full'] as string[];
    return full !== undefined && full !== null ? full : [];
  }

  /** 分类全名列表（含支出/收入全部，用于分类动态刷新） */
  async catsDetail(): Promise<CatsDetail> {
    const text: string = await this.request(this.withKey('/cats'), http.RequestMethod.GET, '');
    return JSON.parse(text) as CatsDetail;
  }

  /** 轻量版本探针：只回几十字节，变了才需要拉数据 */
  async rev(): Promise<RevInfo> {
    const text: string = await this.request(this.withKey('/sync/rev'), http.RequestMethod.GET, '');
    return JSON.parse(text) as RevInfo;
  }

  /** 批量推送（插入/更新/删除都在这里，按 client_uuid 幂等） */
  async push(items: PushItem[]): Promise<PushResult> {
    const wrapper: Record<string, Object> = { 'records': items };
    const body: string = JSON.stringify(wrapper);
    const text: string = await this.request(this.withKey('/sync/push'), http.RequestMethod.POST, body);
    return JSON.parse(text) as PushResult;
  }
}
