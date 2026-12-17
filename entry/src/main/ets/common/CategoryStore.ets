import { preferences } from '@kit.ArkData';

/**
 * 分类缓存（服务端下发的分类清单 + 明细节项）
 *
 * 作用：你在 NocoDB 里加了新分类，App 不用重新编译就能选到。
 * 策略：启动时先读本地缓存（秒开），同步时向服务端拉一次最新并覆盖；
 *       拉不到（没网 / 没配置）就退回 CategoryConstants 里内置的那 13 个。
 */

const STORE_NAME: string = 'ledger_sync_cfg';
const KEY_EXPENSE: string = 'cats_expense';
const KEY_INCOME: string = 'cats_income';
const KEY_DETAIL: string = 'cats_detail';
const KEY_FULL: string = 'cats_full';
/** 选项颜色（旁路缓存）：KEY 与上面四组独立，空响应不会把已有颜色清掉 */
const KEY_COLOR_DETAIL: string = 'cats_color_detail';
const KEY_COLOR_CAT: string = 'cats_color_cat';
const KEY_COLOR_FLAG: string = 'cats_color_flag';
/** 项目 -> 明细 的分组缓存（JSON 数组）；老服务端不返回时为空串，退回全局明细 */
const KEY_DETAIL_MAP: string = 'cats_detail_map';
/** 手动排序：项目展示顺序（全局，含支出+收入，JSON 数组） */
const KEY_ORDER_PROJECT: string = 'cats_order_project';
/** 手动排序：每个项目下明细的展示顺序（JSON 数组，条目同 DetailMapEntry） */
const KEY_ORDER_DETAIL: string = 'cats_order_detail';
/** 只认 #rrggbb，NocoDB 的非法色值一律丢弃 */
const COLOR_PATTERN: RegExp = new RegExp('^#[0-9a-fA-F]{6}$');

/** 颜色持久化用的条目（JSON 数组，避免 Map 不能直接 stringify） */
interface ColorEntry {
  name: string;
  color: string;
}

/** 「项目 -> 明细」持久化用的条目（同上：preferences 只存字符串，Map 不能直接 stringify） */
interface DetailMapEntry {
  project: string;
  details: string[];
}

export class CategoryStore {
  private static instance: CategoryStore | null = null;
  private prefs: preferences.Preferences | null = null;
  private expense: string[] = [];
  private income: string[] = [];
  private detail: string[] = [];
  /** 服务端下发的全部分类（支出 + 收入），用来判断某个分类名是否已知 */
  private full: string[] = [];
  /**
   * 项目 -> 该项目下的明细。
   *
   * 明细唯一性是「项目 + 明细」组合：同名明细可以挂在两个项目下，
   * 记账页选「购物」时只能看到购物下的明细。空 Map = 服务端没下发
   * detail_map（老版本），调用方退回全局 detail 列表。
   */
  private detailMap: Map<string, string[]> = new Map<string, string[]>();
  /** 选项颜色：明细 / 分类 / 收支，拿不到时为空 Map（getter 返回 undefined，界面走灰色兜底） */
  private colorDetail: Map<string, string> = new Map<string, string>();
  private colorCat: Map<string, string> = new Map<string, string>();
  private colorFlag: Map<string, string> = new Map<string, string>();
  /** 手动排序：项目顺序（只存名字，服务端刷新后按名字重新对齐） */
  private orderProject: string[] = [];
  /** 手动排序：项目 -> 明细顺序 */
  private orderDetail: Map<string, string[]> = new Map<string, string[]>();
  private loaded: boolean = false;
  /** 共享初始化任务：并发 init() await 同一个 Promise，不重复读盘/互相覆盖 */
  private initTask: Promise<void> | null = null;
  /**
   * v15：颜色版本。服务端分类/颜色刷新（apply）、
   * 本地缓存首次读入颜色、改名迁移颜色键时递增。
   * 界面把 getColorVersion() 编进 ForEach key / 派生签名，
   * 改色后旧组件不会因 key 不变而残留旧颜色（area1 F5 同类）。
   */
  private colorVersion: number = 0;

  private constructor() {
  }

  static getInstance(): CategoryStore {
    if (!CategoryStore.instance) {
      CategoryStore.instance = new CategoryStore();
    }
    return CategoryStore.instance;
  }

