import { promptAction, router } from '@kit.ArkUI';
import { InsertRecord, Record } from '../model/RecordModel';
import { RecordDatabase } from '../database/RecordDatabase';
import { DateUtil } from '../utils/DateUtil';
import { getCategoriesByType, EXPENSE_CATEGORIES, CategoryItem } from '../constants/CategoryConstants';
import { BudgetPreferences } from '../utils/BudgetPreferences';
import { TabSwitcher } from '../components/TabSwitcher';
import { CategoryStore } from '../common/CategoryStore';
import { SyncService, SyncResult } from '../common/SyncService';
import { SyncConfig } from '../common/SyncConfig';
import { GlassGhost, GlassIcon, GlassPrimary } from '../styles/GlassButton';

/** 编辑模式路由参数 */
class EditRecordParams {
  record?: Record;
}

/**
 * 记账表单内容组件（支持新增/编辑双模式）
 *
 * 设计：金额用系统输入法输入，分类/明细用下拉框，底部固定取消 + 保存。
 * 保存成功后静默触发一次同步（未配置同步时跳过，不打扰用户）。
 */
@Component
export struct AddRecordContent {
  @State currentType: 'expense' | 'income' = 'expense';
  @State amountStr: string = '';
  @State selectedCategory: string = EXPENSE_CATEGORIES[0].name;
  @State categoryNames: string[] = [];
  @State categoryOptions: SelectOption[] = [];
  /** 分类 Select 的显示文字 / 高亮索引（必须 $$ 双向绑定，否则编辑模式不反显） */
  @State categorySelectValue: string = EXPENSE_CATEGORIES[0].name;
  @State categorySelectIndex: number = 0;
  /** 明细（可选），空串表示「无」 */
  @State selectedDetail: string = '';
  /** 明细节项（服务端下发，进页面 / 父页面重新显示时刷新） */
  @State detailOptions: string[] = [];
  /** 下拉框显示项：第 0 项是「无」 */
  @State detailSelectNames: string[] = ['无'];
  @State detailSelectOptions: SelectOption[] = [{ value: '无' }];
  /** 明细 Select 的显示文字 / 高亮索引（同上，编辑模式必须反显） */
  @State detailSelectValue: string = '无';
  @State detailSelectIndex: number = 0;
  /** 父页面每次显示时递增，用来触发明细选项重新读取（同步后选项可能已经变了） */
  @Prop @Watch('onDetailVersionChange') detailVersion: number = 0;
  @State note: string = '';
  @State selectedDate: Date = new Date();
  @State displayDate: string = '今天';
  /** 编辑模式：传入待编辑的记录 */
  @Prop editRecord?: Record;
  /** 底部按钮区距离容器底边的留白：弹窗内 20 足够，独立页面要更大避免贴住屏幕底边/手势区 */
  @Prop bottomInset: number = 20;
  private db: RecordDatabase = RecordDatabase.getInstance();
  private budgetPrefs: BudgetPreferences = BudgetPreferences.getInstance();
  onSaved?: () => void;
  onCancel?: () => void;

  aboutToAppear(): void {
    if (this.editRecord) {
      this.populateEditData();
    } else {
      this.displayDate = DateUtil.formatDateTimeShort(new Date());
    }
    this.rebuildCategoryNames();
    this.reloadDetailOptions();
  }

  /** 父页面 onPageShow 时触发：重读一次明细选项，避免同步后还用着旧列表 */
  onDetailVersionChange(): void {
    this.reloadDetailOptions();
  }

  /** 分类下拉项：服务端下发的优先，编辑记录里已不在清单的补在最前面 */
  private rebuildCategoryNames(): void {
    const cats: CategoryItem[] = getCategoriesByType(this.currentType);
    const names: string[] = [];
    for (const cat of cats) {
      names.push(cat.name);
    }
    if (this.selectedCategory.length > 0 && names.indexOf(this.selectedCategory) < 0) {
      names.unshift(this.selectedCategory);
    }
    if (names.length === 0) {
      names.push(this.currentType === 'expense' ? '🛒购物日用' : '🧧红包');
    }
    if (this.selectedCategory.length === 0) {
      this.selectedCategory = names[0];
    }
    this.categoryNames = names;
    const opts: SelectOption[] = [];
    for (const n of names) {
      opts.push({ value: n });
    }
    this.categoryOptions = opts;
    this.syncSelectDisplay();
  }

