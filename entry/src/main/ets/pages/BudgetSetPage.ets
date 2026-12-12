import { promptAction, router } from '@kit.ArkUI';
import { BudgetPreferences } from '../utils/BudgetPreferences';
import { RecordDatabase } from '../database/RecordDatabase';
import { DateUtil } from '../utils/DateUtil';
import { GlassDanger, GlassGhost, GlassIcon } from '../styles/GlassButton';

/**
 * 预算设置页 —— 用户可以设置/修改月度支出预算
 */
@Entry
@Component
struct BudgetSetPage {
  @State budgetInput: string = '';
  /** 本月已支出（用于预算对照显示） */
  @State monthSpendText: string = '';
  private prefs: BudgetPreferences = BudgetPreferences.getInstance();
  private db: RecordDatabase = RecordDatabase.getInstance();
  /** 保存/清除进行中：防连点双 back（area5 L8；孤儿页，恢复入口前先修） */
  @State saving: boolean = false;
  /** 用户改过输入框：onPageShow 重读时不覆盖正在编辑的值 */
  private inputDirty: boolean = false;
  /** 已离开本页：异步完成回调不再 router.back() 二次退页（area5 M11） */
  private leftPage: boolean = false;

  aboutToAppear(): void {
    this.leftPage = false;
    this.loadBudget();
    this.loadMonthSpend();
  }

  /** 返回本页时重读预算与本月支出（area3 L2）；输入已改动时保留用户输入 */
  onPageShow(): void {
    this.leftPage = false;
    if (!this.inputDirty && !this.saving) {
      this.loadBudget();
    }
    this.loadMonthSpend();
  }

  onPageHide(): void {
    this.leftPage = true;
  }

  aboutToDisappear(): void {
    this.leftPage = true;
  }

  private goBack(): void {
    if (this.saving) {
      promptAction.showToast({ message: '保存中，请稍候', duration: 1500 });
      return;
    }
    if (this.leftPage) {
      return;
    }
    this.leftPage = true;
    router.back();
  }

  private finishAndBack(): void {
    if (!this.leftPage) {
      this.leftPage = true;
      router.back();
    }
  }

  private loadBudget(): void {
    const current: number = this.prefs.getBudgetSync();
    this.budgetInput = current > 0 ? current.toString() : '';
  }

  /** 本月已支出 vs 当前预算（只读展示，失败时不显示） */
  private async loadMonthSpend(): Promise<void> {
    try {
      const ym = DateUtil.getCurrentYearMonth();
      const stats = await this.db.getMonthStats(ym.year, ym.month);
      const budget: number = this.prefs.getBudgetSync();
      this.monthSpendText = budget > 0 ?
        `本月已支出 ¥${stats.totalExpense.toFixed(2)} / 预算 ¥${budget.toFixed(2)}` :
        `本月已支出 ¥${stats.totalExpense.toFixed(2)}（未设置预算）`;
    } catch (e) {
      this.monthSpendText = '';
    }
  }

  /** 清除预算按钮：与保存共用 saving 守卫防连点 */
  private async onClearTap(): Promise<void> {
    if (this.saving) {
      return;
    }
    this.saving = true;
    try {
      await this.clearBudgetLocked();
    } finally {
      this.saving = false;
    }
  }

  /** 空输入或 0 = 清除预算（调用方已持有 saving 守卫） */
  private async clearBudgetLocked(): Promise<void> {
    // 注意：putBudget 失败时返回 false 而不是抛错，必须检查返回值
    const ok: boolean = await this.prefs.putBudget(0);
    if (!ok) {
      promptAction.showToast({ message: '保存失败', duration: 2000 });
      return;
    }
    this.budgetInput = '';
    this.inputDirty = false;
    // 保存后重算本月支出对照行，不再靠返回页面掩盖（area5 L8）
    await this.loadMonthSpend();
    promptAction.showToast({ message: '预算已清除', duration: 1500 });
    this.finishAndBack();
  }

  private async onSave(): Promise<void> {
    if (this.saving) {
      return;
    }
    const text: string = this.budgetInput.trim();
    const value: number = text.length === 0 ? 0 : parseFloat(text);
    if (isNaN(value) || value < 0) {
      promptAction.showToast({ message: '请输入有效的预算金额', duration: 2000 });
      return;
    }
    this.saving = true;
    try {
      if (value === 0) {
        await this.clearBudgetLocked();
        return;
      }
      // 注意：putBudget 失败时返回 false 而不是抛错，必须检查返回值
      const ok: boolean = await this.prefs.putBudget(value);
      if (!ok) {
        promptAction.showToast({ message: '保存失败', duration: 2000 });
        return;
      }
      this.inputDirty = false;
      await this.loadMonthSpend();
      promptAction.showToast({ message: '预算已保存', duration: 1500 });
      this.finishAndBack();
    } finally {
      this.saving = false;
    }
  }

  build() {
    Column() {
      // 导航栏
      Row() {
        Button() {
          Text('←').fontSize(22).fontColor($r('app.color.text_primary'));
        }
        .type(ButtonType.Circle)
        .backgroundColor($r('app.color.surface_secondary'))
        .width(40).height(40)
        .attributeModifier(new GlassIcon())
        .onClick(() => { this.goBack(); });

        Text('预算设置')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center);

        Button() {
          Text('保存')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.accent_blue'));
        }
        .backgroundColor($r('app.color.surface_secondary'))
        .height(40)
        .padding({ left: 16, right: 16 })
        .enabled(!this.saving)
        .attributeModifier(new GlassGhost())
        .opacity(this.saving ? 0.45 : 1)
        .onClick(() => { this.onSave(); });
      }
      .width('100%')
      .height(56)
      .padding({ left: 8, right: 8 })
      .backgroundColor($r('app.color.card_background'));

      // 预算输入区
      Column() {
        Text('每月支出预算')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .margin({ bottom: 10 });

        Row() {
          Text('¥')
            .fontSize(28)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
            .margin({ right: 8 });

          TextInput({ placeholder: '0.00', text: this.budgetInput })
            .fontSize(28)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
            .type(InputType.Number)
            .layoutWeight(1)
            .backgroundColor(Color.Transparent)
            .border({ width: { bottom: 2 }, color: $r('app.color.accent_blue') })
            .placeholderColor($r('app.color.text_secondary'))
            .onChange((value: string) => { this.budgetInput = value; this.inputDirty = true; });
        }
        .alignItems(VerticalAlign.Center);

        Text('设为零或不填表示不限制')
          .fontSize(12)
          .fontColor($r('app.color.text_light'))
          .margin({ top: 12 });

        if (this.monthSpendText.length > 0) {
          Text(this.monthSpendText)
            .fontSize(13)
            .fontColor($r('app.color.text_medium'))
            .margin({ top: 8 });
        }

        Button('清除预算')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.expense_red'))
          .backgroundColor($r('app.color.category_bg_expense'))
          .width('100%')
          .height(48)
          .margin({ top: 16 })
          .enabled(!this.saving)
          .attributeModifier(new GlassDanger())
          .opacity(this.saving ? 0.45 : 1)
          .onClick(() => { this.onClearTap(); });
      }
      .width('100%')
      .padding(20)
      .backgroundColor($r('app.color.card_background'))
      .borderRadius(12)
      .margin(16);
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'));
  }
}
