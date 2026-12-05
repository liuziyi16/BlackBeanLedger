import { promptAction } from '@kit.ArkUI';
import { router } from '@kit.ArkUI';
import { InsertRecord, Record } from '../model/RecordModel';
import { RecordDatabase } from '../database/RecordDatabase';
import { DateUtil } from '../utils/DateUtil';
import { getCategoriesByType, EXPENSE_CATEGORIES } from '../constants/CategoryConstants';
import { BudgetPreferences } from '../utils/BudgetPreferences';
import { TabSwitcher } from '../components/TabSwitcher';
import { AmountDisplay } from '../components/AmountDisplay';
import { CategoryGrid } from '../components/CategoryGrid';
import { CustomKeypad } from '../components/CustomKeypad';
import { CategoryStore } from '../common/CategoryStore';

/** 编辑模式路由参数 */
class EditRecordParams {
  record?: Record;
}

/**
 * 记账表单内容组件（支持新增/编辑双模式）
 */
@Component
export struct AddRecordContent {
  @State currentType: 'expense' | 'income' = 'expense';
  @State amountStr: string = '';
  @State amountExpression: string = '';
  @State computedPreview: string = '';
  @State selectedCategory: string = EXPENSE_CATEGORIES[0].name;
  /** 明细（可选），空串表示「无」 */
  @State selectedDetail: string = '';
  /** 明细节项（服务端下发，进页面 / 父页面重新显示时刷新） */
  @State detailOptions: string[] = [];
  /** 父页面每次显示时递增，用来触发明细选项重新读取（同步后选项可能已经变了） */
  @Prop @Watch('onDetailVersionChange') detailVersion: number = 0;
  /** 颜色版本：明细选项同步回来后递增，驱动胶囊重建（CategoryStore 不是响应式，靠它刷新底色） */
  @State colorTick: number = 0;
  @State note: string = '';
  @State selectedDate: Date = new Date();
  @State displayDate: string = '今天';
  /** 编辑模式：传入待编辑的记录 */
  @Prop editRecord?: Record;
  private db: RecordDatabase = RecordDatabase.getInstance();
  private budgetPrefs: BudgetPreferences = BudgetPreferences.getInstance();
  onSaved?: () => void;

  aboutToAppear(): void {
    if (this.editRecord) {
      this.populateEditData();
    } else {
      this.displayDate = '今天';
    }
    this.reloadDetailOptions();
  }

  /** 父页面 onPageShow 时触发：重读一次明细选项，避免同步后还用着旧列表 */
  onDetailVersionChange(): void {
    this.reloadDetailOptions();
    this.colorTick++;
  }

  /**
   * 重新读一次明细节项（可能 18 个以上，由服务端「新明细」字段下发）。
   * 编辑记录时若它已有的明细不在最新选项里，补一个进去，别让用户看不到。
   */
  private reloadDetailOptions(): void {
    const latest: string[] = CategoryStore.getInstance().getDetail();
    const cur: string = this.selectedDetail;
    if (cur.length > 0 && latest.indexOf(cur) < 0) {
      const merged: string[] = [cur];
      for (const one of latest) {
        merged.push(one);
      }
      this.detailOptions = merged;
    } else {
      this.detailOptions = latest;
    }
  }

  /** 明细区块只在「支出」且已拿到选项时显示 —— 明细选项全是支出语义（房贷/电费/车险…） */
  private isDetailVisible(): boolean {
    return this.currentType === 'expense' && this.detailOptions.length > 0;
  }

  /** 编辑模式：用已有数据填充表单 */
  private populateEditData(): void {
    const rec: Record = this.editRecord!;
    this.currentType = rec.type;
    this.amountStr = rec.amount.toString();
    this.amountExpression = rec.amount.toString();
    this.selectedCategory = rec.category;
    this.selectedDetail = rec.detail !== undefined && rec.detail !== null ? rec.detail : '';
    this.note = rec.note;
    this.displayDate = DateUtil.formatMonthDay(new Date(rec.date));
    this.selectedDate = new Date(rec.date);
  }

  private resetForm(): void {
    this.amountStr = '';
    this.amountExpression = '';
    this.computedPreview = '';
    this.selectedCategory = getCategoriesByType(this.currentType)[0].name;
    this.selectedDetail = '';
    this.note = '';
    this.displayDate = '今天';
    this.selectedDate = new Date();
  }

  private switchTab(type: 'expense' | 'income'): void {
    this.currentType = type;
    this.selectedCategory = getCategoriesByType(type)[0].name;
    // 明细跟着类型走：支出页选的「装修」不能带到收入记录上
    this.selectedDetail = '';
  }

  private showDatePicker(): void {
    this.getUIContext().showDatePickerDialog({
      start: new Date('2000-1-1'),
      end: new Date('2100-12-31'),
      selected: this.selectedDate,
      onDateAccept: (value: Date) => {
        this.selectedDate = value;
        this.displayDate = DateUtil.formatMonthDay(value);
      }
    });
  }

