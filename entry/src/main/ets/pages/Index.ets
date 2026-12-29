import { router, promptAction } from '@kit.ArkUI';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { Record } from '../model/RecordModel';
import { RecordDatabase } from '../database/RecordDatabase';
import { DateUtil } from '../utils/DateUtil';
import { formatAmount as formatAmountText } from '../utils/AmountUtil';
import { BudgetPreferences } from '../utils/BudgetPreferences';
import { HERO_CARD_HEIGHT, RADIUS_CARD, RADIUS_CARD_LARGE, RECORD_CARD_GAP, RECORD_CARD_HEIGHT, RECORD_CARD_ICON_SIZE, RECORD_CARD_MARGIN_H, SHADOW_CARD_OFFSET_Y, SHADOW_RECORD_RADIUS } from '../styles/DesignTokens';
import { getCategoryIcon, categoryLabel } from '../constants/CategoryConstants';
import { AddRecordContent } from './AddRecordPage';
import { StatsContent } from './StatsPage';
import { SettingsContent } from './SettingsPage';
import { CategoryAdminContent } from './CategoryAdminPage';
import { SyncService, SyncProgress } from '../common/SyncService';
import { SyncProgressCard } from '../components/SyncProgressCard';
import { CategoryStore } from '../common/CategoryStore';
import { GlassDialogGhost, GlassGhost, GlassIcon, GlassPrimary } from '../styles/GlassButton';
import { accent2Of, accent2SoftOf, accentDeepOf, accentOf, accentAlphaOf, accentSoftOf, fh, fs } from '../styles/AppTheme';

/**
 * 「项目·明细」复合标识的分隔符（中点 U+00B7）。
 *
 * 明细的唯一性是「项目 + 明细」组合：购物·线上 与 居家·线上 是两条不同的明细，
 * 筛选/摘要都必须带项目前缀才区分得开。
 */
const DETAIL_SEP: string = '·';

/**
 * 下拉「深拉」同步（v17 动态倒计时）：
 * 下拉深度达到 PULL_DEEP_DISTANCE 后开始 2 秒倒计时，提示文案动态显示 2 → 1 → 0；
 * 倒计时归零进入「松手刷新」武装态，此时松手触发与设置页「立即同步」完全相同的
 * quickSync()；归零前松手或把手指推回 PULL_RELEASE_DISTANCE 以内则取消，不同步
 * （只走普通下拉的本地刷新）。迟滞带（80~100px）防深度在阈值附近抖动反复重置倒计时。
 */
const PULL_DEEP_DISTANCE: number = 100;
const PULL_RELEASE_DISTANCE: number = 80;
const PULL_DEEP_HOLD_MS: number = 2000;

/** 分组后的记录结构 —— @Observed 使 records 属性变化可被框架追踪 */
@Observed
class RecordGroup {
  dateLabel: string = '';
  datePart: string = '';
  records: Record[] = [];
}

/**
 * v7：筛选/搜索小计 —— 已过滤记录的条数 + 收入 + 支出。
 * ArkTS 要求具名类型，不用内联对象字面量类型。
 */
@Observed
class FilterSubtotal {
  count: number = 0;
  income: number = 0;
  expense: number = 0;
}

/**
 * v18 日期跳转：有记账的一天（跳转框只列这些日子）。
 * count/income/expense 为当天全部记录的条数与收支小计（不受当前筛选影响，
 * 按分整数累加，与筛选小计同一口径）。
 */
class RecordDayItem {
  datePart: string = '';
  count: number = 0;
  income: number = 0;
  expense: number = 0;
}

/** v18 日期跳转：按月分组的有记账日（月份倒序、组内日期倒序） */
class RecordDayMonth {
  monthKey: string = '';
  monthLabel: string = '';
  days: RecordDayItem[] = [];
  totalCount: number = 0;
  /** v22 月度汇总（元，按分累加后换算，与 hero 月统计同一自然月全量口径） */
  income: number = 0;
  expense: number = 0;
}

/** LazyForEach 数据源 */
class RecordGroupDataSource implements IDataSource {
  private groups: RecordGroup[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.groups.length;
  }

  getData(index: number): RecordGroup {
    return this.groups[index];
  }

  setData(groups: RecordGroup[]): void {
    this.groups = groups;
    this.notifyDataReload();
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const pos: number = this.listeners.indexOf(listener);
    if (pos >= 0) {
      this.listeners.splice(pos, 1);
    }
  }

  notifyDataReload(): void {
    this.listeners.forEach((listener: DataChangeListener) => {
      listener.onDataReloaded();
    });
  }

  notifyDataChange(index: number): void {
    this.listeners.forEach((listener: DataChangeListener) => {
      listener.onDataChanged(index);
    });
  }
}

@Entry
@Component
struct Index {
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  @State monthTitle: string = '';
  @State monthlyIncome: number = 0;
  @State monthlyExpense: number = 0;
  @State monthlyBalance: number = 0;
  /** 本月预算（元，0 = 未设置，从 app_settings 读；>0 时统计卡片显示预算进度条） */
  @State monthlyBudget: number = 0;
  /** 统计卡片数字滚动动画的显示值（真实值仍用 monthlyXxx） */
  @State animBalance: number = 0;
  @State animIncome: number = 0;
  @State animExpense: number = 0;
  private countTimer: number = -1;
  /** 搜索防抖定时器（约 250ms，见 buildSearchBar 的 onChange） */
  private searchTimer: number = -1;
  /** 统计卡片当前展示的年月（左右箭头切换） */
  @State statYear: number = 0;
  @State statMonth: number = 0;
  /**
   * 卡片金额是否隐藏（眼睛图标切换）。
   * v15：初始为 true —— 偏好异步恢复前先遮罩，避免开了隐藏的用户冷启动首帧露金额；
   * 偏好读回后按存储值显示（没开隐藏的用户会看到极短暂的 **** 再揭开，可接受）。
   */
  @State hideAmount: boolean = true;
  /** 当前按下的记录卡片 id（-1 = 无）：按压态轻微缩放用，松手/取消时复位 */
  @State pressedRecordId: number = -1;
  /** 按下时手指 screenY：移动超过阈值（开始滚动）即取消按压态 */
  private pressedStartY: number = 0;
  /** 上方统计卡片是否折叠（控制行的折叠按钮常驻，保证可再次展开；v8 起持久化，重启后保持） */
  @State isTopCollapsed: boolean = false;
  @State isRefreshing: boolean = false;
  /** 手指正在下拉（下拉提示文案的显示开关，松手/刷新后复位） */
  @State isPulling: boolean = false;
  /**
   * 下拉手势追踪：区分「轻拉=刷本地」与「大幅下拉并保持≥2秒=同步服务端」。
   * pullMaxDelta 记录本次手势最大下拉像素；PULL_DEEP_DISTANCE 为深拉阈值，真机可在源码顶部调。
   */
  private pullStartTime: number = 0;
  private pullStartY: number = 0;
  private pullMaxDelta: number = 0;
  private pullLastMoveTime: number = 0;
  /**
   * v17 深拉倒计时状态机：
   * pullPhase 0=未下拉 1=浅拉提示 2=深拉倒计时中 3=已武装（松手刷新）；
   * pullCountdownSec 为提示里显示的秒数（2/1/0）；pullHoldStart 是深度首次
   * 达到深拉阈值的时刻（0=未开始计时）；pullSyncArmed 在松手时由武装态置位，
   * 供随后触发的 onRefresh 消费（onRefresh 的 finally 统一复位）。
   */
  @State pullPhase: number = 0;
  @State pullCountdownSec: number = 2;
  /** v22 下拉深度比例 0~1（浮动胶囊进度轨用，随手指实时更新） */
  @State pullDepthRatio: number = 0;
  private pullHoldStart: number = 0;
  private pullCountdownTimer: number = -1;
  private pullSyncArmed: boolean = false;
  /**
   * 本次手势是否允许下拉刷新提示/倒计时/武装：仅当落指时列表已在最顶部
   * 且处于正常状态（未刷新/未同步、无弹窗打开中、明细 Tab）才为 true。
   * 列表中间滑动（手指下移只是回滚内容）绝不亮提示、不计时、不武装。
   */
  private pullEligible: boolean = false;
  /**
   * 本次手势的深拉已被取消（推回迟滞带以下 / 第二根手指落下）：松手后
   * onRefresh 的旧兜底判定不得再同步，与提示文案「取消」语义一致。
   * 下一次 Down / resetPullGesture 时清掉。
   */
  private pullCancelled: boolean = false;
  /** 发起下拉手势的手指 id（-1 = 无）：多指时只认这根，其余忽略/取消 */
  private pullTouchId: number = -1;
  /**
   * 日期/项目/明细选择弹窗打开中（双击防护，仿 addDialogOpening）：
   * 打开时置位，弹窗关闭（确定/取消/点选/autoCancel）时复位；
   * 同时纳入 pullEligible，弹窗期间不武装深拉。
   */
  private pickerDialogOpen: boolean = false;
  /** 延时滚动代次令牌：新滚动/切 Tab/页面隐藏时递增，旧定时器到期直接作废 */
  private scrollGen: number = 0;
  /**
   * v20 同步进度卡状态（下拉深拉与本地增/删/改后自动同步共用）：
   * syncStage 0=隐藏 1=连接 2=拉取 3=推送 4=合并 5=完成 6=失败；
   * syncPercent 为服务里程碑目标值，syncDisplayPercent 为逐帧平滑后的
   * 显示值（仿 animateCardNumbers，避免进度条跳格）；完成/失败自动收起。
   */
  @State syncStage: number = 0;
  @State syncDisplayPercent: number = 0;
  @State syncDetail: string = '';
  @State syncTitle: string = '';
  @State syncPushed: number = 0;
  @State syncPulled: number = 0;
  private syncPercent: number = 0;
  private syncBannerTimer: number = -1;
  private syncPercentTimer: number = -1;
  /** 已自动收起的那帧进度 updatedAt：返回页面时不把看过的成功卡再弹一遍 */
  private syncDismissedAt: number = 0;
  /** v20 进度监听（注册给 SyncService，aboutToDisappear 注销；保存同一引用） */
  private syncProgressListener: (p: SyncProgress) => void = (p: SyncProgress): void => {
    this.applySyncProgress(p);
  };
  @State isEmpty: boolean = false;
  @State currentTabIndex: number = 0;
  /** 切到设置页时递增，驱动内嵌设置组件刷新同步状态等标签 */
  @State settingsRefreshTick: number = 0;
  /**
   * v15 统一数据失效版本号（失效中枢）：记账保存、分类 CRUD、同步拉到变更、
   * 从路由页返回、深拉同步完成时递增。作为 refreshTick 传给统计/分类 Tab，
   * 作为 detailVersion 传给记账弹窗，驱动它们重读数据，不再靠各自猜时机。
   */
  @State dataTick: number = 0;
  /** 导航点击沉浸光感：涟漪所在项 / 缩放 / 透明度 */
  @State navRippleIdx: number = -1;
  @State navRippleScale: number = 1;
  @State navRippleOpacity: number = 0;
  /** 搜索关键词（金额 / 分类项目 / 明细 / 备注 / 日期） */
  @State searchText: string = '';
  @State searchMode: boolean = false;
  /** 搜索命中的记录条数 */
  @State resultCount: number = 0;
  /** 防抖后实际生效的搜索词（小计条的显隐跟它走，不跟输入框每敲一字走） */
  @State appliedSearchText: string = '';
  /** 当前筛选/搜索结果的小计：条数 + 收入 + 支出（仅筛选或搜索激活时展示） */
  @State filterSubtotal: FilterSubtotal = new FilterSubtotal();
  /** 最近一次通过日期选择器定位到的日期（YYYY-MM-DD），用于分组头高亮 */
  @State selectedDate: string = '';
  /** 组合筛选：日期范围前缀（''=全部 / 'YYYY' / 'YYYY-MM' / 'YYYY-MM-DD'） */
  @State filterDatePrefix: string = '';
  /** 组合筛选：固定明细（''=全部），值是「项目·明细」复合串 */
  @State filterDetail: string = '';
  /** 组合筛选：收支类型（''=全部 / expense / income） */
  @State filterType: string = '';
  /** 统计下钻带来的分类（''=不限），与关键词独立，避免互相覆盖 */
  @State filterCategory: string = '';
  /** 明细页日期三级筛选：''=全部 */
  @State filterYear: string = '';
  @State filterMonth: string = '';
  @State filterDay: string = '';
  /** Select 的 $$ 双向绑定状态：索引控制展开菜单高亮，value 控制按钮显示文字 */
  @State yearSelectedIndex: number = 0;
  @State monthSelectedIndex: number = 0;
  @State daySelectedIndex: number = 0;
  @State typeSelectedIndex: number = 0;
  @State yearValue: string = '全部年';
  @State monthValue: string = '全部月';
  @State dayValue: string = '全部日';
  @State typeValue: string = '全部收支';

  /** 多选筛选：选中的项目（category，空=全部） */
  @State filterProjects: string[] = [];
  /** 多选筛选：选中的明细（「项目·明细」复合串，空=全部；同名明细不跨项目合并） */
  @State filterDetails: string[] = [];
  /** 项目可选项（来自服务端下发的「新项目」分类 + 记录中出现过的） */
  @State projectOptions: string[] = [];
  /** 明细可选项（随选中项目联动：=选中项目下的「项目·明细」复合串） */
  @State detailOptions: string[] = [];
  /** 项目/明细筛选按钮上的摘要文字 */
  @State projectSummary: string = '全部项目';
  @State detailSummary: string = '全部明细';

  private db: RecordDatabase = RecordDatabase.getInstance();
  /** 隐藏金额开关的持久化存储（复用 app_settings，与 ThemePreferences / BudgetPreferences 同库） */
  private settingsStore: preferences.Preferences | null = null;
  private dataSource: RecordGroupDataSource = new RecordGroupDataSource();
  private listScroller: Scroller = new Scroller();
  private tabsController: TabsController = new TabsController();
  private tabTitles: string[] = ['明细', '统计'];
  private pollTimer: number = -1;
  /** loadData / loadMonthStats 序号守卫（仿 StatsPage.loadSeq）：只接受最后一次的结果 */
  private loadSeq: number = 0;
  private monthStatsSeq: number = 0;
  /** 首秀标记：aboutToAppear 已 loadData，首次 onPageShow 不重复加载；之后每次返回都刷新 */
  private firstShowDone: boolean = false;
  /** 页面是否在前台可见（延时滚动等回调执行前检查，避免在详情页下滚动列表） */
  private pageVisible: boolean = false;
  /** 明细列表已过期（分类 CRUD 等）：切回明细 Tab 时补 loadData，保留筛选/月份/滚动语义 */
  private listDirty: boolean = false;
  /** 同步完成监听（注册给 SyncService，aboutToDisappear 时注销；保存同一引用才能 remove） */
  private syncListener: () => void = (): void => {};
  private syncListenerRegistered: boolean = false;
  /** 偏好恢复状态：prefsLoaded 前用户已手动切换的开关不被恢复值覆盖 */
  private prefsLoaded: boolean = false;
  private hideAmountTouched: boolean = false;
  private topCollapsedTouched: boolean = false;
  /**
   * 跨月跟随：statMonthPinned=false 表示结余框在「跟随当前月」，
   * followedYear/followedMonth 是它当前跟随到的年月；App 常驻跨月后自动前进。
   * 用户用箭头/日期跳转切到非当前月即 pinned（不跟随），切回当前月恢复跟随。
   */
  private statMonthPinned: boolean = false;
  private followedYear: number = 0;
  private followedMonth: number = 0;
  /** 双击防护：记录行跳转中 / 记账弹窗打开中（onPageShow 与弹窗关闭时复位） */
  private navigating: boolean = false;
  private addDialogOpening: boolean = false;
  /** 下拉刷新重入守卫 + isRefreshing 复位定时器 id（新一轮开始时清掉旧定时器） */
  private refreshInFlight: boolean = false;
  private refreshResetTimer: number = -1;
  /** 全量记录缓存 —— 搜索只做内存过滤，不重复查库 */
  private allRecords: Record[] = [];
  /** 与 LazyForEach 分组一一对应的日期键，用于 scrollToIndex 定位 */
  private groupDateParts: string[] = [];
  private addDialogController: CustomDialogController = new CustomDialogController({
    builder: AddRecordDialog({
      onSaved: () => {
        // 回调中无法直接 await，通过标记在下次 loadData 中处理
      }
    }),
    autoCancel: true,
    alignment: DialogAlignment.Bottom,
    customStyle: true,
    cornerRadius: 24
  });

  private dateDialogController: CustomDialogController = new CustomDialogController({
    builder: DatePickDialog({
      months: [],
      selectedDate: '',
      hideAmount: true,
      onPick: (_key: string) => {
      },
      onToday: () => {
      }
    }),
    autoCancel: true,
    alignment: DialogAlignment.Center,
    customStyle: true,
    cornerRadius: 24
  });

  /** 项目多选弹窗（每次打开前重建，传入最新选项与已选值） */
  private projectDialogController: CustomDialogController = new CustomDialogController({
    builder: MultiSelectDialog({
      title: '选择项目（可多选）',
      options: [],
      selected: [],
      onConfirm: (values: string[]) => {}
    }),
    autoCancel: true,
    alignment: DialogAlignment.Center,
    customStyle: true,
    cornerRadius: 24
  });

  /** 明细多选弹窗 */
  private detailDialogController: CustomDialogController = new CustomDialogController({
    builder: MultiSelectDialog({
      title: '选择明细（可多选）',
      options: [],
      selected: [],
      onConfirm: (values: string[]) => {}
    }),
    autoCancel: true,
    alignment: DialogAlignment.Center,
    customStyle: true,
    cornerRadius: 24
  });