  /**
   * 重新读一次当前项目下的明细节项。
   *
   * 明细唯一性是「项目 + 明细」组合：选「🛒购物日用」只显示购物下的明细，
   * 别的项目里的同名明细（居家·线上）不会串进来。
   *
   * 编辑记录时若它已有的明细不在最新选项里（历史数据 / 明细已被删），
   * 补一个进去，别让用户看不到。
   */
  private reloadDetailOptions(): void {
    const latest: string[] = CategoryStore.getInstance().getDetailsOf(this.selectedCategory);
    const cur: string = this.selectedDetail;
    const merged: string[] = [];
    if (cur.length > 0 && latest.indexOf(cur) < 0) {
      merged.push(cur);
    }
    for (const one of latest) {
      merged.push(one);
    }
    this.detailOptions = merged;
    const names: string[] = ['无'];
    const opts: SelectOption[] = [{ value: '无' }];
    for (const d of merged) {
      names.push(d);
      opts.push({ value: d });
    }
    this.detailSelectNames = names;
    this.detailSelectOptions = opts;
    this.syncSelectDisplay();
  }

  /**
   * 切换项目后的联动：已选明细不属于新项目就清空，再按新项目重读选项。
   * （不清空的话「购物·线上」会跟着跑到「居家」记录上，服务端查重/统计都会串项目）
   */
  private onProjectChanged(): void {
    if (this.selectedDetail.length > 0) {
      const owned: string[] = CategoryStore.getInstance().getDetailsOf(this.selectedCategory);
      if (owned.indexOf(this.selectedDetail) < 0) {
        this.selectedDetail = '';
      }
    }
    this.reloadDetailOptions();
  }

  /** 明细区块只在「支出」且已拿到选项时显示 —— 明细选项全是支出语义（房贷/电费/车险…） */
  private isDetailVisible(): boolean {
    return this.currentType === 'expense' && this.detailOptions.length > 0;
  }

  /**
   * 把当前选中值同步到两个 Select 的显示文字 / 高亮索引。
   *
   * ArkUI Select 的按钮文字由 value() 决定，selected() 只控制展开菜单的高亮；
   * 两者都必须用 $$ 双向绑定的状态变量驱动，外部改状态（尤其是编辑模式填充、
   * 切换收支、切换项目、父页面同步后刷新选项）才能反显。
   * 任何改动 selectedCategory / selectedDetail / 选项数组的地方都要调一次。
   */
  private syncSelectDisplay(): void {
    // 分类
    const ci: number = this.categoryNames.indexOf(this.selectedCategory);
    this.categorySelectIndex = ci >= 0 ? ci : 0;
    this.categorySelectValue = ci >= 0 ? this.categoryNames[ci] :
      (this.categoryNames.length > 0 ? this.categoryNames[0] : '');
    // 明细：空串对应「无」
    const key: string = this.selectedDetail.length === 0 ? '无' : this.selectedDetail;
    const di: number = this.detailSelectNames.indexOf(key);
    this.detailSelectIndex = di >= 0 ? di : 0;
    this.detailSelectValue = di >= 0 ? this.detailSelectNames[di] : '无';
  }

  /** 编辑模式：用已有数据填充表单 */
  private populateEditData(): void {
    const rec: Record = this.editRecord!;
    this.currentType = rec.type;
    this.amountStr = rec.amount.toString();
    this.selectedCategory = rec.category;
    this.selectedDetail = rec.detail !== undefined && rec.detail !== null ? rec.detail : '';
    this.note = rec.note;
    this.selectedDate = new Date(rec.date);
    this.displayDate = DateUtil.formatDateTimeShort(this.selectedDate);
  }

  private resetForm(): void {
    this.amountStr = '';
    this.selectedCategory = getCategoriesByType(this.currentType)[0].name;
    this.selectedDetail = '';
    this.note = '';
    this.selectedDate = new Date();
    this.displayDate = DateUtil.formatDateTimeShort(this.selectedDate);
    this.rebuildCategoryNames();
    // 分类回到第一个项目，明细选项要跟着换（否则还留着上一个项目的明细）
    this.reloadDetailOptions();
  }