  async init(context: Context): Promise<void> {
    if (this.loaded) {
      return;
    }
    if (this.initTask !== null) {
      await this.initTask;
      return;
    }
    this.initTask = this.doInit(context);
    try {
      await this.initTask;
    } finally {
      // 成功后 loaded 已置位、任务可清；失败（prefs 打不开）同样清掉，
      // 下次 init() 能重试，不会永远卡在已完成的空任务上
      this.initTask = null;
    }
  }

  private async doInit(context: Context): Promise<void> {
    try {
      this.prefs = await preferences.getPreferences(context, STORE_NAME);
    } catch (err) {
      // preferences 本身打不开：保持内置空缓存，loaded 不置位，下次 init() 可重试
      this.prefs = null;
      return;
    }
    // 每个 key 单独读、单独解析：一个损坏不拖垮其余缓存，好 key 照常用
    this.expense = this.parseStringArray(await this.getPrefString(KEY_EXPENSE));
    this.income = this.parseStringArray(await this.getPrefString(KEY_INCOME));
    this.detail = this.parseStringArray(await this.getPrefString(KEY_DETAIL));
    this.full = this.parseStringArray(await this.getPrefString(KEY_FULL));
    const md: Map<string, string> = this.deserializeColors(await this.getPrefString(KEY_COLOR_DETAIL));
    if (md.size > 0) {
      this.colorDetail = md;
    }
    const mc: Map<string, string> = this.deserializeColors(await this.getPrefString(KEY_COLOR_CAT));
    if (mc.size > 0) {
      this.colorCat = mc;
    }
    const mf: Map<string, string> = this.deserializeColors(await this.getPrefString(KEY_COLOR_FLAG));
    if (mf.size > 0) {
      this.colorFlag = mf;
    }
    const mm: Map<string, string[]> = this.deserializeDetailMap(await this.getPrefString(KEY_DETAIL_MAP));
    if (mm.size > 0) {
      this.detailMap = mm;
    }
    if (this.colorDetail.size > 0 || this.colorCat.size > 0 || this.colorFlag.size > 0) {
      this.colorVersion++;
    }
    this.orderProject = this.parseStringArray(await this.getPrefString(KEY_ORDER_PROJECT));
    const om: Map<string, string[]> = this.deserializeDetailMap(await this.getPrefString(KEY_ORDER_DETAIL));
    if (om.size > 0) {
      this.orderDetail = om;
    }
    this.loaded = true;
  }

  /** 读一个字符串偏好，读不到返回 ''（不抛） */
  private async getPrefString(key: string): Promise<string> {
    if (!this.prefs) {
      return '';
    }
    try {
      return (await this.prefs.get(key, '')) as string;
    } catch (err) {
      return '';
    }
  }

  /** 解析字符串数组缓存：空串或损坏的 JSON 返回 []，不抛 */
  private parseStringArray(src: string): string[] {
    if (src === undefined || src === null || src.length === 0) {
      return [];
    }
    try {
      return this.sanitize(JSON.parse(src) as string[]);
    } catch (err) {
      return [];
    }
  }

  /** 去空、去重（保持服务端下发的顺序），避免脏选项出现在界面上 */
  private sanitize(src: string[]): string[] {
    const out: string[] = [];
    if (src === undefined || src === null) {
      return out;
    }
    for (const one of src) {
      if (one === undefined || one === null) {
        continue;
      }
      const v: string = one.trim();
      if (v.length === 0) {
        continue;
      }
      if (out.indexOf(v) < 0) {
        out.push(v);
      }
    }
    return out;
  }

  /**
   * 颜色清洗：键去空白、值必须是 #rrggbb，其余丢弃。
   * 服务端不下发颜色（老版本）时返回空 Map，界面自动退回灰色。
   */
  private sanitizeColors(src: Record<string, string> | undefined): Map<string, string> {
    const out: Map<string, string> = new Map<string, string>();
    if (src === undefined || src === null) {
      return out;
    }
    const keys: string[] = Object.keys(src);
    for (const k of keys) {
      const name: string = k === undefined || k === null ? '' : k.trim();
      if (name.length === 0) {
        continue;
      }
      const raw: string = src[k];
      if (raw === undefined || raw === null) {
        continue;
      }
      const v: string = raw.trim();
      if (!COLOR_PATTERN.test(v)) {
        continue;
      }
      out.set(name, v);
    }
    return out;
  }

