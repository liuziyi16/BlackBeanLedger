import { SyncConfig, ServerEntry } from './SyncConfig';
import { NocoClient } from './NocoClient';

/** 单台服务器的探活结果 */
export interface ProbeResult {
  /** v15（area3 M12）：稳定身份。结果一律按 uid 存取，删服务器后
   * 其余结果不会因下标左移而整体错位；index 只是展示时的当前位置。 */
  uid: string;
  index: number;
  ok: boolean;
  latency: number;
  isLan: boolean;
  alias: string;
  url: string;
}

/**
 * 服务器选路服务
 *
 * - 自动识别局域网地址（SyncConfig.detectLan）
 * - 定时探活测延迟（默认 60s 一轮），同步前对最优候选复测
 * - 选路策略：局域网优先，其次延迟低；探活失败的排到最后
 * - 故障切换：请求失败时把当前服务器临时降权，下次选路自动换一台
 */
export class ServerSelector {
  private static instance: ServerSelector | null = null;
  private config: SyncConfig = SyncConfig.getInstance();
  private results: Map<string, ProbeResult> = new Map<string, ProbeResult>();
  private probeTimer: number = -1;
  private probing: boolean = false;
  /** 临时失败次数：服务器 uid -> 连续失败数，用于降权 */
  private failCount: Map<string, number> = new Map<string, number>();
  private static readonly PROBE_INTERVAL_MS: number = 60 * 1000;

  private constructor() {
  }

  static getInstance(): ServerSelector {
    if (!ServerSelector.instance) {
      ServerSelector.instance = new ServerSelector();
    }
    return ServerSelector.instance;
  }

  /** 启动定时探活（EntryAbility 初始化后调用一次，重复调用安全） */
  start(): void {
    if (this.probeTimer >= 0) {
      return;
    }
    this.probeAll();
    this.probeTimer = setInterval((): void => {
      this.probeAll();
    }, ServerSelector.PROBE_INTERVAL_MS);
  }

  stop(): void {
    if (this.probeTimer >= 0) {
      clearInterval(this.probeTimer);
      this.probeTimer = -1;
    }
  }

  /** 探活全部服务器（后台执行，不阻塞调用方） */
  async probeAll(): Promise<ProbeResult[]> {
    if (this.probing) {
      return this.snapshot();
    }
    this.probing = true;
    const servers: ServerEntry[] = this.config.getServers();
    const tasks: Promise<ProbeResult>[] = [];
    for (let i: number = 0; i < servers.length; i++) {
      tasks.push(this.probeOne(i, servers[i]));
    }
    try {
      await Promise.all(tasks);
    } catch (e) {
      // 单台失败已在 probeOne 内消化
    } finally {
      this.probing = false;
    }
    this.pruneStaleResults();
    return this.snapshot();
  }

  /** 探活单台：用轻量 /sync/rev 接口测往返耗时 */
  private async probeOne(index: number, server: ServerEntry): Promise<ProbeResult> {
    const start: number = Date.now();
    let ok: boolean = false;
    if (server.url.length > 0 && server.key.length > 0) {
      try {
        const client: NocoClient = new NocoClient(server.url, server.key);
        const rev = await client.rev();
        ok = rev.ok;
      } catch (e) {
        ok = false;
      }
    }
    const latency: number = Date.now() - start;
    const result: ProbeResult = {
      uid: server.uid,
      index: index,
      ok: ok,
      latency: latency,
      isLan: server.isLan,
      alias: server.alias,
      url: server.url
    };
    // 探活途中这台被删了：结果不再落表，免得删掉的服务器「复活」占位
    let stillExists: boolean = false;
    for (const s of this.config.getServers()) {
      if (s.uid === server.uid) {
        stillExists = true;
        break;
      }
    }
    if (stillExists) {
      this.results.set(server.uid, result);
      if (ok) {
        this.failCount.delete(server.uid);
      }
    }
    return result;
  }

  /** 同步前选路：按排序依次复测前几位候选，直到一台可用；失败则按排序换下一台 */
  async selectBest(): Promise<number> {
    const servers: ServerEntry[] = this.config.getServers();
    if (servers.length === 0) {
      return -1;
    }
    // 先按当前探活结果排序
    const ordered: number[] = this.rankIndexes(servers);
    // 依次复测排在前面的候选（最多 3 台），有一台可用就停；
    // 以前只复测首位，首位挂了会直接选中一台没复测过的，同步大概率失败
    const candidates: number[] = ordered.slice(0, 3);
    for (const idx of candidates) {
      await this.probeOne(idx, servers[idx]);
      const r: ProbeResult | undefined = this.results.get(servers[idx].uid);
      if (r !== undefined && r.ok) {
        // v13：只在已复测成功的候选里选。旧逻辑复测后重新全排序，
        // 第 4 台若留有旧的「局域网+成功」记录会排到刚复测成功的
        // 公网服务器前面被选中，而它其实可能已不可达。
        this.config.setActiveIndex(idx);
        return idx;
      }
    }
    // 候选全复测失败：仍选排序第一的尝试一次（探活失败不等于业务接口必失败），
    // 同步失败会 reportFailure 降权，下一轮轮询再选路重试。
    const chosen: number = ordered.length > 0 ? ordered[0] : 0;
    this.config.setActiveIndex(chosen);
    return chosen;
  }

