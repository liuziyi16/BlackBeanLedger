import { http } from '@kit.NetworkKit';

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
  /** 选项颜色：{选项名: '#rrggbb'}，老服务端不返回时缺省 */
  color_cat?: Record<string, string>;
  color_detail?: Record<string, string>;
  color_flag?: Record<string, string>;
  /**
   * 项目 -> 该项目下的明细（词库表按「项目一级」分组）。
   *
   * 明细的唯一性是「项目 + 明细」组合，不是明细名全局唯一，所以同名明细
   * （购物/线上 与 居家/线上）必须靠这张表区分。老服务端不返回时缺省，
   * 此时退回上面的全局 detail 列表（见 CategoryStore.getDetailsOf）。
   */
  detail_map?: Record<string, string[]>;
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


// ==================== 分类维护（/admin/*）类型 ====================

/** 项目树里的一个明细（词库表一行；id 是行的 Id，改名不变） */
export class AdminDetail {
  id: number = 0;
  name: string = '';
  /** 服务端下发的选项颜色（#rrggbb）；没有则为空串，界面自行兜底 */
  color: string = '';
}

/** 项目树里的一个项目（含其下明细；details 为空 = 允许存在的无明细项目） */
export class AdminProject {
  id: number = 0;
  name: string = '';
  /** 收入 / 支出 */
  flag: string = '支出';
  color: string = '';
  details: AdminDetail[] = [];
}

/** /admin/tree 的 stats 块 */
export class AdminTreeStats {
  projects: number = 0;
  details: number = 0;
  income: number = 0;
  expense: number = 0;
}

/** GET /admin/tree 返回（失败时 ok=false 且带中文 error） */
export class AdminTreeResult {
  ok: boolean = false;
  error: string = '';
  rev: string = '';
  httpCode: number = 0;
  projects: AdminProject[] = [];
  stats: AdminTreeStats = new AdminTreeStats();
}

/**
 * 分类维护写操作的结果。
 *
 * 契约里的 snake_case 字段在这里归一化成驼峰 + 默认值，
 * 界面只需判 ok / error / inUse / needCascade，不用到处判 undefined。
 */
export class AdminOpResult {
  ok: boolean = false;
  /** 失败原因：服务端返回的中文 error，或本地兜底文案 */
  error: string = '';
  httpCode: number = 0;
  id: number = 0;
  name: string = '';
  flag: string = '';
  project: string = '';
  /** 删项目：服务端要求二次确认（need_cascade） */
  needCascade: boolean = false;
  /** 删项目：会被一并删除的明细数（契约 details） */
  detailCount: number = 0;
  /** 删明细：仍在使用该明细的记账记录数（契约 in_use） */
  inUse: number = 0;
  /** 历史记账记录受影响条数 */
  recordsAffected: number = 0;
  deletedProjects: number = 0;
  deletedDetails: number = 0;
}

/** 写操作响应体（字段与契约一致，全部可选） */
interface AdminRespBody {
  ok?: boolean;
  error?: string;
  id?: number;
  name?: string;
  flag?: string;
  project?: string;
  need_cascade?: boolean;
  details?: number;
  in_use?: number;
  records_affected?: number;
  deleted_projects?: number;
  deleted_details?: number;
}

/** /admin/tree 响应体 */
interface AdminTreeBody {
  ok?: boolean;
  error?: string;
  rev?: string;
  projects?: AdminProject[];
  stats?: AdminTreeStats;
}

/** 一次 admin 请求的原始响应（HTTP 非 200 也不抛，交给调用方判 ok/error） */
class AdminRaw {
  code: number = 0;
  text: string = '';
}

/** 新建项目请求体 */
class CreateProjectBody {
  name: string = '';
  flag: string = '';
}

/** 新建明细请求体（project 必填，服务端校验） */
class CreateDetailBody {
  project: string = '';
  name: string = '';
}

/** 改项目请求体：只带要改的字段，undefined 会被 JSON.stringify 丢掉 */
class PatchProjectBody {
  id: number = 0;
  name?: string;
  flag?: string;
}