  /** Map -> JSON 数组（preferences 只能存字符串） */
  private serializeColors(m: Map<string, string>): string {
    const arr: ColorEntry[] = [];
    if (m !== undefined && m !== null) {
      m.forEach((v: string, k: string) => {
        arr.push({ name: k, color: v });
      });
    }
    return JSON.stringify(arr);
  }

  /** JSON 数组 -> Map，解析失败返回空 Map（不抛，别让缓存坏数据拖垮启动） */
  private deserializeColors(src: string): Map<string, string> {
    const out: Map<string, string> = new Map<string, string>();
    if (src === undefined || src === null || src.length === 0) {
      return out;
    }
    try {
      const arr: ColorEntry[] = JSON.parse(src) as ColorEntry[];
      if (arr === undefined || arr === null) {
        return out;
      }
      for (const one of arr) {
        if (one === undefined || one === null) {
          continue;
        }
        const name: string = one.name === undefined || one.name === null ? '' : one.name.trim();
        const raw: string = one.color === undefined || one.color === null ? '' : one.color.trim();
        if (name.length === 0 || !COLOR_PATTERN.test(raw)) {
          continue;
        }
        out.set(name, raw);
      }
    } catch (err) {
      return new Map<string, string>();
    }
    return out;
  }

  /**
   * 分组清洗：项目名去空白、明细数组去空去重，空项目直接丢弃。
   * 服务端不下发 detail_map（老版本）时返回空 Map。
   */
  private sanitizeDetailMap(src: Record<string, string[]> | undefined): Map<string, string[]> {
    const out: Map<string, string[]> = new Map<string, string[]>();
    if (src === undefined || src === null) {
      return out;
    }
    const keys: string[] = Object.keys(src);
    for (const k of keys) {
      const project: string = k === undefined || k === null ? '' : k.trim();
      if (project.length === 0) {
        continue;
      }
      const list: string[] = this.sanitize(src[k]);
      if (list.length === 0) {
        continue;
      }
      out.set(project, list);
    }
    return out;
  }

  /** Map -> JSON 数组（preferences 只能存字符串；与 ColorEntry 同一套做法） */
  private serializeDetailMap(m: Map<string, string[]>): string {
    const arr: DetailMapEntry[] = [];
    if (m !== undefined && m !== null) {
      m.forEach((v: string[], k: string) => {
        arr.push({ project: k, details: v });
      });
    }
    return JSON.stringify(arr);
  }

  /** JSON 数组 -> Map，解析失败返回空 Map（坏缓存不能让记账页明细下拉变空） */
  private deserializeDetailMap(src: string): Map<string, string[]> {
    const out: Map<string, string[]> = new Map<string, string[]>();
    if (src === undefined || src === null || src.length === 0) {
      return out;
    }
    try {
      const arr: DetailMapEntry[] = JSON.parse(src) as DetailMapEntry[];
      if (arr === undefined || arr === null) {
        return out;
      }
      for (const one of arr) {
        if (one === undefined || one === null) {
          continue;
        }
        const project: string = one.project === undefined || one.project === null ? '' : one.project.trim();
        if (project.length === 0) {
          continue;
        }
        const list: string[] = this.sanitize(one.details);
        if (list.length === 0) {
          continue;
        }
        out.set(project, list);
      }
    } catch (err) {
      return new Map<string, string[]>();
    }
    return out;
  }

  /** 项目名比对用的归一化：去掉 emoji / 空白 / 标点，只留汉字与字母数字 */
  private aliasKey(name: string): string {
    const out: string[] = [];
    for (let i = 0; i < name.length; i++) {
      const ch: string = name.charAt(i);
      const code: number = name.charCodeAt(i);
      const isDigit: boolean = code >= 48 && code <= 57;
      const isUpper: boolean = code >= 65 && code <= 90;
      const isLower: boolean = code >= 97 && code <= 122;
      const isCjk: boolean = code >= 0x4e00 && code <= 0x9fa5;
      if (isDigit || isUpper || isLower || isCjk) {
        out.push(ch);
      }
    }
    return out.join('');
  }