  private switchTab(type: 'expense' | 'income'): void {
    this.currentType = type;
    this.selectedCategory = '';
    this.rebuildCategoryNames();
    // 明细跟着类型走：支出页选的「装修」不能带到收入记录上
    this.selectedDetail = '';
    // 项目也换了（支出/收入两套），明细选项必须按新项目重取
    this.reloadDetailOptions();
  }

  /** 先选日期，确定后接着选时间，合并成完整时间戳 */
  private showDatePicker(): void {
    this.getUIContext().showDatePickerDialog({
      start: new Date('2000-1-1'),
      end: new Date('2100-12-31'),
      selected: this.selectedDate,
      onDateAccept: (value: Date) => {
        this.getUIContext().showTimePickerDialog({
          selected: value,
          useMilitaryTime: true,
          onAccept: (time: TimePickerResult) => {
            value.setHours(time.hour);
            value.setMinutes(time.minute);
            this.selectedDate = value;
            this.displayDate = DateUtil.formatDateTimeShort(value);
          }
        });
      }
    });
  }

  /** 保存后静默同步：本地已落库并标脏，即使此刻无网也会在下一轮轮询补推 */
  private async autoSyncAfterSave(): Promise<void> {
    try {
      if (!SyncConfig.getInstance().isReady()) {
        return;
      }
      const result: SyncResult = await SyncService.getInstance().quickSync();
      if (result.ok) {
        promptAction.showToast({ message: '已保存并同步到服务端', duration: 1500 });
      } else {
        promptAction.showToast({ message: '已保存，将自动重试同步', duration: 1500 });
      }
    } catch (e) {
      // 同步失败不打扰用户，记账数据已在本地，等待下次自动同步
    }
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
      const dateTime: string = DateUtil.formatDateTime(this.selectedDate);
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
        // 选中值已不在最新选项里（服务端删掉了这个明细），按「无」处理
        detailValue = '';
      }
      newRec.detail = detailValue;
      newRec.note = this.note;
      newRec.date = dateTime;
      newRec.timestamp = timestamp;
      if (this.editRecord) {
        await this.db.updateRecord(this.editRecord.id, newRec);
      } else {
        await this.db.insertRecord(newRec);
      }
      this.resetForm();
      this.onSaved?.();

