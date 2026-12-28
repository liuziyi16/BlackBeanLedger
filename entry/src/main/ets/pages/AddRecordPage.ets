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
import { SyncService } from '../common/SyncService';
import { SyncConfig } from '../common/SyncConfig';
import { GlassGhost, GlassIcon, GlassPrimary } from '../styles/GlassButton';
import { SyncProgressHost } from '../components/SyncProgressHost';
import { accent2Of, accent2SoftOf, accentDeepOf, accentOf, accentSoftOf, fh, fs } from '../styles/AppTheme';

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
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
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
  /** 独立页返回请求计数：父页点返回/系统返回时递增，这里走与「取消」同一套
   *  dirty 检查（干净直接关、脏弹放弃确认、保存中拦截），父页不另判 dirty */
  @Prop @Watch('onCancelRequestChange') cancelRequest: number = 0;
  @State note: string = '';
  @State selectedDate: Date = new Date();
  @State displayDate: string = DateUtil.formatDateTimeShort(new Date());
  /** 常用分类（当前类型下用得最多的 5 个，由已有记录统计得出） */
  @State frequentCategories: string[] = [];
  /** 防重复提交：保存进行中时再次点保存直接忽略 */
  private isSaving: boolean = false;
  /**
   * 保存流程进行中（含预算查询与超支确认框期间）。
   * isSaving 只覆盖真正落库那段；超支路径下双击保存会弹两个确认框、
   * 存出两条，所以整个流程都要防重入。复位点：确认框取消/关闭、
   * performSave 的 finally、aboutToAppear 重置兜底。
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
  /** 保存流程状态变化通知父页面（独立页据此拦截返回键，area5 M11） */
  onSaveFlowChange?: (active: boolean) => void;
  /** 用户已手动改过表单：restoreLastUsed 异步返回时不得覆盖（area3 M13/area5 M8） */
  private userInteracted: boolean = false;
  /** 新建表单的干净基线（恢复上次选择后更新）：仅恢复值不算 dirty（area5 L9） */
  private baseType: 'expense' | 'income' = 'expense';
  private baseCategory: string = EXPENSE_CATEGORIES[0].name;
  private baseDate: string = '';
  /** 编辑基线：打开时/外部刷新后/保存成功后的记录快照，dirty 与预算旧额都以它为准 */
  private editBaseline: Record | null = null;
  /** 已提示过的外部变更指纹，避免同步监听反复 toast */
  private warnedExternal: string = '';
  /** 已离开（弹窗关闭/页面隐藏）：异步完成不再回调退页、不再落库 */
  private leftPage: boolean = false;
  /** 放弃确认 / 日期-时间选择链已打开：连点不叠第二个对话框 */
  private dialogOpen: boolean = false;
  /** 常用 chips 横滚控制器：切收支时回滚到开头（area4 L4） */
  private frequentScroller: Scroller = new Scroller();
  /** 同步拉到新数据时刷新选项；编辑模式下检查本条是否被外部改动（area3 M6） */
  private syncListener: () => void = () => {
    if (this.leftPage || this.saveFlowActive || this.isSaving) {
      return;
    }
    this.rebuildCategoryNames();
    this.reloadDetailOptions();
    this.loadFrequentCategories();
    if (this.editRecord) {
      this.checkExternalEdit();
    }
  };

  aboutToAppear(): void {
    this.leftPage = false;
    this.dialogOpen = false;
    SyncService.getInstance().addSyncListener(this.syncListener);
    // 弹窗实例若被复用，打开时全量重置，不带回上次放弃的表单（area3 M2 本页侧）
    this.userInteracted = false;
    this.warnedExternal = '';
    this.setSaveFlow(false);
    this.isSaving = false;
    this.stashExpenseCategory = '';
    this.stashExpenseDetail = '';
    this.stashIncomeCategory = '';
    this.stashIncomeDetail = '';
    if (this.editRecord) {
      this.populateEditData(this.editRecord);
    } else {
      this.currentType = 'expense';
      this.amountStr = '';
      this.selectedCategory = EXPENSE_CATEGORIES[0].name;
      this.selectedDetail = '';
      this.note = '';
      this.selectedDate = new Date();
      this.displayDate = DateUtil.formatDateTimeShort(this.selectedDate);
      this.captureBaseline();
      // 新建：恢复上次使用的类型/分类（异步读到后再应用，用户先动手则放弃）
      this.restoreLastUsed();
    }
    this.rebuildCategoryNames();
    this.reloadDetailOptions();
    this.loadFrequentCategories();
  }

  aboutToDisappear(): void {
    this.leftPage = true;
    this.dialogOpen = false;
    SyncService.getInstance().removeSyncListener(this.syncListener);
  }

  /** 父页返回请求：与点「取消」完全同路（dirty 检查 + 放弃确认） */
  onCancelRequestChange(): void {
    this.onCancelTap();
  }

  /** 统一改 saveFlowActive 并通知父页面拦截返回键 */
  private setSaveFlow(active: boolean): void {
    if (this.saveFlowActive !== active) {
      this.saveFlowActive = active;
      this.onSaveFlowChange?.(active);
    }
  }

  /** 记录当前新建表单为干净基线 */
  private captureBaseline(): void {
    this.baseType = this.currentType;
    this.baseCategory = this.selectedCategory;
    this.baseDate = DateUtil.formatDateTime(this.selectedDate);
  }

  private recordFingerprint(rec: Record): string {
    return `${rec.amount}|${rec.type}|${rec.category}|${rec.detail ?? ''}|${rec.note ?? ''}|${rec.date}`;
  }

  /**
   * 编辑期间记录被外部（同步/另一入口）改动时的处理（area3 M6）：
   * 表单未改 -> 直接刷新为最新值；表单已改 -> 只提示一次、不覆盖，
   * 仍允许保存（保存将整行覆盖外部值，属用户在知情后的选择）。
   * 记录已被删 -> 提示，留在表单页，保存时会如实报「已不存在」。
   */
  private async checkExternalEdit(): Promise<void> {
    if (!this.editBaseline || this.leftPage || this.saveFlowActive || this.isSaving) {
      return;
    }
    try {
      const fresh: Record | null = await this.db.getRecordById(this.editBaseline.id);
      if (this.leftPage || this.saveFlowActive || this.isSaving || !this.editBaseline) {
        return;
      }
      if (!fresh) {
        if (this.warnedExternal !== 'deleted') {
          this.warnedExternal = 'deleted';
          promptAction.showToast({ message: '这条记录已在其他地方删除', duration: 2500 });
        }
        return;
      }
      const fp: string = this.recordFingerprint(fresh);
      if (fp === this.recordFingerprint(this.editBaseline)) {
        return;
      }
      if (!this.isFormDirty()) {
        this.populateEditData(fresh);
        this.rebuildCategoryNames();
        this.reloadDetailOptions();
        this.computeFrequentCategories();
        promptAction.showToast({ message: '记录已在其他地方更新，已刷新', duration: 2000 });
      } else if (this.warnedExternal !== fp) {
        this.warnedExternal = fp;
        promptAction.showToast({
          message: '这条记录已在其他地方修改，保存将覆盖最新内容',
          duration: 2500
        });
      }
    } catch (e) {
      // 重读失败不打扰编辑，保存路径仍有行数检查兜底
    }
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
    // 偏好读回前用户已经动手（切类型/选分类/填金额等）：放弃恢复，不覆盖用户选择
    if (this.userInteracted || this.leftPage || this.editRecord) {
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
    // 恢复值是干净基线：什么都没填点取消不弹放弃确认（area5 L9）
    this.captureBaseline();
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
      const rec: Record = this.editBaseline ?? this.editRecord;
      return this.amountStr.trim() !== rec.amount.toString() ||
        this.currentType !== rec.type ||
        this.selectedCategory !== rec.category ||
        this.selectedDetail !== (rec.detail ?? '') ||
        this.note.trim() !== (rec.note ?? '') ||
        DateUtil.formatDateTime(this.selectedDate) !== rec.date;
    }
    // 与打开/恢复后的基线比：恢复的上次类型/分类本身不算改动
    return this.amountStr.trim().length > 0 ||
      this.note.trim().length > 0 ||
      this.selectedDetail.length > 0 ||
      this.currentType !== this.baseType ||
      this.selectedCategory !== this.baseCategory ||
      DateUtil.formatDateTime(this.selectedDate) !== this.baseDate;
  }

  /** 取消：填过内容先确认「放弃此次记账？」，空白表单直接关闭。
   *  保存流程进行中不允许取消 —— 否则表单关了、pending 的保存照样落库。 */
  private onCancelTap(): void {
    if (this.saveFlowActive || this.isSaving) {
      promptAction.showToast({ message: '保存中，请稍候', duration: 1500 });
      return;
    }
    if (this.dialogOpen) {
      return;
    }
    if (!this.isFormDirty()) {
      this.resetBeforeClose();
      this.onCancel?.();
      return;
    }
    this.dialogOpen = true;
    this.getUIContext().showAlertDialog({
      title: '放弃此次记账？',
      message: '已填写的内容将不会保存。',
      // 点空白/系统返回划掉时也要清标志，不能锁死取消/返回
      cancel: () => {
        this.dialogOpen = false;
      },
      primaryButton: {
        value: '放弃',
        fontColor: $r('app.color.expense_red'),
        backgroundColor: $r('app.color.category_bg_expense'),
        action: () => {
          this.dialogOpen = false;
          this.resetBeforeClose();
          this.onCancel?.();
        }
      },
      secondaryButton: {
        value: '继续编辑',
        action: () => {
          this.dialogOpen = false;
        }
      }
    });
  }

  /** 取消/放弃关闭前重置新建表单（autoCancel 点外关闭时 aboutToAppear 也会重置，双保险） */
  private resetBeforeClose(): void {
    if (!this.editRecord) {
      this.resetForm();
    }
  }

  /**
   * 父页面每次显示/数据变化时触发（detailVersion=dataTick）：
   * 分类、明细选项与常用分类一起重读（此前只重读明细，area5 M8）；
   * 编辑模式顺带按 id 重读本条，处理外部改动。
   */
  onDetailVersionChange(): void {
    // 保存流程中 / 已离开时不重读选项：重读会改 selectedDetail 等表单值，
    // 与正在落库/确认的快照打架；保存完成或下次进入时会再刷新
    if (this.leftPage || this.saveFlowActive || this.isSaving) {
      return;
    }
    // 注意：不在这里复位 saveFlowActive——dataTick 可能在预算检查/超支
    // 确认框期间变化，复位会放行第二次保存；复位靠确认框 cancel/按钮
    // 与 performSave finally，aboutToAppear 再兜底。
    this.rebuildCategoryNames();
    this.reloadDetailOptions();
    this.loadFrequentCategories();
    if (this.editRecord) {
      this.checkExternalEdit();
    }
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
      const base: Record | null = this.editBaseline ?? this.editRecord ?? null;
      const isEditOriginal: boolean = base !== null &&
        this.currentType === base.type &&
        this.selectedCategory === base.category &&
        cur === (base.detail ?? '');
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

  /** 编辑模式：用记录数据填充表单，并记为干净基线 */
  private populateEditData(rec: Record): void {
    this.editBaseline = rec;
    this.warnedExternal = '';
    this.userInteracted = false;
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
    // 分类清单可能为空（服务端删光/未拉到）：不取 [0] 崩掉，
    // 留空由 rebuildCategoryNames 兜底补默认项并选中
    const cats: CategoryItem[] = getCategoriesByType(this.currentType);
    this.selectedCategory = cats.length > 0 ? cats[0].name : '';
    this.selectedDetail = '';
    this.note = '';
    this.selectedDate = new Date();
    this.displayDate = DateUtil.formatDateTimeShort(this.selectedDate);
    this.stashExpenseCategory = '';
    this.stashExpenseDetail = '';
    this.stashIncomeCategory = '';
    this.stashIncomeDetail = '';
    this.userInteracted = false;
    this.rebuildCategoryNames();
    // 分类回到第一个项目，明细选项要跟着换（否则还留着上一个项目的明细）
    this.reloadDetailOptions();
    this.captureBaseline();
  }

  private switchTab(type: 'expense' | 'income'): void {
    // 点已经选中的 Tab 无副作用（以前会悄悄清掉已选明细）
    if (type === this.currentType) {
      return;
    }
    this.userInteracted = true;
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
    const base: Record | null = this.editBaseline ?? this.editRecord ?? null;
    const isEditOriginal: boolean = base !== null &&
      base.type === type && stashCategory === base.category;
    this.selectedCategory = (names.indexOf(stashCategory) >= 0 || isEditOriginal) ? stashCategory : '';
    this.selectedDetail = this.selectedCategory.length > 0 ? stashDetail : '';
    this.rebuildCategoryNames();
    // 明细选项按恢复后的项目重取；暂存明细不属于该项目时在 reload 里会被清掉
    this.reloadDetailOptions();
    this.computeFrequentCategories();
    // 常用 chips 横滚回开头，不把支出侧的偏移带到收入侧（area4 L4）
    this.frequentScroller.scrollTo({ xOffset: 0, yOffset: 0 });
  }

  /** 先选日期，确定后接着选时间，合并成完整时间戳。
   * v15：日期先暂存、时间确认后才一起提交；取消时间选择则日期也不改
   * （此前取消时间时日期已悄悄生效，area3 L6）。 */
  private showDatePicker(): void {
    // 保存流程中不开选择器（改了日期会与预算检查/落库快照不一致）；
    // 已有对话框（放弃确认/选择链本身）时连点不叠第二个
    if (this.saveFlowActive || this.isSaving || this.dialogOpen || this.leftPage) {
      return;
    }
    this.dialogOpen = true;
    this.getUIContext().showDatePickerDialog({
      start: new Date('2000-1-1'),
      end: new Date('2100-12-31'),
      selected: this.selectedDate,
      onCancel: () => {
        this.dialogOpen = false;
      },
      onDateAccept: (value: Date) => {
        // 链上第二段打开前复查：期间已离开/进入保存就不接着弹时间选择
        if (this.leftPage || this.saveFlowActive || this.isSaving) {
          this.dialogOpen = false;
          return;
        }
        const merged: Date = new Date(value);
        merged.setHours(this.selectedDate.getHours());
        merged.setMinutes(this.selectedDate.getMinutes());
        this.getUIContext().showTimePickerDialog({
          selected: merged,
          useMilitaryTime: true,
          onCancel: () => {
            this.dialogOpen = false;
          },
          onAccept: (time: TimePickerResult) => {
            this.dialogOpen = false;
            if (this.leftPage || this.saveFlowActive || this.isSaving) {
              return;
            }
            const withTime: Date = new Date(merged);
            withTime.setHours(time.hour);
            withTime.setMinutes(time.minute);
            this.selectedDate = withTime;
            this.displayDate = DateUtil.formatDateTimeShort(withTime);
            this.userInteracted = true;
          }
        });
      }
    });
  }

  /**
   * 保存后自动同步：本地已落库并标脏，即使此刻无网也会在下一轮轮询补推。
   * 自动同步开关关掉时不跑（v13 修：旧版关掉开关保存后照样同步）。
   * v20：进度/完成/失败统一由首页顶部同步进度卡呈现（SyncService 进度
   * 事件），这里不再弹 toast，避免与进度卡重复报同一件事；保存本身的
   * 反馈是弹窗关闭/退回列表 + 新记录出现。
   */
  private async autoSyncAfterSave(): Promise<void> {
    try {
      const config: SyncConfig = SyncConfig.getInstance();
      if (!config.isReady() || !config.isAutoSync()) {
        return;
      }
      await SyncService.getInstance().quickSync();
    } catch (e) {
      // 同步失败已由进度卡呈现，记账数据已在本地，等待下次自动同步
    }
  }

  /**
   * 保存入口。防重复提交：整个流程（含预算查询与超支确认框）只允许一轮在跑。
   *
   * 预算检查竞态（area5 H6/汇总高11）：金额不再在 await 前捕获后沿用到底。
   * 循环用「当前表单」做检查：预算查询 await 期间用户改了金额/类型/日期，
   * 回来发现快照不一致就以最新值重跑检查；超支确认框是模态的，期间改不了，
   * 确认后 performSave 仍会重解析金额，与确认金额不一致则整轮重跑检查，
   * 保证落库金额 = 屏幕金额，且超支确认覆盖的正是要存的金额。
   */
  private async saveRecord(): Promise<void> {
    if (this.isSaving || this.saveFlowActive) {
      return;
    }
    this.setSaveFlow(true);
    try {
      while (true) {
        if (this.leftPage) {
          this.setSaveFlow(false);
          return;
        }
        // 严格金额校验：非法格式直接提示，不静默截断
        const parsed = parseAmountStrict(this.amountStr);
        if (!parsed.ok) {
          promptAction.showToast({ message: parsed.error, duration: 2000 });
          this.setSaveFlow(false);
          return;
        }
        const amount: number = parsed.value;
        if (!this.selectedCategory) {
          promptAction.showToast({ message: '请选择分类', duration: 2000 });
          this.setSaveFlow(false);
          return;
        }
        // 超支检查：针对支出，按所选日期的年月算（不只是当前月）；编辑也检查，
        // 编辑时预计总额 = 该月支出 - 旧金额 + 新金额（旧记录在同月时才减）
        if (this.currentType === 'expense') {
          const budget: number = this.budgetPrefs.getBudgetSync();
          if (budget > 0) {
            const snapAmountStr: string = this.amountStr;
            const snapType: string = this.currentType;
            const snapDate: string = DateUtil.formatDateTime(this.selectedDate);
            let overBudget: boolean = false;
            let monthExpense: number = 0;
            try {
              const year: number = this.selectedDate.getFullYear();
              const month: number = this.selectedDate.getMonth() + 1;
              const monthStats = await this.db.getMonthStats(year, month);
              monthExpense = monthStats.totalExpense;
              let projectedTotal: number = monthStats.totalExpense + amount;
              const base: Record | null = this.editBaseline ?? this.editRecord ?? null;
              if (base && base.type === 'expense') {
                const oldDate: Date = this.parseRecordDate(base.date);
                if (oldDate.getFullYear() === year && oldDate.getMonth() + 1 === month) {
                  projectedTotal -= base.amount;
                }
              }
              overBudget = projectedTotal > budget;
            } catch (err) {
              console.error(`预算检查失败: ${JSON.stringify(err)}`);
              // 预算检查出错时不阻断，继续保存（金额仍在 performSave 重解析）
            }
            // await 期间表单被改：以最新金额/类型/日期重跑整轮检查
            if (this.amountStr !== snapAmountStr || this.currentType !== snapType ||
              DateUtil.formatDateTime(this.selectedDate) !== snapDate) {
              continue;
            }
            if (this.leftPage) {
              this.setSaveFlow(false);
              return;
            }
            if (overBudget) {
              this.getUIContext().showAlertDialog({
                title: '超支提醒',
                message: `本月已支出 ¥${monthExpense.toFixed(2)}，本次 ¥${amount.toFixed(2)}，合计将超出预算 ¥${budget}。\n确定继续记录吗？`,
                // 确认框被点空白/系统返回划掉时也要复位保存流程标志，不能锁死保存按钮
                cancel: () => {
                  this.setSaveFlow(false);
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
                    this.setSaveFlow(false);
                  }
                }
              });
              return;
            }
          }
        }
        await this.performSave(amount);
        return;
      }
    } catch (err) {
      console.error(`保存流程失败: ${JSON.stringify(err)}`);
      this.setSaveFlow(false);
    }
  }

  /** 实际执行保存（已通过校验与超支确认）。
   * 落库前重解析 amountStr（area5 H6）：与预算检查/确认时的金额不一致时
   * 不存旧金额，而是整轮重跑 saveRecord 重新做预算检查。
   * 防重入由 saveFlowActive 覆盖全流程；isSaving 再挡一层真正的落库段。 */
  private async performSave(checkedAmount: number): Promise<void> {
    if (this.isSaving) {
      this.setSaveFlow(false);
      return;
    }
    if (this.leftPage) {
      // 保存流程中弹窗被点外关闭/页面已离开：不落库、不回调
      this.setSaveFlow(false);
      return;
    }
    const parsed = parseAmountStrict(this.amountStr);
    if (!parsed.ok) {
      promptAction.showToast({ message: parsed.error, duration: 2000 });
      this.setSaveFlow(false);
      return;
    }
    if (parsed.value !== checkedAmount) {
      this.setSaveFlow(false);
      this.saveRecord();
      return;
    }
    const amount: number = parsed.value;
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
        const base: Record | null = this.editBaseline ?? this.editRecord ?? null;
        if (base && this.currentType === base.type &&
          this.selectedCategory === base.category) {
          const old: string = base.detail;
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
        // 基线推进到刚保存的值：随后自动同步的监听不会误报「外部修改」
        const saved: Record = {
          id: this.editRecord.id,
          amount: newRec.amount,
          type: newRec.type,
          category: newRec.category,
          note: newRec.note,
          detail: newRec.detail,
          date: newRec.date,
          timestamp: newRec.timestamp
        };
        this.editBaseline = saved;
        this.warnedExternal = '';
        this.userInteracted = false;
      } else {
        await this.db.insertRecord(newRec);
      }
      // 保存成功后记住本次类型 + 分类（要在 resetForm 之前，reset 会改回默认分类）
      await this.saveLastUsed();
      // 编辑模式不清空表单（保留在编辑页的上下文）；新增才重置
      if (!this.editRecord) {
        this.resetForm();
      }
      // 已离开则不回调退页（避免二次 router.back 把下一层弹掉，area5 M11）
      if (!this.leftPage) {
        this.onSaved?.();
      }

      // 保存成功后自动同步；未配置同步时给出普通保存提示
      if (SyncConfig.getInstance().isReady()) {
        this.autoSyncAfterSave();
      } else if (!this.leftPage) {
        promptAction.showToast({ message: '保存成功', duration: 1500 });
      }
    } catch (err) {
      const e = err as Error;
      if (!this.leftPage) {
        if (e.message === '记录已不存在') {
          // 编辑期间记录已被删（同步拉取 / 另一入口）：如实告知，留在表单页，不报假成功
          promptAction.showToast({ message: '这条记录已不存在，修改未保存', duration: 2500 });
        } else {
          promptAction.showToast({ message: '保存失败', duration: 2000 });
        }
      }
      console.error(`保存记录失败: ${JSON.stringify(err)}`);
    } finally {
      this.isSaving = false;
      this.setSaveFlow(false);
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
              .fontSize(fs(13, this.fontScale))
              .fontColor($r('app.color.text_secondary'))
              .width('100%');
            Row() {
              Text('¥')
                .fontSize(fs(32, this.fontScale))
                .fontWeight(FontWeight.Bold)
                .fontColor(this.currentType === 'income' ?
                  $r('app.color.income_green') : $r('app.color.expense_red'));
              TextInput({ text: this.amountStr, placeholder: '0.00' })
                .type(InputType.NUMBER_DECIMAL)
                .fontSize(fs(44, this.fontScale))
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.text_primary'))
                .placeholderColor($r('app.color.text_secondary'))
                .backgroundColor(Color.Transparent)
                .border({ width: 0 })
                .padding(0)
                .layoutWeight(1)
                .margin({ left: 8 })
                .onChange((value: string) => { this.amountStr = value; this.userInteracted = true; });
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
                .fontSize(fs(13, this.fontScale))
                .fontColor($r('app.color.text_secondary'))
                .width('100%');
              Scroll(this.frequentScroller) {
                Row() {
                  ForEach(this.frequentCategories, (name: string) => {
                    Text(name)
                      .fontSize(fs(13, this.fontScale))
                      .fontColor(this.selectedCategory === name ?
                        $r('app.color.text_on_dark') : $r('app.color.text_primary'))
                      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                      .borderRadius(14)
                      .backgroundColor(this.selectedCategory === name ?
                        accentOf(this.themeAccent) : $r('app.color.page_background'))
                      .margin({ right: 8 })
                      .onClick(() => {
                        this.userInteracted = true;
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
              .fontSize(fs(15, this.fontScale))
              .fontColor($r('app.color.text_medium'))
              .width(72);
            Select(this.categoryOptions)
              .selected($$this.categorySelectIndex)
              .value($$this.categorySelectValue)
              .fontColor($r('app.color.text_primary'))
              .font({ size: fs(15, this.fontScale) })
              .backgroundColor($r('app.color.card_background'))
              .layoutWeight(1)
              .onSelect((index: number) => {
                if (index >= 0 && index < this.categoryNames.length) {
                  this.userInteracted = true;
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
                .fontSize(fs(15, this.fontScale))
                .fontColor($r('app.color.text_medium'))
                .width(72);
              Select(this.detailSelectOptions)
                .selected($$this.detailSelectIndex)
                .value($$this.detailSelectValue)
                .fontColor($r('app.color.text_primary'))
                .font({ size: fs(15, this.fontScale) })
                .backgroundColor($r('app.color.card_background'))
                .layoutWeight(1)
                .onSelect((index: number) => {
                  if (index >= 0 && index < this.detailSelectNames.length) {
                    this.userInteracted = true;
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
              .fontSize(fs(15, this.fontScale))
              .fontColor($r('app.color.text_medium'))
              .width(72);
            TextInput({ placeholder: '备注 (可选)', text: this.note })
              .fontSize(fs(15, this.fontScale))
              .layoutWeight(1)
              .maxLength(50)
              .backgroundColor(Color.Transparent)
              .border({ width: 0 })
              .padding(0)
              .placeholderColor($r('app.color.text_secondary'))
              .onChange((value: string) => { this.note = value; this.userInteracted = true; });
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 14, bottom: 14 })
          .backgroundColor($r('app.color.card_background'));

          Divider().color($r('app.color.divider')).height(1);

          // 日期
          Row() {
            Text('日期')
              .fontSize(fs(15, this.fontScale))
              .fontColor($r('app.color.text_medium'))
              .width(72);
            Blank();
            Text(this.displayDate)
              .fontSize(fs(15, this.fontScale))
              .fontColor($r('app.color.text_primary'));
            Text('›')
              .fontSize(fs(18, this.fontScale))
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
            .fontSize(fs(16, this.fontScale))
            .fontColor($r('app.color.text_medium'))
            .backgroundColor($r('app.color.surface_secondary'))
            .layoutWeight(1)
            .height(fh(52, this.fontScale))
            .margin({ right: 10 })
            .attributeModifier(new GlassGhost())
            .onClick(() => { this.onCancelTap(); });

          Button('保存')
            .fontSize(fs(16, this.fontScale))
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White)
            .backgroundColor(accentOf(this.themeAccent))
            .layoutWeight(2)
            .height(fh(52, this.fontScale))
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
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  private editRecord?: Record = undefined;
  private isEdit: boolean = false;
  /** 每次页面显示递增，传给表单组件用来重读选项/常用分类并检查外部改动 */
  @State detailVersion: number = 0;
  /** 表单保存流程进行中：返回键拦截，避免完成回调二次退页（area5 M11） */
  @State saveBusy: boolean = false;
  /** 返回请求计数：递增触发表单组件走取消同路的 dirty 检查 */
  @State cancelRequest: number = 0;
  /** 已离开本页：onSaved/onCancel 不再重复 router.back() */
  private leftPage: boolean = false;

  aboutToAppear(): void {
    this.leftPage = false;
    const params = router.getParams() as EditRecordParams;
    if (params && params.record) {
      this.editRecord = params.record;
      this.isEdit = true;
    }
  }

  /**
   * 每次回到本页都重读一次选项。
   * Index 每 30 秒轮询同步，服务端「新明细」随时可能增减。
   */
  onPageShow(): void {
    this.leftPage = false;
    this.detailVersion++;
  }

  onPageHide(): void {
    this.leftPage = true;
  }

  aboutToDisappear(): void {
    this.leftPage = true;
  }

  private goBack(): void {
    if (this.saveBusy) {
      promptAction.showToast({ message: '保存中，请稍候', duration: 1500 });
      return;
    }
    if (this.leftPage) {
      return;
    }
    // 不直接退页：交给表单组件做 dirty 检查（脏弹放弃确认，
    // 干净/确认放弃时经 onCancel -> finishAndBack 退页）
    this.cancelRequest++;
  }

  /** 系统返回键：保存中拦截；其余同样走 dirty 检查，不绕过放弃确认 */
  onBackPress(): boolean {
    if (this.saveBusy) {
      promptAction.showToast({ message: '保存中，请稍候', duration: 1500 });
      return true;
    }
    if (this.leftPage) {
      return true;
    }
    this.cancelRequest++;
    return true;
  }

  private finishAndBack(): void {
    if (!this.leftPage) {
      this.leftPage = true;
      router.back();
    }
  }

  build() {
    Column() {
      // 导航栏
      Row() {
        Button() {
          Text('←').fontSize(fs(22, this.fontScale)).fontColor($r('app.color.text_primary'));
        }
        .type(ButtonType.Circle)
        .backgroundColor(Color.Transparent) // v16: 图标按钮去圆底
        .width(40)
        .height(fh(40, this.fontScale))
        .attributeModifier(new GlassIcon())
        .onClick(() => { this.goBack(); });

        Text(this.isEdit ? '编辑' : '记一笔')
          .fontSize(fs(18, this.fontScale))
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center);

        Blank().width(40).height(fh(40, this.fontScale));
      }
      .width('100%')
      .height(fh(60, this.fontScale))
      .padding({ left: 8, right: 8 })
      .backgroundColor($r('app.color.card_background'))
      .shadow({ radius: 8, color: $r('app.color.shadow_color'), offsetY: 2 });

      // 复用表单组件
      AddRecordContent({
        editRecord: this.editRecord,
        detailVersion: this.detailVersion,
        cancelRequest: this.cancelRequest,
        bottomInset: 40,
        onSaveFlowChange: (active: boolean) => { this.saveBusy = active; },
        onCancel: () => { this.finishAndBack(); },
        onSaved: () => {
          // 编辑保存后退回详情页（详情页 onPageShow 会按 id 重读最新值）。
          // 同步浮动条由详情页/首页宿主接续显示（进度快照补显）。
          // 以前 replaceUrl 到 Index 只替换栈顶，返回时还会撞上编辑前的过期详情页，
          // 再从那里编辑会以旧快照覆盖新修改；还会叠出第二个 Index。
          this.finishAndBack();
        }
      })

      // v22 顶部同步浮动条宿主（独立记账页保存后同步）
      SyncProgressHost()
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'));
  }
}