  /** 排序：可用优先 -> 局域网优先 -> 延迟低优先 -> 失败次数少优先 */
  private rankIndexes(servers: ServerEntry[]): number[] {
    const indexes: number[] = [];
    for (let i: number = 0; i < servers.length; i++) {
      if (servers[i].url.length > 0 && servers[i].key.length > 0) {
        indexes.push(i);
      }
    }
    const self = this;
    indexes.sort((a: number, b: number): number => {
      const ra: ProbeResult | undefined = self.results.get(servers[a].uid);
      const rb: ProbeResult | undefined = self.results.get(servers[b].uid);
      const oka: boolean = ra !== undefined && ra.ok;
      const okb: boolean = rb !== undefined && rb.ok;
      // 探活结果缺失时保守视为可用（首次还没探活完也要能同步）
      const knownA: boolean = ra !== undefined;
      const knownB: boolean = rb !== undefined;
      if (knownA && knownB && oka !== okb) {
        return oka ? -1 : 1;
      }
      // 局域网优先
      if (servers[a].isLan !== servers[b].isLan) {
        return servers[a].isLan ? -1 : 1;
      }
      // 连续失败少优先
      const fa: number = self.failCount.get(servers[a].uid) ?? 0;
      const fb: number = self.failCount.get(servers[b].uid) ?? 0;
      if (fa !== fb) {
        return fa - fb;
      }
      // 延迟低优先
      const la: number = ra !== undefined ? ra.latency : Number.MAX_SAFE_INTEGER;
      const lb: number = rb !== undefined ? rb.latency : Number.MAX_SAFE_INTEGER;
      return la - lb;
    });
    return indexes;
  }

  /** 同步/请求失败时调用：给当前服务器降权，下次选路会换一台 */
  reportFailure(): void {
    const uid: string = this.config.getActiveUid();
    if (uid.length === 0) {
      return;
    }
    const n: number = (this.failCount.get(uid) ?? 0) + 1;
    this.failCount.set(uid, n);
    const r: ProbeResult | undefined = this.results.get(uid);
    if (r !== undefined) {
      r.ok = false;
    }
  }

  /** v15：服务器被删除时丢弃它的探活结果与失败计数（设置页删除时调用） */
  forgetServer(uid: string): void {
    this.results.delete(uid);
    this.failCount.delete(uid);
  }

  /** 清掉配置里已不存在的 uid 的残留结果（删除/换配置后的兜底） */
  private pruneStaleResults(): void {
    const alive: string[] = [];
    for (const s of this.config.getServers()) {
      alive.push(s.uid);
    }
    const stale: string[] = [];
    this.results.forEach((v: ProbeResult, k: string) => {
      if (alive.indexOf(k) < 0) {
        stale.push(k);
      }
    });
    this.failCount.forEach((v: number, k: string) => {
      if (alive.indexOf(k) < 0 && stale.indexOf(k) < 0) {
        stale.push(k);
      }
    });
    for (const uid of stale) {
      this.forgetServer(uid);
    }
  }

  /** 当前各服务器探活状态（设置页展示用） */
  snapshot(): ProbeResult[] {
    const servers: ServerEntry[] = this.config.getServers();
    const list: ProbeResult[] = [];
    for (let i: number = 0; i < servers.length; i++) {
      const r: ProbeResult | undefined = this.results.get(servers[i].uid);
      if (r !== undefined) {
        // 按 uid 命中；index/isLan/alias/url 用当前配置刷新，
        // 删行移位后展示的仍是这台自己的结果与当前位置
        list.push({
          uid: servers[i].uid, index: i, ok: r.ok, latency: r.latency,
          isLan: servers[i].isLan, alias: servers[i].alias, url: servers[i].url
        });
      } else {
        list.push({
          uid: servers[i].uid, index: i, ok: false, latency: -1,
          isLan: servers[i].isLan, alias: servers[i].alias, url: servers[i].url
        });
      }
    }
    return list;
  }

  /** 手动探活一台，返回耗时与结果（设置页"测试"按钮用） */
  async probeServer(index: number): Promise<ProbeResult | null> {
    const servers: ServerEntry[] = this.config.getServers();
    if (index < 0 || index >= servers.length) {
      return null;
    }
    return await this.probeOne(index, servers[index]);
  }

  /** v15：按 uid 手动探活（卡片闭包只带 uid，删行移位后不会测错台） */
  async probeServerByUid(uid: string): Promise<ProbeResult | null> {
    const servers: ServerEntry[] = this.config.getServers();
    for (let i: number = 0; i < servers.length; i++) {
      if (servers[i].uid === uid) {
        return await this.probeOne(i, servers[i]);
      }
    }
    return null;
  }

  /** 当前正在使用的服务器探活结果 */
  getActiveResult(): ProbeResult | null {
    const uid: string = this.config.getActiveUid();
    return uid.length > 0 ? (this.results.get(uid) ?? null) : null;
  }
}
