import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

const STORE_NAME: string = 'app_settings';
const KEY_BUDGET: string = 'monthly_budget';

/**
 * 预算首选项工具
 * 复用 app_settings 存储，仅管理月度预算相关读写
 */
export class BudgetPreferences {
  private static instance: BudgetPreferences | null = null;
  private store: preferences.Preferences | null = null;

  private constructor() {
  }

  static getInstance(): BudgetPreferences {
    if (!BudgetPreferences.instance) {
      BudgetPreferences.instance = new BudgetPreferences();
    }
    return BudgetPreferences.instance;
  }

  async init(context: common.UIAbilityContext): Promise<void> {
    this.store = await preferences.getPreferences(context, STORE_NAME);
  }

  /**
   * 保存月度预算（元）；0 表示清除。
   * @returns true 表示已写入；金额非法（NaN/Infinity/负数）或存储未初始化时
   * 返回 false，本次不写。返回 false 而不是抛错，是因为调用方
   * 预算设置入口已下线（设置页只保留数据同步 / 深色模式），此处仍保留包装
   * 以兼容旧版本已保存的预算值与记账页的超支提醒。
   */
  async putBudget(amount: number): Promise<boolean> {
    if (!Number.isFinite(amount) || amount < 0) {
      console.error('BudgetPreferences: 预算金额无效');
      return false;
    }
    if (!this.store) {
      console.error('BudgetPreferences: 存储未初始化');
      return false;
    }
    await this.store.put(KEY_BUDGET, amount);
    await this.store.flush();
    return true;
  }

  /**
   * 读取月度预算，默认 0 表示未设置
   */
  getBudgetSync(): number {
    return (this.store?.getSync(KEY_BUDGET, 0) as number) ?? 0;
  }

  /**
   * 读取月度预算（异步）
   */
  async getBudget(): Promise<number> {
    const val = await this.store?.get(KEY_BUDGET, 0);
    return (val as number) ?? 0;
  }
}