  /**
   * 用服务端下发的清单覆盖缓存。
   *
   * v13：区分「字段缺失（undefined）」与「明确空数组」。
   * 缺失 = 服务端没下发这一组（老版本/少字段），保留旧缓存；
   * 明确空数组 = 服务端说这一组已经删光，必须覆盖清空，
   * 否则删掉的最后一个分类会在记账页「复活」还能继续选。
   * 颜色映射与 detailMap 同理：undefined 保留，空对象清空。
   *
   * @returns true 表示清单有变化（界面需要重新读）
   */
  async apply(expense: string[] | undefined, income: string[] | undefined,
    detail: string[] | undefined, full: string[] | undefined,
    colorDetail?: Record<string, string>, colorCat?: Record<string, string>,
    colorFlag?: Record<string, string>,
    detailMap?: Record<string, string[]>): Promise<boolean> {
    if (expense === undefined && income === undefined && detail === undefined &&
      full === undefined && colorDetail === undefined && colorCat === undefined &&
      colorFlag === undefined && detailMap === undefined) {
      return false;
    }
    const beforeStr: string = JSON.stringify([this.expense, this.income, this.detail, this.full]) +
      this.serializeColors(this.colorDetail) + this.serializeColors(this.colorCat) +
      this.serializeColors(this.colorFlag) + this.serializeDetailMap(this.detailMap);
    if (expense !== undefined) {
      this.expense = this.sanitize(expense);
    }
    if (income !== undefined) {
      this.income = this.sanitize(income);
    }
    if (detail !== undefined) {
      this.detail = this.sanitize(detail);
    }
    if (full !== undefined) {
      this.full = this.sanitize(full);
    } else if (expense !== undefined || income !== undefined) {
      // 服务端没单独回 full 时，用支出 + 收入拼一份，保证「是否已知分类」判断可用
      this.full = this.sanitize(this.expense.concat(this.income));
    }
    if (colorDetail !== undefined) {
      this.colorDetail = this.sanitizeColors(colorDetail);
    }
    if (colorCat !== undefined) {
      this.colorCat = this.sanitizeColors(colorCat);
    }
    if (colorFlag !== undefined) {
      this.colorFlag = this.sanitizeColors(colorFlag);
    }
    if (detailMap !== undefined) {
      this.detailMap = this.sanitizeDetailMap(detailMap);
    }
    const afterStr: string = JSON.stringify([this.expense, this.income, this.detail, this.full]) +
      this.serializeColors(this.colorDetail) + this.serializeColors(this.colorCat) +
      this.serializeColors(this.colorFlag) + this.serializeDetailMap(this.detailMap);
    const changed: boolean = afterStr !== beforeStr;
    // 只有真变化才递增颜色版本并落盘：无变化的刷新（轮询/同步每轮都来）
    // 不再让界面 key 无谓变化、整列组件重建。改色/换图标属于真变化，照常递增。
    if (changed) {
      this.colorVersion++;
    }
    if (changed && this.prefs) {
      try {
        // 各项互相独立：并行写入后统一 flush，缩短同步完成后的落盘耗时
        await Promise.all([
          this.prefs.put(KEY_EXPENSE, JSON.stringify(this.expense)),
          this.prefs.put(KEY_INCOME, JSON.stringify(this.income)),
          this.prefs.put(KEY_DETAIL, JSON.stringify(this.detail)),
          this.prefs.put(KEY_FULL, JSON.stringify(this.full)),
          this.prefs.put(KEY_COLOR_DETAIL, this.serializeColors(this.colorDetail)),
          this.prefs.put(KEY_COLOR_CAT, this.serializeColors(this.colorCat)),
          this.prefs.put(KEY_COLOR_FLAG, this.serializeColors(this.colorFlag)),
          this.prefs.put(KEY_DETAIL_MAP, this.serializeDetailMap(this.detailMap)),
          this.prefs.put(KEY_ORDER_PROJECT, JSON.stringify(this.orderProject)),
          this.prefs.put(KEY_ORDER_DETAIL, this.serializeDetailMap(this.orderDetail))
        ]);
        await this.prefs.flush();
      } catch (err) {
        // 缓存写失败不影响本次使用
      }
    }
    return changed;
  }

  /** v15：当前颜色版本（颜色刷新/迁移后递增，供界面编进 key 强制重建） */
  getColorVersion(): number {
    return this.colorVersion;
  }