      // 保存成功后自动同步；未配置同步时给出普通保存提示
      if (SyncConfig.getInstance().isReady()) {
        this.autoSyncAfterSave();
      } else {
        promptAction.showToast({ message: '保存成功', duration: 1500 });
      }
    } catch (err) {
      promptAction.showToast({ message: '保存失败', duration: 2000 });
      console.error(`保存记录失败: ${JSON.stringify(err)}`);
    }
  }

  build() {
    Column() {
      TabSwitcher({
        currentType: this.currentType,
        onChange: (type: 'expense' | 'income') => this.switchTab(type),
        incomeColor: CategoryStore.getInstance().getFlagColor('收入') ?? '',
        expenseColor: CategoryStore.getInstance().getFlagColor('支出') ?? ''
      });

      Scroll() {
        Column() {
          // 金额：系统输入法
          Column() {
            Text('金额')
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .width('100%');
            Row() {
              Text('¥')
                .fontSize(32)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.currentType === 'income' ?
                  $r('app.color.income_green') : $r('app.color.expense_red'));
              TextInput({ text: this.amountStr, placeholder: '0.00' })
                .type(InputType.NUMBER_DECIMAL)
                .fontSize(44)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.text_primary'))
                .placeholderColor($r('app.color.text_secondary'))
                .backgroundColor(Color.Transparent)
                .border({ width: 0 })
                .padding(0)
                .layoutWeight(1)
                .margin({ left: 8 })
                .onChange((value: string) => { this.amountStr = value; });
            }
            .width('100%')
            .margin({ top: 8 })
            .alignItems(VerticalAlign.Center);
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 20, bottom: 20 })
          .backgroundColor($r('app.color.card_background'))
          .borderRadius(24)
          .shadow({ radius: 12, color: $r('app.color.shadow_color'), offsetY: 4 });

          Blank().height(12);

          // 分类：下拉框
          Row() {
            Text('分类')
              .fontSize(15)
              .fontColor($r('app.color.text_medium'))
              .width(72);
            Select(this.categoryOptions)
              .selected($$this.categorySelectIndex)
              .value($$this.categorySelectValue)
              .fontColor($r('app.color.text_primary'))
              .font({ size: 15 })
              .backgroundColor($r('app.color.card_background'))
              .layoutWeight(1)
              .onSelect((index: number) => {
                if (index >= 0 && index < this.categoryNames.length) {
                  this.selectedCategory = this.categoryNames[index];
                  this.onProjectChanged();
                  this.syncSelectDisplay();
                }
              });
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 14, bottom: 14 })
          .backgroundColor($r('app.color.card_background'))
          .borderRadius({ topLeft: 16, topRight: 16 });

          Divider().color($r('app.color.divider')).height(1);

          // 明细：下拉框（只给支出用，选项全是支出语义）
          if (this.isDetailVisible()) {
            Row() {
              Text('明细')
                .fontSize(15)
                .fontColor($r('app.color.text_medium'))
                .width(72);
              Select(this.detailSelectOptions)
                .selected($$this.detailSelectIndex)
                .value($$this.detailSelectValue)
                .fontColor($r('app.color.text_primary'))
                .font({ size: 15 })
                .backgroundColor($r('app.color.card_background'))
                .layoutWeight(1)
                .onSelect((index: number) => {
                  if (index >= 0 && index < this.detailSelectNames.length) {
                    this.selectedDetail = index === 0 ? '' : this.detailSelectNames[index];
                    this.syncSelectDisplay();
                  }
                });
            }
            .width('100%')
            .padding({ left: 20, right: 20, top: 14, bottom: 14 })
            .backgroundColor($r('app.color.card_background'));

            Divider().color($r('app.color.divider')).height(1);
          }

          // 备注
          Row() {
            Text('备注')
              .fontSize(15)
              .fontColor($r('app.color.text_medium'))
              .width(72);
            TextInput({ placeholder: '备注 (可选)', text: this.note })
              .fontSize(15)
              .layoutWeight(1)
              .maxLength(50)
              .backgroundColor(Color.Transparent)
              .border({ width: 0 })
              .padding(0)
              .placeholderColor($r('app.color.text_secondary'))
              .onChange((value: string) => { this.note = value; });
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 14, bottom: 14 })
          .backgroundColor($r('app.color.card_background'));

          Divider().color($r('app.color.divider')).height(1);

          // 日期
          Row() {
            Text('日期')
              .fontSize(15)
              .fontColor($r('app.color.text_medium'))
              .width(72);
            Blank();
            Text(this.displayDate)
              .fontSize(15)
              .fontColor($r('app.color.text_primary'));
            Text('›')
              .fontSize(18)
              .fontColor($r('app.color.text_secondary'))
              .margin({ left: 6 });
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 14, bottom: 14 })
          .backgroundColor($r('app.color.card_background'))
          .borderRadius({ bottomLeft: 16, bottomRight: 16 })
          .onClick(() => { this.showDatePicker(); });

          Blank().height(24);
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 4 });
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring);

      // 底部固定按钮（往上抬，避开屏幕底边与手势区）
      Column() {
        Row() {
          Button('取消')
            .fontSize(16)
            .fontColor($r('app.color.text_medium'))
            .backgroundColor($r('app.color.card_background'))
            .layoutWeight(1)
            .height(54)
            .borderRadius(27)
            .margin({ right: 10 })
            .attributeModifier(new GlassGhost())
            .onClick(() => { if (this.onCancel) { this.onCancel(); } });

          Button('保存')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White)
            .backgroundColor($r('app.color.accent_orange'))
            .layoutWeight(2)
            .height(54)
            .borderRadius(27)
            .attributeModifier(new GlassPrimary())
            .onClick(() => { this.saveRecord(); });
        }
        .width('100%')
        .padding({ left: 16, right: 16 });
      }
      .width('100%')
      .padding({ top: 10, bottom: this.bottomInset })
      .backgroundColor($r('app.color.page_background'));
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'));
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
   * Index 每 30 秒轮询同步，服务端「新明细」随时可能增减。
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
        .attributeModifier(new GlassIcon())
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
      .height(60)
      .padding({ left: 8, right: 8 })
      .backgroundColor($r('app.color.card_background'))
      .shadow({ radius: 8, color: $r('app.color.shadow_color'), offsetY: 2 });

      // 复用表单组件
      AddRecordContent({
        editRecord: this.editRecord,
        detailVersion: this.detailVersion,
        bottomInset: 40,
        onCancel: () => { router.back(); },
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
    .backgroundColor($r('app.color.page_background'));
  }
}