  private async saveRecord(): Promise<void> {
    const amount: number = parseFloat(this.amountStr) || 0;
    if (amount <= 0) {
      promptAction.showToast({ message: '请输入金额', duration: 2000 });
      return;
    }
    if (!this.selectedCategory) {
      promptAction.showToast({ message: '请选择分类', duration: 2000 });
      return;
    }

    // 超支检查：仅针对新增支出（非编辑、非收入）
    if (!this.editRecord && this.currentType === 'expense') {
      const budget: number = this.budgetPrefs.getBudgetSync();
      if (budget > 0) {
        try {
          const currentYM = DateUtil.getCurrentYearMonth();
          const monthStats = await this.db.getMonthStats(currentYM.year, currentYM.month);
          const projectedTotal: number = monthStats.totalExpense + amount;
          if (projectedTotal > budget) {
            this.getUIContext().showAlertDialog({
              title: '超支提醒',
              message: `本月已支出 ¥${monthStats.totalExpense.toFixed(2)}，本次 ¥${amount.toFixed(2)}，合计将超出预算 ¥${budget}。\n确定继续记录吗？`,
              primaryButton: {
                value: '继续',
                fontColor: $r('app.color.expense_red'),
                action: () => {
                  this.performSave(amount);
                }
              },
              secondaryButton: {
                value: '取消',
                action: () => {
                }
              }
            });
            return;
          }
        } catch (err) {
          console.error(`预算检查失败: ${JSON.stringify(err)}`);
          // 预算检查出错时不阻断，继续保存
        }
      }
    }

    await this.performSave(amount);
  }

  /** 实际执行保存（已通过校验与超支确认） */
  private async performSave(amount: number): Promise<void> {
    try {
      const dateTime: string = DateUtil.formatDateTime(
        this.displayDate === '今天' ? new Date() : this.selectedDate
      );
      const timestamp: number = DateUtil.getTimestamp(dateTime);
      const newRec: InsertRecord = new InsertRecord();
      newRec.amount = amount;
      newRec.type = this.currentType;
      newRec.category = this.selectedCategory;
      let detailValue: string = this.selectedDetail;
      if (!this.isDetailVisible()) {
        // 明细区块没显示（收入页 / 没拉到选项）时，不能把记录里已有的明细清掉
        detailValue = '';
        if (this.editRecord) {
          const old: string = this.editRecord.detail;
          if (old !== undefined && old !== null) {
            detailValue = old;
          }
        }
      } else if (detailValue.length > 0 && this.detailOptions.indexOf(detailValue) < 0) {
        // 选中值已不在最新选项里（服务端删掉了这个明细），按「无」处理，
        // 判断依据是「值在不在选项清单里」而不是「选项是不是空」
        detailValue = '';
      }
      newRec.detail = detailValue;
      newRec.note = this.note;
      newRec.date = dateTime;
      newRec.timestamp = timestamp;
      if (this.editRecord) {
        await this.db.updateRecord(this.editRecord.id, newRec);
        promptAction.showToast({ message: '修改成功', duration: 2000 });
      } else {
        await this.db.insertRecord(newRec);
        promptAction.showToast({ message: '保存成功', duration: 2000 });
      }
      this.resetForm();
      this.onSaved?.();
    } catch (err) {
      promptAction.showToast({ message: '保存失败', duration: 2000 });
      console.error(`保存记录失败: ${JSON.stringify(err)}`);
    }
  }

  /**
   * 明细的一个选项（胶囊）。空串代表「无」。
   * 选中态沿用分类宫格的写法：底色 + 橙色描边 + 加粗（交互语义优先）。
   * 未选中态用 NocoDB 里「新明细」选项配的底色，没配就退回页面灰。
   */
  @Builder
  buildDetailChip(name: string) {
    Text(name.length === 0 ? '无' : name)
      .fontSize(13)
      .fontColor(this.selectedDetail === name ?
        $r('app.color.category_text_selected') :
        $r('app.color.text_medium'))
      .fontWeight(this.selectedDetail === name ? FontWeight.Medium : FontWeight.Normal)
      .padding({ left: 14, right: 14, top: 8, bottom: 8 })
      .borderRadius(12)
      .backgroundColor(this.selectedDetail === name ?
        $r('app.color.category_bg_selected') :
        (CategoryStore.getInstance().getDetailColor(name) ?? $r('app.color.page_background')))
      .border({
        width: this.selectedDetail === name ? 1.5 : 0,
        color: $r('app.color.accent_orange')
      })
      .onClick(() => {
        this.selectedDetail = name;
      });
  }