  /** 是否已经从服务端拿到过分类 */
  hasRemote(): boolean {
    return this.expense.length > 0 || this.income.length > 0;
  }

  /** 用别名（去 emoji）把名字对齐到顺序表里的写法，认不出就原样返回 */
  private alignOrderKey(name: string, order: string[]): string {
    for (const o of order) {
      if (o === name) {
        return o;
      }
    }
    const want: string = this.aliasKey(name);
    for (const o of order) {
      if (this.aliasKey(o) === want) {
        return o;
      }
    }
    return name;
  }

  /** 按给定顺序表重排名字列表：表内的按表顺序，表外的新项按原顺序追加在后面 */
  private sortByOrder(names: string[], order: string[]): string[] {
    if (order.length === 0) {
      return names.slice();
    }
    // 每个名字只对齐一次并把结果放到对应顺序槽：原实现按槽位反复扫描 names +
    // alignOrderKey 每次线性扫 order，数据量上来后是 O(n²·m)，这里降为 O(n·m)
    const orderIndex: Map<string, number> = new Map();
    for (let i = 0; i < order.length; i++) {
      if (!orderIndex.has(order[i])) {
        orderIndex.set(order[i], i);
      }
    }
    const buckets: string[][] = [];
    for (let i = 0; i < order.length; i++) {
      const bucket: string[] = [];
      buckets.push(bucket);
    }
    const outside: string[] = [];
    for (const n of names) {
      const key: string = this.alignOrderKey(n, order);
      const idx: number | undefined = orderIndex.get(key);
      if (idx !== undefined) {
        buckets[idx].push(n);
      } else {
        outside.push(n);
      }
    }
    const out: string[] = [];
    for (let i = 0; i < buckets.length; i++) {
      for (const n of buckets[i]) {
        out.push(n);
      }
    }
    for (const n of outside) {
      out.push(n);
    }
    return out;
  }

  /** 手动排序：保存项目展示顺序（传入的是项目名数组） */
  async setProjectOrder(names: string[]): Promise<void> {
    this.orderProject = this.sanitize(names);
    if (this.prefs) {
      try {
        await this.prefs.put(KEY_ORDER_PROJECT, JSON.stringify(this.orderProject));
        await this.prefs.flush();
      } catch (err) {
        // 写失败不影响本次显示
      }
    }
  }

  /** 手动排序：保存某项目下的明细展示顺序 */
  async setDetailOrder(project: string, names: string[]): Promise<void> {
    const key: string = this.alignOrderKey(project, this.getDetailProjects());
    this.orderDetail.set(key, this.sanitize(names));
    if (this.prefs) {
      try {
        await this.prefs.put(KEY_ORDER_DETAIL, this.serializeDetailMap(this.orderDetail));
        await this.prefs.flush();
      } catch (err) {
      }
    }
  }

  /** 手动排序后的项目展示顺序（支出 + 收入合一，供分类页对齐） */
  getProjectOrder(): string[] {
    return this.orderProject.slice();
  }

  /** 手动排序后某项目下的明细展示顺序 */
  getDetailOrder(project: string): string[] {
    const key: string = this.alignOrderKey(project, this.getDetailProjects());
    const v: string[] | undefined = this.orderDetail.get(key);
    return v !== undefined ? v.slice() : [];
  }

  /**
   * 项目改名后，把本地缓存里的旧名全部换成新名并落盘：
   * 手动排序表（只存名字，不迁移的话改名项目会掉到列表末尾）、
   * 支出/收入/全量清单、detail_map 与明细顺序的键、分类颜色键。
   * 服务端刷新（apply）随后会覆盖清单部分；这里保证刷新失败时本地也不残留旧名。
   */
  async renameProjectCache(oldName: string, newName: string): Promise<void> {
    if (oldName.length === 0 || newName.length === 0 || oldName === newName) {
      return;
    }
    const swap = (arr: string[]): string[] => {
      const out: string[] = [];
      for (const n of arr) {
        const v: string = n === oldName ? newName : n;
        if (out.indexOf(v) < 0) {
          out.push(v);
        }
      }
      return out;
    };
    this.orderProject = swap(this.orderProject);
    this.expense = swap(this.expense);
    this.income = swap(this.income);
    this.full = swap(this.full);
    const dm: Map<string, string[]> = new Map<string, string[]>();
    this.detailMap.forEach((v: string[], k: string) => {
      dm.set(k === oldName ? newName : k, v);
    });
    this.detailMap = dm;
    const om: Map<string, string[]> = new Map<string, string[]>();
    this.orderDetail.forEach((v: string[], k: string) => {
      om.set(k === oldName ? newName : k, v);
    });
    this.orderDetail = om;
    const catColor: string | undefined = this.colorCat.get(oldName);
    if (catColor !== undefined) {
      this.colorCat.delete(oldName);
      if (!this.colorCat.has(newName)) {
        this.colorCat.set(newName, catColor);
      }
      this.colorVersion++;
    }
    await this.persistAll();
  }