  aboutToAppear(): void {
    this.pageVisible = true;
    // v15：注册同步完成监听——任何路径的同步（冷启动/保存后静默/设置页手动/轮询）
    // 只要改动了本地数据或分类，就通知这里刷新列表并递增 dataTick 驱动其他 Tab。
    // 旧监听先注销，避免 aboutToAppear 重入时叠加。
    if (this.syncListenerRegistered) {
      SyncService.getInstance().removeSyncListener(this.syncListener);
    }
    this.syncListener = (): void => {
      this.onSyncDataChanged();
    };
    SyncService.getInstance().addSyncListener(this.syncListener);
    this.syncListenerRegistered = true;
    // v20：进度监听与完成监听同生命周期；先注销再注册防重入叠加
    SyncService.getInstance().removeProgressListener(this.syncProgressListener);
    SyncService.getInstance().addProgressListener(this.syncProgressListener);
    // 记账弹窗不在这里建控制器：每次打开前重建（见 openAddRecordDialog），
    // 与日期/多选弹窗一致，避免取消后重开残留草稿、分类选项过期。
    this.dateDialogController = new CustomDialogController({
      builder: DatePickDialog({
        months: [],
        selectedDate: '',
        hideAmount: true,
        onPick: (key: string) => {
          this.jumpToDate(this.toDate(key));
        },
        onToday: () => {
          this.resetToToday();
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      customStyle: true,
      cornerRadius: 24
    });
    this.loadLocalPrefs();
    this.loadData();
  }

  onPageShow(): void {
    this.pageVisible = true;
    // 复位瞬时状态：进详情时 Up 可能未送达（卡片保持缩放）、双击防护标记、导航涟漪中间态
    this.pressedRecordId = -1;
    this.resetPullGesture();
    this.pullSyncArmed = false;
    this.navigating = false;
    this.addDialogOpening = false;
    this.navRippleIdx = -1;
    this.navRippleScale = 1;
    this.navRippleOpacity = 0;
    // v20 同步进度卡恢复：编辑/删除在路由页触发的同步，返回时可能还在跑
    // 或刚结束。读服务快照补显：进行中直接接上；完成/失败仅当 8 秒内
    // 且没被自动收起过才补显，看过的成功卡不重复弹。已在显示则只重挂
    // 自动收起定时器（onPageHide 清过）。
    const lastProgress: SyncProgress | null = SyncService.getInstance().getLastProgress();
    if (lastProgress !== null && lastProgress.stage >= 1 && lastProgress.stage <= 4) {
      this.applySyncProgress(lastProgress);
    } else if (lastProgress !== null && lastProgress.stage >= 5 &&
      Date.now() - lastProgress.updatedAt < 8000 &&
      lastProgress.updatedAt > this.syncDismissedAt && this.syncStage === 0) {
      this.applySyncProgress(lastProgress);
    } else if (this.syncStage >= 5) {
      this.armSyncAutoDismiss();
    }
    // 搜索防抖在 onPageHide 被清：输入框有词但未生效时，本次 loadData 会按当前词过滤；
    // 先清掉残留定时器避免它之后再补一刀，并记下待生效标记用于回顶。
    const pendingSearch: boolean =
      this.searchText.trim().toLowerCase() !== this.appliedSearchText;
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    if (pendingSearch) {
      this.selectedDate = '';
    }
    if (!this.firstShowDone) {
      // 首秀：aboutToAppear 刚调过 loadData，不重复加载（旧版 1 秒去重会误伤
      // 「下拉刷新后立刻进详情删记录再返回」等快速往返，故改为只认首秀）
      this.firstShowDone = true;
      if (pendingSearch) {
        this.applyFilter(true);
      }
    } else {
      // 从路由页返回（详情编辑/删除、同步设置改配置、深色模式等）：
      // 递增失效版本驱动统计/分类 Tab，设置标签也刷新，全量重读明细。
      this.dataTick++;
      this.settingsRefreshTick++;
      this.loadData().then(() => {
        if (pendingSearch && this.pageVisible && this.currentTabIndex === 0 && this.resultCount > 0) {
          this.listScroller.scrollToIndex(0, false, ScrollAlign.START);
        }
      }).catch(() => {
        // loadData 内部已记录错误，这里只防未捕获的 Promise 拒绝
      });
    }
    this.startPoll();
  }

  onPageHide(): void {
    this.pageVisible = false;
    this.stopPoll();
    // 停掉数字滚动前先把显示值落到目标值，避免返回时结余冻在动画中间值（显示错钱）；
    // 同步横幅/搜索防抖定时器照常清，恢复逻辑在 onPageShow（收横幅、补搜索）。
    this.snapAnimToTargets();
    this.pressedRecordId = -1;
    if (this.syncBannerTimer >= 0) {
      clearTimeout(this.syncBannerTimer);
      this.syncBannerTimer = -1;
    }
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.pullSyncArmed = false;
    this.scrollGen++;
    this.resetPullGesture();
  }

  aboutToDisappear(): void {
    this.pageVisible = false;
    this.stopPoll();
    if (this.syncListenerRegistered) {
      SyncService.getInstance().removeSyncListener(this.syncListener);
      this.syncListenerRegistered = false;
    }
    SyncService.getInstance().removeProgressListener(this.syncProgressListener);
    if (this.syncPercentTimer >= 0) {
      clearInterval(this.syncPercentTimer);
      this.syncPercentTimer = -1;
    }
    this.snapAnimToTargets();
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    if (this.syncBannerTimer >= 0) {
      clearTimeout(this.syncBannerTimer);
      this.syncBannerTimer = -1;
    }
    if (this.refreshResetTimer >= 0) {
      clearTimeout(this.refreshResetTimer);
      this.refreshResetTimer = -1;
    }
    this.pullSyncArmed = false;
    this.pickerDialogOpen = false;
    this.scrollGen++;
    this.refreshInFlight = false;
    this.isRefreshing = false;
    this.resetPullGesture();
  }

  /**
   * 同步完成且改动了本地数据/分类（SyncService 监听回调）：
   * 递增失效版本（统计/分类 Tab 随 refreshTick 重读）+ 明细全量重读。
   * 多轮同步连发时靠 loadData 序号守卫合并，只有最后一轮结果落 UI。
   */
  private onSyncDataChanged(): void {
    this.dataTick++;
    this.listDirty = true;
    this.loadData();
  }

  /**
   * 分类页 CRUD 完成回调：递增失效版本 + 标记明细过期。
   * 正在明细 Tab 时立即重读；否则等切回明细 Tab 时补 loadData
   * （loadData 保留筛选/搜索/月份状态，只换数据）。
   */
  private onCategoryDataChanged(): void {
    this.dataTick++;
    this.listDirty = true;
    if (this.currentTabIndex === 0) {
      this.loadData();
    }
  }

  /**
   * 前台轻量轮询：每 30 秒问一次服务端版本号（几十字节），
   * 只有真的变了才拉数据、才刷界面。切到后台立刻停，不耗电。
   */
  private startPoll(): void {
    this.stopPoll();
    this.pollTimer = setInterval(() => {
      SyncService.getInstance().syncIfChanged().then((changed: boolean) => {
        if (changed) {
          this.loadData();
        }
      }).catch(() => {
        // 网络抖动忽略，下一轮再试
      });
    }, 30000);
  }

  private stopPoll(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  /** 读 app_settings 里的本地偏好：隐藏金额 + 结余框折叠态，恢复上次的开关（读不到就保持默认） */
  private async loadLocalPrefs(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      this.settingsStore = await preferences.getPreferences(ctx, 'app_settings');
      // 用户已在恢复完成前手动切换过的开关，以用户操作为准，不被存储值覆盖；
      // 当时 settingsStore 还没就绪、没能落盘，这里补写一次。
      if (this.hideAmountTouched) {
        this.persistHideAmount();
      } else {
        this.hideAmount = (this.settingsStore.getSync('hide_amount', false) as boolean) ?? false;
      }
      if (this.topCollapsedTouched) {
        this.persistTopCollapsed();
      } else {
        this.isTopCollapsed = (this.settingsStore.getSync('hero_collapsed', false) as boolean) ?? false;
      }
    } catch (e) {
      // 偏好读取失败：未手动切换时揭开金额（回到默认显示），不让页面永久遮罩
      if (!this.hideAmountTouched) {
        this.hideAmount = false;
      }
    }
    this.prefsLoaded = true;
  }

  private persistHideAmount(): void {
    this.settingsStore?.put('hide_amount', this.hideAmount).then(() => {
      this.settingsStore?.flush();
    }).catch(() => {
      // 写入失败不影响本次切换
    });
  }

  private persistTopCollapsed(): void {
    this.settingsStore?.put('hero_collapsed', this.isTopCollapsed).then(() => {
      this.settingsStore?.flush();
    }).catch(() => {
      // 写入失败不影响本次切换
    });
  }

  /** 切换隐藏金额开关并持久化 */
  private toggleHideAmount(): void {
    this.hideAmountTouched = true;
    this.hideAmount = !this.hideAmount;
    // 偏好未恢复完时 settingsStore 可能为 null，loadLocalPrefs 会在就绪后补写
    if (this.prefsLoaded) {
      this.persistHideAmount();
    }
  }

  /** 折叠/展开结余框并持久化（v8：折叠态下次打开仍保持，列表空间最大） */
  private toggleTopCollapsed(): void {
    this.topCollapsedTouched = true;
    this.isTopCollapsed = !this.isTopCollapsed;
    if (this.prefsLoaded) {
      this.persistTopCollapsed();
    }
  }

  /** 预算已用百分比（0-100，向下取整；未设置预算返回 0） */
  private budgetUsedPct(): number {
    if (this.monthlyBudget <= 0) {
      return 0;
    }
    return Math.min(100, Math.floor(this.monthlyExpense / this.monthlyBudget * 100));
  }

  /** 预算剩余额度（不低于 0） */
  private budgetRemain(): number {
    return Math.max(0, this.monthlyBudget - this.monthlyExpense);
  }

  /** 结余框当前展示的是否就是本月（预算行只在本月显示，避免拿本月预算比往月支出） */
  private isCurrentStatMonth(): boolean {
    const now = DateUtil.getCurrentYearMonth();
    return this.statYear === now.year && this.statMonth === now.month;
  }

  /** 预算行是否渲染：设了预算且正在看本月（卡片高度与此保持一致） */
  private showBudgetRow(): boolean {
    return this.monthlyBudget > 0 && this.isCurrentStatMonth();
  }

  async onRecordSaved(): Promise<void> {
    this.dataTick++;
    await this.loadData();
  }

  /** 把滚动动画显示值直接落到目标值并停表（页面隐藏/销毁时防冻结在中间值） */
  private snapAnimToTargets(): void {
    if (this.countTimer >= 0) {
      clearInterval(this.countTimer);
      this.countTimer = -1;
    }
    this.animBalance = this.monthlyBalance;
    this.animIncome = this.monthlyIncome;
    this.animExpense = this.monthlyExpense;
  }

  /**
   * 统计卡片数字滚动动画：从当前显示值缓动到目标值（easeOutCubic，约 700ms）。
   * v15：不再每次从 0 重播（轮询/保存刷新时与预算条等最终值互相矛盾、瞥一眼读到错钱）；
   * 目标与显示值相同则不播。首次加载显示值为 0，自然呈现从 0 滚入。
   * 用 setInterval 逐帧更新 @State，避免 animateTo 对纯数字 Text 不生效的问题。
   */
  private animateCardNumbers(): void {
    if (this.countTimer >= 0) {
      clearInterval(this.countTimer);
      this.countTimer = -1;
    }
    const targetBalance: number = this.monthlyBalance;
    const targetIncome: number = this.monthlyIncome;
    const targetExpense: number = this.monthlyExpense;
    const startBalance: number = this.animBalance;
    const startIncome: number = this.animIncome;
    const startExpense: number = this.animExpense;
    if (startBalance === targetBalance && startIncome === targetIncome &&
      startExpense === targetExpense) {
      return;
    }
    const duration: number = 700;
    const stepMs: number = 16;
    const totalSteps: number = Math.max(1, Math.floor(duration / stepMs));
    let step: number = 0;
    this.countTimer = setInterval(() => {
      step++;
      const progress: number = Math.min(step / totalSteps, 1);
      const eased: number = 1 - Math.pow(1 - progress, 3);
      this.animBalance = startBalance + (targetBalance - startBalance) * eased;
      this.animIncome = startIncome + (targetIncome - startIncome) * eased;
      this.animExpense = startExpense + (targetExpense - startExpense) * eased;
      if (step >= totalSteps) {
        clearInterval(this.countTimer);
        this.countTimer = -1;
        this.animBalance = targetBalance;
        this.animIncome = targetIncome;
        this.animExpense = targetExpense;
      }
    }, stepMs);
  }

  private statMonthTitle(year: number, month: number): string {
    return `${year}年${String(month).padStart(2, '0')}月`;
  }

  /**
   * 按指定年月刷新统计卡片（左右箭头切月时调用）。
   * v15 序号守卫：连点切月/与 loadData 撞车时乱序返回的旧结果直接丢弃，
   * 且写入前校验 (year, month) 仍是当前展示月份，标题与金额永不错月。
   */
  async loadMonthStats(year: number, month: number): Promise<void> {
    const seq: number = ++this.monthStatsSeq;
    try {
      const stats = await this.db.getMonthStats(year, month);
      if (seq !== this.monthStatsSeq) {
        return;
      }
      if (year !== this.statYear || month !== this.statMonth) {
        return;
      }
      this.monthlyIncome = stats.totalIncome;
      this.monthlyExpense = stats.totalExpense;
      this.monthlyBalance = this.monthlyIncome - this.monthlyExpense;
      this.monthTitle = this.statMonthTitle(year, month);
      this.animateCardNumbers();
    } catch (err) {
      if (seq === this.monthStatsSeq) {
        console.error(`月度统计加载失败: ${JSON.stringify(err)}`);
      }
    }
  }

  /**
   * 记录用户手动选定的展示月份与跨月跟随状态：
   * 选到当前月 → 恢复跟随（之后跨月自动前进）；选到其他月 → pinned，不跟随。
   */
  private noteManualStatMonth(year: number, month: number): void {
    const now = DateUtil.getCurrentYearMonth();
    if (year === now.year && month === now.month) {
      this.statMonthPinned = false;
      this.followedYear = now.year;
      this.followedMonth = now.month;
    } else {
      this.statMonthPinned = true;
    }
  }

  /**
   * 跨月检查（onPageShow 经 loadData、切回明细 Tab 时调用）：
   * 结余框在跟随当前月且月份已滚动时前进到新当前月；pinned 的月份恰好
   * 变成当前月时恢复跟随。返回展示月份是否被推进（调用方决定是否重读月统计）。
   */
  private checkMonthRollover(): boolean {
    if (this.statYear === 0 || this.statMonth === 0) {
      return false;
    }
    const now = DateUtil.getCurrentYearMonth();
    if (this.statMonthPinned) {
      if (this.statYear === now.year && this.statMonth === now.month) {
        this.statMonthPinned = false;
        this.followedYear = now.year;
        this.followedMonth = now.month;
      }
      return false;
    }
    if (this.statYear === this.followedYear && this.statMonth === this.followedMonth &&
      (now.year !== this.followedYear || now.month !== this.followedMonth)) {
      this.statYear = now.year;
      this.statMonth = now.month;
      this.followedYear = now.year;
      this.followedMonth = now.month;
      this.monthTitle = this.statMonthTitle(now.year, now.month);
      this.selectedDate = '';
      return true;
    }
    return false;
  }

  /** 统计卡片切换月份：delta = -1 上个月 / +1 下个月（搜索态箭头禁用，列表不按展示月过滤） */
  private changeStatMonth(delta: number): void {
    // 首帧 loadData 初始化年月之前点箭头：statYear=0 会算出 0 年，直接忽略
    if (this.statYear === 0 || this.statMonth === 0) {
      return;
    }
    if (this.searchMode) {
      return;
    }
    let y: number = this.statYear;
    let m: number = this.statMonth + delta;
    if (m < 1) {
      m = 12;
      y -= 1;
    } else if (m > 12) {
      m = 1;
      y += 1;
    }
    this.statYear = y;
    this.statMonth = m;
    this.monthTitle = this.statMonthTitle(y, m);
    this.selectedDate = '';
    this.noteManualStatMonth(y, m);
    this.loadMonthStats(y, m);
  }

  /**
   * 加载统计数据与记录列表。保留全部筛选/搜索/展示月份状态，只换数据。
   * v15 序号守卫：轮询、保存、同步监听、返回页面多路并发时只有最后一轮落 UI，
   * 旧一轮的 getAllRecords 晚返回不会把列表打回旧状态。
   */
  async loadData(): Promise<void> {
    const seq: number = ++this.loadSeq;
    const tickAtStart: number = this.dataTick;
    try {
      // 首次加载才用当前年月初始化（并进入跨月跟随）；之后保留用户切到的月份，
      // 避免轮询/保存/切页签回来把月份打回当月——除非跟随状态下月份已滚动
      if (this.statYear === 0 || this.statMonth === 0) {
        const currentYM = DateUtil.getCurrentYearMonth();
        this.statYear = currentYM.year;
        this.statMonth = currentYM.month;
        this.monthTitle = this.statMonthTitle(currentYM.year, currentYM.month);
        this.statMonthPinned = false;
        this.followedYear = currentYM.year;
        this.followedMonth = currentYM.month;
      } else {
        this.checkMonthRollover();
      }
      await this.loadMonthStats(this.statYear, this.statMonth);
      if (seq !== this.loadSeq) {
        return;
      }
      // 预算随首页数据一起刷新（未设置时为 0，卡片不显示预算条）
      this.monthlyBudget = BudgetPreferences.getInstance().getBudgetSync();

      const records: Record[] = await this.db.getAllRecords();
      if (seq !== this.loadSeq) {
        return;
      }
      this.allRecords = records;
      this.refreshDatePickers();
      this.rebuildDetailFilterOptions();
      this.rebuildProjectOptions();
      this.rebuildDetailOptions();
      this.updateFilterSummaries();
      this.applyFilter();
      // 加载期间又有失效事件（dataTick 变化）时保留 dirty，
      // 切回明细 Tab 时还会再补一轮，不把那次变更吞掉
      if (this.dataTick === tickAtStart) {
        this.listDirty = false;
      }
    } catch (err) {
      if (seq === this.loadSeq) {
        console.error(`首页数据加载失败: ${JSON.stringify(err)}`);
      }
    }
  }

  /**
   * 按当前搜索词 + 组合筛选条件过滤 → 分组 → 刷新列表（不查库，纯内存）。
   * userInitiated=true 表示用户刚改了筛选/搜索条件：清掉日期定位高亮并回顶，
   * 避免深滚后结果缩短停在空白区；数据刷新类（轮询/同步/loadData）保持滚动位置。
   */
  private applyFilter(userInitiated: boolean = false): void {
    if (userInitiated) {
      this.selectedDate = '';
    }
    const q: string = this.searchText.trim().toLowerCase();
    let list: Record[] = this.allRecords;
    // 时间范围：date 以 filterDatePrefix 开头
    if (this.filterDatePrefix.length > 0) {
      list = list.filter((r: Record): boolean => r.date.startsWith(this.filterDatePrefix));
    }
    // 固定明细（旧单选，保留兼容）：值是「项目·明细」复合串
    if (this.filterDetail.length > 0) {
      list = list.filter((r: Record): boolean => this.matchDetailKey(r, this.filterDetail));
    }
    // 项目多选（命中任一项目即保留）
    if (this.filterProjects.length > 0) {
      list = list.filter((r: Record): boolean => this.filterProjects.indexOf(r.category) >= 0);
    }
    // 明细多选（命中任一个「项目·明细」即保留，同名明细不跨项目合并）
    if (this.filterDetails.length > 0) {
      list = list.filter((r: Record): boolean => this.matchAnyDetailKey(r));
    }
    // 收支类型
    if (this.filterType.length > 0) {
      list = list.filter((r: Record): boolean => r.type === this.filterType);
    }
    // 统计下钻的分类
    if (this.filterCategory.length > 0) {
      list = list.filter((r: Record): boolean => r.category === this.filterCategory);
    }
    // 关键词
    if (q.length > 0) {
      list = list.filter((r: Record): boolean => this.matchRecord(r, q));
    }
    const groups: RecordGroup[] = this.groupRecordsByDate(list);
    const parts: string[] = [];
    for (const g of groups) {
      parts.push(g.datePart);
    }
    this.groupDateParts = parts;
    // 日期锚点已不在当前分组里（同步删了那天/筛选变化）：清掉高亮，不留过期定位
    if (this.selectedDate.length > 0 && parts.indexOf(this.selectedDate) < 0) {
      this.selectedDate = '';
    }
    this.resultCount = list.length;
    this.appliedSearchText = q;
    this.filterSubtotal = this.calcFilterSubtotal(list);
    this.dataSource.setData(groups);
    this.isEmpty = groups.length === 0;
    if (userInitiated && groups.length > 0) {
      // 下一帧再滚，等 LazyForEach 换完数据源；已切 Tab/页面隐藏/被更新的
      // 滚动取代（scrollGen 变化）则不滚，避免在别的 Tab 下跳位置
      const gen: number = ++this.scrollGen;
      setTimeout(() => {
        if (gen === this.scrollGen && this.pageVisible && this.currentTabIndex === 0) {
          this.listScroller.scrollToIndex(0, false, ScrollAlign.START);
        }
      }, 80);
    }
  }

  /** 筛选/搜索是否激活：有（已生效的）关键词或任一筛选条件即激活，小计条随之显示 */
  private isFilterActive(): boolean {
    if (this.appliedSearchText.length > 0) {
      return true;
    }
    if (this.filterDatePrefix.length > 0 || this.filterDetail.length > 0 ||
      this.filterType.length > 0 || this.filterCategory.length > 0) {
      return true;
    }
    if (this.filterProjects.length > 0 || this.filterDetails.length > 0) {
      return true;
    }
    return false;
  }

  /**
   * 对已过滤的记录求小计：条数 + 收入 + 支出（与列表同一批内存数据，不重新查库）。
   * 按「分」整数累加再除以 100，避免浮点逐笔相加的 0.01 误差（金额本身已是两位小数）。
   */
  private calcFilterSubtotal(list: Record[]): FilterSubtotal {
    const subtotal: FilterSubtotal = new FilterSubtotal();
    let incomeCents: number = 0;
    let expenseCents: number = 0;
    for (const r of list) {
      const cents: number = Math.round(r.amount * 100);
      if (r.type === 'income') {
        incomeCents += cents;
      } else {
        expenseCents += cents;
      }
    }
    subtotal.count = list.length;
    subtotal.income = incomeCents / 100;
    subtotal.expense = expenseCents / 100;
    return subtotal;
  }

  /**
   * 一条记录是否命中搜索词
   * 支持：分类项目名、明细、备注、金额、日期
   */
  private matchRecord(r: Record, q: string): boolean {
    const label: string = categoryLabel(r.category);
    if (label.toLowerCase().indexOf(q) >= 0) {
      return true;
    }
    if (r.category !== undefined && r.category !== null && r.category.toLowerCase().indexOf(q) >= 0) {
      return true;
    }
    if (r.detail !== undefined && r.detail !== null && r.detail.toLowerCase().indexOf(q) >= 0) {
      return true;
    }
    if (r.note !== undefined && r.note !== null && r.note.toLowerCase().indexOf(q) >= 0) {
      return true;
    }
    if (r.amount.toFixed(2).indexOf(q) >= 0) {
      return true;
    }
    if (r.date !== undefined && r.date !== null && r.date.toLowerCase().indexOf(q) >= 0) {
      return true;
    }
    return false;
  }

  /** 记录拼成「项目·明细」复合标识；没有明细时返回空串 */
  private detailKeyOf(r: Record): string {
    if (r.detail === undefined || r.detail === null || r.detail.length === 0) {
      return '';
    }
    if (r.category === undefined || r.category === null || r.category.length === 0) {
      return r.detail;
    }
    return r.category + DETAIL_SEP + r.detail;
  }

  /**
   * 一条记录是否命中某个明细筛选值。
   *
   * 值是「项目·明细」时拆开比 category + detail（购物·线上 不会命中 居家·线上）；
   * 没有分隔符时按明细名跨项目匹配 —— 老服务端不下发 detail_map 时的兜底。
   */
  private matchDetailKey(r: Record, key: string): boolean {
    if (key === undefined || key === null || key.length === 0) {
      return false;
    }
    const i: number = key.indexOf(DETAIL_SEP);
    if (i < 0) {
      return r.detail !== undefined && r.detail !== null && r.detail === key;
    }
    const project: string = key.substring(0, i);
    const detail: string = key.substring(i + DETAIL_SEP.length);
    return r.category === project && r.detail !== undefined && r.detail !== null && r.detail === detail;
  }

  /** 多选明细里任意一项命中即保留 */
  private matchAnyDetailKey(r: Record): boolean {
    for (const key of this.filterDetails) {
      if (this.matchDetailKey(r, key)) {
        return true;
      }
    }
    return false;
  }

  /** 将记录按日期分组（已按时间倒序） */
  private groupRecordsByDate(records: Record[]): RecordGroup[] {
    const groupMap: Map<string, Record[]> = new Map();
    for (const record of records) {
      const datePart: string = DateUtil.extractDatePart(record.date);
      if (!groupMap.has(datePart)) {
        groupMap.set(datePart, []);
      }
      groupMap.get(datePart)!.push(record);
    }
    const groups: RecordGroup[] = [];
    groupMap.forEach((recs: Record[], datePart: string) => {
      const group: RecordGroup = new RecordGroup();
      group.datePart = datePart;
      group.dateLabel = DateUtil.formatDateDisplay(datePart);
      group.records = recs;
      groups.push(group);
    });
    return groups;
  }

  /**
   * LazyForEach 分组 key：日期 + 组内记录内容签名。
   *
   * 框架按 key 判断子组件是否刷新：key 不变就不重建（官方文档明确说明）。
   * 旧写法 key 只用 datePart，于是同一天在两次筛选里都出现时，分组组件被
   * 直接复用、builder 不再执行，列表里留着上一次筛选的记录——典型复现：
   * 统计下钻美食 → 回统计再下钻购物日用，筛选框/提示条/小计都已是购物日用，
   * 但两个项目同日都有记录的那些天，列表里仍显示美食的记录（v14 修复）。
   * 把组内每条记录的显示字段编进 key：内容变了 key 必变、强制重建；
   * 内容没变（如轮询无变化、日期高亮）key 不变，仍走复用不重建。
   */
  private groupKey(group: RecordGroup): string {
    const parts: string[] = [];
    for (const r of group.records) {
      parts.push(JSON.stringify([r.id, r.amount, r.type, r.category, r.detail, r.note, r.date]));
    }
    // 明细胶囊色来自 CategoryStore 服务端下发色，不在记录字段里：
    // 把颜色版本号编进 key，同步改色后分组强制重建、胶囊换新色
    return group.datePart + '#c' + CategoryStore.getInstance().getColorVersion() +
      '#' + parts.join(';');
  }

  /** 停掉深拉倒计时定时器（不改变阶段文案，复位统一走 resetPullGesture） */
  private stopPullCountdown(): void {
    if (this.pullCountdownTimer >= 0) {
      clearInterval(this.pullCountdownTimer);
      this.pullCountdownTimer = -1;
    }
  }

  /**
   * 复位全部下拉手势追踪（松手/取消/页面隐藏/消失时调用）。
   * 注意：松手时先把武装态转存到 pullSyncArmed 再调本方法，
   * onRefresh 消费 pullSyncArmed 后在 finally 里清掉，这里不清它，
   * 否则松手与 onRefreshing 的先后顺序会把武装态吞掉。
   */
  private resetPullGesture(): void {
    this.stopPullCountdown();
    this.pullStartTime = 0;
    this.pullStartY = 0;
    this.pullMaxDelta = 0;
    this.pullLastMoveTime = 0;
    this.pullHoldStart = 0;
    this.pullEligible = false;
    this.pullCancelled = false;
    this.pullTouchId = -1;
    this.isPulling = false;
    this.pullPhase = 0;
    this.pullCountdownSec = 2;
    this.pullDepthRatio = 0;
  }

  /**
   * 深拉倒计时：深度首次达到阈值时启动，100ms 一跳更新提示秒数（2 → 1 → 0）。
   * 手指静止时没有 Move 事件，必须靠定时器推进；归零进入武装态（松手刷新），
   * 定时器自停。深度推回迟滞带以下时由 onTouch 调 cancelPullCountdown 取消。
   */
  private startPullCountdown(): void {
    if (this.pullCountdownTimer >= 0 || this.pullHoldStart <= 0) {
      return;
    }
    this.pullPhase = 2;
    this.pullCountdownSec = 2;
    this.pullCountdownTimer = setInterval(() => {
      // 手势资格中途失效（切 Tab/页面隐藏/弹窗打开）：整手势作废，不再武装
      if (!this.pullEligible || this.currentTabIndex !== 0 || !this.pageVisible ||
        this.pickerDialogOpen || this.addDialogOpening) {
        this.pullSyncArmed = false;
        this.resetPullGesture();
        return;
      }
      if (this.pullHoldStart <= 0) {
        this.stopPullCountdown();
        return;
      }
      const remaining: number = PULL_DEEP_HOLD_MS - (Date.now() - this.pullHoldStart);
      if (remaining <= 0) {
        this.pullCountdownSec = 0;
        this.pullPhase = 3;
        this.stopPullCountdown();
        return;
      }
      const sec: number = Math.ceil(remaining / 1000);
      if (sec !== this.pullCountdownSec) {
        this.pullCountdownSec = sec;
      }
    }, 100);
  }

  /**
   * 深度不足取消倒计时：回到浅拉提示，武装态一并解除（手指还在屏幕上）。
   * 同时清掉 pullMaxDelta 并置 pullCancelled：否则退到 65~79px 停住 2 秒
   * 松手时，onRefresh 旧兜底（maxDelta>=100 且停住>=2s）仍会同步，
   * 与「推回即取消」的提示语义矛盾。重新深拉达阈值时在 onTouch 清除取消标记。
   */
  private cancelPullCountdown(): void {
    this.stopPullCountdown();
    this.pullCancelled = true;
    this.pullMaxDelta = 0;
    this.pullSyncArmed = false;
    this.pullHoldStart = 0;
    this.pullCountdownSec = 2;
    if (this.pullPhase >= 2) {
      this.pullPhase = 1;
    }
  }

  /**
   * v20：应用一帧同步进度（下拉/保存/删除/设置页手动同步同一入口）。
   * 新一轮同步（阶段回到连接且上一帧已完成/失败）时显示值从 0 重新爬，
   * 同一轮内只前进不后退；完成 3.2 秒、失败 6.5 秒后自动收起。
   */
  private applySyncProgress(p: SyncProgress): void {
    if (this.syncBannerTimer >= 0) {
      clearTimeout(this.syncBannerTimer);
      this.syncBannerTimer = -1;
    }
    if (p.stage === 1 && (this.syncStage === 0 || this.syncStage >= 5)) {
      this.syncDisplayPercent = 0;
    }
    this.syncStage = p.stage;
    // 进行中只前进不后退；新一轮连接与失败帧按事件值精确落位
    // （失败条停在失败处，不被上一轮的 100% 顶满）
    this.syncPercent = (p.stage === 1 || p.stage === 6) ?
      p.percent : Math.max(this.syncPercent, p.percent);
    this.syncDetail = p.detail;
    this.syncTitle = p.title;
    this.syncPushed = p.pushed;
    this.syncPulled = p.pulled;
    this.animateSyncPercent();
    if (p.stage >= 5) {
      this.armSyncAutoDismiss();
    }
  }

  /** 完成/失败自动收起；收起时记下该帧时间，返回页面不再重复补显 */
  private armSyncAutoDismiss(): void {
    if (this.syncBannerTimer >= 0) {
      clearTimeout(this.syncBannerTimer);
      this.syncBannerTimer = -1;
    }
    const dismissedAt: number = Date.now();
    this.syncBannerTimer = setTimeout(() => {
      this.syncBannerTimer = -1;
      this.syncStage = 0;
      this.syncDetail = '';
      this.syncTitle = '';
      this.syncPushed = 0;
      this.syncPulled = 0;
      this.syncPercent = 0;
      this.syncDisplayPercent = 0;
      this.syncDismissedAt = dismissedAt;
    }, this.syncStage === 5 ? 3200 : 6500);
  }

  /** 进度显示值逐帧缓动到里程碑目标（easeOut，约 500ms），不跳格 */
  private animateSyncPercent(): void {
    if (this.syncPercentTimer >= 0) {
      clearInterval(this.syncPercentTimer);
      this.syncPercentTimer = -1;
    }
    const target: number = this.syncPercent;
    const start: number = this.syncDisplayPercent;
    if (start === target) {
      return;
    }
    const totalSteps: number = 30;
    let step: number = 0;
    this.syncPercentTimer = setInterval(() => {
      step++;
      const progress: number = Math.min(step / totalSteps, 1);
      const eased: number = 1 - Math.pow(1 - progress, 3);
      this.syncDisplayPercent = start + (target - start) * eased;
      if (step >= totalSteps) {
        clearInterval(this.syncPercentTimer);
        this.syncPercentTimer = -1;
        this.syncDisplayPercent = target;
      }
    }, 16);
  }

  /** v20 失败卡点按重试：与下拉深拉同一入口 quickSync，进度事件驱动卡片 */
  private retrySyncFromCard(): void {
    if (SyncService.getInstance().isRunning()) {
      return;
    }
    SyncService.getInstance().quickSync().then(() => {
      this.dataTick++;
      this.loadData();
    }).catch(() => {
      // 失败已由进度事件呈现，这里只防未捕获的 Promise 拒绝
    });
  }

  /** 下拉刷新：轻拉只刷本地数据；深拉倒计时归零后松手则立即同步服务端（同设置页按钮） */
  async onRefresh(): Promise<void> {
    // 重入守卫：上一轮未完成时再次触发直接忽略（刷新指示由上一轮 finally 收起）
    if (this.refreshInFlight) {
      return;
    }
    this.refreshInFlight = true;
    if (this.refreshResetTimer >= 0) {
      clearTimeout(this.refreshResetTimer);
      this.refreshResetTimer = -1;
    }
    this.isRefreshing = true;
    // v17：倒计时归零武装后松手 = 深拉同步；旧判定（大幅下拉且手指停住≥2秒）
    // 保留为兜底，覆盖倒计时定时器被系统节流等极端情况，两条路语义一致。
    const stillMs: number = Date.now() - this.pullLastMoveTime;
    const deepPull: boolean = this.pullSyncArmed ||
      (!this.pullCancelled && this.pullMaxDelta >= PULL_DEEP_DISTANCE &&
        stillMs >= PULL_DEEP_HOLD_MS);
    try {
      if (deepPull) {
        // 深拉武装松手：与设置页「立即同步」同一入口 quickSync()，语义完全一致。
        // v20：进度卡由 SyncService 进度事件驱动（连接→拉取→推送→合并→完成），
        // 这里不再拼状态栏文案；成功计数/失败原因都在事件里。
        const r = await SyncService.getInstance().quickSync();
        if (r.ok) {
          // 递增失效版本驱动统计/分类 Tab（同步完成监听也会刷明细，双保险同 v15）
          this.dataTick++;
        } else if (r.busy && this.syncStage === 0) {
          // 已有同步在跑（保存后同步/轮询）且进度卡没在显示：给一帧提示，
          // 不是失败；完成时监听会刷新界面。4 秒后按完成态自动收起。
          this.applySyncProgress({
            stage: 5, percent: 100, pushed: 0, pulled: 0,
            detail: '已有同步在进行，完成后自动刷新', title: '同步进行中',
            updatedAt: Date.now()
          });
        }
        // 非 busy 的失败已由进度事件呈现为失败卡（含重试入口）
      }
      // 无论轻拉/深拉，都重新加载本地数据刷新列表
      await this.loadData();
    } catch (e) {
      const err = e as Error;
      this.applySyncProgress({
        stage: 6, percent: this.syncPercent, pushed: this.syncPushed,
        pulled: this.syncPulled,
        detail: `${err.message}，本地数据已保存，稍后将自动重试`,
        title: '', updatedAt: Date.now()
      });
      // 失败只由顶部浮动条呈现（含重试），不再叠 toast 重复报同一件事
      // 同步失败不再重复 loadData：列表保留旧数据即可，成功路径已在 try 里刷过本地数据
    } finally {
      // 复位手势追踪（含武装标记），避免下次轻拉误判为深拉
      this.pullSyncArmed = false;
      this.resetPullGesture();
      this.refreshInFlight = false;
      // 复位定时器存 id：下一轮刷新开始时会清掉它，不会提前关掉新一轮的刷新指示
      if (this.refreshResetTimer >= 0) {
        clearTimeout(this.refreshResetTimer);
      }
      this.refreshResetTimer = setTimeout(() => {
        this.refreshResetTimer = -1;
        this.isRefreshing = false;
      }, 400);
    }
  }

  /** "YYYY-MM-DD" → Date（不用 new Date(str) 以避免各版本解析差异） */
  private toDate(ds: string): Date {
    const parts: string[] = ds.split('-');
    if (parts.length === 3) {
      return new Date(parseInt(parts[0]), parseInt(parts[1]) - 1, parseInt(parts[2]));
    }
    return new Date();
  }

  /**
   * 打开日期跳转框（v18）：只列有记账的日子（按月分组倒序，带条数与收支小计），
   * 点某天定位到该分组；底部「回到今天」恢复初始状态。
   * 数据取全量 allRecords（已在内存，不查库）：覆盖全部有记录日期，不限当前月/筛选；
   * 每次打开前重建控制器，保证列表与最新数据一致。
   */
  private openDatePicker(): void {
    // 初始化前（statYear=0）或已有弹窗打开中：忽略，避免双开叠两个弹窗
    if (this.statYear === 0 || this.statMonth === 0 ||
      this.pickerDialogOpen || this.addDialogOpening) {
      return;
    }
    this.pickerDialogOpen = true;
    this.dateDialogController = new CustomDialogController({
      builder: DatePickDialog({
        months: this.buildRecordDays(),
        initialYear: this.statYear,
        initialMonth: this.statMonth,
        selectedDate: this.selectedDate,
        hideAmount: this.hideAmount,
        onPick: (key: string) => {
          this.jumpToDate(this.toDate(key));
        },
        onToday: () => {
          this.resetToToday();
        },
        onClosed: () => {
          this.pickerDialogOpen = false;
        }
      }),
      autoCancel: true,
      cancel: () => {
        this.pickerDialogOpen = false;
      },
      alignment: DialogAlignment.Center,
      customStyle: true,
      cornerRadius: 24
    });
    this.dateDialogController.open();
  }

  /** 全量记录 → 按月分组的有记账日列表（倒序；金额按分整数累加） */
  private buildRecordDays(): RecordDayMonth[] {
    const dayMap: Map<string, RecordDayItem> = new Map();
    for (const r of this.allRecords) {
      const key: string = DateUtil.extractDatePart(r.date);
      let item: RecordDayItem | undefined = dayMap.get(key);
      if (item === undefined) {
        item = new RecordDayItem();
        item.datePart = key;
        dayMap.set(key, item);
      }
      item.count++;
      const cents: number = Math.round(r.amount * 100);
      if (r.type === 'income') {
        item.income += cents;
      } else {
        item.expense += cents;
      }
    }
    const keys: string[] = [];
    dayMap.forEach((_item: RecordDayItem, key: string) => {
      keys.push(key);
    });
    keys.sort((a: string, b: string): number => (a < b ? 1 : (a > b ? -1 : 0)));
    const months: RecordDayMonth[] = [];
    for (const key of keys) {
      const item: RecordDayItem = dayMap.get(key)!;
      item.income = item.income / 100;
      item.expense = item.expense / 100;
      const monthKey: string = key.substring(0, 7);
      let month: RecordDayMonth | undefined =
        months.length > 0 && months[months.length - 1].monthKey === monthKey ?
          months[months.length - 1] : undefined;
      if (month === undefined) {
        month = new RecordDayMonth();
        month.monthKey = monthKey;
        month.monthLabel =
          `${monthKey.substring(0, 4)}年${parseInt(monthKey.substring(5, 7))}月`;
        months.push(month);
      }
      month.days.push(item);
      month.totalCount += item.count;
      month.income += item.income;
      month.expense += item.expense;
    }
    // 月汇总按分抹零，避免浮点累加尾差（与 getMonthStats 同一处理）
    for (const m of months) {
      m.income = Math.round(m.income * 100) / 100;
      m.expense = Math.round(m.expense * 100) / 100;
    }
    return months;
  }

  /**
   * 回到今天（v18）：恢复明细页初始状态，不留日期锚点、不弹提示。
   * 初始状态 = 搜索关闭且关键词清空、全部筛选清空（含下钻标记与小计条）、
   * 日期定位高亮清除、结余框回到当前月并恢复跨月跟随、列表回顶。
   * 隐藏金额/折叠等个人偏好不属于筛选状态，保持不动。
   */
  private resetToToday(): void {
    this.searchMode = false;
    this.clearAllFilters();
    const now = DateUtil.getCurrentYearMonth();
    this.statYear = now.year;
    this.statMonth = now.month;
    this.monthTitle = this.statMonthTitle(now.year, now.month);
    this.noteManualStatMonth(now.year, now.month);
    this.loadMonthStats(now.year, now.month);
    // clearAllFilters 已 applyFilter(true) 回顶并清除 selectedDate；
    // 这里再兜底一次，确保没有任何锚点残留影响分组高亮
    this.selectedDate = '';
  }

  /** 跳转到指定日期的分组；v9：同时把结余框联动到所选日期所在的月份 */
  private jumpToDate(d: Date): void {
    const key: string = DateUtil.formatDate(d);
    // 联动：结余框（statYear/statMonth + 月度统计）切到所选日期所在的月，与 ‹ › 切月一致；
    // 同月内跳转不重复加载，只保留原来的滚动 + 高亮
    const y: number = d.getFullYear();
    const m: number = d.getMonth() + 1;
    if (this.statYear !== y || this.statMonth !== m) {
      this.statYear = y;
      this.statMonth = m;
      this.monthTitle = this.statMonthTitle(y, m);
      this.noteManualStatMonth(y, m);
      this.loadMonthStats(y, m);
    }
    const idx: number = this.groupDateParts.indexOf(key);
    if (idx >= 0) {
      this.selectedDate = key;
      // 滚动放到下一帧更可靠；执行时按日期键重算下标，
      // 80ms 内轮询/改筛选换了分组也不会滚到错误位置；
      // 已切 Tab/隐藏/被更新滚动取代则作废
      const gen: number = ++this.scrollGen;
      setTimeout(() => {
        const freshIdx: number = this.groupDateParts.indexOf(key);
        if (gen === this.scrollGen && freshIdx >= 0 && this.pageVisible &&
          this.currentTabIndex === 0) {
          this.listScroller.scrollToIndex(freshIdx, true, ScrollAlign.START);
        }
      }, 80);
      // v18：定位成功不再弹「已定位到」锚点提示，分组头高亮即反馈
    } else {
      this.selectedDate = '';
      // 区分「那天真没记录」与「有记录但被当前筛选/搜索挡住」，别误报没有记账
      let existsInAll: boolean = false;
      for (const r of this.allRecords) {
        if (DateUtil.extractDatePart(r.date) === key) {
          existsInAll = true;
          break;
        }
      }
      promptAction.showToast({
        message: existsInAll ?
          `${DateUtil.formatDateDisplay(key)} 有记录，但不在当前筛选结果中` :
          `${DateUtil.formatDateDisplay(key)} 没有记账记录`,
        duration: 2000
      });
    }
  }

  /**
   * 打开记账弹窗：每次打开前重建控制器（与日期/多选弹窗一致）。
   * 重建保证表单是全新实例——点弹窗外关闭（autoCancel 绕过放弃确认）后
   * 重开不会残留金额/备注/旧日期草稿；detailVersion 传当前 dataTick，
   * 分类/明细选项按最新数据加载。双击防护靠 addDialogOpening，
   * 在弹窗关闭（保存/取消按钮/autoCancel）与 onPageShow 时复位。
   */
  private openAddRecordDialog(): void {
    if (this.addDialogOpening || this.pickerDialogOpen) {
      return;
    }
    this.addDialogOpening = true;
    this.addDialogController = new CustomDialogController({
      builder: AddRecordDialog({
        detailVersion: this.dataTick,
        onSaved: () => {
          this.onRecordSaved();
        },
        onClosed: () => {
          this.addDialogOpening = false;
        }
      }),
      autoCancel: true,
      cancel: () => {
        // 点弹窗外/下滑关闭：草稿随控制器重建丢弃，这里只复位双击防护
        this.addDialogOpening = false;
      },
      alignment: DialogAlignment.Bottom,
      customStyle: true,
      cornerRadius: 24
    });
    this.addDialogController.open();
  }


  /**
   * v22 下拉提示胶囊卡：浅拉=渐变圆点+引导文案+深度进度轨；
   * 深拉倒计时=大号秒数徽标+「保持下拉」+倒计时进度轨；
   * 武装=橙绿强调「松手同步」满格轨。与 SyncProgressCard 同族：
   * 实底 card_background、细边框、圆角 20、强阴影、紫蓝渐变。
   */
  @Builder
  buildPullHint() {
    Column() {
      Row() {
        Stack({ alignContent: Alignment.Center }) {
          Row()
            .width(34)
            .height(fh(34, this.fontScale))
            .borderRadius(17)
            .backgroundColor(this.pullPhase === 3 ?
              $r('app.color.category_bg_income') : accent2SoftOf(this.themeAccent));
          if (this.pullPhase >= 2) {
            Text(`${this.pullCountdownSec}`)
              .fontSize(fs(16, this.fontScale))
              .fontWeight(FontWeight.Bold)
              .fontColor(this.pullPhase === 3 ?
                $r('app.color.income_green') : accent2Of(this.themeAccent));
          } else {
            Row()
              .width(22)
              .height(22)
              .borderRadius(11)
              .linearGradient({
                direction: GradientDirection.RightBottom,
                colors: [[accent2Of(this.themeAccent), 0],
                  [accent2Of(this.themeAccent), 1]]
              });
            Row().width(2).height(8).borderRadius(1)
              .backgroundColor($r('app.color.text_on_dark'))
              .offset({ y: -2 });
            Row().width(7).height(2).borderRadius(1)
              .backgroundColor($r('app.color.text_on_dark'))
              .rotate({ angle: 45 }).offset({ x: -2.4, y: 2 });
            Row().width(7).height(2).borderRadius(1)
              .backgroundColor($r('app.color.text_on_dark'))
              .rotate({ angle: -45 }).offset({ x: 2.4, y: 2 });
          }
        }
        .width(38)
        .height(fh(38, this.fontScale))

        Column() {
          Text(this.pullPhase === 3 ? '松手同步服务端' :
            (this.pullPhase === 2 ? '保持下拉，正在武装同步' : '下拉同步服务端'))
            .fontSize(fs(15, this.fontScale))
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1);
          Text(this.pullPhase === 3 ? '松开手指立即与服务端同步' :
            (this.pullPhase === 2 ? `${this.pullCountdownSec} 秒后松手即可同步，推回可取消` :
              '继续下拉并保持 2 秒，松手同步'))
            .fontSize(fs(12, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .margin({ top: 2 });
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 10 })

        if (this.pullPhase === 3) {
          Text('松手')
            .fontSize(fs(12, this.fontScale))
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.income_green'))
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .backgroundColor($r('app.color.category_bg_income'))
            .borderRadius(10);
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Stack({ alignContent: Alignment.Start }) {
        Row()
          .width('100%')
          .height(6)
          .borderRadius(3)
          .backgroundColor($r('app.color.progress_track'));
        Row()
          .width(`${Math.round((this.pullPhase === 3 ? 1 :
            (this.pullPhase === 2 ? (2 - this.pullCountdownSec) / 2 :
              this.pullDepthRatio)) * 100)}%`)
          .height(6)
          .borderRadius(3)
          .linearGradient({
            direction: GradientDirection.RightBottom,
            colors: this.pullPhase === 3 ?
              [[$r('app.color.income_green'), 0], [accent2Of(this.themeAccent), 1]] :
              [[accent2Of(this.themeAccent), 0], [accent2Of(this.themeAccent), 0.65],
                [accentOf(this.themeAccent), 1]]
          })
          .animation({ duration: 240, curve: Curve.EaseOut });
      }
      .width('100%')
      .margin({ top: 12 })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 13, bottom: 11 })
    .backgroundColor($r('app.color.card_background'))
    .border({ width: 1, color: $r('app.color.border_soft') })
    .borderRadius(20)
    .shadow({ radius: 28, color: $r('app.color.shadow_color'), offsetY: 12 })
  }

  build() {
    // 悬浮胶囊导航叠加在 Tabs 之上：隐藏系统平铺 TabBar，用自定义药丸导航切换
    Stack({ alignContent: Alignment.Bottom }) {
      Tabs({ index: this.currentTabIndex, controller: this.tabsController }) {
        // Tab 0: 明细
        TabContent() {
        Stack({ alignContent: Alignment.BottomEnd }) {
          Column() {
            // v8：结余框置顶；日期/搜索/折叠收进它下方紧贴的控制行（旧标题栏已删）
            if (!this.searchMode && !this.isTopCollapsed) {
              this.buildStatsCard();
            }
            this.buildControlRow();

            // v22 下拉提示改顶部浮动胶囊卡（见 Tab0 Stack 末尾 buildPullHint），
            // 不再占列表布局、出现/消失不引起内容跳动。

            // 搜索栏（开启搜索时出现）+ 小计条/匹配条数（仅搜索态）
            if (this.searchMode) {
              this.buildSearchBar();
              // v7：筛选/搜索激活时显示小计条（条数 + 支出 + 收入），否则沿用原来的匹配条数
              if (this.isFilterActive()) {
                this.buildFilterSubtotal();
              } else {
                Row() {
                  Text(`共 ${this.resultCount} 条匹配`)
                    .fontSize(fs(12, this.fontScale))
                    .fontColor($r('app.color.text_secondary'));
                }
                .width('100%')
                .padding({ left: 16, right: 16, bottom: 8 });
              }
            }

            // 记录列表
            Refresh({ refreshing: $$this.isRefreshing }) {
              List({ scroller: this.listScroller }) {
                if (this.isEmpty) {
                  ListItem() {
                    this.buildEmptyState();
                  }
                }
                // 分组 key = 日期 + 组内内容签名（见 groupKey）：内容变了才重建整组，
                // 避免重复下钻/改筛选时同日分组被复用、列表残留上一次的记录（v14）；
                // 分组头高亮由 buildGroupHeader 内部读 @State selectedDate 驱动，不靠 key
                // v5：每条记录一张独立浮卡 —— 分组本身是透明容器（只有日期小标题），
                // 卡片样式在 ListItem 上；组内首尾卡片多留一半间距，卡间 6vp。
                LazyForEach(this.dataSource, (group: RecordGroup, groupIndex: number) => {
                  ListItemGroup({ header: this.buildGroupHeader(group.dateLabel, group.datePart) }) {
                    ForEach(group.records, (record: Record, recordIndex: number) => {
                      ListItem() {
                        this.buildRecordRow(record);
                      }
                      .backgroundColor($r('app.color.card_background'))
                      .borderRadius(RADIUS_CARD)
                      .border({ width: 1, color: $r('app.color.border_soft') })
                      .shadow({ radius: SHADOW_RECORD_RADIUS, color: $r('app.color.shadow_color'), offsetY: SHADOW_CARD_OFFSET_Y })
                      .margin({
                        left: RECORD_CARD_MARGIN_H,
                        right: RECORD_CARD_MARGIN_H,
                        top: recordIndex === 0 ? RECORD_CARD_GAP : RECORD_CARD_GAP / 2,
                        bottom: recordIndex === group.records.length - 1 ? RECORD_CARD_GAP : RECORD_CARD_GAP / 2
                      })
                      // 按压态：轻微缩放 + 微透明（v3 按钮哲学：0.98 是轻推不是猛缩）
                      .scale({
                        x: this.pressedRecordId === record.id ? 0.98 : 1,
                        y: this.pressedRecordId === record.id ? 0.98 : 1
                      })
                      .opacity(this.pressedRecordId === record.id ? 0.92 : 1)
                      .animation({ duration: 120, curve: Curve.EaseOut })
                      .onTouch((event: TouchEvent) => {
                        if (event.type === TouchType.Down) {
                          this.pressedRecordId = record.id;
                          this.pressedStartY = event.touches.length > 0 ?
                            event.touches[0].screenY : 0;
                        } else if (event.type === TouchType.Move) {
                          // 移动超过阈值 = 开始滚动/下拉，取消按压态不留缩放残影
                          if (this.pressedRecordId === record.id &&
                            event.touches.length > 0 &&
                            Math.abs(event.touches[0].screenY - this.pressedStartY) > 10) {
                            this.pressedRecordId = -1;
                          }
                        } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
                          this.pressedRecordId = -1;
                        }
                      })
                      .onClick(() => {
                        // 双击防护：跳转完成前忽略重复点击，避免叠两个详情页；
                        // navigating 在返回本页 onPageShow 时复位，跳转失败立即复位
                        if (this.navigating) {
                          return;
                        }
                        this.navigating = true;
                        this.pressedRecordId = -1;
                        router.pushUrl({
                          url: 'pages/RecordDetailPage',
                          params: { id: record.id }
                        }).catch(() => {
                          this.navigating = false;
                        });
                      })
                    }, (record: Record) => record.id.toString())
                  }
                  // 分组容器透明：不再是白色大卡，卡片之间露出页面底色，区分靠单张卡
                  .backgroundColor(Color.Transparent)
                }, (group: RecordGroup, groupIndex: number) => this.groupKey(group))
              }
              .width('100%')
              .layoutWeight(1)
              // 底部留白，避免最后一条记录被悬浮胶囊导航遮挡
              .padding({ bottom: 70 })
              // v4：卡片之间不再画分隔线（.divider 已删掉），区分靠卡片本身的边框 + 阴影
            }
            .onRefreshing(() => {
              this.onRefresh();
            })
            .onTouch((event: TouchEvent) => {
              if (event.type === TouchType.Down) {
                // 多指：已有手势进行中时第二根手指落下 = 取消本次下拉，
                // 不武装、松手兜底也不得同步（pullCancelled 挡住 onRefresh）
                if (this.pullStartTime > 0) {
                  this.pullSyncArmed = false;
                  this.resetPullGesture();
                  this.pullCancelled = true;
                  return;
                }
                // 新手势先把上一手势的阶段/提示/倒计时清干净，不残留
                this.stopPullCountdown();
                this.pullPhase = 0;
                this.pullCountdownSec = 2;
                this.isPulling = false;
                this.pullCancelled = false;
                this.pullTouchId = event.changedTouches.length > 0 ?
                  event.changedTouches[0].id : -1;
                this.pullStartTime = Date.now();
                this.pullStartY = event.touches[0].screenY;
                this.pullLastMoveTime = Date.now();
                this.pullMaxDelta = 0;
                this.pullHoldStart = 0;
                this.pullSyncArmed = false;
                // 门控：只有落指时列表已在最顶部、且处于正常状态（未刷新/同步中、
                // 无弹窗打开中、明细 Tab），本次手势才允许下拉提示/倒计时/武装。
                // 列表中间滑动时手指下移只是回滚内容，不得亮提示（Jackie 2026-12-13 反馈）。
                // 空列表 offset 为 0，同样允许下拉同步。
                this.pullEligible = this.listScroller.currentOffset().yOffset <= 1 &&
                  !this.isRefreshing && !this.refreshInFlight &&
                  !this.addDialogOpening && !this.pickerDialogOpen && !this.navigating &&
                  this.currentTabIndex === 0;
              } else if (event.type === TouchType.Move && this.pullStartTime > 0 && this.pullEligible) {
                // 只认发起手势的那根手指，其余手指的移动一律忽略
                let touchY: number = 0;
                let found: boolean = false;
                for (const t of event.touches) {
                  if (t.id === this.pullTouchId) {
                    touchY = t.screenY;
                    found = true;
                    break;
                  }
                }
                if (!found) {
                  return;
                }
                // 手势中途列表离开顶部（如快速甩动后内容回弹滚动）：立即取消资格与提示，
                // 本次手势剩余部分不再追踪，避免滚动中误亮倒计时。
                if (this.listScroller.currentOffset().yOffset > 2) {
                  this.pullEligible = false;
                  this.pullMaxDelta = 0;
                  this.cancelPullCountdown();
                  this.isPulling = false;
                  this.pullPhase = 0;
                  return;
                }
                this.pullLastMoveTime = Date.now();
                const delta: number = touchY - this.pullStartY;
                this.pullDepthRatio =
                  Math.max(0, Math.min(1, delta / PULL_DEEP_DISTANCE));
                if (delta > this.pullMaxDelta) {
                  this.pullMaxDelta = delta;
                }
                // 下拉超过 30px 才亮提示，避免轻微触碰就闪文案（只在 false→true 时赋值，少刷 @State）
                if (delta > 30 && !this.isPulling) {
                  this.isPulling = true;
                  this.pressedRecordId = -1;
                  if (this.pullPhase === 0) {
                    this.pullPhase = 1;
                  }
                }
                // v17 深拉倒计时：深度达阈值开始计时（微小移动不重置，只看深度）；
                // 推回迟滞带以下取消倒计时/解除武装；归零前松手只走本地刷新，不同步。
                // 取消后重新深拉达阈值 = 新一轮倒计时，清掉取消标记重新计时。
                if (delta >= PULL_DEEP_DISTANCE) {
                  if (this.pullHoldStart <= 0) {
                    this.pullCancelled = false;
                    this.pullHoldStart = Date.now();
                    this.startPullCountdown();
                  }
                } else if (delta < PULL_RELEASE_DISTANCE && this.pullHoldStart > 0) {
                  this.cancelPullCountdown();
                }
              } else if (event.type === TouchType.Cancel) {
                // 非发起手指的取消不影响本次手势
                if (this.pullTouchId >= 0 && event.changedTouches.length > 0 &&
                  event.changedTouches[0].id !== this.pullTouchId) {
                  return;
                }
                // 手势被取消（不会触发刷新）：直接复位全部手势追踪量，武装态不保留
                this.pullSyncArmed = false;
                this.resetPullGesture();
              } else if (event.type === TouchType.Up) {
                // 非发起手指抬起不结束本次手势
                if (this.pullTouchId >= 0 && event.changedTouches.length > 0 &&
                  event.changedTouches[0].id !== this.pullTouchId) {
                  return;
                }
                // 松手：武装态（倒计时归零）转存 pullSyncArmed 供随后 onRefresh 消费；
                // pullMaxDelta / pullLastMoveTime / pullCancelled 留给 onRefresh 兜底判定，
                // 其 finally 会统一复位。这里只停倒计时、收提示，不清追踪量。
                if (this.pullEligible && this.pullPhase === 3 && !this.pullCancelled) {
                  this.pullSyncArmed = true;
                }
                this.stopPullCountdown();
                this.pullStartTime = 0;
                this.pullTouchId = -1;
                this.pullEligible = false;
                this.isPulling = false;
                this.pullPhase = 0;
              }
            })
            .refreshOffset(64)
            .layoutWeight(1)
          }
          .width('100%')
          .height('100%')

          // v22 下拉倒计时浮动胶囊：与同步进度卡同族（实底/圆角/阴影/渐变），
          // 浮在顶部不占布局；同步卡出现时让位（同一位置不叠卡）。
          if (this.isPulling && this.pullEligible && !this.isRefreshing &&
            this.pullPhase > 0 && this.syncStage === 0) {
            Column() {
              this.buildPullHint()
            }
            .width('100%')
            .padding({ left: 30, right: 30 })
            .position({ x: 0, y: 10 })
          }
        }
        .width('100%')
        .height('100%')
        .backgroundColor($r('app.color.page_background'))
      }
      .tabBar('📋 明细')

      // Tab 1: 统计（点击分类项下钻到明细）
      TabContent() {
        StatsContent({
          activeTab: this.currentTabIndex,
          refreshTick: this.dataTick,
          hideAmount: this.hideAmount,
          onDrillDown: (period: string, category: string, type: string, detail: string): void => {
            this.handleDrillDown(period, category, type, detail);
          }
        })
      }
      .tabBar('📊 统计')

      // Tab 2: 分类维护（项目 / 明细的增删改，在统计之后、设置之前）
      TabContent() {
        CategoryAdminContent({
          activeTab: this.currentTabIndex,
          refreshTick: this.dataTick,
          onDataChanged: (): void => {
            this.onCategoryDataChanged();
          }
        })
      }
      .tabBar('🏷️ 分类')

      // Tab 3: 设置
      TabContent() {
        SettingsContent({ refreshTick: this.settingsRefreshTick })
      }
      .tabBar('⚙️ 设置')
    }
      .barWidth(0)
      .barHeight(0)
      .vertical(false)
      .width('100%')
      .height('100%')
      // 手指左右滑动页签时同步当前索引，保证悬浮导航高亮跟随
      .onChange((index: number) => {
        // 切 Tab 先作废明细页的瞬时手势/定时器：下拉倒计时、按压态、搜索防抖、
        // 延时滚动都不跨 Tab 残留（搜索词本身保留，切回明细时 applyFilter 生效）
        this.resetPullGesture();
        this.pullSyncArmed = false;
        this.pressedRecordId = -1;
        if (this.searchTimer >= 0) {
          clearTimeout(this.searchTimer);
          this.searchTimer = -1;
        }
        this.scrollGen++;
        // 滑动切 Tab 时清掉旧涟漪；点按切 Tab 时涟漪目标就是新 Tab，保留动画
        if (this.navRippleIdx !== index) {
          this.navRippleIdx = -1;
          this.navRippleScale = 1;
          this.navRippleOpacity = 0;
        }
        this.currentTabIndex = index;
        if (index === 0) {
          // 跨月跟随：常驻跨月后切回明细，结余框前进到新当前月
          const rolled: boolean = this.checkMonthRollover();
          if (this.listDirty) {
            // 分类 CRUD 等已让明细过期：补全量重读（保留筛选/月份状态）
            this.loadData();
          } else {
            if (rolled) {
              this.loadMonthStats(this.statYear, this.statMonth);
            }
            // 重建筛选选项同步分类页刚改过的排序；rebuildDetailOptions 可能剔除
            // 已选明细，必须同步摘要与列表，否则三处口径不一致（保持滚动位置）
            this.rebuildProjectOptions();
            this.rebuildDetailOptions();
            this.updateFilterSummaries();
            this.applyFilter();
            // 数字滚动仅在显示值与目标不一致时补播（animateCardNumbers 内部判断）
            if (this.animBalance !== this.monthlyBalance ||
              this.animIncome !== this.monthlyIncome || this.animExpense !== this.monthlyExpense) {
              this.animateCardNumbers();
            }
          }
        }
        // 统计/分类 Tab 的刷新由 refreshTick(dataTick) + activeTab 的 @Watch 处理
        // 切到设置页时刷新标签（同步状态等），避免内嵌组件读到初始化前的空值
        if (index === 3) {
          this.settingsRefreshTick++;
        }
      })

      // v20 同步进度卡：浮动在顶部（不占列表布局、不引起跳动），
      // 下拉深拉与本地增/删/改后自动同步共用；任意 Tab 都可见。
      if (this.syncStage > 0) {
        Column() {
          SyncProgressCard({
            stage: this.syncStage,
            percent: this.syncDisplayPercent,
            detail: this.syncDetail,
            title: this.syncTitle,
            pushed: this.syncPushed,
            pulled: this.syncPulled,
            onRetry: (): void => {
              this.retrySyncFromCard();
            }
          })
        }
        .width('100%')
        .padding({ left: 30, right: 30 })
        .position({ x: 0, y: 10 })
      }

      // 悬浮胶囊主导航（叠加在 Tabs 之上，参考药丸形毛玻璃风格）
      this.buildFloatingNav()
    }
  }

  /**
   * 悬浮胶囊主导航：药丸形圆角、深色底、浮起阴影。
   * 四项「明细 / 统计 / 分类 / 设置」使用 Path 矢量线性图标 + 文字，选中项高亮。
   * 图标改为简约二维线条后，导航条高度从 60 压缩到 48。
   * 点击直接切 TabsController，保持下钻等既有逻辑不变。
   */
  @Builder
  buildFloatingNav() {
    Row() {
      // 明细页：5 项均分（明细 / 统计 / 加号 / 分类 / 设置），加号在正中间
      if (this.currentTabIndex === 0) {
        this.navItemBuilder(0)
        this.navItemBuilder(1)
        this.navPlusItem()
        this.navItemBuilder(2)
        this.navItemBuilder(3)
      } else {
        // 其他页：加号消失，4 项均分
        this.navItemBuilder(0)
        this.navItemBuilder(1)
        this.navItemBuilder(2)
        this.navItemBuilder(3)
      }
    }
    .width('92%')
    .height(fh(56, this.fontScale))
    .margin({ bottom: 14 })
    .borderRadius(28)
    .backgroundColor('#F217171F')
    .border({ width: 1, color: '#33FFFFFF' })
    .shadow({ radius: 20, color: '#4D17171F', offsetY: 8 })
  }

  /** 单个导航项：图标 + 沉浸光晕 + 文字，含点击切页 */
  @Builder
  navItemBuilder(idx: number) {
    Column() {
      Stack() {
        Row()
          .width(38)
          .height(28)
          .borderRadius(14)
          .backgroundColor(idx === this.currentTabIndex ? accentAlphaOf(this.themeAccent, '33') : Color.Transparent)
          .animation({ duration: 260, curve: Curve.EaseOut })
        if (this.navRippleIdx === idx) {
          Row()
            .width(26)
            .height(26)
            .borderRadius(13)
            .backgroundColor(accentAlphaOf(this.themeAccent, '59'))
            .scale({ x: this.navRippleScale, y: this.navRippleScale })
            .opacity(this.navRippleOpacity)
        }
        this.navIconView(idx)
      }
      .width(40)
      .height(28)
      .alignContent(Alignment.Center)
      Text(this.navLabel(idx))
        .fontSize(fs(11, this.fontScale))
        .fontWeight(idx === this.currentTabIndex ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(idx === this.currentTabIndex ?
          accentOf(this.themeAccent) : $r('app.color.text_light'))
        .margin({ top: 2 });
    }
    .layoutWeight(1)
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .onClick(() => {
      this.onNavItemClick(idx);
    })
  }

  /** 明细页专属：居中的记账加号，与其余四项等宽均分 */
  @Builder
  navPlusItem() {
    Column() {
      Button() {
        Text('+')
          .fontSize(fs(26, this.fontScale))
          .fontColor(Color.White)
      }
      .type(ButtonType.Circle)
      .width(46)
      .height(fh(46, this.fontScale))
      .backgroundColor(accentOf(this.themeAccent))
      .attributeModifier(new GlassPrimary())
      .onClick(() => {
        this.openAddRecordDialog();
      })
    }
    .layoutWeight(1)
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }

  /**
   * 点击导航项：切换页签 + 触发沉浸光感涟漪。
   * 先设涟漪起点（小、不透明），用 animateTo 驱动到放大并淡出，形成柔和扩散反馈。
   */
  private onNavItemClick(idx: number): void {
    // 跳转详情中 / 点的就是当前 Tab：忽略，不重复 changeIndex、不重播涟漪
    if (this.navigating || idx === this.currentTabIndex) {
      return;
    }
    this.currentTabIndex = idx;
    this.tabsController.changeIndex(idx);
    this.navRippleIdx = idx;
    this.navRippleScale = 0.6;
    this.navRippleOpacity = 1;
    this.getUIContext().animateTo({ duration: 420, curve: Curve.EaseOut }, () => {
      this.navRippleScale = 2.2;
      this.navRippleOpacity = 0;
    });
  }

  /** 导航图标颜色：选中橙色，未选中浅灰。直接读 @State 保证切页签时实时刷新。 */
  private navColor(idx: number): ResourceColor {
    return idx === this.currentTabIndex ?
      accentOf(this.themeAccent) : $r('app.color.text_light');
  }

  /**
   * 简约二维线性图标 —— 用 Row/圆角方块等基本形状按 vp 直接绘制，
   * 尺寸所见即所得，避免 Path 坐标不随组件尺寸缩放导致图标偏小。
   * 选中态在 Builder 内直接读取 currentTabIndex，@Builder 按值传参无法触发刷新，
   * 因此不再把 active 作为参数传入。
   */
  @Builder
  navIconView(idx: number) {
    Column() {
      if (idx === 0) {
        // 明细：三条横线（再缩小 25%，约 16vp）
        Column() {
          Row().width(15).height(1.5).backgroundColor(this.navColor(idx)).borderRadius(1);
          Row().width(15).height(1.5).backgroundColor(this.navColor(idx)).borderRadius(1).margin({ top: 4 });
          Row().width(15).height(1.5).backgroundColor(this.navColor(idx)).borderRadius(1).margin({ top: 4 });
        }
        .height(16)
        .justifyContent(FlexAlign.Center)
      } else if (idx === 1) {
        // 统计：三根柱状
        Row() {
          Column().width(3).height(8).backgroundColor(this.navColor(idx)).borderRadius(1.5);
          Column().width(3).height(15).backgroundColor(this.navColor(idx)).borderRadius(1.5).margin({ left: 4 });
          Column().width(3).height(11).backgroundColor(this.navColor(idx)).borderRadius(1.5).margin({ left: 4 });
        }
        .height(16)
        .alignItems(VerticalAlign.Bottom)
      } else if (idx === 2) {
        // 分类：四宫格
        Column() {
          Row() {
            Row().width(7).height(7).backgroundColor(this.navColor(idx)).borderRadius(1.5);
            Row().width(7).height(7).backgroundColor(this.navColor(idx)).borderRadius(1.5).margin({ left: 2 });
          }
          Row() {
            Row().width(7).height(7).backgroundColor(this.navColor(idx)).borderRadius(1.5);
            Row().width(7).height(7).backgroundColor(this.navColor(idx)).borderRadius(1.5).margin({ left: 2 });
          }
          .margin({ top: 2 })
        }
        .width(16)
        .height(16)
      } else {
        // 设置：三条带滑块的横线
        Column() {
          Stack({ alignContent: Alignment.Center }) {
            Row().width(15).height(1.5).backgroundColor(this.navColor(idx)).borderRadius(1);
            Row().width(5).height(5).backgroundColor(this.navColor(idx)).borderRadius(2.5).offset({ x: 3 });
          }
          .height(5)
          Stack({ alignContent: Alignment.Center }) {
            Row().width(15).height(1.5).backgroundColor(this.navColor(idx)).borderRadius(1);
            Row().width(5).height(5).backgroundColor(this.navColor(idx)).borderRadius(2.5).offset({ x: 8 });
          }
          .height(5).margin({ top: 1.5 })
          Stack({ alignContent: Alignment.Center }) {
            Row().width(15).height(1.5).backgroundColor(this.navColor(idx)).borderRadius(1);
            Row().width(5).height(5).backgroundColor(this.navColor(idx)).borderRadius(2.5).offset({ x: 5 });
          }
          .height(5).margin({ top: 1.5 })
        }
        .height(16)
        .justifyContent(FlexAlign.Center)
      }
    }
    .width(16)
    .height(16)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  private navLabel(idx: number): string {
    if (idx === 0) {
      return '明细';
    }
    if (idx === 1) {
      return '统计';
    }
    if (idx === 2) {
      return '分类';
    }
    return '设置';
  }

  /** 明细页左上角日历图标：简约二维线性（外框 + 顶部横线 + 两个挂钩） */
  @Builder
  calendarIconView() {
    Stack({ alignContent: Alignment.Bottom }) {
      Row() {
        Row().width(1.4).height(4).backgroundColor($r('app.color.text_primary')).borderRadius(1);
        Row().width(1.4).height(4).backgroundColor($r('app.color.text_primary')).borderRadius(1);
      }
      .width(10)
      .height(4)
      .justifyContent(FlexAlign.SpaceBetween)
      .margin({ bottom: 10 });
      Column() {
        Row()
          .width(11)
          .height(1.2)
          .backgroundColor($r('app.color.text_primary'));
      }
      .width(14)
      .height(12)
      .border({ width: 1.4, color: $r('app.color.text_primary') })
      .borderRadius(2)
      .justifyContent(FlexAlign.Center);
    }
    .width(14)
    .height(16)
  }

  /** 顶部标题栏：左侧日期可点开选择器，右侧搜索 / 设置 */
  /**
   * v8：紧贴结余框下方的控制行 —— 上月 ‹ / 月份（点开日期选择器）/ 下月 › +
   * 隐藏金额 + 搜索 + 折叠，全部收进 36vp 一行。
   * 旧标题栏（72vp：上边距 20 + 40 高 + 下边距 12）已删：日期、搜索、折叠
   * 从页面最上方挪到这里；结余框内部的月份行同时抽出，卡片随之收矮。
   * 月份左右箭头、眼睛、搜索、折叠的点击逻辑与原来完全一致，只是换了位置。
   */
  @Builder
  buildControlRow() {
    Row() {
      // v9：月份紧凑组 —— ‹ + 月份 + › 贴在一起，组内 Blank 吃掉剩余空间。
      // 之前月份 Row 带 layoutWeight(1)，把 › 顶到行尾，右边留出一大段空隙。
      Row() {
        // 上个月（原来在结余框内部左上角）
        Button() {
          this.monthChevronIcon(true)
        }
        .type(ButtonType.Circle)
        .width(40).height(fh(40, this.fontScale))
        .backgroundColor(Color.Transparent) // v16: 图标按钮去圆底
        .margin({ left: 2, right: 2 })
        .opacity(this.searchMode ? 0.35 : 1)
        .attributeModifier(new GlassIcon())
        .onClick(() => { this.changeStatMonth(-1); });

        // 月份（点开日期选择器定位某天；原来在旧标题栏左侧）
        // 窄屏时 flexShrink(1) 让月份文字先缩（省略号），‹ › 与右端按钮不被挤掉
        Row() {
          Text(this.monthTitle)
            .fontSize(fs(16, this.fontScale))
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
          Stack() {
            this.calendarIconView()
          }
          .width(14)
          .height(16)
          .margin({ left: 6 });
        }
        .height(fh(36, this.fontScale))
        .alignItems(VerticalAlign.Center)
        .flexShrink(1)
        .margin({ left: 2, right: 2 })
        .onClick(() => {
          this.openDatePicker();
        });

        // 下个月（原来在结余框内部）：紧贴月份文字，与 ‹ 的间距同为 2vp
        Button() {
          this.monthChevronIcon(false)
        }
        .type(ButtonType.Circle)
        .width(40).height(fh(40, this.fontScale))
        .backgroundColor(Color.Transparent) // v16: 图标按钮去圆底
        .margin({ left: 2, right: 2 })
        .opacity(this.searchMode ? 0.35 : 1)
        .attributeModifier(new GlassIcon())
        .onClick(() => { this.changeStatMonth(1); });

        // 组内留白：吃掉控制行剩余宽度，把眼睛 / 搜索 / 折叠顶到右端
        Blank()
          .layoutWeight(1);
      }
      .layoutWeight(1)
      .height(fh(40, this.fontScale))
      .alignItems(VerticalAlign.Center)
      .justifyContent(FlexAlign.Start);

      // 隐藏金额（原来在结余框内部右上角）
      Button() {
        this.eyeIconView()
      }
      .type(ButtonType.Circle)
      .width(40).height(fh(40, this.fontScale))
      // v16: 默认透明只留字形；隐藏金额开启时给淡底 + 橙字标明激活态
      .backgroundColor(this.hideAmount ? $r('app.color.surface_secondary') : Color.Transparent)
      .margin({ left: 2, right: 2 })
      .attributeModifier(new GlassIcon())
      .onClick(() => { this.toggleHideAmount(); });

      // 搜索开关（原来在旧标题栏右侧；打开后结余框隐藏，搜索栏 + 小计条出现；关闭时清空筛选）
      Button() {
        this.searchIconView()
      }
      .type(ButtonType.Circle)
      .width(40).height(fh(40, this.fontScale))
      // v16: 默认透明只留字形；搜索打开时给淡底标明激活态
      .backgroundColor(this.searchMode ? $r('app.color.surface_secondary') : Color.Transparent)
      .margin({ left: 2, right: 2 })
      .attributeModifier(new GlassIcon())
      .onClick(() => {
        this.searchMode = !this.searchMode;
        if (!this.searchMode) {
          this.clearAllFilters();
        }
      });

      // 折叠结余框（原来在旧标题栏右上角的上下箭头 ^/v；收起后整页只剩本行）
      Button() {
        this.collapseIconView()
      }
      .type(ButtonType.Circle)
      .width(40).height(fh(40, this.fontScale))
      .backgroundColor(Color.Transparent) // v16: 图标按钮去圆底
      .margin({ left: 2, right: 2 })
      .attributeModifier(new GlassIcon())
      .onClick(() => {
        this.toggleTopCollapsed();
      });
    }
    .width('100%')
    .height(fh(40, this.fontScale))
    .padding({ left: 12, right: 12 })
  }

  /**
   * 月份左右切换箭头（矢量 chevron，与折叠/导航图标的线条风格统一）。
   * left=true 画 ‹，false 画 ›；两条旋转短线在端点交会。
   */
  @Builder
  monthChevronIcon(left: boolean) {
    Stack({ alignContent: Alignment.Center }) {
      Row().width(9).height(1.8).backgroundColor($r('app.color.text_primary'))
        .borderRadius(1)
        .rotate({ angle: left ? -45 : 45 })
        .offset({ y: -2.4 });
      Row().width(9).height(1.8).backgroundColor($r('app.color.text_primary'))
        .borderRadius(1)
        .rotate({ angle: left ? 45 : -45 })
        .offset({ y: 2.4 });
    }
    .width(18)
    .height(18)
  }

  /**
   * 隐藏金额眼睛图标：眼眶椭圆 + 瞳孔；隐藏态加一条斜线（eye-off）。
   * 直接读取 @State hideAmount，切换后即时刷新；替代原先字体符号
   * '◉/◌'（小圆点在真机上像加载圈，与旁边矢量图标不搭）。
   */
  @Builder
  eyeIconView() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(17)
        .height(11)
        .borderRadius(6)
        .border({
          width: 1.5,
          color: this.hideAmount ? accentOf(this.themeAccent) : $r('app.color.text_primary')
        });
      if (this.hideAmount) {
        Row()
          .width(4)
          .height(4)
          .borderRadius(2)
          .backgroundColor(accentOf(this.themeAccent));
        // 斜线压在眼眶与瞳孔之上，表示金额已遮蔽
        Row()
          .width(21)
          .height(1.6)
          .borderRadius(1)
          .backgroundColor(accentOf(this.themeAccent))
          .rotate({ angle: 45 });
      } else {
        Row()
          .width(4.5)
          .height(4.5)
          .borderRadius(2.25)
          .backgroundColor($r('app.color.text_primary'));
      }
    }
    .width(22)
    .height(22)
  }

  /**
   * 折叠按钮箭头：展开态 ^（点击可收起），收起态 v（点击可展开）。
   * 两条旋转横线的左右位置互换即可翻转 chevron 朝向；内部直接读取 @State 保证点击后刷新。
   */
  @Builder
  collapseIconView() {
    Stack({ alignContent: Alignment.Center }) {
      // 收起态 v：左上右下线在左、左下右上线在右；展开态 ^ 反之
      Row().width(9).height(1.8).backgroundColor($r('app.color.text_primary'))
        .borderRadius(1).rotate({ angle: 45 })
        .offset({ x: this.isTopCollapsed ? -2 : 2, y: 0 });
      Row().width(9).height(1.8).backgroundColor($r('app.color.text_primary'))
        .borderRadius(1).rotate({ angle: -45 })
        .offset({ x: this.isTopCollapsed ? 2 : -2, y: 0 });
    }
    .width(18)
    .height(18)
  }

  /**
   * 搜索按钮：放大镜 / 关闭，用基本形状绘制，与导航图标同尺寸。
   * 直接读 @State searchMode（不传布尔参数）：@Builder 按值传参可能不触发刷新，
   * 与 navIconView / collapseIconView 的既有写法一致。
   */
  @Builder
  searchIconView() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.searchMode) {
        // 关闭：两条交叉线（再缩小 25%）
        Row().width(14).height(1.5).backgroundColor($r('app.color.text_primary'))
          .borderRadius(1).rotate({ angle: 45 });
        Row().width(14).height(1.5).backgroundColor($r('app.color.text_primary'))
          .borderRadius(1).rotate({ angle: -45 });
      } else {
        // 放大镜：圆环 + 斜柄
        Row() {
          Row()
            .width(10)
            .height(10)
            .borderRadius(5)
            .border({ width: 1.5, color: $r('app.color.text_primary') });
        }
        .width(14)
        .height(14)
        .justifyContent(FlexAlign.Start)
        .alignItems(VerticalAlign.Top)
        Row()
          .width(6)
          .height(1.5)
          .backgroundColor($r('app.color.text_primary'))
          .borderRadius(1)
          .rotate({ angle: 45 })
          .offset({ x: 4, y: 4 });
      }
    }
    .width(16)
    .height(16)
  }