  build() {
    Column() {
      Scroll() {
        Column() {
          // Tab 切换
          TabSwitcher({
            currentType: this.currentType,
            onChange: (type: 'expense' | 'income') => this.switchTab(type),
            incomeColor: CategoryStore.getInstance().getFlagColor('收入') ?? '',
            expenseColor: CategoryStore.getInstance().getFlagColor('支出') ?? ''
          });

          // 金额展示
          AmountDisplay({
            expression: this.amountExpression,
            preview: this.computedPreview
          });

          Divider().color($r('app.color.divider')).margin({ left: 16, right: 16 });

          // 分类宫格
          CategoryGrid({
            categories: getCategoriesByType(this.currentType),
            selectedCategory: $selectedCategory,
            colorVersion: this.detailVersion
          });

          Divider().color($r('app.color.divider')).margin({ left: 16, right: 16 });

          // 明细（可选）：只给支出用 —— 选项全是支出语义（房贷/电费/车险…），收入页不显示
          if (this.currentType === 'expense' && this.detailOptions.length > 0) {
            Column() {
              Text('明细 (可选)')
                .fontSize(13)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .margin({ bottom: 8 });

              Scroll() {
                Row({ space: 8 }) {
                  this.buildDetailChip('');
                  ForEach(this.detailOptions, (opt: string, idx: number) => {
                    this.buildDetailChip(opt);
                  }, (opt: string, idx: number) => `${idx}_${opt}_${this.colorTick}`)
                }
                .padding({ right: 16 });
              }
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)
              .edgeEffect(EdgeEffect.Spring)
              .width('100%');
            }
            .width('100%')
            .padding({ left: 16, top: 12, bottom: 12 })
            .backgroundColor($r('app.color.card_background'))
            .alignItems(HorizontalAlign.Start);

            Divider().color($r('app.color.divider')).margin({ left: 16, right: 16 });
          }

          // 备注
          Row() {
            TextInput({ placeholder: '备注 (可选)', text: this.note })
              .fontSize(15)
              .layoutWeight(1)
              .maxLength(50)
              .backgroundColor(Color.Transparent)
              .borderRadius(0)
              .border({ width: 0, color: Color.Transparent })
              .padding(0)
              .placeholderColor($r('app.color.text_secondary'))
              .onChange((value: string) => { this.note = value; });
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: 14 })
          .backgroundColor($r('app.color.card_background'))
          .alignItems(VerticalAlign.Center);

          Divider().color($r('app.color.divider')).margin({ left: 16, right: 16 });

          // 日期
          Row() {
            Text('日期').fontSize(15).fontColor($r('app.color.text_medium'));
            Blank();
            Text(this.displayDate).fontSize(15).fontColor($r('app.color.text_primary')).margin({ right: 8 });
            Text('›').fontSize(18).fontColor($r('app.color.text_secondary'));
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: 14 })
          .backgroundColor($r('app.color.card_background'))
          .alignItems(VerticalAlign.Center)
          .onClick(() => { this.showDatePicker(); });

          Blank().height(20);
        }
        .width('100%');
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)

      // 自定义键盘
      CustomKeypad({
        expression: $amountExpression,
        preview: $computedPreview,
        onComplete: (value: number) => {
          this.amountStr = value.toString();
          this.saveRecord();
        }
      });
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
  }
}

/**
 * 记账页面（独立路由入口，支持新增/编辑）
 */
@Entry
@Component
struct AddRecordPage {
  private editRecord?: Record = undefined;
  private isEdit: boolean = false;
  /** 每次页面显示递增，传给表单组件用来重读明细选项（同步后选项可能变了） */
  @State detailVersion: number = 0;

  aboutToAppear(): void {
    const params = router.getParams() as EditRecordParams;
    if (params && params.record) {
      this.editRecord = params.record;
      this.isEdit = true;
    }
  }

  /**
   * 每次回到本页都重读一次明细选项。
   * Index 每 30 秒轮询同步，服务端「新明细」随时可能增减，
   * 只靠 aboutToAppear 读一次会一直用着旧列表。
   */
  onPageShow(): void {
    this.detailVersion++;
  }

  build() {
    Column() {
      // 导航栏
      Row() {
        Button() {
          Text('←').fontSize(22).fontColor($r('app.color.text_primary'));
        }
        .type(ButtonType.Circle)
        .backgroundColor(Color.Transparent)
        .width(40)
        .height(40)
        .onClick(() => { router.back(); });

        Text(this.isEdit ? '编辑' : '记一笔')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center);

        Blank().width(40).height(40);
      }
      .width('100%')
      .height(56)
      .padding({ left: 8, right: 8 })
      .backgroundColor($r('app.color.card_background'));

      // 复用表单组件
      AddRecordContent({
        editRecord: this.editRecord,
        detailVersion: this.detailVersion,
        onSaved: () => {
          if (this.isEdit) {
            router.replaceUrl({ url: 'pages/Index' });
          } else {
            router.back();
          }
        }
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
  }
}