  /**
   * 明细改名 / 换项目后，迁移本地缓存：
   * detail_map 里从旧项目移到新项目（改名则换名）、明细顺序表同样迁移、
   * 全局明细清单与明细颜色键换名。刷新失败时本地也不残留旧组合。
   */
  async renameDetailCache(oldProject: string, oldDetail: string,
    newProject: string, newDetail: string): Promise<void> {
    if (oldDetail.length === 0 || newDetail.length === 0) {
      return;
    }
    if (oldProject === newProject && oldDetail === newDetail) {
      return;
    }
    const moveInMap = (m: Map<string, string[]>): void => {
      const oldList: string[] | undefined = m.get(oldProject);
      if (oldProject === newProject) {
        // 同项目内改名：原位替换，保留手动排好的顺序（旧实现删旧名再追加会掉到末尾）
        if (oldList !== undefined) {
          const replaced: string[] = [];
          for (const n of oldList) {
            const v: string = n === oldDetail ? newDetail : n;
            if (replaced.indexOf(v) < 0) {
              replaced.push(v);
            }
          }
          if (replaced.indexOf(newDetail) < 0) {
            replaced.push(newDetail);
          }
          m.set(newProject, replaced);
        } else {
          const newList: string[] | undefined = m.get(newProject);
          const merged: string[] = newList !== undefined ? newList.slice() : [];
          if (merged.indexOf(newDetail) < 0) {
            merged.push(newDetail);
          }
          m.set(newProject, merged);
        }
        return;
      }
      if (oldList !== undefined) {
        const rest: string[] = [];
        for (const n of oldList) {
          if (n !== oldDetail) {
            rest.push(n);
          }
        }
        if (rest.length > 0) {
          m.set(oldProject, rest);
        } else {
          m.delete(oldProject);
        }
      }
      const newList: string[] | undefined = m.get(newProject);
      const merged: string[] = newList !== undefined ? newList.slice() : [];
      if (merged.indexOf(newDetail) < 0) {
        merged.push(newDetail);
      }
      m.set(newProject, merged);
    };
    moveInMap(this.detailMap);
    moveInMap(this.orderDetail);
    if (oldDetail !== newDetail) {
      const det: string[] = [];
      for (const n of this.detail) {
        const v: string = n === oldDetail ? newDetail : n;
        if (det.indexOf(v) < 0) {
          det.push(v);
        }
      }
      this.detail = det;
      const c: string | undefined = this.colorDetail.get(oldDetail);
      if (c !== undefined) {
        this.colorDetail.delete(oldDetail);
        if (!this.colorDetail.has(newDetail)) {
          this.colorDetail.set(newDetail, c);
        }
        this.colorVersion++;
      }
    }
    await this.persistAll();
  }

  /** 把全部缓存写回 preferences（apply 与改名迁移共用，写失败不抛） */
  private async persistAll(): Promise<void> {
    if (!this.prefs) {
      return;
    }
    try {
      await this.prefs.put(KEY_EXPENSE, JSON.stringify(this.expense));
      await this.prefs.put(KEY_INCOME, JSON.stringify(this.income));
      await this.prefs.put(KEY_DETAIL, JSON.stringify(this.detail));
      await this.prefs.put(KEY_FULL, JSON.stringify(this.full));
      await this.prefs.put(KEY_COLOR_DETAIL, this.serializeColors(this.colorDetail));
      await this.prefs.put(KEY_COLOR_CAT, this.serializeColors(this.colorCat));
      await this.prefs.put(KEY_COLOR_FLAG, this.serializeColors(this.colorFlag));
      await this.prefs.put(KEY_DETAIL_MAP, this.serializeDetailMap(this.detailMap));
      await this.prefs.put(KEY_ORDER_PROJECT, JSON.stringify(this.orderProject));
      await this.prefs.put(KEY_ORDER_DETAIL, this.serializeDetailMap(this.orderDetail));
      await this.prefs.flush();
    } catch (err) {
      // 缓存写失败不影响本次使用
    }
  }