  /**
   * v7：筛选/搜索小计条 —— 仅在筛选或搜索激活时出现，显示已过滤记录的
   * 条数 + 支出小计 + 收入小计（与列表同一批已过滤数据，不重新查库）。
   * 隐藏金额开启时金额显示 ¥ ****，条数照常显示；与防抖后的搜索结果同步更新。
   */
  @Builder
  buildFilterSubtotal() {
    Row() {
      Text(`共 ${this.filterSubtotal.count} 条`)
        .fontSize(fs(12, this.fontScale))
        .fontColor($r('app.color.text_secondary'));
      Blank();
      Text('支出 ')
        .fontSize(fs(12, this.fontScale))
        .fontColor($r('app.color.text_secondary'));
      Text(this.hideAmount ? '¥ ****' : '¥' + this.formatAmount(this.filterSubtotal.expense))
        .fontSize(fs(12, this.fontScale))
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.expense_red'));
      Text('  收入 ')
        .fontSize(fs(12, this.fontScale))
        .fontColor($r('app.color.text_secondary'));
      Text(this.hideAmount ? '¥ ****' : '¥' + this.formatAmount(this.filterSubtotal.income))
        .fontSize(fs(12, this.fontScale))
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.income_green'));
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 8 });
  }

  /** 组合筛选面板：日期范围 + 明细 + 收支类型 + 关键词，可任意叠加 */
  @Builder
  buildSearchBar() {
    Column() {
      // 统计下钻条件提示（可单独清除，也可点「重置」全部清空）
      if (this.filterCategory.length > 0) {
        Row() {
          Text(`🔍 统计下钻：${this.drillDownLabel()}`)
            .fontSize(fs(13, this.fontScale))
            .fontColor(accentOf(this.themeAccent))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          Text('清除 ✕')
            .fontSize(fs(13, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 10, right: 10, top: 8, bottom: 8 })
            .borderRadius(12)
            .margin({ left: 8 })
            .onClick(() => { this.clearDrillDown(); });
        }
        .width('100%')
        .padding({ bottom: 8 });
      }

      // 关键词搜索
      TextInput({ text: this.searchText, placeholder: '搜索内容：金额 / 项目 / 明细 / 备注' })
        .width('100%')
        .height(fh(44, this.fontScale))
        .fontSize(fs(14, this.fontScale))
        .backgroundColor($r('app.color.surface_secondary'))
        .borderRadius(20)
        .padding({ left: 16, right: 16 })
        .onChange((v: string) => {
          this.searchText = v;
          // 搜索词一变，之前的日期定位高亮就与当前上下文无关，立即清掉
          this.selectedDate = '';
          // 防抖：连续输入时停顿 250ms 后再过滤一次，避免每敲一个字都全量分组
          if (this.searchTimer >= 0) {
            clearTimeout(this.searchTimer);
          }
          this.searchTimer = setTimeout(() => {
            this.searchTimer = -1;
            // 已切走 Tab / 页面隐藏则不执行（切 Tab 时本定时器已被清，
            // 这里再兜一层）；搜索词保留，切回明细时由 onChange 的 applyFilter 生效
            if (this.currentTabIndex === 0 && this.pageVisible) {
              this.applyFilter(true);
            }
          }, 250);
        });

      // 第一行筛选：年 / 月 / 日 独占一行（v23：原与收支/重置挤一行，
      // 每格只剩约 70vp，「全部年/全部月/全部日」被截成「全..」分不清；
      // 独占一行后每格约 105vp，年月日完整展示）
      // 关键：Select 按钮文字由 value() 决定，selected() 只控制展开菜单的高亮。
      // value 与 selected 都用 $$ 双向绑定状态变量，外部（下钻/联动清空）改状态即可反显。
      Row() {
        Select(this.yearLabels.map((label: string): SelectOption => ({ value: label })))
          .selected($$this.yearSelectedIndex)
          .value($$this.yearValue)
          .font({ size: fs(12, this.fontScale) })
          .fontColor($r('app.color.text_primary'))
          .backgroundColor($r('app.color.surface_secondary'))
          .layoutWeight(1)
          .height(fh(40, this.fontScale))
          .onSelect((index: number) => { this.onFilterYearSelected(index); });

        Blank().width(4);

        Select(this.monthLabels.map((label: string): SelectOption => ({ value: label })))
          .selected($$this.monthSelectedIndex)
          .value($$this.monthValue)
          .font({ size: fs(12, this.fontScale) })
          .fontColor($r('app.color.text_primary'))
          .backgroundColor($r('app.color.surface_secondary'))
          .layoutWeight(1)
          .height(fh(40, this.fontScale))
          .onSelect((index: number) => { this.onFilterMonthSelected(index); });

        Blank().width(4);

        Select(this.dayLabels.map((label: string): SelectOption => ({ value: label })))
          .selected($$this.daySelectedIndex)
          .value($$this.dayValue)
          .font({ size: fs(12, this.fontScale) })
          .fontColor($r('app.color.text_primary'))
          .backgroundColor($r('app.color.surface_secondary'))
          .layoutWeight(1)
          .height(fh(40, this.fontScale))
          .onSelect((index: number) => { this.onFilterDaySelected(index); });

      }
      .width('100%')
      .margin({ top: 8 });

      // 第二行：收支类型 + 重置
      Row() {

        Select([{ value: '全部收支' }, { value: '仅支出' }, { value: '仅收入' }])
          .selected($$this.typeSelectedIndex)
          .value($$this.typeValue)
          .font({ size: fs(13, this.fontScale) })
          .fontColor($r('app.color.text_primary'))
          .backgroundColor($r('app.color.surface_secondary'))
          .layoutWeight(1)
          .height(fh(40, this.fontScale))
          .onSelect((index: number) => {
            this.clearDrillDownMarker();
            this.filterType = index === 1 ? 'expense' : (index === 2 ? 'income' : '');
            this.typeValue = index === 1 ? '仅支出' : (index === 2 ? '仅收入' : '全部收支');
            this.applyFilter(true);
          });

        Blank().width(8);

        Text('重置')
          .fontSize(fs(13, this.fontScale))
          .fontWeight(FontWeight.Medium)
          .fontColor(accentOf(this.themeAccent))
          .padding({ left: 12, right: 12, top: 10, bottom: 10 })
          .onClick(() => { this.clearAllFilters(); });
      }
      .width('100%')
      .margin({ top: 8 });

      // 第三行：项目 + 明细 多选筛选框（并排一行，均支持多选，选项目后明细选项联动）
      Row() {
        // 项目多选框
        Row() {
          Text(this.projectSummary)
            .fontSize(fs(13, this.fontScale))
            .fontColor(this.filterProjects.length > 0 ?
              accentOf(this.themeAccent) : $r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          Text('▾')
            .fontSize(fs(12, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 4 });
        }
        .layoutWeight(1)
        .height(fh(40, this.fontScale))
        .padding({ left: 12, right: 10 })
        .backgroundColor($r('app.color.surface_secondary'))
        .borderRadius(12)
        .onClick(() => { this.openProjectPicker(); });

        Blank().width(8);

        // 明细多选框（选项随项目联动）
        Row() {
          Text(this.detailSummary)
            .fontSize(fs(13, this.fontScale))
            .fontColor(this.filterDetails.length > 0 ?
              accentOf(this.themeAccent) : $r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          Text('▾')
            .fontSize(fs(12, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 4 });
        }
        .layoutWeight(1)
        .height(fh(40, this.fontScale))
        .padding({ left: 12, right: 10 })
        .backgroundColor($r('app.color.surface_secondary'))
        .borderRadius(12)
        .onClick(() => { this.openDetailPicker(); });
      }
      .width('100%')
      .margin({ top: 8 });
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 10 });
  }

  /**
   * 明细筛选选项：第 0 项「全部明细」，后面是「项目·明细」复合串。
   * 同名明细挂在不同项目下会各占一项（购物·线上 / 居家·线上），不合并。
   */
  private detailFilterNames: string[] = ['全部明细'];
  private detailFilterOptions: SelectOption[] = [{ value: '全部明细' }];

  /** 刷新明细筛选下拉项（同步后项目 / 明细可能变化） */
  private rebuildDetailFilterOptions(): void {
    const names: string[] = ['全部明细'];
    const opts: SelectOption[] = [{ value: '全部明细' }];
    const store: CategoryStore = CategoryStore.getInstance();
    const projects: string[] = store.getDetailProjects();
    if (projects.length > 0) {
      for (const p of projects) {
        // 项目名对齐到分类清单里的写法（'购物日用' -> '🛒购物日用'），否则筛不到记录
        const display: string = store.canonicalProject(p);
        for (const d of store.getDetailsOf(p)) {
          const key: string = display + DETAIL_SEP + d;
          names.push(key);
          opts.push({ value: key });
        }
      }
    } else {
      // 老服务端没有 detail_map：退回全局明细名（匹配时按明细名跨项目命中）
      for (const d of store.getDetail()) {
        names.push(d);
        opts.push({ value: d });
      }
    }
    this.detailFilterNames = names;
    this.detailFilterOptions = opts;
  }

  private detailFilterIndex(): number {
    const i: number = this.detailFilterNames.indexOf(this.filterDetail.length > 0 ? this.filterDetail : '全部明细');
    return i >= 0 ? i : 0;
  }

  // ==================== 项目 / 明细 多选筛选 ====================

  /** 重建项目可选项：服务端下发分类 + 记录中出现过的项目，去重排序 */
  private rebuildProjectOptions(): void {
    const set: Set<string> = new Set<string>();
    for (const c of CategoryStore.getInstance().getExpense()) {
      set.add(c);
    }
    for (const c of CategoryStore.getInstance().getIncome()) {
      set.add(c);
    }
    for (const r of this.allRecords) {
      if (r.category !== undefined && r.category !== null && r.category.length > 0) {
        set.add(r.category);
      }
    }
    // 已选项目（含统计下钻带入的分类）必须始终留在选项里，
    // 否则项目筛选框打开时看不到勾选，条件就像没带进来。
    for (const p of this.filterProjects) {
      if (p.length > 0) {
        set.add(p);
      }
    }
    this.projectOptions = Array.from(set).sort((a: string, b: string): number => a.localeCompare(b, 'zh-CN'));
  }

  /**
   * 重建明细可选项（随选中项目联动），值是「项目·明细」复合标识：
   * 未选项目 → 服务端 detail_map 全量 + 记录中出现过的组合；
   * 选了项目 → 仅这些项目下的组合（服务端下发的 + 历史记录里出现过的）。
   *
   * 老服务端不下发 detail_map 时退回「明细名」单值，匹配时按明细名跨项目命中。
   */
  private rebuildDetailOptions(): void {
    const store: CategoryStore = CategoryStore.getInstance();
    const set: Set<string> = new Set<string>();
    const mapProjects: string[] = store.getDetailProjects();
    if (mapProjects.length > 0) {
      // 选了项目就只枚举选中的那些（用界面上的项目名，能走别名匹配）
      const targets: string[] = this.filterProjects.length > 0 ? this.filterProjects : mapProjects;
      for (const p of targets) {
        const display: string = store.canonicalProject(p);
        for (const d of store.getDetailsOf(p)) {
          set.add(display + DETAIL_SEP + d);
        }
      }
    } else {
      for (const d of store.getDetail()) {
        set.add(d);
      }
    }
    // 历史记录里出现过的组合也要能筛到（明细后来被删、或服务端还没下发 detail_map）
    for (const r of this.allRecords) {
      if (this.filterProjects.length > 0 && this.filterProjects.indexOf(r.category) < 0) {
        continue;
      }
      const key: string = this.detailKeyOf(r);
      if (key.length > 0) {
        set.add(key);
      }
    }
    this.detailOptions = Array.from(set).sort((a: string, b: string): number => a.localeCompare(b, 'zh-CN'));

    // 剔除已选明细中不再可选的项，避免筛出永远为空的结果
    const kept: string[] = this.filterDetails.filter((d: string): boolean => this.detailOptions.indexOf(d) >= 0);
    if (kept.length !== this.filterDetails.length) {
      this.filterDetails = kept;
    }
  }

  /** 刷新项目/明细按钮上的摘要文字（明细摘要直接显示「项目·明细」复合串） */
  private updateFilterSummaries(): void {
    if (this.filterProjects.length === 0) {
      this.projectSummary = '全部项目';
    } else if (this.filterProjects.length === 1) {
      this.projectSummary = categoryLabel(this.filterProjects[0]);
    } else {
      this.projectSummary = `已选 ${this.filterProjects.length} 个项目`;
    }
    if (this.filterDetails.length === 0) {
      this.detailSummary = '全部明细';
    } else if (this.filterDetails.length === 1) {
      this.detailSummary = this.filterDetails[0];
    } else {
      this.detailSummary = `已选 ${this.filterDetails.length} 个明细`;
    }
  }

  /** 打开项目多选弹窗（每次重建以传入最新选项与已选值） */
  private openProjectPicker(): void {
    if (this.pickerDialogOpen || this.addDialogOpening) {
      return;
    }
    this.pickerDialogOpen = true;
    this.projectDialogController = new CustomDialogController({
      builder: MultiSelectDialog({
        title: '选择项目（可多选）',
        options: this.projectOptions.slice(),
        selected: this.filterProjects.slice(),
        onConfirm: (values: string[]) => { this.onProjectsConfirmed(values); },
        onClosed: () => { this.pickerDialogOpen = false; }
      }),
      autoCancel: true,
      cancel: () => { this.pickerDialogOpen = false; },
      alignment: DialogAlignment.Center,
      customStyle: true,
      cornerRadius: 24
    });
    this.projectDialogController.open();
  }

  /** 打开明细多选弹窗 */
  private openDetailPicker(): void {
    if (this.pickerDialogOpen || this.addDialogOpening) {
      return;
    }
    this.pickerDialogOpen = true;
    this.detailDialogController = new CustomDialogController({
      builder: MultiSelectDialog({
        title: '选择明细（可多选）',
        options: this.detailOptions.slice(),
        selected: this.filterDetails.slice(),
        onConfirm: (values: string[]) => { this.onDetailsConfirmed(values); },
        onClosed: () => { this.pickerDialogOpen = false; }
      }),
      autoCancel: true,
      cancel: () => { this.pickerDialogOpen = false; },
      alignment: DialogAlignment.Center,
      customStyle: true,
      cornerRadius: 24
    });
    this.detailDialogController.open();
  }

  /** 项目选择确认：更新选中项 → 联动重算明细选项 → 过滤 */
  private onProjectsConfirmed(values: string[]): void {
    this.filterProjects = values.slice();
    // 用户在项目筛选框里改了选择后，旧下钻标记不再代表当前条件：
    // 只有仍恰好单选下钻分类时才保留提示，避免隐藏的 filterCategory 继续叠加筛选。
    if (!(values.length === 1 && values[0] === this.filterCategory)) {
      this.clearDrillDownMarker();
    }
    this.rebuildDetailOptions();
    this.updateFilterSummaries();
    this.applyFilter(true);
  }

  /** 明细选择确认 */
  private onDetailsConfirmed(values: string[]): void {
    this.filterDetails = values.slice();
    this.updateFilterSummaries();
    this.applyFilter(true);
  }

  /** 三级日期下拉的选项值与显示标签（第 0 项均为「全部」）—— 必须 @State，否则选项变化不刷新 UI */
  @State yearKeys: string[] = [''];
  @State yearLabels: string[] = ['全部年'];
  @State monthKeys: string[] = [''];
  @State monthLabels: string[] = ['全部月'];
  @State dayKeys: string[] = [''];
  @State dayLabels: string[] = ['全部日'];

  /** 从所有记录重建年 / 月 / 日三级选项（下钻选中的值始终保留在选项里） */
  private rebuildDatePickers(): void {
    // 年
    const ySet: Set<string> = new Set<string>();
    for (const r of this.allRecords) {
      ySet.add(r.date.substring(0, 4));
    }
    if (this.filterYear.length > 0) {
      ySet.add(this.filterYear);
    }
    this.yearKeys = [''].concat(Array.from(ySet).sort().reverse());
    this.yearLabels = this.yearKeys.map((y: string): string => y.length === 0 ? '全部年' : `${y}年`);

    // 月（属于当前年）
    const mSet: Set<string> = new Set<string>();
    for (const r of this.allRecords) {
      if (this.filterYear.length > 0 && r.date.substring(0, 4) === this.filterYear) {
        mSet.add(r.date.substring(5, 7));
      }
    }
    if (this.filterMonth.length > 0) {
      mSet.add(this.filterMonth);
    }
    this.monthKeys = [''].concat(Array.from(mSet).sort().reverse());
    this.monthLabels = this.monthKeys.map((m: string): string => m.length === 0 ? '全部月' : `${parseInt(m)}月`);

    // 日（属于当前年月）
    const dSet: Set<string> = new Set<string>();
    const ym: string = `${this.filterYear}-${this.filterMonth}`;
    for (const r of this.allRecords) {
      if (this.filterYear.length > 0 && this.filterMonth.length > 0 && r.date.substring(0, 7) === ym) {
        dSet.add(r.date.substring(8, 10));
      }
    }
    if (this.filterDay.length > 0) {
      dSet.add(this.filterDay);
    }
    this.dayKeys = [''].concat(Array.from(dSet).sort().reverse());
    // 筛选行日格最窄（年/月/日/收支/重置同行），加星期必截断，保持「27日」；
    // 星期在下方分组头与统计日下拉已带
    this.dayLabels = this.dayKeys.map((d: string): string => d.length === 0 ? '全部日' : `${parseInt(d)}日`);
  }

  /** 由年/月/日三级选择合成过滤前缀 */
  private syncDatePrefix(): void {
    if (this.filterYear.length === 0) {
      this.filterDatePrefix = '';
    } else if (this.filterMonth.length === 0) {
      this.filterDatePrefix = this.filterYear;
    } else if (this.filterDay.length === 0) {
      this.filterDatePrefix = `${this.filterYear}-${this.filterMonth}`;
    } else {
      this.filterDatePrefix = `${this.filterYear}-${this.filterMonth}-${this.filterDay}`;
    }
  }

  private yearOptionIndex(): number {
    const i: number = this.yearKeys.indexOf(this.filterYear);
    return i >= 0 ? i : 0;
  }

  private monthOptionIndex(): number {
    const i: number = this.monthKeys.indexOf(this.filterMonth);
    return i >= 0 ? i : 0;
  }

  private dayOptionIndex(): number {
    const i: number = this.dayKeys.indexOf(this.filterDay);
    return i >= 0 ? i : 0;
  }

  /**
   * 重建日期选项并把当前筛选状态同步到 Select 的显示文字与选中索引。
   * ArkUI Select 按钮文字由 value() 决定，必须用 $$ 双向绑定的状态变量驱动，
   * 所以这里同时刷新 value 与 selected 索引，下钻反显与联动清空才能正确显示。
   */
  private refreshDatePickers(): void {
    this.rebuildDatePickers();
    // 年
    const yi: number = this.yearOptionIndex();
    this.yearSelectedIndex = yi;
    this.yearValue = this.yearLabels[yi];
    // 月
    const mi: number = this.monthOptionIndex();
    this.monthSelectedIndex = mi;
    this.monthValue = this.monthLabels[mi];
    // 日
    const di: number = this.dayOptionIndex();
    this.daySelectedIndex = di;
    this.dayValue = this.dayLabels[di];
    // 收支类型
    this.typeSelectedIndex = this.filterType === 'expense' ? 1 : (this.filterType === 'income' ? 2 : 0);
    this.typeValue = this.filterType === 'expense' ? '仅支出' : (this.filterType === 'income' ? '仅收入' : '全部收支');
  }

  private onFilterYearSelected(index: number): void {
    this.clearDrillDownMarker();
    this.filterYear = index >= 0 && index < this.yearKeys.length ? this.yearKeys[index] : '';
    // 改年份 → 月份、日期联动清空
    this.filterMonth = '';
    this.filterDay = '';
    this.refreshDatePickers();
    this.syncDatePrefix();
    this.applyFilter(true);
  }

  private onFilterMonthSelected(index: number): void {
    this.clearDrillDownMarker();
    this.filterMonth = index >= 0 && index < this.monthKeys.length ? this.monthKeys[index] : '';
    // 改月份 → 日期联动清空
    this.filterDay = '';
    this.refreshDatePickers();
    this.syncDatePrefix();
    this.applyFilter(true);
  }

  private onFilterDaySelected(index: number): void {
    this.clearDrillDownMarker();
    this.filterDay = index >= 0 && index < this.dayKeys.length ? this.dayKeys[index] : '';
    this.syncDatePrefix();
    this.applyFilter(true);
  }

  /** 统计下钻提示文案：周期 · 分类 · 收支类型，与筛选框里的实际条件一致 */
  private drillDownLabel(): string {
    const parts: string[] = [];
    if (this.filterDatePrefix.length === 4) {
      parts.push(`${this.filterDatePrefix}年`);
    } else if (this.filterDatePrefix.length === 7) {
      parts.push(`${this.filterDatePrefix.substring(0, 4)}年${parseInt(this.filterDatePrefix.substring(5, 7))}月`);
    } else if (this.filterDatePrefix.length === 10) {
      parts.push(`${this.filterDatePrefix.substring(0, 4)}年${parseInt(this.filterDatePrefix.substring(5, 7))}月${parseInt(this.filterDatePrefix.substring(8, 10))}日 ${DateUtil.weekdayOfDatePart(this.filterDatePrefix)}`);
    }
    parts.push(categoryLabel(this.filterCategory));
    // v19：明细下钻时提示条带明细名（filterDetails 恰为该分类下一项时）
    if (this.filterDetails.length === 1 &&
      this.filterDetails[0].startsWith(this.filterCategory + DETAIL_SEP)) {
      parts.push(this.filterDetails[0].substring(this.filterCategory.length + 1));
    }
    if (this.filterType === 'expense') {
      parts.push('仅支出');
    } else if (this.filterType === 'income') {
      parts.push('仅收入');
    }
    return parts.join(' · ');
  }

  /** 只清下钻标记（提示条 + 独立分类条件），不碰筛选框里用户当前的选择 */
  private clearDrillDownMarker(): void {
    this.filterCategory = '';
  }

  /** 统计页下钻：带周期 + 分类 + 收支类型切到明细页，并落进对应筛选框 */
  private handleDrillDown(period: string, category: string, type: string, detail: string): void {
    // 取消尚未生效的搜索防抖，避免它在下钻后又触发一次旧搜索过滤
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.searchMode = true;
    this.searchText = '';
    this.appliedSearchText = '';
    this.selectedDate = '';
    // 按统计周期粒度反显：年→只填年；年月→填年月、日为空；年月日→全填
    this.filterYear = period.length >= 4 ? period.substring(0, 4) : '';
    this.filterMonth = period.length >= 7 ? period.substring(5, 7) : '';
    this.filterDay = period.length >= 10 ? period.substring(8, 10) : '';
    this.filterCategory = category;
    this.filterDetail = '';
    // v11 关键修复：分类必须同时落进「项目」筛选框（filterProjects），
    // 而不是只存在于独立的 filterCategory 隐藏条件里。旧写法把项目框清成
    // 「全部项目」，用户看不到条件带进来；之后再改项目框还会与隐藏条件叠加。
    this.filterProjects = category.length > 0 ? [category] : [];
    // v19：明细排行下钻落进明细筛选框（「项目·明细」复合串，与多选框同口径）；
    // 未填明细（detail=''）无法用筛选框表达，退到分类全部记录。
    this.filterDetails = category.length > 0 && detail.length > 0 ?
      [category + DETAIL_SEP + detail] : [];
    this.rebuildProjectOptions();
    this.rebuildDetailOptions();
    this.updateFilterSummaries();
    // 收支类型由统计排行项原样带入（当前排行是支出；不再靠明细页猜测），须在 refresh 之前设置
    this.filterType = type === 'income' || type === 'expense' ? type : '';
    this.refreshDatePickers();
    this.syncDatePrefix();
    this.currentTabIndex = 0;
    this.tabsController.changeIndex(0);
    // userInitiated：列表回到顶部，沿用下钻前的滚动位置会让短结果看起来像没筛到/筛错了
    this.applyFilter(true);
  }

  /** 清除统计下钻：提示条、独立分类条件与项目筛选框里的下钻分类一起清掉 */
  private clearDrillDown(): void {
    const category: string = this.filterCategory;
    this.clearDrillDownMarker();
    if (category.length > 0) {
      this.filterProjects = this.filterProjects.filter((p: string): boolean => p !== category);
      this.filterDetails = this.filterDetails.filter(
        (d: string): boolean => !d.startsWith(category + DETAIL_SEP));
    }
    this.rebuildDetailOptions();
    this.updateFilterSummaries();
    this.applyFilter(true);
  }

  /** 关闭搜索时清空全部筛选条件 */
  private clearAllFilters(): void {
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.searchText = '';
    this.filterDatePrefix = '';
    this.filterDetail = '';
    this.filterType = '';
    this.filterCategory = '';
    this.filterYear = '';
    this.filterMonth = '';
    this.filterDay = '';
    this.filterDatePrefix = '';
    this.filterProjects = [];
    this.filterDetails = [];
    this.updateFilterSummaries();
    this.rebuildDetailOptions();
    this.selectedDate = '';
    this.refreshDatePickers();
    this.applyFilter(true);
  }

  /** 深墨 aurora 统计卡片：紫蓝渐变底 + 三色柔光晕 + 玻璃质感收支胶囊 */
  @Builder
  buildStatsCard() {
    Stack() {
      // aurora 底色：紫墨 -> 深墨（有预算时卡片加高 40，给预算进度条留位置）
      Column()
        .width('100%')
        .height(fh(this.showBudgetRow() ? HERO_CARD_HEIGHT + 40 : HERO_CARD_HEIGHT, this.fontScale))
        .borderRadius(RADIUS_CARD_LARGE)
        .linearGradient({
          direction: GradientDirection.RightBottom,
          colors: [[accentDeepOf(this.themeAccent), 0], [$r('app.color.dark_card_background'), 0.6], ['#12121F', 1]]
        });

      // 柔光晕（纯色块 + 低透明度，无需新资源；API 20 安全）
      Row()
        .width(200)
        .height(200)
        .borderRadius(100)
        .backgroundColor(accent2Of(this.themeAccent))
        .opacity(0.35)
        .position({ x: 200, y: -80 });
      Row()
        .width(160)
        .height(160)
        .borderRadius(80)
        .backgroundColor(accent2Of(this.themeAccent))
        .opacity(0.28)
        .position({ x: -60, y: 120 });
      Row()
        .width(120)
        .height(120)
        .borderRadius(60)
        .backgroundColor(accentOf(this.themeAccent))
        .opacity(0.22)
        .position({ x: 260, y: 110 });

      Column() {
        // v8：月份 + 左右箭头 + 眼睛已抽到卡片下方的控制行，这里只剩结余/收入/支出/预算
        // 中间：结余大字（放大为主视觉）
        Text('结余')
          .fontSize(fs(13, this.fontScale))
          .fontColor($r('app.color.text_on_dark_secondary'))
          .width('100%')
          .margin({ bottom: 2 });
        Text(this.hideAmount ? '¥ ****' : '¥' + this.formatAmount(this.animBalance))
          .fontSize(fs(34, this.fontScale))
          .minFontSize(22)
          .maxFontSize(34)
          .maxLines(1)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_on_dark'))
          .fontFamily('HarmonyOS Sans')
          .width('100%')
          .margin({ bottom: 10 });

        // 底部：收入 / 支出 —— 两个玻璃胶囊
        Row() {
          Column() {
            Row() {
              Row().width(8).height(8).borderRadius(4).backgroundColor($r('app.color.income_green'));
              Text('收入').fontSize(fs(12, this.fontScale)).fontColor($r('app.color.text_on_dark_secondary')).margin({ left: 6 });
            }
            .margin({ bottom: 3 });
            Text(this.hideAmount ? '****' : this.formatAmount(this.animIncome))
              .fontSize(fs(16, this.fontScale)).minFontSize(11).maxFontSize(16).maxLines(1)
              .fontWeight(FontWeight.Bold).fontColor($r('app.color.income_green'));
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          .backgroundColor('#29FFFFFF')
          .border({ width: 1, color: '#2EFFFFFF' })
          .borderRadius(16)
          .padding({ left: 14, right: 14, top: 8, bottom: 8 });

          Column() {
            Row() {
              Row().width(8).height(8).borderRadius(4).backgroundColor($r('app.color.expense_red'));
              Text('支出').fontSize(fs(12, this.fontScale)).fontColor($r('app.color.text_on_dark_secondary')).margin({ left: 6 });
            }
            .margin({ bottom: 3 });
            Text(this.hideAmount ? '****' : this.formatAmount(this.animExpense))
              .fontSize(fs(16, this.fontScale)).minFontSize(11).maxFontSize(16).maxLines(1)
              .fontWeight(FontWeight.Bold).fontColor($r('app.color.expense_red'));
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          .backgroundColor('#29FFFFFF')
          .border({ width: 1, color: '#2EFFFFFF' })
          .borderRadius(16)
          .padding({ left: 14, right: 14, top: 8, bottom: 8 })
          .margin({ left: 10 });
        }
        .width('100%');

        // 本月预算进度（设了预算且正在看本月才显示；看往月时整行隐藏，
        // 不拿本月预算去比往月支出。超预算用红，否则用绿；隐藏金额时只遮金额不遮百分比）
        if (this.showBudgetRow()) {
          Column() {
            Text(`本月预算 ¥${this.hideAmount ? '****' : this.formatAmount(this.monthlyBudget)} · 已用 ${this.budgetUsedPct()}% / 剩余 ¥${this.hideAmount ? '****' : this.formatAmount(this.budgetRemain())}`)
              .fontSize(fs(11, this.fontScale))
              .fontColor($r('app.color.text_on_dark_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
            Row() {
              Row()
                .width(`${this.budgetUsedPct()}%`)
                .height(6)
                .borderRadius(3)
                .backgroundColor(this.monthlyExpense > this.monthlyBudget ?
                  $r('app.color.expense_red') : $r('app.color.income_green'));
            }
            .width('100%')
            .height(6)
            .borderRadius(3)
            .backgroundColor($r('app.color.divider_on_dark'))
            .margin({ top: 6 });
          }
          .width('100%')
          .margin({ top: 12 });
        }
      }
      .width('100%')
      .height(fh(this.showBudgetRow() ? HERO_CARD_HEIGHT + 40 : HERO_CARD_HEIGHT, this.fontScale))
      .padding({ left: 20, right: 20, top: 12, bottom: 10 });
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 6 })
    .borderRadius(RADIUS_CARD_LARGE)
    .clip(true)
    .shadow({ radius: 16, color: $r('app.color.shadow_color'), offsetY: 6 })
  }

  /** 分组头部（v4：只是安静的日期小标题，不是卡片；被日期选择器定位到的那天高亮） */
  @Builder
  buildGroupHeader(label: string, datePart: string) {
    Row() {
      Text(label)
        .fontSize(fs(13, this.fontScale))
        .fontColor(datePart === this.selectedDate ?
          accentOf(this.themeAccent) : $r('app.color.text_secondary'))
        .fontWeight(datePart === this.selectedDate ? FontWeight.Bold : FontWeight.Medium);
      if (datePart === this.selectedDate) {
        Text('📍 已定位')
          .fontSize(fs(11, this.fontScale))
          .fontColor(accentOf(this.themeAccent))
          .margin({ left: 8 });
        Blank();
        // v23：已定位提示行最右侧直接回到今天（语义同日历弹窗底部按钮：
        // 清搜索/筛选/锚点、结余框回本月、列表回顶），免得再开日历找入口
        Text('回到今天')
          .fontSize(fs(12, this.fontScale))
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .backgroundColor(accentOf(this.themeAccent))
          .borderRadius(14)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .onClick(() => { this.resetToToday(); });
      }
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 16, bottom: 8 })
    .backgroundColor(datePart === this.selectedDate ?
      accentSoftOf(this.themeAccent) : Color.Transparent)
  }

  /** 单条记录卡（v5）：每条记录一张独立浮卡，内容层级保持原样 */
  @Builder
  buildRecordRow(record: Record) {
    Row() {
      Stack() {
        Text(getCategoryIcon(record.category, record.type))
          .fontSize(fs(18, this.fontScale));
      }
      .width(RECORD_CARD_ICON_SIZE)
      .height(RECORD_CARD_ICON_SIZE)
      // v16: 图标底由圆形描边改为柔和圆角方块，去描边（Jackie：背景圆圈多此一举）
      .borderRadius(12)
      .backgroundColor(record.type === 'expense' ?
        $r('app.color.category_bg_expense') :
        $r('app.color.category_bg_income'))
      .margin({ right: 12 });

      Column() {
        Text(categoryLabel(record.category))
          .fontSize(fs(15, this.fontScale))
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'));
        if (record.note || (record.detail !== undefined && record.detail !== null && record.detail.length > 0)) {
          Row() {
            // 明细在前：带底色胶囊框，用服务端下发的明细色兜底
            if (record.detail !== undefined && record.detail !== null && record.detail.length > 0) {
              Text(record.detail)
                .fontSize(fs(10, this.fontScale))
                .fontColor(this.detailChipColor(record.detail))
                .backgroundColor(accentSoftOf(this.themeAccent))
                .borderRadius(8)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(0);
            }
            // 备注在后
            if (record.note) {
              Text(record.note)
                .fontSize(fs(12, this.fontScale))
                .fontColor($r('app.color.text_secondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(1)
                .margin({ left: 5 });
            }
          }
          .width('100%')
          .margin({ top: 2 });
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);

      Text(this.hideAmount ? '¥ ****' :
        `${record.type === 'expense' ? '-' : '+'}¥${record.amount.toFixed(2)}`)
        .fontSize(fs(17, this.fontScale))
        .fontWeight(FontWeight.Bold)
        .fontColor(record.type === 'expense' ?
          $r('app.color.expense_red') :
          $r('app.color.income_green'));
      // 轻提示可点进详情（Record.date 里本就有 "HH:mm"，这里不新增时间字段）
      Text('›')
        .fontSize(fs(16, this.fontScale))
        .fontColor($r('app.color.arrow_chevron'))
        .margin({ left: 6 });
    }
    .width('100%')
    .height(fh(RECORD_CARD_HEIGHT, this.fontScale))
    .padding({ left: 16, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  /** 空状态（区分"没有记录"与"搜不到") */
  @Builder
  buildEmptyState() {
    Column() {
      Stack() {
        Text(this.isFilterActive() ? '🔍' : '📋')
          .fontSize(fs(44, this.fontScale));
      }
      .width(88)
      .height(fh(88, this.fontScale))
      .borderRadius(44)
      .backgroundColor($r('app.color.surface_secondary'))
      .margin({ bottom: 16 });
      Text(this.isFilterActive() ? '没有匹配的记录' : '暂无记录')
        .fontSize(fs(17, this.fontScale))
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .margin({ bottom: 4 });
      Text(this.isFilterActive() ?
        '试试调整筛选条件，或换个关键词（金额、项目、明细、备注）' : '开始记下你的第一笔账吧')
        .fontSize(fs(14, this.fontScale))
        .fontColor($r('app.color.text_secondary'))
        .textAlign(TextAlign.Center);
      if (!this.isFilterActive()) {
        Button('＋ 记一笔')
          .fontSize(fs(15, this.fontScale))
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .height(fh(44, this.fontScale))
          .padding({ left: 28, right: 28 })
          .backgroundColor(accentOf(this.themeAccent))
          .attributeModifier(new GlassPrimary())
          .margin({ top: 20 })
          .onClick(() => {
            this.openAddRecordDialog();
          });
      }
    }
    .width('100%')
    .height(320)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /** 明细胶囊文字色：优先服务端下发色，兜底主题橙 */
  private detailChipColor(detail: string): ResourceColor {
    const c: string | undefined = CategoryStore.getInstance().getDetailColor(detail);
    return c !== undefined && c.length > 0 ? c : accentOf(this.themeAccent);
  }

  /** 格式化金额（千分位）：统一走 AmountUtil，本类保留同名转发方便模板内调用 */
  private formatAmount(amount: number): string {
    return formatAmountText(amount);
  }
}

/**
 * 记账弹窗（底部弹出，嵌入 AddRecordContent 表单）
 */
@CustomDialog
struct AddRecordDialog {
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  controller: CustomDialogController;
  /** 打开时的 dataTick：驱动表单按最新分类/明细重读选项 */
  detailVersion: number = 0;
  onSaved?: () => void;
  /** 保存/取消按钮关闭时通知 Index 复位双击防护（autoCancel 关闭走控制器 cancel 回调） */
  onClosed?: () => void;
  /** 关闭动作一次性守卫：连点保存/取消只执行第一次 */
  private actionDone: boolean = false;

  private claimAction(): boolean {
    if (this.actionDone) {
      return false;
    }
    this.actionDone = true;
    return true;
  }

  build() {
    Column() {
      AddRecordContent({
        detailVersion: this.detailVersion,
        onCancel: () => {
          if (!this.claimAction()) {
            return;
          }
          this.onClosed?.();
          this.controller.close();
        },
        onSaved: () => {
          if (!this.claimAction()) {
            return;
          }
          this.onSaved?.();
          this.onClosed?.();
          this.controller.close();
        }
      })
    }
    .width('100%')
    .height('80%')
    .borderRadius({ topLeft: 24, topRight: 24 })
    .backgroundColor($r('app.color.page_background'))
  }
}

/**
 * 日期跳转弹窗（v22 重设计：年度月消费 + 日历表格）
 *
 * 两级视图：
 * 1) 年度视图：年份步进（‹ › 只在有记账的年份间跳）+ 全年汇总条 +
 *    12 月网格，每格显示当月支出（主）/收入/结余，点击进入该月日历；
 *    无记账月份灰显但可点开看空日历。
 * 2) 日历视图：周一~周日表头 + 日期格（日号 + 当天支出红字/收入绿字，
 *    大额缩写防撑爆；空白日留空；今天橙圈、锚点日高亮、周末日号弱化），
 *    点有记账的日子定位到明细分组，点空白日提示无记录不关闭。
 * 默认打开在控制行展示年（initialYear）的年度视图；
 * 底部「回到今天」恢复初始状态。金额口径为自然月/日全量（不受筛选影响，
 * 按分整数累加），隐藏金额时只显示条数/圆点。
 * 每次打开由 Index 重建控制器传最新快照，数据变更后重开即刷新。
 */
@CustomDialog
struct DatePickDialog {
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  controller: CustomDialogController;
  months: RecordDayMonth[] = [];
  initialYear: number = 0;
  initialMonth: number = 0;
  selectedDate: string = '';
  hideAmount: boolean = true;
  onPick?: (key: string) => void;
  onToday?: () => void;
  /** 关闭动作（取消/点选/回到今天）时通知 Index 复位弹窗双击防护 */
  onClosed?: () => void;
  /** 关闭动作一次性守卫：连点只执行第一次 */
  private actionDone: boolean = false;
  @State curYear: number = 0;
  @State curMonth: number = 0;
  /** 0=年度月消费，1=当月日历 */
  @State viewMode: number = 0;

  private claimAction(): boolean {
    if (this.actionDone) {
      return false;
    }
    this.actionDone = true;
    return true;
  }

  aboutToAppear(): void {
    // 默认年度：控制行展示年（有记账）> 锚点年 > 当前年 > 最近有记账年；
    // 展示月仅作年度网格高亮参考，不直接进日历（先看全年每月消费）
    const years: number[] = this.recordYears();
    let year: number = this.initialYear;
    if (years.indexOf(year) < 0) {
      const anchorYear: number = this.selectedDate.length >= 4 ?
        parseInt(this.selectedDate.substring(0, 4)) : 0;
      const nowYear: number = DateUtil.getCurrentYearMonth().year;
      if (years.indexOf(anchorYear) >= 0) {
        year = anchorYear;
      } else if (years.indexOf(nowYear) >= 0) {
        year = nowYear;
      } else {
        year = years.length > 0 ? years[0] : nowYear;
      }
    }
    this.curYear = year;
    this.curMonth = this.initialMonth >= 1 && this.initialMonth <= 12 ?
      this.initialMonth : 1;
    this.viewMode = 0;
  }

  private findMonth(monthKey: string): RecordDayMonth | undefined {
    for (const m of this.months) {
      if (m.monthKey === monthKey) {
        return m;
      }
    }
    return undefined;
  }

  private monthKeyOf(year: number, month: number): string {
    return `${year}-${month < 10 ? '0' : ''}${month}`;
  }

  /** 有记账的年份（倒序去重） */
  private recordYears(): number[] {
    const years: number[] = [];
    for (const m of this.months) {
      const y: number = parseInt(m.monthKey.substring(0, 4));
      if (years.indexOf(y) < 0) {
        years.push(y);
      }
    }
    return years;
  }

  /** 年份步进：跳到上/下一个有记账的年份（停留在年度视图看该年每月消费） */
  private stepYear(dir: number): void {
    const years: number[] = this.recordYears();
    let target: number = 0;
    for (const y of years) {
      if (dir < 0 && y < this.curYear && (target === 0 || y > target)) {
        target = y;
      }
      if (dir > 0 && y > this.curYear && (target === 0 || y < target)) {
        target = y;
      }
    }
    if (target !== 0) {
      this.curYear = target;
    }
  }

  private canStep(dir: number): boolean {
    for (const y of this.recordYears()) {
      if (dir < 0 && y < this.curYear) {
        return true;
      }
      if (dir > 0 && y > this.curYear) {
        return true;
      }
    }
    return false;
  }

  /** 金额缩写：日历格/月格防撑爆（≥1万用万，≥1000取整，其余去尾零） */
  private amountShort(v: number): string {
    const abs: number = Math.abs(v);
    if (abs >= 10000) {
      const w: string = (v / 10000).toFixed(1);
      return (w.endsWith('.0') ? w.substring(0, w.length - 2) : w) + '万';
    }
    if (abs >= 1000) {
      return `${Math.round(v)}`;
    }
    if (abs >= 100) {
      return `${Math.round(v)}`;
    }
    const t: string = v.toFixed(1);
    return t.endsWith('.0') ? t.substring(0, t.length - 2) : t;
  }

  /** 当年汇总（支出/收入/结余，元） */
  private yearIncome(): number {
    let sum: number = 0;
    for (const m of this.months) {
      if (parseInt(m.monthKey.substring(0, 4)) === this.curYear) {
        sum += m.income;
      }
    }
    return Math.round(sum * 100) / 100;
  }

  private yearExpense(): number {
    let sum: number = 0;
    for (const m of this.months) {
      if (parseInt(m.monthKey.substring(0, 4)) === this.curYear) {
        sum += m.expense;
      }
    }
    return Math.round(sum * 100) / 100;
  }

  private summaryText(income: number, expense: number): string {
    if (this.hideAmount) {
      return '金额已隐藏';
    }
    const balance: number = Math.round((income - expense) * 100) / 100;
    return `支出 ¥${expense.toFixed(2)} · 收入 ¥${income.toFixed(2)} · 结余 ¥${balance.toFixed(2)}`;
  }

  @Builder
  monthCell(month: number) {
    // 每月消费格：支出为主数字，收入/结余小字；无记账灰显可点开空日历
    Column() {
      Text(`${month}月`)
        .fontSize(fs(15, this.fontScale))
        .fontWeight(month === this.curMonth ? FontWeight.Bold : FontWeight.Medium)
        .fontColor(month === this.curMonth ? accentOf(this.themeAccent) :
          $r('app.color.text_primary'))
        .maxLines(1);
      if (this.findMonth(this.monthKeyOf(this.curYear, month)) === undefined) {
        Text('无记录')
          .fontSize(fs(11, this.fontScale))
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 4 });
      } else if (this.hideAmount) {
        Text(`${this.findMonth(this.monthKeyOf(this.curYear, month))!.totalCount} 条`)
          .fontSize(fs(12, this.fontScale))
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 4 })
          .maxLines(1);
      } else {
        Text(`支 ${this.amountShort(this.findMonth(this.monthKeyOf(this.curYear, month))!.expense)}`)
          .fontSize(fs(13, this.fontScale))
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.expense_red'))
          .margin({ top: 3 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
        Text(`收 ${this.amountShort(this.findMonth(this.monthKeyOf(this.curYear, month))!.income)} · 余 ${this.amountShort(this.findMonth(this.monthKeyOf(this.curYear, month))!.income - this.findMonth(this.monthKeyOf(this.curYear, month))!.expense)}`)
          .fontSize(fs(10, this.fontScale))
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 2 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
      }
    }
    .layoutWeight(1)
    .height(fh(72, this.fontScale))
    .justifyContent(FlexAlign.Center)
    .borderRadius(12)
    .backgroundColor(month === this.curMonth ? $r('app.color.surface_secondary') :
      Color.Transparent)
    .opacity(this.findMonth(this.monthKeyOf(this.curYear, month)) === undefined ? 0.4 : 1)
    .onClick(() => {
      this.curMonth = month;
      this.viewMode = 1;
    });
  }

  /** 当月某日的聚合（无记账返回 undefined） */
  private findDay(day: number): RecordDayItem | undefined {
    const month: RecordDayMonth | undefined =
      this.findMonth(this.monthKeyOf(this.curYear, this.curMonth));
    if (month === undefined) {
      return undefined;
    }
    const key: string = `${this.monthKeyOf(this.curYear, this.curMonth)}-${day < 10 ? '0' : ''}${day}`;
    for (const d of month.days) {
      if (d.datePart === key) {
        return d;
      }
    }
    return undefined;
  }

  /** 日历格：day=0 为月初空白占位；有记账可点跳转，空白日点按提示 */
  @Builder
  dayCell(day: number) {
    Column() {
      if (day > 0) {
        Text(`${day}`)
          .fontSize(fs(14, this.fontScale))
          .fontWeight(this.isTodayCell(day) || this.isAnchorCell(day) ?
            FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.isAnchorCell(day) ? accentOf(this.themeAccent) :
            (this.isWeekendCell(day) ? $r('app.color.text_secondary') :
              $r('app.color.text_primary')))
          .maxLines(1);
        if (this.findDay(day) !== undefined) {
          if (this.hideAmount) {
            Text(`${this.findDay(day)!.count}条`)
              .fontSize(fs(9, this.fontScale))
              .fontColor($r('app.color.text_secondary'))
              .margin({ top: 2 })
              .maxLines(1);
          } else {
            if (this.findDay(day)!.expense > 0) {
              Text(`-${this.amountShort(this.findDay(day)!.expense)}`)
                .fontSize(fs(10, this.fontScale))
                .fontColor($r('app.color.expense_red'))
                .margin({ top: 2 })
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            }
            if (this.findDay(day)!.income > 0) {
              Text(`+${this.amountShort(this.findDay(day)!.income)}`)
                .fontSize(fs(9, this.fontScale))
                .fontColor($r('app.color.income_green'))
                .margin({ top: 1 })
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis });
            }
          }
        }
      }
    }
    .layoutWeight(1)
    .height(fh(54, this.fontScale))
    .justifyContent(FlexAlign.Center)
    .borderRadius(10)
    .backgroundColor(day > 0 && this.isAnchorCell(day) ?
      $r('app.color.surface_secondary') : Color.Transparent)
    .border({
      width: day > 0 && this.isTodayCell(day) ? 1.5 : 0,
      color: accentOf(this.themeAccent)
    })
    .onClick(() => {
      if (day <= 0) {
        return;
      }
      const item: RecordDayItem | undefined = this.findDay(day);
      if (item === undefined) {
        promptAction.showToast({
          message: `${this.curYear}年${this.curMonth}月${day}日 ${DateUtil.weekdayOfDatePart(this.monthKeyOf(this.curYear, this.curMonth) + '-' + (day < 10 ? '0' : '') + day)} 没有记账记录`,
          duration: 1500
        });
        return;
      }
      if (!this.claimAction()) {
        return;
      }
      this.onClosed?.();
      this.onPick?.(item.datePart);
      this.controller.close();
    });
  }

  private isTodayCell(day: number): boolean {
    const now: Date = new Date();
    return this.curYear === now.getFullYear() &&
      this.curMonth === now.getMonth() + 1 && day === now.getDate();
  }

  private isAnchorCell(day: number): boolean {
    const key: string = `${this.monthKeyOf(this.curYear, this.curMonth)}-${day < 10 ? '0' : ''}${day}`;
    return key === this.selectedDate;
  }

  private isWeekendCell(day: number): boolean {
    const wd: number = new Date(this.curYear, this.curMonth - 1, day).getDay();
    return wd === 0 || wd === 6;
  }

  /** 日历周行数与每行 7 格的日号（0=占位），周一为一周之首 */
  private calendarRows(): number[][] {
    const firstWeekday: number = new Date(this.curYear, this.curMonth - 1, 1).getDay();
    const leading: number = (firstWeekday + 6) % 7;
    const daysInMonth: number = new Date(this.curYear, this.curMonth, 0).getDate();
    const rows: number[][] = [];
    let row: number[] = [];
    for (let i: number = 0; i < leading; i++) {
      row.push(0);
    }
    for (let d: number = 1; d <= daysInMonth; d++) {
      row.push(d);
      if (row.length === 7) {
        rows.push(row);
        row = [];
      }
    }
    if (row.length > 0) {
      while (row.length < 7) {
        row.push(0);
      }
      rows.push(row);
    }
    return rows;
  }

  @Builder
  yearView() {
    Column() {
      // 年份步进：‹ › 只在有记账的年份间跳
      Row() {
        Text('‹')
          .fontSize(fs(22, this.fontScale))
          .fontColor($r('app.color.text_primary'))
          .width(48)
          .height(fh(44, this.fontScale))
          .textAlign(TextAlign.Center)
          .opacity(this.canStep(-1) ? 1 : 0.25)
          .onClick(() => {
            this.stepYear(-1);
          });
        Text(`${this.curYear}年`)
          .fontSize(fs(17, this.fontScale))
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center);
        Text('›')
          .fontSize(fs(22, this.fontScale))
          .fontColor($r('app.color.text_primary'))
          .width(48)
          .height(fh(44, this.fontScale))
          .textAlign(TextAlign.Center)
          .opacity(this.canStep(1) ? 1 : 0.25)
          .onClick(() => {
            this.stepYear(1);
          });
      }
      .width('100%')
      .padding({ left: 8, right: 8 })
      .alignItems(VerticalAlign.Center);

      Text(this.summaryText(this.yearIncome(), this.yearExpense()))
        .fontSize(fs(12, this.fontScale))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .textAlign(TextAlign.Center)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ left: 16, right: 16, bottom: 6 });

      // 12 月消费网格：点某月进入该月日历
      Column() {
        Row() {
          this.monthCell(1);
          this.monthCell(2);
          this.monthCell(3);
          this.monthCell(4);
        }
        .width('100%');
        Row() {
          this.monthCell(5);
          this.monthCell(6);
          this.monthCell(7);
          this.monthCell(8);
        }
        .width('100%');
        Row() {
          this.monthCell(9);
          this.monthCell(10);
          this.monthCell(11);
          this.monthCell(12);
        }
        .width('100%');
      }
      .width('100%')
      .padding({ left: 12, right: 12, bottom: 8 });
    }
    .width('100%')
  }

  @Builder
  calendarView() {
    Column() {
      // 返回年度 + 当月标题 + 上下月步进（只在同年内，跨年回年度视图换年）
      Row() {
        Text('‹ 全年')
          .fontSize(fs(14, this.fontScale))
          .fontColor(accentOf(this.themeAccent))
          .width(64)
          .height(fh(44, this.fontScale))
          .textAlign(TextAlign.Start)
          .padding({ top: 12 })
          .onClick(() => {
            this.viewMode = 0;
          });
        Text(`${this.curYear}年${this.curMonth}月`)
          .fontSize(fs(17, this.fontScale))
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center);
        Text('‹')
          .fontSize(fs(20, this.fontScale))
          .fontColor($r('app.color.text_primary'))
          .width(36)
          .height(fh(44, this.fontScale))
          .textAlign(TextAlign.Center)
          .opacity(this.curMonth > 1 ? 1 : 0.25)
          .onClick(() => {
            if (this.curMonth > 1) {
              this.curMonth--;
            }
          });
        Text('›')
          .fontSize(fs(20, this.fontScale))
          .fontColor($r('app.color.text_primary'))
          .width(36)
          .height(fh(44, this.fontScale))
          .textAlign(TextAlign.Center)
          .opacity(this.curMonth < 12 ? 1 : 0.25)
          .onClick(() => {
            if (this.curMonth < 12) {
              this.curMonth++;
            }
          });
      }
      .width('100%')
      .padding({ left: 12, right: 8 })
      .alignItems(VerticalAlign.Center);

      Text(this.findMonth(this.monthKeyOf(this.curYear, this.curMonth)) === undefined ?
        '本月暂无记账记录' :
        this.summaryText(
          this.findMonth(this.monthKeyOf(this.curYear, this.curMonth))!.income,
          this.findMonth(this.monthKeyOf(this.curYear, this.curMonth))!.expense))
        .fontSize(fs(12, this.fontScale))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .textAlign(TextAlign.Center)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ left: 16, right: 16, bottom: 6 });

      // 周一~周日表头
      Row() {
        ForEach(['一', '二', '三', '四', '五', '六', '日'], (label: string) => {
          Text(label)
            .fontSize(fs(12, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
            .textAlign(TextAlign.Center);
        }, (label: string): string => label);
      }
      .width('100%')
      .padding({ left: 12, right: 12, bottom: 4 });

      // 日历表格：key 带年月与当月签名，切月/数据变化必重建
      Column() {
        ForEach(this.calendarRows(), (row: number[], rowIndex: number) => {
          Row() {
            ForEach(row, (day: number) => {
              this.dayCell(day);
            }, (day: number): string =>
              `${this.curYear}-${this.curMonth}-${day}-` +
              (this.findDay(day) === undefined ? '0' :
                `${this.findDay(day)!.count}#${this.findDay(day)!.income}#${this.findDay(day)!.expense}`) +
              (this.isAnchorCell(day) ? '#a' : ''));
          }
          .width('100%');
        }, (row: number[], rowIndex: number): string =>
          `${this.curYear}-${this.curMonth}-w${rowIndex}`);
      }
      .width('100%')
      .padding({ left: 12, right: 12, bottom: 8 });
    }
    .width('100%')
  }

  build() {
    Column() {
      Row() {
        Text('取消')
          .fontSize(fs(15, this.fontScale))
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Start)
          .padding({ top: 10, bottom: 10 })
          .onClick(() => {
            if (!this.claimAction()) {
              return;
            }
            this.onClosed?.();
            this.controller.close();
          });
        Text(this.viewMode === 0 ? '每月消费' : '日历')
          .fontSize(fs(17, this.fontScale))
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center);
        Text('')
          .layoutWeight(1);
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 4 });

      if (this.months.length === 0) {
        Text('暂无记账记录')
          .fontSize(fs(14, this.fontScale))
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 32, bottom: 32 });
      } else if (this.viewMode === 0) {
        this.yearView();
      } else {
        this.calendarView();
      }

      // 回到今天：恢复初始状态（清筛选/搜索/日期锚点，结余框回当前月，列表回顶）
      Button('回到今天')
        .fontSize(fs(15, this.fontScale))
        .fontColor(accentOf(this.themeAccent))
        .backgroundColor($r('app.color.surface_secondary'))
        .width('100%')
        .height(fh(48, this.fontScale))
        .margin({ bottom: 16 })
        .attributeModifier(new GlassDialogGhost())
        .onClick(() => {
          if (!this.claimAction()) {
            return;
          }
          this.onClosed?.();
          this.onToday?.();
          this.controller.close();
        });
    }
    .width('92%')
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(24)
  }
}

