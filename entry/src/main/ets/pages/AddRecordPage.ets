import { promptAction, router } from '@kit.ArkUI';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { InsertRecord, Record } from '../model/RecordModel';
import { RecordDatabase } from '../database/RecordDatabase';
import { DateUtil } from '../utils/DateUtil';
import { parseAmountStrict } from '../utils/AmountUtil';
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
  /** 常用分类（当前类型下用得最多的 5 个，由已有记录统计得出） */
  @State frequentCategories: string[] = [];
  /** 防重复提交：保存进行中时再次点保存直接忽略 */
  private isSaving: boolean = false;
  /**
   * 保存流程进行中（含预算查询与超支确认框期间）。
   * isSaving 只覆盖真正落库那段；超支路径下双击保存会弹两个确认框、
   * 存出两条，所以整个流程都要防重入。复位点：确认框取消/关闭、
   * performSave 的 finally、页面重新显示时兜底。
   */
  private saveFlowActive: boolean = false;
  /** 按收支类型暂存上次选中的分类/明细，来回切换 Tab 时恢复，不静默丢选择 */
  private stashExpenseCategory: string = '';
  private stashExpenseDetail: string = '';
  private stashIncomeCategory: string = '';
  private stashIncomeDetail: string = '';
  /** 统计常用分类用的全量记录缓存（aboutToAppear 时查一次） */
  private allRecordsCache: Record[] = [];
  /** 上次使用的类型/分类存在 app_settings（与 Budget/Theme 同一个 store） */
  private lastUsedStore: preferences.Preferences | null = null;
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
      // 新建：恢复上次使用的类型/分类（异步读到后再应用）
      this.restoreLastUsed();
    }
    this.rebuildCategoryNames();
    this.reloadDetailOptions();
    this.loadFrequentCategories();
  }

  /** 查一次全量记录并算出常用分类（失败时静默，常用行不显示） */
  private async loadFrequentCategories(): Promise<void> {
    try {
      this.allRecordsCache = await this.db.getAllRecords();
      this.computeFrequentCategories();
    } catch (e) {
      this.allRecordsCache = [];
      this.frequentCategories = [];
    }
  }

  /** 按当前类型统计各分类出现次数，取前 5 个。
   *  只展示仍在当前类型清单内的分类：已删/改名的旧分类做成 chip 后，
   *  点它会让下拉框显示与实际保存不一致，还会把旧分类不断复活。 */
  private computeFrequentCategories(): void {
    const validNames: string[] =
      getCategoriesByType(this.currentType).map((c: CategoryItem): string => c.name);
    const counts: Map<string, number> = new Map();
    for (const r of this.allRecordsCache) {
      if (r.type !== this.currentType) {
        continue;
      }
      if (validNames.indexOf(r.category) < 0) {
        continue;
      }
      counts.set(r.category, (counts.get(r.category) ?? 0) + 1);
    }
    const sorted: string[] = [];
    counts.forEach((v: number, k: string): void => {
      sorted.push(k);
    });
    sorted.sort((a: string, b: string): number => (counts.get(b) ?? 0) - (counts.get(a) ?? 0));
    this.frequentCategories = sorted.slice(0, 5);
  }

  private async getLastUsedStore(): Promise<preferences.Preferences | null> {
    if (this.lastUsedStore !== null) {
      return this.lastUsedStore;
    }
    try {
      const ctx: common.UIAbilityContext =
        this.getUIContext().getHostContext() as common.UIAbilityContext;
      this.lastUsedStore = await preferences.getPreferences(ctx, 'app_settings');
      return this.lastUsedStore;
    } catch (e) {
      return null;
    }
  }

  /** 新建时恢复上次使用的类型 + 分类（仅当该分类仍属于该类型时才用） */
  private async restoreLastUsed(): Promise<void> {
    const store: preferences.Preferences | null = await this.getLastUsedStore();
    if (store === null) {
      return;
    }
    const t: string = store.getSync('last_record_type', '') as string;
    if (t !== 'expense' && t !== 'income') {
      return;
    }
    const type: 'expense' | 'income' = t as 'expense' | 'income';
    const names: string[] = getCategoriesByType(type).map((c: CategoryItem): string => c.name);
    this.currentType = type;
    const c: string = store.getSync('last_record_category', '') as string;
    this.selectedCategory = (c.length > 0 && names.indexOf(c) >= 0) ? c : (names.length > 0 ? names[0] : '');
    this.selectedDetail = '';
    this.rebuildCategoryNames();
    this.reloadDetailOptions();
    this.computeFrequentCategories();
  }

  /** 保存成功后记住本次的类型 + 分类，供下次新建默认选中 */
  private async saveLastUsed(): Promise<void> {
    try {
      const store: preferences.Preferences | null = await this.getLastUsedStore();
      if (store === null) {
        return;
      }
      await store.put('last_record_type', this.currentType);
      await store.put('last_record_category', this.selectedCategory);
      await store.flush();
    } catch (e) {
      // 记住失败不影响保存结果
    }
  }

  /** 把 "YYYY-MM-DD HH:mm" 解析成 Date；严格解析失败时用本地拆分兜底，再失败返回 new Date()
   * 注意：DateUtil.parseDateTime 是另一位负责人刚补的严格解析（非法返回 null），优先用它。 */
  private parseRecordDate(dateStr: string): Date {
    const strict: Date | null = DateUtil.parseDateTime(dateStr);
    if (strict !== null) {
      return strict;
    }
    try {
      const parts: string[] = dateStr.split(' ');
      const dParts: string[] = parts[0].split('-');
      if (dParts.length !== 3) {
        return new Date();
      }
      const y: number = parseInt(dParts[0]);
      const m: number = parseInt(dParts[1]);
      const d: number = parseInt(dParts[2]);
      let hh: number = 0;
      let mm: number = 0;
      if (parts.length > 1) {
        const tParts: string[] = parts[1].split(':');
        if (tParts.length >= 2) {
          hh = parseInt(tParts[0]);
          mm = parseInt(tParts[1]);
        }
      }
      const parsed: Date = new Date(y, m - 1, d, hh, mm);
      return isNaN(parsed.getTime()) ? new Date() : parsed;
    } catch (e) {
      return new Date();
    }
  }

  /** 表单是否填过内容（取消时据此决定是否弹确认框） */
  private isFormDirty(): boolean {
    if (this.editRecord) {
      const rec: Record = this.editRecord;
      return this.amountStr.trim() !== rec.amount.toString() ||
        this.currentType !== rec.type ||
        this.selectedCategory !== rec.category ||
        this.selectedDetail !== (rec.detail ?? '') ||
        this.note.trim() !== (rec.note ?? '') ||
        DateUtil.formatDateTime(this.selectedDate) !== rec.date;
    }
    const firstCats: CategoryItem[] = getCategoriesByType(this.currentType);
    const firstName: string = firstCats.length > 0 ? firstCats[0].name : '';
    return this.amountStr.trim().length > 0 ||
      this.note.trim().length > 0 ||
      this.selectedDetail.length > 0 ||
      this.selectedCategory !== firstName;
  }

  /** 取消：填过内容先确认「放弃此次记账？」，空白表单直接关闭。
   *  保存流程进行中不允许取消 —— 否则表单关了、pending 的保存照样落库。 */
  private onCancelTap(): void {
    if (this.saveFlowActive || this.isSaving) {
      promptAction.showToast({ message: '保存中，请稍候', duration: 1500 });
      return;
    }
    if (!this.isFormDirty()) {
      this.onCancel?.();
      return;
    }
    this.getUIContext().showAlertDialog({
      title: '放弃此次记账？',
      message: '已填写的内容将不会保存。',
      primaryButton: {
        value: '放弃',
        fontColor: $r('app.color.expense_red'),
        backgroundColor: $r('app.color.category_bg_expense'),
        action: () => {
          this.onCancel?.();
        }
      },
      secondaryButton: {
        value: '继续编辑',
        action: () => {
        }
      }
    });
  }

  /** 父页面 onPageShow 时触发：重读一次明细选项，避免同步后还用着旧列表 */
  onDetailVersionChange(): void {
    // 兜底复位：超支确认框若被系统返回划掉且 cancel 回调没触发，
    // 保存流程标志不能一直锁死保存按钮（真正落库中 isSaving 为 true 时不碰）
    if (!this.isSaving) {
      this.saveFlowActive = false;
    }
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
   * 编辑记录时若它原有的明细不在最新选项里（历史数据 / 明细已被删），
   * 且用户没改过类型和分类，补一个进去保持可见可改，别让它悄悄消失；
   * 其余情况（新建时选的明细被同步删掉、换了分类等）已失效的选中值直接清掉，
   * 保证保存时的失效检查是真的，不会把失效明细存回去。
   */
  private reloadDetailOptions(): void {
    const latest: string[] = CategoryStore.getInstance().getDetailsOf(this.selectedCategory);
    const cur: string = this.selectedDetail;
    const merged: string[] = [];
    if (cur.length > 0 && latest.indexOf(cur) < 0) {
      const isEditOriginal: boolean = this.editRecord !== undefined && this.editRecord !== null &&
        this.currentType === this.editRecord.type &&
        this.selectedCategory === this.editRecord.category &&
        cur === (this.editRecord.detail ?? '');
      if (isEditOriginal) {
        merged.push(cur);
      } else {
        this.selectedDetail = '';
      }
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
    this.selectedDate = this.parseRecordDate(rec.date);
    this.displayDate = DateUtil.formatDateTimeShort(this.selectedDate);
    // 暂存原记录的选择：切到另一类型再切回来时恢复原分类/明细，不静默改掉
    if (rec.type === 'expense') {
      this.stashExpenseCategory = this.selectedCategory;
      this.stashExpenseDetail = this.selectedDetail;
    } else {
      this.stashIncomeCategory = this.selectedCategory;
      this.stashIncomeDetail = this.selectedDetail;
    }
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
    // 点已经选中的 Tab 无副作用（以前会悄悄清掉已选明细）
    if (type === this.currentType) {
      return;
    }
    // 先暂存当前类型的选择，再恢复目标类型上次的选择；
    // 来回切换（误触后切回）不会把分类/明细静默重置
    if (this.currentType === 'expense') {
      this.stashExpenseCategory = this.selectedCategory;
      this.stashExpenseDetail = this.selectedDetail;
    } else {
      this.stashIncomeCategory = this.selectedCategory;
      this.stashIncomeDetail = this.selectedDetail;
    }
    this.currentType = type;
    const names: string[] = getCategoriesByType(type).map((c: CategoryItem): string => c.name);
    const stashCategory: string = type === 'expense' ? this.stashExpenseCategory : this.stashIncomeCategory;
    const stashDetail: string = type === 'expense' ? this.stashExpenseDetail : this.stashIncomeDetail;
    // 暂存分类仍属于该类型（或就是编辑记录的原分类）才恢复，否则回到第一个
    const isEditOriginal: boolean = this.editRecord !== undefined && this.editRecord !== null &&
      this.editRecord.type === type && stashCategory === this.editRecord.category;
    this.selectedCategory = (names.indexOf(stashCategory) >= 0 || isEditOriginal) ? stashCategory : '';
    this.selectedDetail = this.selectedCategory.length > 0 ? stashDetail : '';
    this.rebuildCategoryNames();
    // 明细选项按恢复后的项目重取；暂存明细不属于该项目时在 reload 里会被清掉
    this.reloadDetailOptions();
    this.computeFrequentCategories();
  }

  /** 先选日期，确定后接着选时间，合并成完整时间戳。
   * 日期在 onDateAccept 里立即提交（保留原时间），时间选择器只调时间，
   * 所以取消时间选择也不会丢掉刚选的日期。 */
  private showDatePicker(): void {
    this.getUIContext().showDatePickerDialog({
      start: new Date('2000-1-1'),
      end: new Date('2100-12-31'),
      selected: this.selectedDate,
      onDateAccept: (value: Date) => {
        const merged: Date = new Date(value);
        merged.setHours(this.selectedDate.getHours());
        merged.setMinutes(this.selectedDate.getMinutes());
        this.selectedDate = merged;
        this.displayDate = DateUtil.formatDateTimeShort(merged);
        this.getUIContext().showTimePickerDialog({
          selected: merged,
          useMilitaryTime: true,
          onAccept: (time: TimePickerResult) => {
            const withTime: Date = new Date(this.selectedDate);
            withTime.setHours(time.hour);
            withTime.setMinutes(time.minute);
            this.selectedDate = withTime;
            this.displayDate = DateUtil.formatDateTimeShort(withTime);
          }
        });
      }
    });
  }

  /** 保存后静默同步：本地已落库并标脏，即使此刻无网也会在下一轮轮询补推。
   *  自动同步开关关掉时不跑（v13 修：旧版关掉开关保存后照样同步）。 */
  private async autoSyncAfterSave(): Promise<void> {
    try {
      const config: SyncConfig = SyncConfig.getInstance();
      if (!config.isReady() || !config.isAutoSync()) {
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
    // 防重复提交：整个保存流程（含预算查询与超支确认框）只允许一轮在跑，
    // 否则超支路径双击会弹两个确认框、存出两条
    if (this.isSaving || this.saveFlowActive) {
      return;
    }
    // 严格金额校验：非法格式直接提示，不静默截断
    const parsed = parseAmountStrict(this.amountStr);
    if (!parsed.ok) {
      promptAction.showToast({ message: parsed.error, duration: 2000 });
      return;
    }
    const amount: number = parsed.value;
    if (!this.selectedCategory) {
      promptAction.showToast({ message: '请选择分类', duration: 2000 });
      return;
    }
    this.saveFlowActive = true;

    // 超支检查：针对支出，按所选日期的年月算（不只是当前月）；编辑也检查，
    // 编辑时预计总额 = 该月支出 - 旧金额 + 新金额（旧记录在同月时才减）
    if (this.currentType === 'expense') {
      const budget: number = this.budgetPrefs.getBudgetSync();
      if (budget > 0) {
        try {
          const year: number = this.selectedDate.getFullYear();
          const month: number = this.selectedDate.getMonth() + 1;
          const monthStats = await this.db.getMonthStats(year, month);
          let projectedTotal: number = monthStats.totalExpense + amount;
          if (this.editRecord && this.editRecord.type === 'expense') {
            const oldDate: Date = this.parseRecordDate(this.editRecord.date);
            if (oldDate.getFullYear() === year && oldDate.getMonth() + 1 === month) {
              projectedTotal -= this.editRecord.amount;
            }
          }
          if (projectedTotal > budget) {
            this.getUIContext().showAlertDialog({
              title: '超支提醒',
              message: `本月已支出 ¥${monthStats.totalExpense.toFixed(2)}，本次 ¥${amount.toFixed(2)}，合计将超出预算 ¥${budget}。\n确定继续记录吗？`,
              // 确认框被点空白/系统返回划掉时也要复位保存流程标志，不能锁死保存按钮
              cancel: () => {
                this.saveFlowActive = false;
              },
              primaryButton: {
                value: '继续',
                fontColor: $r('app.color.expense_red'),
                backgroundColor: $r('app.color.category_bg_expense'),
                action: () => {
                  this.performSave(amount);
                }
              },
              secondaryButton: {
                value: '取消',
                action: () => {
                  this.saveFlowActive = false;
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

  /** 实际执行保存（已通过校验与超支确认）。
   * 防重入由 saveRecord 的 saveFlowActive 覆盖全流程（含超支确认框，
   * 取消/划掉确认框都会复位）；isSaving 再挡一层真正的落库段。 */
  private async performSave(amount: number): Promise<void> {
    if (this.isSaving) {
      this.saveFlowActive = false;
      return;
    }
    this.isSaving = true;
    try {
      const dateTime: string = DateUtil.formatDateTime(this.selectedDate);
      const timestamp: number = DateUtil.getTimestamp(dateTime);
      const newRec: InsertRecord = new InsertRecord();
      newRec.amount = amount;
      newRec.type = this.currentType;
      newRec.category = this.selectedCategory;
      let detailValue: string = this.selectedDetail;
      if (!this.isDetailVisible()) {
        // 明细区块没显示时分两种情况：
        // ① 用户改过类型/分类（切到收入、换到无明细项目）——被清掉的明细不能复活，按空存；
        // ② 类型/分类都没动，只是没拉到选项——保留记录原有明细，别悄悄清掉。
        detailValue = '';
        if (this.editRecord && this.currentType === this.editRecord.type &&
          this.selectedCategory === this.editRecord.category) {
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
      newRec.note = this.note.trim();
      newRec.date = dateTime;
      newRec.timestamp = timestamp;
      if (this.editRecord) {
        await this.db.updateRecord(this.editRecord.id, newRec);
      } else {
        await this.db.insertRecord(newRec);
      }
      // 保存成功后记住本次类型 + 分类（要在 resetForm 之前，reset 会改回默认分类）
      await this.saveLastUsed();
      // 编辑模式不清空表单（保留在编辑页的上下文）；新增才重置
      if (!this.editRecord) {
        this.resetForm();
      }
      this.onSaved?.();

      // 保存成功后自动同步；未配置同步时给出普通保存提示
      if (SyncConfig.getInstance().isReady()) {
        this.autoSyncAfterSave();
      } else {
        promptAction.showToast({ message: '保存成功', duration: 1500 });
      }
    } catch (err) {
      const e = err as Error;
      if (e.message === '记录已不存在') {
        // 编辑期间记录已被删（同步拉取 / 另一入口）：如实告知，留在表单页，不报假成功
        promptAction.showToast({ message: '这条记录已不存在，修改未保存', duration: 2500 });
      } else {
        promptAction.showToast({ message: '保存失败', duration: 2000 });
      }
      console.error(`保存记录失败: ${JSON.stringify(err)}`);
    } finally {
      this.isSaving = false;
      this.saveFlowActive = false;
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

          // 常用分类：当前类型下用得最多的 5 个，点一下直接选中
          if (this.frequentCategories.length > 0) {
            Column() {
              Text('常用')
                .fontSize(13)
                .fontColor($r('app.color.text_secondary'))
                .width('100%');
              Scroll() {
                Row() {
                  ForEach(this.frequentCategories, (name: string) => {
                    Text(name)
                      .fontSize(13)
                      .fontColor(this.selectedCategory === name ?
                        $r('app.color.text_on_dark') : $r('app.color.text_primary'))
                      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                      .borderRadius(14)
                      .backgroundColor(this.selectedCategory === name ?
                        $r('app.color.accent_orange') : $r('app.color.page_background'))
                      .margin({ right: 8 })
                      .onClick(() => {
                        this.selectedCategory = name;
                        this.onProjectChanged();
                        this.syncSelectDisplay();
                      });
                  }, (name: string) => name);
                }
              }
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)
              .width('100%')
              .margin({ top: 8 });
            }
            .width('100%')
            .padding({ left: 20, right: 20, top: 14, bottom: 14 })
            .backgroundColor($r('app.color.card_background'))
            .borderRadius(16);

            Blank().height(12);
          }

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
            .backgroundColor($r('app.color.surface_secondary'))
            .layoutWeight(1)
            .height(52)
            .margin({ right: 10 })
            .attributeModifier(new GlassGhost())
            .onClick(() => { this.onCancelTap(); });

          Button('保存')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White)
            .backgroundColor($r('app.color.accent_orange'))
            .layoutWeight(2)
            .height(52)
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
        .backgroundColor($r('app.color.surface_secondary'))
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
          // 编辑保存后退回详情页（详情页 onPageShow 会按 id 重读最新值）。
          // 以前 replaceUrl 到 Index 只替换栈顶，返回时还会撞上编辑前的过期详情页，
          // 再从那里编辑会以旧快照覆盖新修改；还会叠出第二个 Index。
          router.back();
        }
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'));
  }
}