  getExpense(): string[] {
    return this.sortByOrder(this.expense, this.orderProject);
  }

  getIncome(): string[] {
    return this.sortByOrder(this.income, this.orderProject);
  }

  /** 明细节项（「新明细」单选字段）；没拉到过就返回空数组，界面据此隐藏明细区块 */
  getDetail(): string[] {
    return this.detail.slice();
  }

  /** 有明细的项目名（detail_map 的键，保持服务端下发顺序；空数组 = 老服务端没下发） */
  getDetailProjects(): string[] {
    const out: string[] = [];
    this.detailMap.forEach((v: string[], k: string) => {
      out.push(k);
    });
    return this.sortByOrder(out, this.orderProject);
  }

  /**
   * 把 detail_map 里的项目名对齐到分类清单里的写法。
   *
   * 词库表「项目一级」可能写成「购物日用」，而「新项目」选项是「🛒购物日用」；
   * 记录里存的是后者。不做对齐的话，明细页筛「购物日用·线上」永远筛不到记录。
   * 认不出来就原样返回（新项目还没进分类清单时也能用）。
   */
  canonicalProject(name: string): string {
    if (name === undefined || name === null || name.length === 0) {
      return '';
    }
    if (this.full.indexOf(name) >= 0) {
      return name;
    }
    const want: string = this.aliasKey(name);
    if (want.length === 0) {
      return name;
    }
    for (const c of this.full) {
      if (this.aliasKey(c) === want) {
        return c;
      }
    }
    return name;
  }

  /**
   * 某个项目下的明细（明细唯一性 = 项目 + 明细，同名明细分属不同项目）。
   *
   * - 项目在 detail_map 里：返回该项目自己的明细，别的项目的同名明细不会串进来；
   * - 项目不在里面（新建项目还没挂明细 / 未知项目）：返回空数组，界面就不显示明细区块；
   * - 服务端完全没下发 detail_map（老版本）：退回全局 detail 列表，保持老行为。
   *
   * 项目名比对先精确匹配，再按去 emoji 的别名匹配 —— 词库表里写「购物日用」、
   * 分类选项是「🛒购物日用」时也能对上。
   */
  getDetailsOf(project: string): string[] {
    if (project === undefined || project === null || project.length === 0) {
      return [];
    }
    let result: string[] = [];
    if (this.detailMap.size === 0) {
      result = this.detail;
    } else {
      const hit: string[] | undefined = this.detailMap.get(project);
      if (hit !== undefined) {
        result = hit;
      } else {
        const want: string = this.aliasKey(project);
        if (want.length > 0) {
          const keys: string[] = this.getDetailProjects();
          for (const k of keys) {
            if (this.aliasKey(k) === want) {
              const list: string[] | undefined = this.detailMap.get(k);
              if (list !== undefined) {
                result = list;
              }
              break;
            }
          }
        }
      }
    }
    return this.sortByOrder(result, this.getDetailOrder(project));
  }

  /** 「新明细」某个选项的底色；没配颜色返回 undefined（界面走灰色兜底） */
  getDetailColor(name: string): string | undefined {
    if (name === undefined || name === null || name.length === 0) {
      return undefined;
    }
    return this.colorDetail.get(name);
  }

  /** 「新项目」某个分类的底色；没配颜色返回 undefined */
  getCatColor(name: string): string | undefined {
    if (name === undefined || name === null || name.length === 0) {
      return undefined;
    }
    return this.colorCat.get(name);
  }

  /** 「收支」字段某个取值（收入 / 支出）的颜色；没配颜色返回 undefined */
  getFlagColor(name: string): string | undefined {
    if (name === undefined || name === null || name.length === 0) {
      return undefined;
    }
    return this.colorFlag.get(name);
  }

  /**
   * 全部分类（支出 + 收入，服务端下发的原样）。
   * 用来判断「这个分类名服务端认不认」，从而决定要不要对历史数据做兜底映射。
   */
  getFull(): string[] {
    return this.full.slice();
  }
}