/**
 * 通用多选弹窗（项目 / 明细共用）
 *
 * options=可选项；selected=初始已选；点确定回传新的选中数组。
 * 全选 / 清空为快捷操作，Checkbox 逐项勾选。
 */
@CustomDialog
struct MultiSelectDialog {
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  controller: CustomDialogController;
  title: string = '';
  options: string[] = [];
  selected: string[] = [];
  onConfirm?: (values: string[]) => void;
  /** 关闭动作（取消/确定）时通知 Index 复位弹窗双击防护 */
  onClosed?: () => void;
  /** 关闭动作一次性守卫：连点确定/取消只执行第一次 */
  private actionDone: boolean = false;
  @State picked: string[] = [];

  private claimAction(): boolean {
    if (this.actionDone) {
      return false;
    }
    this.actionDone = true;
    return true;
  }

  aboutToAppear(): void {
    this.picked = this.selected.slice();
  }

  /** 勾选/取消某一项 */
  private toggle(option: string, checked: boolean): void {
    const next: string[] = this.picked.slice();
    const i: number = next.indexOf(option);
    if (checked && i < 0) {
      next.push(option);
    } else if (!checked && i >= 0) {
      next.splice(i, 1);
    }
    this.picked = next;
  }

  build() {
    Column() {
      // 标题栏
      Row() {
        Text('取消')
          .fontSize(fs(15, this.fontScale))
          .fontColor($r('app.color.text_secondary'))
          .width(56)
          .textAlign(TextAlign.Start)
          .padding({ top: 10, bottom: 10 })
          .onClick(() => {
            if (!this.claimAction()) {
              return;
            }
            this.onClosed?.();
            this.controller.close();
          });
        Text(this.title)
          .fontSize(fs(17, this.fontScale))
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .maxLines(1);
        Text('确定')
          .fontSize(fs(15, this.fontScale))
          .fontWeight(FontWeight.Medium)
          .fontColor(accentOf(this.themeAccent))
          .width(56)
          .textAlign(TextAlign.End)
          .padding({ top: 10, bottom: 10 })
          .onClick(() => {
            if (!this.claimAction()) {
              return;
            }
            this.onClosed?.();
            this.onConfirm?.(this.picked.slice());
            this.controller.close();
          });
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 8 });

      // 全选 / 清空
      Row() {
        Text('全选')
          .fontSize(fs(13, this.fontScale))
          .fontColor(accentOf(this.themeAccent))
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .borderRadius(16)
          .backgroundColor($r('app.color.surface_secondary'))
          .onClick(() => { this.picked = this.options.slice(); });
        Text('清空')
          .fontSize(fs(13, this.fontScale))
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .borderRadius(16)
          .backgroundColor($r('app.color.surface_secondary'))
          .margin({ left: 8 })
          .onClick(() => { this.picked = []; });
        Blank();
        Text(`已选 ${this.picked.length}`)
          .fontSize(fs(12, this.fontScale))
          .fontColor($r('app.color.text_secondary'));
      }
      .width('100%')
      .padding({ left: 6, right: 16, bottom: 6 });

      // 选项列表
      Scroll() {
        Column() {
          if (this.options.length === 0) {
            Text('暂无可选项')
              .fontSize(fs(14, this.fontScale))
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 30, bottom: 30 });
          } else {
            ForEach(this.options, (option: string) => {
              Row() {
                Checkbox()
                  .select(this.picked.indexOf(option) >= 0)
                  .selectedColor(accentOf(this.themeAccent))
                  .onChange((checked: boolean) => { this.toggle(option, checked); });
                Text(option)
                  .fontSize(fs(15, this.fontScale))
                  .fontColor($r('app.color.text_primary'))
                  .margin({ left: 10 })
                  .layoutWeight(1)
                  .onClick(() => {
                    this.toggle(option, this.picked.indexOf(option) < 0);
                  });
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 10, bottom: 10 });
            }, (option: string): string => option);
          }
        }
        .width('100%')
      }
      .width('100%')
      .height(340)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .margin({ bottom: 8 });
    }
    .width('92%')
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(24)
    .padding({ bottom: 20 })
  }
}
