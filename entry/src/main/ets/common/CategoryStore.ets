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

export class CategoryStore {
  private static instance: CategoryStore | null = null;
  private prefs: preferences.Preferences | null = null;
  private expense: string[] = [];
  private income: string[] = [];
  private detail: string[] = [];
  /** 服务端下发的全部分类（支出 + 收入），用来判断某个分类名是否已知 */
  private full: string[] = [];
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
    } catch (err) {
      // 读不到就用内置分类，不影响使用
      this.expense = [];
      this.income = [];
      this.detail = [];
      this.full = [];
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
   * 用服务端下发的清单覆盖缓存。
   *
   * 四组各自独立判断：某一组为空时保留旧值 —— 服务端少给一个字段
   * （比如只回 expense 没回 income）时，不会把已有的收入分类清空，
   * 收入分类也就不会退回内置名单或被支出清单顶掉。
   *
   * @returns true 表示清单有变化（界面需要重新读）
   */
  async apply(expense: string[], income: string[], detail: string[], full: string[]): Promise<boolean> {
    const exp: string[] = this.sanitize(expense);
    const inc: string[] = this.sanitize(income);
    const det: string[] = this.sanitize(detail);
    const all: string[] = this.sanitize(full);
    if (exp.length === 0 && inc.length === 0 && det.length === 0 && all.length === 0) {
      return false;
    }
    const before: string[][] = [this.expense, this.income, this.detail, this.full];
    const beforeStr: string = JSON.stringify(before);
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
    const after: string[][] = [this.expense, this.income, this.detail, this.full];
    const changed: boolean = JSON.stringify(after) !== beforeStr;
    if (this.prefs) {
      try {
        await this.prefs.put(KEY_EXPENSE, JSON.stringify(this.expense));
        await this.prefs.put(KEY_INCOME, JSON.stringify(this.income));
        await this.prefs.put(KEY_DETAIL, JSON.stringify(this.detail));
        await this.prefs.put(KEY_FULL, JSON.stringify(this.full));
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

  /**
   * 全部分类（支出 + 收入，服务端下发的原样）。
   * 用来判断「这个分类名服务端认不认」，从而决定要不要对历史数据做兜底映射。
   */
  getFull(): string[] {
    return this.full;
  }
}
