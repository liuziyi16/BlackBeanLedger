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
    try {
      this.prefs = await preferences.getPreferences(context, STORE_NAME);
      const e: string = await this.prefs.get(KEY_EXPENSE, '') as string;
      const i: string = await this.prefs.get(KEY_INCOME, '') as string;
      const d: string = await this.prefs.get(KEY_DETAIL, '') as string;
      const f: string = await this.prefs.get(KEY_FULL, '') as string;
      const cd: string = await this.prefs.get(KEY_COLOR_DETAIL, '') as string;
      const cc: string = await this.prefs.get(KEY_COLOR_CAT, '') as string;
      const cf: string = await this.prefs.get(KEY_COLOR_FLAG, '') as string;
      const dm: string = await this.prefs.get(KEY_DETAIL_MAP, '') as string;
      const op: string = await this.prefs.get(KEY_ORDER_PROJECT, '') as string;
      const od: string = await this.prefs.get(KEY_ORDER_DETAIL, '') as string;
      if (e.length > 0) {
        this.expense = this.sanitize(JSON.parse(e) as string[]);
      }
      if (i.length > 0) {
        this.income = this.sanitize(JSON.parse(i) as string[]);
      }
      if (d.length > 0) {
        this.detail = this.sanitize(JSON.parse(d) as string[]);
      }
      if (f.length > 0) {
        this.full = this.sanitize(JSON.parse(f) as string[]);
      }
      const md: Map<string, string> = this.deserializeColors(cd);
      if (md.size > 0) {
        this.colorDetail = md;
      }
      const mc: Map<string, string> = this.deserializeColors(cc);
      if (mc.size > 0) {
        this.colorCat = mc;
      }
      const mf: Map<string, string> = this.deserializeColors(cf);
      if (mf.size > 0) {
        this.colorFlag = mf;
      }
      const mm: Map<string, string[]> = this.deserializeDetailMap(dm);
      if (mm.size > 0) {
        this.detailMap = mm;
      }
      if (op.length > 0) {
        this.orderProject = this.sanitize(JSON.parse(op) as string[]);
      }
      const om: Map<string, string[]> = this.deserializeDetailMap(od);
      if (om.size > 0) {
        this.orderDetail = om;
      }
    } catch (err) {
      // 读不到就用内置分类，不影响使用
      this.expense = [];
      this.income = [];
      this.detail = [];
      this.full = [];
      this.detailMap = new Map<string, string[]>();
      this.colorDetail = new Map<string, string>();
      this.colorCat = new Map<string, string>();
      this.colorFlag = new Map<string, string>();
      this.orderProject = [];
      this.orderDetail = new Map<string, string[]>();
    }
    this.loaded = true;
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
   * 四组各自独立判断：某一组为空时保留旧值 —— 服务端少给一个字段
   * （比如只回 expense 没回 income）时，不会把已有的收入分类清空，
   * 收入分类也就不会退回内置名单或被支出清单顶掉。
   *
   * 三个颜色映射是新增的可选尾部参数：老调用方（只传四组）行为完全不变；
   * 服务端回空对象时同样保留旧颜色，不会因为一次失败响应把配色刷没。
   *
   * detailMap（项目 -> 明细）同样是可选尾部参数：服务端没回 detail_map
   * 时保留旧缓存，不会把「明细按项目隔离」的能力一次刷没。
   *
   * @returns true 表示清单有变化（界面需要重新读）
   */
  async apply(expense: string[], income: string[], detail: string[], full: string[],
    colorDetail?: Record<string, string>, colorCat?: Record<string, string>,
    colorFlag?: Record<string, string>,
    detailMap?: Record<string, string[]>): Promise<boolean> {
    const exp: string[] = this.sanitize(expense);
    const inc: string[] = this.sanitize(income);
    const det: string[] = this.sanitize(detail);
    const all: string[] = this.sanitize(full);
    const dm: Map<string, string[]> = this.sanitizeDetailMap(detailMap);
    if (exp.length === 0 && inc.length === 0 && det.length === 0 && all.length === 0 &&
      dm.size === 0) {
      return false;
    }
    const cd: Map<string, string> = this.sanitizeColors(colorDetail);
    const cc: Map<string, string> = this.sanitizeColors(colorCat);
    const cf: Map<string, string> = this.sanitizeColors(colorFlag);
    const beforeStr: string = JSON.stringify([this.expense, this.income, this.detail, this.full]) +
      this.serializeColors(this.colorDetail) + this.serializeColors(this.colorCat) +
      this.serializeColors(this.colorFlag) + this.serializeDetailMap(this.detailMap);
    if (exp.length > 0) {
      this.expense = exp;
    }
    if (inc.length > 0) {
      this.income = inc;
    }
    if (det.length > 0) {
      this.detail = det;
    }
    if (all.length > 0) {
      this.full = all;
    } else {
      // 服务端没单独回 full 时，用支出 + 收入拼一份，保证「是否已知分类」判断可用
      const merged: string[] = this.sanitize(this.expense.concat(this.income));
      if (merged.length > 0) {
        this.full = merged;
      }
    }
    if (cd.size > 0) {
      this.colorDetail = cd;
    }
    if (cc.size > 0) {
      this.colorCat = cc;
    }
    if (cf.size > 0) {
      this.colorFlag = cf;
    }
    if (dm.size > 0) {
      this.detailMap = dm;
    }
    const afterStr: string = JSON.stringify([this.expense, this.income, this.detail, this.full]) +
      this.serializeColors(this.colorDetail) + this.serializeColors(this.colorCat) +
      this.serializeColors(this.colorFlag) + this.serializeDetailMap(this.detailMap);
    const changed: boolean = afterStr !== beforeStr;
    if (this.prefs) {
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
    return changed;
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
    const out: string[] = [];
    const used: boolean[] = new Array(order.length).fill(false);
    for (const n of names) {
      const key: string = this.alignOrderKey(n, order);
      const idx: number = order.indexOf(key);
      if (idx >= 0 && !used[idx]) {
        used[idx] = true;
      }
    }
    for (let i = 0; i < order.length; i++) {
      if (!used[i]) {
        continue;
      }
      for (const n of names) {
        const key: string = this.alignOrderKey(n, order);
        if (order.indexOf(key) === i) {
          out.push(n);
        }
      }
    }
    for (const n of names) {
      const key: string = this.alignOrderKey(n, order);
      if (order.indexOf(key) < 0) {
        out.push(n);
      }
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

  getExpense(): string[] {
    return this.sortByOrder(this.expense, this.orderProject);
  }

  getIncome(): string[] {
    return this.sortByOrder(this.income, this.orderProject);
  }

  /** 明细节项（「新明细」单选字段）；没拉到过就返回空数组，界面据此隐藏明细区块 */
  getDetail(): string[] {
    return this.detail;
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
    return this.full;
  }
}
