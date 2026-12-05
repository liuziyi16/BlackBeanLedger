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
/** 只认 #rrggbb，NocoDB 的非法色值一律丢弃 */
const COLOR_PATTERN: RegExp = new RegExp('^#[0-9a-fA-F]{6}$');

/** 颜色持久化用的条目（JSON 数组，避免 Map 不能直接 stringify） */
interface ColorEntry {
  name: string;
  color: string;
}

export class CategoryStore {
  private static instance: CategoryStore | null = null;
  private prefs: preferences.Preferences | null = null;
  private expense: string[] = [];
  private income: string[] = [];
  private detail: string[] = [];
  /** 服务端下发的全部分类（支出 + 收入），用来判断某个分类名是否已知 */
  private full: string[] = [];
  /** 选项颜色：明细 / 分类 / 收支，拿不到时为空 Map（getter 返回 undefined，界面走灰色兜底） */
  private colorDetail: Map<string, string> = new Map<string, string>();
  private colorCat: Map<string, string> = new Map<string, string>();
  private colorFlag: Map<string, string> = new Map<string, string>();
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
    } catch (err) {
      // 读不到就用内置分类，不影响使用
      this.expense = [];
      this.income = [];
      this.detail = [];
      this.full = [];
      this.colorDetail = new Map<string, string>();
      this.colorCat = new Map<string, string>();
      this.colorFlag = new Map<string, string>();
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
   * 用服务端下发的清单覆盖缓存。
   *
   * 四组各自独立判断：某一组为空时保留旧值 —— 服务端少给一个字段
   * （比如只回 expense 没回 income）时，不会把已有的收入分类清空，
   * 收入分类也就不会退回内置名单或被支出清单顶掉。
   *
   * 三个颜色映射是新增的可选尾部参数：老调用方（只传四组）行为完全不变；
   * 服务端回空对象时同样保留旧颜色，不会因为一次失败响应把配色刷没。
   *
   * @returns true 表示清单有变化（界面需要重新读）
   */
  async apply(expense: string[], income: string[], detail: string[], full: string[],
    colorDetail?: Record<string, string>, colorCat?: Record<string, string>,
    colorFlag?: Record<string, string>): Promise<boolean> {
    const exp: string[] = this.sanitize(expense);
    const inc: string[] = this.sanitize(income);
    const det: string[] = this.sanitize(detail);
    const all: string[] = this.sanitize(full);
    if (exp.length === 0 && inc.length === 0 && det.length === 0 && all.length === 0) {
      return false;
    }
    const cd: Map<string, string> = this.sanitizeColors(colorDetail);
    const cc: Map<string, string> = this.sanitizeColors(colorCat);
    const cf: Map<string, string> = this.sanitizeColors(colorFlag);
    const beforeStr: string = JSON.stringify([this.expense, this.income, this.detail, this.full]) +
      this.serializeColors(this.colorDetail) + this.serializeColors(this.colorCat) +
      this.serializeColors(this.colorFlag);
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
    const afterStr: string = JSON.stringify([this.expense, this.income, this.detail, this.full]) +
      this.serializeColors(this.colorDetail) + this.serializeColors(this.colorCat) +
      this.serializeColors(this.colorFlag);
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

  getExpense(): string[] {
    return this.expense;
  }

  getIncome(): string[] {
    return this.income;
  }

  /** 明细节项（「新明细」单选字段）；没拉到过就返回空数组，界面据此隐藏明细区块 */
  getDetail(): string[] {
    return this.detail;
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