/** 改明细请求体 */
class PatchDetailBody {
  id: number = 0;
  name?: string;
  project?: string;
}

/** 删除请求体 */
class DeleteBody {
  id: number = 0;
  force: boolean = false;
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

  /** 本 client 指向的地址（分类刷新合并/丢弃判断用，不含 key） */
  getBaseUrl(): string {
    return this.baseUrl;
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
    } else if (p.startsWith('/list') || p.startsWith('/stats') || p.startsWith('/cats') || p.startsWith('/admin')) {
      p = '/add' + p;
    }
    const sep: string = p.indexOf('?') >= 0 ? '&' : '?';
    return `${this.baseUrl}${p}${sep}k=${encodeURIComponent(this.apiKey)}`;
  }

  private async request(url: string, method: http.RequestMethod, body: string,
    timeoutMs?: number): Promise<string> {
    const req: http.HttpRequest = http.createHttp();
    try {
      const header: Record<string, string> = { 'Content-Type': 'application/json' };
      const options: http.HttpRequestOptions = {
        method: method,
        header: header,
        // sidecar 冷缓存（重启后首次查 NocoDB 元数据）实测要 20s+，
        // 阅读超时留足余量，避免"测试连接/首次同步"被误判为连不上。
        // timeoutMs 只给探活路径传短超时（3s）；业务请求不传，保持长超时
        connectTimeout: timeoutMs !== undefined && timeoutMs > 0 ? timeoutMs : 15000,
        readTimeout: timeoutMs !== undefined && timeoutMs > 0 ? timeoutMs : 45000,
        expectDataType: http.HttpDataType.STRING
      };
      if (body.length > 0) {
        options.extraData = body;
      }
      const resp: http.HttpResponse = await req.request(url, options);
      const text: string = resp.result as string;
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        // 尽量把服务端的 error 抛出来，便于界面提示。
        // v13：只包 JSON.parse，旧写法把自己抛的带原因异常又 catch 掉，
        // 服务端中文错误永远到不了界面，只剩「HTTP 400」。
        let serverError: string = '';
        try {
          const err: ErrorBody = JSON.parse(text) as ErrorBody;
          if (err.error !== undefined && err.error !== null) {
            serverError = err.error;
          }
        } catch (e) {
          serverError = '';
        }
        if (serverError.length > 0) {
          throw new Error(`HTTP ${resp.responseCode}: ${serverError}`);
        }
        throw new Error(`HTTP ${resp.responseCode}`);
      }
      return text;
    } finally {
      req.destroy();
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
    const text: string = await this.request(this.withKey('/cats?force=1'), http.RequestMethod.GET, '');
    const obj: Record<string, Object> = JSON.parse(text) as Record<string, Object>;
    const full: string[] = obj['full'] as string[];
    return full !== undefined && full !== null ? full : [];
  }

  /** 分类全名列表（含支出/收入全部，用于分类动态刷新） */
  async catsDetail(): Promise<CatsDetail> {
    const text: string = await this.request(this.withKey('/cats?force=1'), http.RequestMethod.GET, '');
    return JSON.parse(text) as CatsDetail;
  }

  /** 轻量版本探针：只回几十字节，变了才需要拉数据。
   *  timeoutMs 仅探活路径（ServerSelector.probeOne）传 3000，
   *  同步/轮询的业务 rev 不传，走默认长超时。 */
  async rev(timeoutMs?: number): Promise<RevInfo> {
    const text: string = await this.request(this.withKey('/sync/rev'), http.RequestMethod.GET, '',
      timeoutMs);
    return JSON.parse(text) as RevInfo;
  }

  /** 批量推送（插入/更新/删除都在这里，按 client_uuid 幂等） */
  async push(items: PushItem[]): Promise<PushResult> {
    const wrapper: Record<string, Object> = { 'records': items };
    const body: string = JSON.stringify(wrapper);
    const text: string = await this.request(this.withKey('/sync/push'), http.RequestMethod.POST, body);
    return JSON.parse(text) as PushResult;
  }

  // ==================== 分类维护（/admin/*） ====================

  /**
   * 发一次 admin 请求，返回原始响应。
   * 与 request() 的区别：HTTP 非 200 不抛异常 —— 契约里的业务错误体
   * （need_cascade / in_use / error）要原样交给界面做二次确认。
   */
  private async adminCall(path: string, method: http.RequestMethod, body: string): Promise<AdminRaw> {
    const req: http.HttpRequest = http.createHttp();
    const raw: AdminRaw = new AdminRaw();
    try {
      const header: Record<string, string> = { 'Content-Type': 'application/json' };
      const options: http.HttpRequestOptions = {
        method: method,
        header: header,
        connectTimeout: 15000,
        readTimeout: 45000,
        expectDataType: http.HttpDataType.STRING
      };
      if (body.length > 0) {
        options.extraData = body;
      }
      const resp: http.HttpResponse = await req.request(this.withKey(path), options);
      raw.code = resp.responseCode;
      raw.text = resp.result as string;
      return raw;
    } finally {
      req.destroy();
    }
  }

  private optStr(v: string | undefined): string {
    if (v === undefined || v === null) {
      return '';
    }
    return v;
  }

  private optNum(v: number | undefined): number {
    if (v === undefined || v === null) {
      return 0;
    }
    return v;
  }

  private parseOpBody(text: string): AdminRespBody | null {
    if (text === undefined || text === null || text.length === 0) {
      return null;
    }
    try {
      return JSON.parse(text) as AdminRespBody;
    } catch (e) {
      return null;
    }
  }

  private parseTreeBody(text: string): AdminTreeBody | null {
    if (text === undefined || text === null || text.length === 0) {
      return null;
    }
    try {
      return JSON.parse(text) as AdminTreeBody;
    } catch (e) {
      return null;
    }
  }

  /** 原始响应 -> 写操作结果（统一在这里把契约字段映射成驼峰） */
  private toOpResult(raw: AdminRaw): AdminOpResult {
    const out: AdminOpResult = new AdminOpResult();
    out.httpCode = raw.code;
    const body: AdminRespBody | null = this.parseOpBody(raw.text);
    if (body === null) {
      out.error = raw.code === 200 ? '服务端返回内容为空' : `服务端返回异常（HTTP ${raw.code}）`;
      return out;
    }
    out.ok = body.ok === true && raw.code >= 200 && raw.code < 300;
    out.error = this.optStr(body.error);
    out.id = this.optNum(body.id);
    out.name = this.optStr(body.name);
    out.flag = this.optStr(body.flag);
    out.project = this.optStr(body.project);
    out.needCascade = body.need_cascade === true;
    out.detailCount = this.optNum(body.details);
    out.inUse = this.optNum(body.in_use);
    out.recordsAffected = this.optNum(body.records_affected);
    out.deletedProjects = this.optNum(body.deleted_projects);
    out.deletedDetails = this.optNum(body.deleted_details);
    if (!out.ok && out.error.length === 0) {
      out.error = `请求失败（HTTP ${raw.code}）`;
    }
    return out;
  }

  /** 原始响应 -> 项目树（明细颜色缺省时继承项目色） */
  private toTreeResult(raw: AdminRaw): AdminTreeResult {
    const out: AdminTreeResult = new AdminTreeResult();
    out.httpCode = raw.code;
    const body: AdminTreeBody | null = this.parseTreeBody(raw.text);
    if (body === null) {
      out.error = raw.code === 200 ? '服务端返回内容为空' : `加载失败（HTTP ${raw.code}）`;
      return out;
    }
    out.ok = body.ok === true && raw.code >= 200 && raw.code < 300;
    out.error = this.optStr(body.error);
    out.rev = this.optStr(body.rev);

    const list: AdminProject[] = [];
    const srcProjects: AdminProject[] | undefined = body.projects;
    if (srcProjects !== undefined && srcProjects !== null) {
      for (const one of srcProjects) {
        const proj: AdminProject = new AdminProject();
        proj.id = this.optNum(one.id);
        proj.name = this.optStr(one.name);
        const f: string = this.optStr(one.flag);
        proj.flag = f.length > 0 ? f : '支出';
        proj.color = this.optStr(one.color);
        const details: AdminDetail[] = [];
        const srcDetails: AdminDetail[] | undefined = one.details;
        if (srcDetails !== undefined && srcDetails !== null) {
          for (const d of srcDetails) {
            const det: AdminDetail = new AdminDetail();
            det.id = this.optNum(d.id);
            det.name = this.optStr(d.name);
            const dc: string = this.optStr(d.color);
            det.color = dc.length > 0 ? dc : proj.color;
            details.push(det);
          }
        }
        proj.details = details;
        list.push(proj);
      }
    }
    out.projects = list;

    const stats: AdminTreeStats = new AdminTreeStats();
    const st: AdminTreeStats | undefined = body.stats;
    if (st !== undefined && st !== null) {
      stats.projects = this.optNum(st.projects);
      stats.details = this.optNum(st.details);
      stats.income = this.optNum(st.income);
      stats.expense = this.optNum(st.expense);
    }
    out.stats = stats;
    if (!out.ok && out.error.length === 0) {
      out.error = `加载失败（HTTP ${raw.code}）`;
    }
    return out;
  }

  /** 完整「项目 - 明细」树 */
  async adminTree(): Promise<AdminTreeResult> {
    const raw: AdminRaw = await this.adminCall('/admin/tree', http.RequestMethod.GET, '');
    return this.toTreeResult(raw);
  }

  /** 新建项目（可以没有明细） */
  async adminCreateProject(name: string, flag: string): Promise<AdminOpResult> {
    const body: CreateProjectBody = new CreateProjectBody();
    body.name = name;
    body.flag = flag;
    const raw: AdminRaw = await this.adminCall('/admin/project', http.RequestMethod.POST,
      JSON.stringify(body));
    return this.toOpResult(raw);
  }

  /** 新建明细（project 必填，必须是已存在的项目） */
  async adminCreateDetail(project: string, name: string): Promise<AdminOpResult> {
    const body: CreateDetailBody = new CreateDetailBody();
    body.project = project;
    body.name = name;
    const raw: AdminRaw = await this.adminCall('/admin/detail', http.RequestMethod.POST,
      JSON.stringify(body));
    return this.toOpResult(raw);
  }

  /** 改项目：name / flag 至少给一个 */
  async adminUpdateProject(id: number, name?: string, flag?: string): Promise<AdminOpResult> {
    const body: PatchProjectBody = new PatchProjectBody();
    body.id = id;
    body.name = name;
    body.flag = flag;
    const raw: AdminRaw = await this.adminCall('/admin/project', http.RequestMethod.PATCH,
      JSON.stringify(body));
    return this.toOpResult(raw);
  }

  /** 改明细：改名 / 换所属项目 */
  async adminUpdateDetail(id: number, name?: string, project?: string): Promise<AdminOpResult> {
    const body: PatchDetailBody = new PatchDetailBody();
    body.id = id;
    body.name = name;
    body.project = project;
    const raw: AdminRaw = await this.adminCall('/admin/detail', http.RequestMethod.PATCH,
      JSON.stringify(body));
    return this.toOpResult(raw);
  }

  /** 删项目：有明细且 force=false 时服务端回 need_cascade，界面二次确认后带 true 重发 */
  async adminDeleteProject(id: number, force: boolean): Promise<AdminOpResult> {
    const body: DeleteBody = new DeleteBody();
    body.id = id;
    body.force = force;
    const raw: AdminRaw = await this.adminCall('/admin/project', http.RequestMethod.DELETE,
      JSON.stringify(body));
    return this.toOpResult(raw);
  }

  /** 删明细：使用中且 force=false 时服务端回 in_use，界面提示后带 true 重发 */
  async adminDeleteDetail(id: number, force: boolean): Promise<AdminOpResult> {
    const body: DeleteBody = new DeleteBody();
    body.id = id;
    body.force = force;
    const raw: AdminRaw = await this.adminCall('/admin/detail', http.RequestMethod.DELETE,
      JSON.stringify(body));
    return this.toOpResult(raw);
  }
}
