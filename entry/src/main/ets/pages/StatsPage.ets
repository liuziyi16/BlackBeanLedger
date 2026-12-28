import { router } from '@kit.ArkUI';
import { Record } from '../model/RecordModel';
import { RecordDatabase } from '../database/RecordDatabase';
import { DateUtil } from '../utils/DateUtil';
import { formatAmount as formatAmountText } from '../utils/AmountUtil';
import { getCategoriesByType, CategoryItem, categoryLabel } from '../constants/CategoryConstants';
import { GlassIcon } from '../styles/GlassButton';
import { RADIUS_CARD, RADIUS_CARD_LARGE } from '../styles/DesignTokens';
import { accent2Of, accent2SoftOf, accentDeepOf, accentOf, accentSoftOf, fh, fs } from '../styles/AppTheme';

/** 统计维度 */
type StatDimension = 'year' | 'month' | 'day';

/** 维度切换项 */
class DimOption {
  key: StatDimension = 'month';
  label: string = '';
}

/** 分类统计 */
class CategoryStat {
  name: string = '';
  /** 该排行项的收支类型：当前排行只统计支出，下钻时原样带到明细筛选框 */
  type: string = 'expense';
  icon: string = '';
  amount: number = 0;
  percent: number = 0;
  color: string = '';
  /** v19：该分类下的明细排行（按金额降序，含「未填明细」桶） */
  details: DetailStat[] = [];
}

/** v19：分类内明细统计（records.detail 字段聚合；空明细归「未填明细」） */
class DetailStat {
  /** 明细原名；空串表示未填明细 */
  name: string = '';
  amount: number = 0;
  /** 占所属分类金额的百分比 */
  percent: number = 0;
  count: number = 0;
}

/** 单月趋势点（v6） */
class MonthTrendPoint {
  key: string = '';
  label: string = '';
  expense: number = 0;
  income: number = 0;
  isCurrent: boolean = false;
}

/** 单月收支合计（v6：趋势与对比共用的按月聚合） */
class MonthTotal {
  expense: number = 0;
  income: number = 0;
  /** v15：整数分累加（area5 L1），expense/income 由分值换算，避免浮点直加差 0.01 */
  expenseCents: number = 0;
  incomeCents: number = 0;
}

/**
 * 月度对比数据（v6）
 * 百分比只在有上期数据时有效：上期无数据或为 0 时对应 has* 为 false，界面显示“—”，
 * 绝不出现除零、Infinity 或 NaN。
 */
class ComparisonData {
  momExpense: number = 0;
  hasMomExpense: boolean = false;
  momIncome: number = 0;
  hasMomIncome: boolean = false;
  yoyExpense: number = 0;
  hasYoyExpense: boolean = false;
  yoyIncome: number = 0;
  hasYoyIncome: boolean = false;
  dailyAvgExpense: number = 0;
  forecastExpense: number = 0;
  isCurrentMonth: boolean = false;
  daysElapsed: number = 0;
  daysInMonth: number = 0;
}

/** 环形图颜色 */
const RING_COLORS: string[] = [
  '#FF7A29', '#FF5C6C', '#F0508C', '#8B5CF6',
  '#6366F1', '#3B82F6', '#06B6D4', '#22A06B',
  '#A3E635', '#F59E0B'
];

/**
 * 统计页面内容组件（可在 Tab 中嵌入或独立使用）
 *
 * 支持年 / 月 / 日三级维度：先选维度，再选具体的年 / 年月 / 年月日。
 * 所有统计基于本地库记录按日期前缀内存过滤，不额外查库。
 */
@Component
export struct StatsContent {
  @StorageLink('themeAccent') @Watch('onThemeAccentChanged') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  @State totalExpense: number = 0;
  @State totalIncome: number = 0;
  /** v6：月度趋势（默认近 12 个月，可切 6 个月） */
  @State trendPoints: MonthTrendPoint[] = [];
  @State trendWindow: number = 12;
  @State trendMax: number = 0;
  /** v6：月度对比（仅按月维度显示） */
  @State comparison: ComparisonData = new ComparisonData();
  private trendSettings: RenderingContextSettings = new RenderingContextSettings(true);
  private trendContext: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.trendSettings);
  /** v6：按月聚合（YYYY-MM → 收支合计），一次 loadStats 算好，供趋势与对比共用 */
  private monthTotals: Map<string, MonthTotal> = new Map();
  /** 数字滚动动画显示值 */
  @State displayExpense: number = 0;
  @State displayIncome: number = 0;
  private countTimer: number = -1;
  /** Canvas 延时绘制定时器 id，aboutToDisappear 时一并取消 */
  private drawTimer: number = -1;
  private trendDrawTimer: number = -1;
  /** 当前选中的主 Tab 索引（由外层 Index 传入）；切到统计页（=1）时重新加载（v15 H1/H2） */
  @Prop @Watch('onActiveTabChanged') activeTab: number = 0;
  /**
   * v15：数据失效 tick（Index 传入 dataTick）。记账/编辑/删除/分类 CRUD/同步完成时递增：
   * 正在统计页则立即重载，不在则置脏标记，下次切入时重载（area3 H1 / area4 H1 / area5 H2）。
   */
  @Prop @Watch('onRefreshTickChanged') refreshTick: number = 0;
  /** v15：隐藏金额（Index 传入，与明细页眼睛开关同源）；统计页金额统一遮罩（area4 M2） */
  @Prop hideAmount: boolean = false;
  /** refreshTick 在非统计 Tab 时到达：数据已脏，切入时必须重载 */
  private statsDirty: boolean = false;
  /** 上次 loadStats 时的当前月份 YYYY-MM，用于跨月跟随判定（area3 M9） */
  private lastCurrentMonthKey: string = '';
  /** 用户是否手动选过非当前周期；选回当前周期则恢复跟随（跨月自动前进） */
  private periodManuallyPicked: boolean = false;
  /** 统计页 Scroll 控制器：切维度回顶（area4 L2） */
  private statsScroller: Scroller = new Scroller();
  @State categoryStats: CategoryStat[] = [];
  /** v19：排行/环图当前收支类型（支出/收入切换，默认支出保持旧行为） */
  @State rankType: string = 'expense';
  /** v19：当前展开明细排行的分类名（单开；''=全部收起） */
  @State expandedCategory: string = '';
  /** v21：各分类行头在窗口中的全局 Y（onAreaChange 实测），展开锚定滚动用 */
  private rankHeaderGlobalY: Map<string, number> = new Map<string, number>();
  /** v21：统计 Scroll 视口顶在窗口中的全局 Y（onAreaChange 实测） */
  private statsViewportTop: number = -1;
  /** v21：展开后等重排完成的锚定定时器 */
  private anchorTimer: number = -1;
  /** v21：锚定序号，快速连点时只执行最后一次 */
  private anchorSeq: number = 0;
  /** v19：当前周期全部记录（切收支类型时内存重算排行，不查库） */
  private periodRecords: Record[] = [];
  /** 当前 categoryStats 实际对应的统计周期（与排行同批写入，避免切周期加载中下钻错配新周期） */
  private categoryStatsPeriod: string = '';
  /** loadStats 序号：只接受最后一次加载结果，旧请求晚返回时不覆盖新周期排行 */
  private loadSeq: number = 0;
  @State periodTitle: string = '';
  @State isLoading: boolean = true;
  /** 统计维度 */
  @State dimension: StatDimension = 'month';
  /** 当前选中的日期键：year='YYYY' / month='YYYY-MM' / day='YYYY-MM-DD' */
  @State selectedKey: string = '';
  /** 年/月/日三级选择值（月、日为两位字符串） */
  @State selectedYear: string = '';
  @State selectedMonth: string = '';
  @State selectedDay: string = '';
  /** 各级下拉选项（倒序） */
  @State yearKeys: string[] = [];
  @State yearLabels: string[] = [];
  @State monthKeys: string[] = [];
  @State monthLabels: string[] = [];
  @State dayKeys: string[] = [];
  @State dayLabels: string[] = [];
  /** Select 的 $$ 双向绑定状态：索引控制展开菜单高亮，value 控制按钮显示文字 */
  @State yearSelectedIndex: number = 0;
  @State monthSelectedIndex: number = 0;
  @State daySelectedIndex: number = 0;
  @State yearValue: string = '';
  @State monthValue: string = '';
  @State dayValue: string = '';
  private db: RecordDatabase = RecordDatabase.getInstance();
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ringContext: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private allRecords: Record[] = [];
  private dimOptions: DimOption[] = [
    { key: 'year', label: '按年' },
    { key: 'month', label: '按月' },
    { key: 'day', label: '按日' }
  ];
  /** 点击分类排行项下钻到明细：period=排行实际周期，category=分类全名，type=收支类型 */
  onDrillDown: (period: string, category: string, type: string, detail: string) => void = () => {};

  /** v23：主题色切换即时重算排行颜色并重画环图，不等下次 loadStats */
  onThemeAccentChanged(): void {
    this.categoryStats = this.buildCategoryStats(
      this.periodRecords.filter((r: Record): boolean => r.type === this.rankType), this.rankType);
    this.drawRingChart();
  }

  aboutToAppear(): void {
    this.initPeriods();
    this.loadStats();
  }

  onPageShow(): void {
    // 独立路由页路径；内嵌 Tab 时不依赖此回调（切入靠 activeTab/refreshTick，v15）
    this.checkMonthRollover();
    this.loadStats();
  }

  onPageHide(): void {
    this.stopCountAnimation(true);
  }

  aboutToDisappear(): void {
    // 停全部定时器：数字滚动 interval + 两处延时绘制，
    // 不再写已销毁组件的 @State / 对已销毁 Canvas 绘制
    this.stopCountAnimation(false);
    if (this.drawTimer >= 0) {
      clearTimeout(this.drawTimer);
      this.drawTimer = -1;
    }
    if (this.trendDrawTimer >= 0) {
      clearTimeout(this.trendDrawTimer);
      this.trendDrawTimer = -1;
    }
    if (this.anchorTimer >= 0) {
      clearTimeout(this.anchorTimer);
      this.anchorTimer = -1;
    }
    this.anchorSeq++;
  }

  /** 停数字滚动；snap=true 时把显示值落到目标值，避免冻在动画中间值显示错钱 */
  private stopCountAnimation(snap: boolean): void {
    if (this.countTimer >= 0) {
      clearInterval(this.countTimer);
      this.countTimer = -1;
    }
    if (snap) {
      this.displayExpense = this.totalExpense;
      this.displayIncome = this.totalIncome;
    }
  }

  /** 当前月份键 YYYY-MM */
  private currentMonthKey(): string {
    const now: Date = new Date();
    return `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}`;
  }

  /**
   * v15 跨月跟随（area3 M9）：上次加载时看的是当月、且用户没手动选过别的周期，
   * App 常驻跨月后切入统计页时把选择推进到新当月（年月日一并对齐今天）。
   * 手动选过历史/未来周期则不打扰；loadStats 随后的 rebuildPickers 会保留新选择。
   */
  private checkMonthRollover(): void {
    const nowKey: string = this.currentMonthKey();
    if (this.lastCurrentMonthKey.length === 0 || this.lastCurrentMonthKey === nowKey ||
      this.periodManuallyPicked) {
      return;
    }
    let wasCurrent: boolean = false;
    if (this.dimension === 'year') {
      wasCurrent = this.selectedYear === this.lastCurrentMonthKey.substring(0, 4);
    } else if (this.dimension === 'month') {
      wasCurrent = this.selectedKey === this.lastCurrentMonthKey;
    } else {
      wasCurrent = this.selectedKey.substring(0, 7) === this.lastCurrentMonthKey;
    }
    if (!wasCurrent) {
      return;
    }
    const now: Date = new Date();
    this.selectedYear = `${now.getFullYear()}`;
    this.selectedMonth = String(now.getMonth() + 1).padStart(2, '0');
    this.selectedDay = String(now.getDate()).padStart(2, '0');
    this.syncSelectedKey();
  }

  /** 手动选周期后更新跟随标记：选的正是当前周期则仍可跨月跟随，否则视为手动锁定 */
  private updateManualPickFlag(): void {
    const now: Date = new Date();
    if (this.dimension === 'year') {
      this.periodManuallyPicked = this.selectedYear !== `${now.getFullYear()}`;
    } else if (this.dimension === 'month') {
      this.periodManuallyPicked = this.selectedKey !== this.currentMonthKey();
    } else {
      const today: string =
        `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
      this.periodManuallyPicked = this.selectedKey !== today;
    }
  }

  /** 从所有记录中提取完整日期 YYYY-MM-DD，并保证今天在列表里 */
  private collectDates(): string[] {
    const seen: Set<string> = new Set<string>();
    for (const r of this.allRecords) {
      const full: string = r.date.substring(0, 10);
      if (full.length === 10) {
        seen.add(full);
      }
    }
    const now: Date = new Date();
    const today: string = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
    seen.add(today);
    return Array.from(seen).sort().reverse();
  }

  /**
   * 重建年/月/日三级下拉选项，并修正当前选中值（v15 area4 M4 / area5 M12B）。
   * 原则：只修正「无效」选择（为空、格式错、超出该月天数），绝不因所选周期暂时
   * 无记录就静默跳到最新有记录周期——无记录周期照常显示空态。所选值不在记录
   * 派生选项里时，把它并入选项（倒序），Select 显示与统计周期始终一致。
   * 选择为空（首次进入）时默认当前年月日，而非最新有记录周期。
   */
  private rebuildPickers(): void {
    const dates: string[] = this.collectDates();
    const now: Date = new Date();
    const curYear: string = `${now.getFullYear()}`;
    const curMonth: string = String(now.getMonth() + 1).padStart(2, '0');
    const curDay: string = String(now.getDate()).padStart(2, '0');

    // 年
    const yearSet: Set<string> = new Set<string>();
    for (const d of dates) {
      yearSet.add(d.substring(0, 4));
    }
    if (!this.isValidYear(this.selectedYear)) {
      this.selectedYear = curYear;
    }
    yearSet.add(this.selectedYear);
    this.yearKeys = Array.from(yearSet).sort().reverse();
    this.yearLabels = this.yearKeys.map((y: string): string => `${y}年`);

    // 月（属于当前年；保留所选月，即使该月无记录）
    const monthSet: Set<string> = new Set<string>();
    for (const d of dates) {
      if (d.substring(0, 4) === this.selectedYear) {
        monthSet.add(d.substring(5, 7));
      }
    }
    if (!this.isValidMonth(this.selectedMonth)) {
      // 空/无效时：选的是今年则默认本月，否则默认该年 1 月（不跳最新有记录月）
      this.selectedMonth = this.selectedYear === curYear ? curMonth : '01';
    }
    monthSet.add(this.selectedMonth);
    this.monthKeys = Array.from(monthSet).sort().reverse();
    this.monthLabels = this.monthKeys.map((m: string): string => `${parseInt(m)}月`);

    // 日（属于当前年月；保留所选日，仅当超出该月天数时钳到月末）
    const daySet: Set<string> = new Set<string>();
    const ym: string = `${this.selectedYear}-${this.selectedMonth}`;
    for (const d of dates) {
      if (d.substring(0, 7) === ym) {
        daySet.add(d.substring(8, 10));
      }
    }
    if (!this.isValidDay(this.selectedDay)) {
      this.selectedDay = ym === `${curYear}-${curMonth}` ? curDay : '01';
    }
    const maxDay: number = this.daysInMonthOf(parseInt(this.selectedYear), parseInt(this.selectedMonth));
    if (parseInt(this.selectedDay) > maxDay) {
      this.selectedDay = String(maxDay).padStart(2, '0');
    }
    daySet.add(this.selectedDay);
    this.dayKeys = Array.from(daySet).sort().reverse();
    this.dayLabels = this.dayKeys.map((d: string): string =>
      `${parseInt(d)}日 ${DateUtil.weekdayOfDatePart(`${this.selectedYear}-${this.selectedMonth}-${d}`)}`);

    // 同步 Select 的按钮显示文字与展开高亮索引（$$ 双向绑定状态）
    const yi: number = this.yearIndex();
    this.yearSelectedIndex = yi;
    this.yearValue = this.yearLabels.length > 0 ? this.yearLabels[yi] : '';
    const mi: number = this.monthIndex();
    this.monthSelectedIndex = mi;
    this.monthValue = this.monthLabels.length > 0 ? this.monthLabels[mi] : '';
    const di: number = this.dayIndex();
    this.daySelectedIndex = di;
    this.dayValue = this.dayLabels.length > 0 ? this.dayLabels[di] : '';
  }

  private isValidYear(v: string): boolean {
    return v.length === 4 && !Number.isNaN(parseInt(v));
  }

  private isValidMonth(v: string): boolean {
    if (v.length !== 2) {
      return false;
    }
    const m: number = parseInt(v);
    return !Number.isNaN(m) && m >= 1 && m <= 12;
  }

  private isValidDay(v: string): boolean {
    if (v.length !== 2) {
      return false;
    }
    const d: number = parseInt(v);
    return !Number.isNaN(d) && d >= 1 && d <= 31;
  }

  /** 根据年/月/日选择拼出统计周期前缀 */
  private syncSelectedKey(): void {
    if (this.dimension === 'year') {
      this.selectedKey = this.selectedYear;
    } else if (this.dimension === 'month') {
      this.selectedKey = `${this.selectedYear}-${this.selectedMonth}`;
    } else {
      this.selectedKey = `${this.selectedYear}-${this.selectedMonth}-${this.selectedDay}`;
    }
  }

  private keyLabel(key: string): string {
    const parts: string[] = key.split('-');
    if (parts.length === 1) {
      return `${parts[0]}年`;
    }
    if (parts.length === 2) {
      return `${parts[0]}年${parseInt(parts[1])}月`;
    }
    return `${parts[0]}年${parseInt(parts[1])}月${parseInt(parts[2])}日 ${DateUtil.weekdayOfDatePart(key)}`;
  }

  /** 初始化/刷新周期选择器（保留调用点） */
  private initPeriods(): void {
    this.rebuildPickers();
    this.syncSelectedKey();
  }

  /**
   * 切换维度（v15 area4 M4）：保留年/月/日选择，不再清空低层级——
   * 按日看 3 月 15 日切按月再切回，仍回到 3 月 15 日。rebuildPickers 只修正无效值。
   * 同时 Scroll 回顶，避免对比卡增减后视口停在旧偏移（area4 L2）。
   */
  private switchDimension(dim: StatDimension): void {
    if (this.dimension === dim) {
      return;
    }
    this.dimension = dim;
    this.rebuildPickers();
    this.syncSelectedKey();
    this.statsScroller.scrollEdge(Edge.Top);
    this.loadStats();
  }

  private yearIndex(): number {
    const i: number = this.yearKeys.indexOf(this.selectedYear);
    return i >= 0 ? i : 0;
  }

  private monthIndex(): number {
    const i: number = this.monthKeys.indexOf(this.selectedMonth);
    return i >= 0 ? i : 0;
  }

  private dayIndex(): number {
    const i: number = this.dayKeys.indexOf(this.selectedDay);
    return i >= 0 ? i : 0;
  }

  private onYearSelected(index: number): void {
    if (index >= 0 && index < this.yearKeys.length) {
      this.selectedYear = this.yearKeys[index];
      // v15：保留月/日选择（该年月无记录则显示空态，不静默跳最新月，area5 M12B）
      this.rebuildPickers();
      this.syncSelectedKey();
      this.updateManualPickFlag();
      this.loadStats();
    }
  }

  private onMonthSelected(index: number): void {
    if (index >= 0 && index < this.monthKeys.length) {
      this.selectedMonth = this.monthKeys[index];
      // v15：保留日选择（超出该月天数时 rebuildPickers 钳到月末）
      this.rebuildPickers();
      this.syncSelectedKey();
      this.updateManualPickFlag();
      this.loadStats();
    }
  }

  private onDaySelected(index: number): void {
    if (index >= 0 && index < this.dayKeys.length) {
      this.selectedDay = this.dayKeys[index];
      this.syncSelectedKey();
      this.updateManualPickFlag();
      this.loadStats();
    }
  }

  /**
   * 外层切到统计页（index=1）时重新加载（v15 H1/H2：此前只重播旧数字动画）。
   * loadStats 内含数字动画与 Canvas 重绘（定时器 + onReady 双触发）；
   * 与 refreshTick 同拍触发时 loadSeq 守卫丢弃旧一轮，不会串数据。
   * 切走时把动画落到目标值，避免回来看到冻结的中间值。
   */
  onActiveTabChanged(): void {
    if (this.activeTab === 1) {
      this.checkMonthRollover();
      this.statsDirty = false;
      this.loadStats();
    } else {
      this.stopCountAnimation(true);
    }
  }

  /** v15：数据失效 tick 变化——在统计页立即重载，不在则置脏、切入时重载 */
  onRefreshTickChanged(): void {
    if (this.activeTab === 1) {
      this.checkMonthRollover();
      this.statsDirty = false;
      this.loadStats();
    } else {
      this.statsDirty = true;
    }
  }

  /**
   * 数字滚动动画（v15 area5 M2）：从当前显示值缓动到目标值（easeOutCubic，约 700ms），
   * 不再每次从 0 重播；目标未变（分币相等）直接落值、不播动画，
   * 避免切 Tab/轮询刷新时总览与环心/排行最终值互相矛盾。
   */
  private animateNumbers(): void {
    if (this.countTimer >= 0) {
      clearInterval(this.countTimer);
      this.countTimer = -1;
    }
    const targetExpense: number = this.totalExpense;
    const targetIncome: number = this.totalIncome;
    const startExpense: number = this.displayExpense;
    const startIncome: number = this.displayIncome;
    if (Math.round(startExpense * 100) === Math.round(targetExpense * 100) &&
      Math.round(startIncome * 100) === Math.round(targetIncome * 100)) {
      this.displayExpense = targetExpense;
      this.displayIncome = targetIncome;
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
      this.displayExpense = startExpense + (targetExpense - startExpense) * eased;
      this.displayIncome = startIncome + (targetIncome - startIncome) * eased;
      if (step >= totalSteps) {
        clearInterval(this.countTimer);
        this.countTimer = -1;
        this.displayExpense = targetExpense;
        this.displayIncome = targetIncome;
      }
    }, stepMs);
  }

  async loadStats(): Promise<void> {
    // 跨月跟随统一入口（切入/tick 已查过时此处为无操作：选择已是新当月）
    this.checkMonthRollover();
    const seq: number = ++this.loadSeq;
    this.isLoading = true;
    try {
      const records: Record[] = await this.db.getAllRecords();
      // 切换周期会连续触发 loadStats：旧请求若晚返回，直接丢弃，
      // 否则界面排行与 selectedKey 会属于不同周期，下钻条件随之错位。
      if (seq !== this.loadSeq) {
        return;
      }
      this.allRecords = records;
      this.rebuildPickers();
      this.syncSelectedKey();
      const prefix: string = this.selectedKey;
      const inPeriod: Record[] = prefix.length > 0
        ? this.allRecords.filter((r: Record): boolean => r.date.startsWith(prefix))
        : this.allRecords;

      this.periodTitle = this.keyLabel(prefix);
      this.lastCurrentMonthKey = this.currentMonthKey();
      this.statsDirty = false;

      // v15 area5 L1：整数分累加，与明细小计/结余框同口径，不再浮点直加差 0.01
      let incomeCents: number = 0;
      let expenseCents: number = 0;
      for (const r of inPeriod) {
        const cents: number = Math.round(r.amount * 100);
        if (r.type === 'income') {
          incomeCents += cents;
        } else {
          expenseCents += cents;
        }
      }
      this.periodRecords = inPeriod;
      this.totalExpense = expenseCents / 100;
      this.totalIncome = incomeCents / 100;
      this.animateNumbers();
      this.categoryStatsPeriod = prefix;
      this.expandedCategory = '';
      this.categoryStats = this.buildCategoryStats(
        inPeriod.filter((r: Record): boolean => r.type === this.rankType), this.rankType);
      // v6：一次遍历聚合出各月收支，趋势与对比共用，不再额外查库
      this.buildMonthTotals();
      this.buildTrendPoints();
      this.comparison = this.computeComparison();

      if (this.drawTimer >= 0) {
        clearTimeout(this.drawTimer);
      }
      this.drawTimer = setTimeout(() => {
        this.drawTimer = -1;
        this.drawRingChart();
        this.drawTrendChart();
      }, 100);
    } catch (err) {
      if (seq === this.loadSeq) {
        console.error(`统计页数据加载失败: ${JSON.stringify(err)}`);
      }
    } finally {
      if (seq === this.loadSeq) {
        this.isLoading = false;
      }
    }
  }

  /**
   * 构建分类统计数据
   */
  private buildCategoryStats(records: Record[], type: string): CategoryStat[] {
    // v15 area5 L1：按整数分聚合，amount/percent 由分值换算
    const categoryMap: Map<string, number> = new Map();
    // v19：分类 → 明细名 → [分, 笔数]（用两个 Map 避免元组类型）
    const detailCents: Map<string, Map<string, number>> = new Map();
    const detailCounts: Map<string, Map<string, number>> = new Map();
    let totalCents: number = 0;

    for (const record of records) {
      const cents: number = Math.round(record.amount * 100);
      const current: number = categoryMap.get(record.category) || 0;
      categoryMap.set(record.category, current + cents);
      totalCents += cents;
      const detailName: string = record.detail !== undefined && record.detail !== null
        ? record.detail.trim() : '';
      let centsMap: Map<string, number> | undefined = detailCents.get(record.category);
      let countMap: Map<string, number> | undefined = detailCounts.get(record.category);
      if (centsMap === undefined || countMap === undefined) {
        centsMap = new Map();
        countMap = new Map();
        detailCents.set(record.category, centsMap);
        detailCounts.set(record.category, countMap);
      }
      centsMap.set(detailName, (centsMap.get(detailName) || 0) + cents);
      countMap.set(detailName, (countMap.get(detailName) || 0) + 1);
    }

    const stats: CategoryStat[] = [];
    const typeCategories: CategoryItem[] = getCategoriesByType(type === 'income' ? 'income' : 'expense');

    categoryMap.forEach((cents: number, category: string) => {
      const catItem: CategoryItem | undefined = typeCategories.find(c => c.name === category);
      const stat: CategoryStat = new CategoryStat();
      stat.name = category;
      stat.type = type;
      stat.icon = catItem ? catItem.icon : '📋';
      stat.amount = cents / 100;
      stat.percent = totalCents > 0 ? (cents / totalCents) * 100 : 0;
      // v19：明细排行（占分类百分比，金额降序，同额按笔数）
      const centsMap: Map<string, number> | undefined = detailCents.get(category);
      const countMap: Map<string, number> | undefined = detailCounts.get(category);
      const details: DetailStat[] = [];
      if (centsMap !== undefined && countMap !== undefined) {
        centsMap.forEach((dCents: number, dName: string) => {
          const d: DetailStat = new DetailStat();
          d.name = dName;
          d.amount = dCents / 100;
          d.percent = cents > 0 ? (dCents / cents) * 100 : 0;
          d.count = countMap.get(dName) || 0;
          details.push(d);
        });
      }
      details.sort((a: DetailStat, b: DetailStat) =>
        b.amount !== a.amount ? b.amount - a.amount : b.count - a.count);
      stat.details = details;
      stats.push(stat);
    });

    stats.sort((a: CategoryStat, b: CategoryStat) => b.amount - a.amount);
    // 颜色按金额排行顺序分配（金额最大的拿第一个颜色），与环形图绘制顺序一致
    stats.forEach((s: CategoryStat, i: number) => {
      s.color = i === 0 ? accentOf(this.themeAccent) : (i === 1 ? accent2Of(this.themeAccent) : RING_COLORS[i % RING_COLORS.length]);
    });
    return stats;
  }

  /** v19：切换排行收支类型（内存重算 + 重画环图，不查库；展开态清掉避免跨类型残留） */
  private switchRankType(type: string): void {
    if (type !== 'expense' && type !== 'income') {
      return;
    }
    if (this.rankType === type) {
      return;
    }
    this.rankType = type;
    this.expandedCategory = '';
    this.categoryStats = this.buildCategoryStats(
      this.periodRecords.filter((r: Record): boolean => r.type === type), type);
    if (this.drawTimer >= 0) {
      clearTimeout(this.drawTimer);
    }
    this.drawTimer = setTimeout(() => {
      this.drawTimer = -1;
      this.drawRingChart();
    }, 50);
  }

  /**
   * v21：展开/收起分类明细排行（单开）。
   * 展开时上方已展开项同时收起会让本行上移出视口，旧行为焦点不跟随。
   * 改为展开后等一帧重排（onAreaChange 回报新位置），再把本行头
   * 平滑滚动到视口顶部（留 8vp），明细紧随其下完整可见。
   * 收起自身不滚动，视口保持原地。
   */
  private toggleExpandedCategory(name: string): void {
    if (this.expandedCategory === name) {
      this.expandedCategory = '';
      this.anchorSeq++;
      return;
    }
    this.expandedCategory = name;
    const seq: number = ++this.anchorSeq;
    if (this.anchorTimer >= 0) {
      clearTimeout(this.anchorTimer);
    }
    // 90ms 等收起+展开重排与 onAreaChange 落定；位置未就绪再补一次
    this.anchorTimer = setTimeout(() => {
      this.anchorTimer = -1;
      if (!this.anchorExpandedToTop(name, seq)) {
        this.anchorTimer = setTimeout(() => {
          this.anchorTimer = -1;
          this.anchorExpandedToTop(name, seq);
        }, 90);
      } else {
        // 滚动动画结束后校正一次：防重排时序误差留下的残余偏移
        this.anchorTimer = setTimeout(() => {
          this.anchorTimer = -1;
          this.anchorExpandedToTop(name, seq);
        }, 400);
      }
    }, 90);
  }

  /** 把已展开分类行头滚到视口顶部；位置未实测到返回 false 待重试 */
  private anchorExpandedToTop(name: string, seq: number): boolean {
    if (seq !== this.anchorSeq || this.expandedCategory !== name) {
      return true;
    }
    const headerY: number | undefined = this.rankHeaderGlobalY.get(name);
    if (headerY === undefined || this.statsViewportTop < 0) {
      return false;
    }
    const delta: number = headerY - this.statsViewportTop - 8;
    if (Math.abs(delta) > 4) {
      const target: number = Math.max(0, this.statsScroller.currentOffset().yOffset + delta);
      this.statsScroller.scrollTo({ xOffset: 0, yOffset: target, animation: true });
    }
    return true;
  }

  /** v6：把“YYYY-MM”平移 delta 个月（处理 1 月↔去年 12 月的跨年边界） */
  private shiftMonthKey(key: string, delta: number): string {
    const parts: string[] = key.split('-');
    if (parts.length !== 2) {
      return '';
    }
    const year: number = parseInt(parts[0]);
    const month: number = parseInt(parts[1]);
    if (Number.isNaN(year) || Number.isNaN(month) || month < 1 || month > 12) {
      return '';
    }
    const total: number = year * 12 + (month - 1) + delta;
    const newYear: number = Math.floor(total / 12);
    const newMonth: number = total - newYear * 12 + 1;
    return `${newYear}-${String(newMonth).padStart(2, '0')}`;
  }

  /** v6：某年某月共多少天（month 为 1–12） */
  private daysInMonthOf(year: number, month: number): number {
    return new Date(year, month, 0).getDate();
  }

  /** v6：一次遍历 allRecords，按月聚合收支（趋势与对比共用，不再额外查库） */
  private buildMonthTotals(): void {
    const totals: Map<string, MonthTotal> = new Map();
    for (const r of this.allRecords) {
      const key: string = r.date.substring(0, 7);
      if (key.length !== 7) {
        continue;
      }
      let t: MonthTotal | undefined = totals.get(key);
      if (t === undefined) {
        t = new MonthTotal();
        totals.set(key, t);
      }
      // v15 area5 L1：整数分累加，趋势/对比与总览同口径
      const cents: number = Math.round(r.amount * 100);
      if (r.type === 'income') {
        t.incomeCents += cents;
        t.income = t.incomeCents / 100;
      } else {
        t.expenseCents += cents;
        t.expense = t.expenseCents / 100;
      }
    }
    this.monthTotals = totals;
  }

  /** v6：按当前 trendWindow 生成趋势点（锚定本月往前数，无记录的月份补 0，不跳过） */
  private buildTrendPoints(): void {
    const now: Date = new Date();
    const currentKey: string = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}`;
    const points: MonthTrendPoint[] = [];
    let maxValue: number = 0;
    for (let i: number = this.trendWindow - 1; i >= 0; i--) {
      const key: string = this.shiftMonthKey(currentKey, -i);
      if (key.length === 0) {
        continue;
      }
      const t: MonthTotal | undefined = this.monthTotals.get(key);
      const p: MonthTrendPoint = new MonthTrendPoint();
      p.key = key;
      p.label = `${parseInt(key.substring(5, 7))}月`;
      p.expense = t !== undefined ? t.expense : 0;
      p.income = t !== undefined ? t.income : 0;
      p.isCurrent = key === currentKey;
      points.push(p);
      maxValue = Math.max(maxValue, p.expense, p.income);
    }
    this.trendPoints = points;
    this.trendMax = maxValue;
  }

  /** v6：切换趋势窗口（6 / 12 个月），只重算内存数据并重画，不查库 */
  private switchTrendWindow(window: number): void {
    if (window !== 6 && window !== 12) {
      return;
    }
    if (this.trendWindow === window) {
      return;
    }
    this.trendWindow = window;
    this.buildTrendPoints();
    if (this.trendDrawTimer >= 0) {
      clearTimeout(this.trendDrawTimer);
    }
    this.trendDrawTimer = setTimeout(() => {
      this.trendDrawTimer = -1;
      this.drawTrendChart();
    }, 50);
  }

  /** v6：百分比变化（本期 vs 上期）；上期无数据或为 0 时返回 null，界面显示“—” */
  private pctChange(current: number, previous: number | undefined): number | null {
    if (previous === undefined || previous <= 0) {
      return null;
    }
    return ((current - previous) / previous) * 100;
  }

  /** v6：按当前选中的月份算对比数据；仅按月维度有意义，其他维度返回空数据 */
  private computeComparison(): ComparisonData {
    const result: ComparisonData = new ComparisonData();
    if (this.dimension !== 'month' || this.selectedKey.length !== 7) {
      return result;
    }
    const parts: string[] = this.selectedKey.split('-');
    const year: number = parseInt(parts[0]);
    const month: number = parseInt(parts[1]);
    if (Number.isNaN(year) || Number.isNaN(month)) {
      return result;
    }
    const now: Date = new Date();
    const currentKey: string = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}`;
    result.isCurrentMonth = this.selectedKey === currentKey;
    result.daysInMonth = this.daysInMonthOf(year, month);
    result.daysElapsed = result.isCurrentMonth ? now.getDate() : result.daysInMonth;

    const cur: MonthTotal | undefined = this.monthTotals.get(this.selectedKey);
    const curExpense: number = cur !== undefined ? cur.expense : 0;
    const curIncome: number = cur !== undefined ? cur.income : 0;

    const prevKey: string = this.shiftMonthKey(this.selectedKey, -1);
    const prev: MonthTotal | undefined = prevKey.length > 0 ? this.monthTotals.get(prevKey) : undefined;
    const momE: number | null = this.pctChange(curExpense, prev !== undefined ? prev.expense : undefined);
    if (momE !== null) {
      result.momExpense = momE;
      result.hasMomExpense = true;
    }
    const momI: number | null = this.pctChange(curIncome, prev !== undefined ? prev.income : undefined);
    if (momI !== null) {
      result.momIncome = momI;
      result.hasMomIncome = true;
    }

    const yoyKey: string = `${year - 1}-${String(month).padStart(2, '0')}`;
    const yoy: MonthTotal | undefined = this.monthTotals.get(yoyKey);
    const yoyE: number | null = this.pctChange(curExpense, yoy !== undefined ? yoy.expense : undefined);
    if (yoyE !== null) {
      result.yoyExpense = yoyE;
      result.hasYoyExpense = true;
    }
    const yoyI: number | null = this.pctChange(curIncome, yoy !== undefined ? yoy.income : undefined);
    if (yoyI !== null) {
      result.yoyIncome = yoyI;
      result.hasYoyIncome = true;
    }

    result.dailyAvgExpense = result.daysElapsed > 0 ? curExpense / result.daysElapsed : 0;
    result.forecastExpense = result.isCurrentMonth ? result.dailyAvgExpense * result.daysInMonth : 0;
    return result;
  }

  /** v6：百分比格式化（+12.3% / -5.0% / 0.0%） */
  private formatPct(pct: number): string {
    const v: number = Math.abs(pct) < 0.05 ? 0 : pct;
    const sign: string = v > 0 ? '+' : '';
    return `${sign}${v.toFixed(1)}%`;
  }

  /**
   * 绘制环形图
   */
  private drawRingChart(): void {
    const ctx: CanvasRenderingContext2D = this.ringContext;
    const centerX: number = 160;
    const centerY: number = 160;
    const outerRadius: number = 130;
    const innerRadius: number = 85;
    const lineWidth: number = outerRadius - innerRadius;

    // v15 area4 L7：空态 UI 显示占位卡、根本不挂 Canvas，旧的灰环+canvasRingBg
    // 深浅色机制永远画不出来，整套删除；空数据时只清画布（定时器可能在空态触发）。
    // 非空环色为固定 hex、深浅模式同色，切模式/切 Tab 由 loadStats+onReady 重绘即可。
    ctx.clearRect(0, 0, 320, 320);
    if (this.categoryStats.length === 0) {
      return;
    }
    ctx.lineCap = 'round';

    let totalCents: number = 0;
    for (const stat of this.categoryStats) {
      totalCents += Math.round(stat.amount * 100);
    }

    let startAngle: number = -Math.PI / 2;

    for (let i: number = 0; i < this.categoryStats.length; i++) {
      const stat: CategoryStat = this.categoryStats[i];
      const sweepAngle: number = totalCents > 0 ?
        (Math.round(stat.amount * 100) / totalCents) * 2 * Math.PI : 0;

      ctx.beginPath();
      ctx.arc(centerX, centerY, (outerRadius + innerRadius) / 2, startAngle, startAngle + sweepAngle);
      ctx.strokeStyle = stat.color;
      ctx.lineWidth = lineWidth;
      ctx.stroke();

      startAngle += sweepAngle;
    }
  }

  /**
   * v6：绘制月度趋势柱状图（支出红柱 + 收入绿柱，每月一组）
   * 月份标签用 ArkUI Text 画在 Canvas 下方，不走 Canvas 字体接口；
   * Canvas 只画矩形与基线。颜色用十六进制字面量（Canvas 不接受 $r 资源）。
   */
  private drawTrendChart(): void {
    const ctx: CanvasRenderingContext2D = this.trendContext;
    const width: number = 320;
    const height: number = 160;
    ctx.clearRect(0, 0, width, height);
    const points: MonthTrendPoint[] = this.trendPoints;
    const baseY: number = height - 1;
    if (points.length === 0 || this.trendMax <= 0) {
      // 无数据：只画一条基线，空态文字由 UI 层显示
      ctx.fillStyle = 'rgba(142,142,147,0.4)';
      ctx.fillRect(0, baseY, width, 1);
      return;
    }
    const topPad: number = 8;
    const maxBarHeight: number = height - topPad - 2;
    const groupWidth: number = width / points.length;
    const barWidth: number = points.length > 6 ? 9 : 16;
    const barGap: number = 2;
    for (let i: number = 0; i < points.length; i++) {
      const p: MonthTrendPoint = points[i];
      const groupX: number = i * groupWidth;
      const pairWidth: number = barWidth * 2 + barGap;
      const startX: number = groupX + (groupWidth - pairWidth) / 2;
      const expenseHeight: number = (p.expense / this.trendMax) * maxBarHeight;
      const incomeHeight: number = (p.income / this.trendMax) * maxBarHeight;
      ctx.fillStyle = '#E5484D';
      ctx.fillRect(startX, baseY - expenseHeight, barWidth, expenseHeight);
      ctx.fillStyle = '#22A06B';
      ctx.fillRect(startX + barWidth + barGap, baseY - incomeHeight, barWidth, incomeHeight);
    }
    ctx.fillStyle = 'rgba(142,142,147,0.4)';
    ctx.fillRect(0, baseY, width, 1);
  }

  build() {
    Column() {
      // 维度 + 周期选择器
      this.buildPeriodSelector();

      Scroll(this.statsScroller) {
        Column() {
          // 周期总览
          this.buildMonthlyOverview();

          // v6：月度对比（仅按月维度）
          if (this.dimension === 'month') {
            this.buildComparisonRow();
          }

          // v6：月度趋势（近 6 / 12 个月，锚定本月）
          this.buildTrendArea();

          // 环形图
          this.buildRingArea();

          // 分类排行榜
          this.buildCategoryRanking();

          // 底部留白，避免悬浮导航条（约 62vp）遮盖分类排行榜末项
          Blank().height(fh(88, this.fontScale));
        }
        .width('100%')
        // v15 area4 L1 / area5 M12A：加载中把旧周期数据置灰，不冒充新周期
        .opacity(this.isLoading ? 0.55 : 1);
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .onAreaChange((oldArea: Area, newArea: Area) => {
        this.statsViewportTop = newArea.globalPosition.y as number;
      });
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
  }

  /** 维度切换 + 周期下拉 */
  @Builder
  buildPeriodSelector() {
    Column() {
      // 维度分段控件：整体槽 + 选中滑块，三段等宽
      Row() {
        ForEach(this.dimOptions, (item: DimOption) => {
          Text(item.label)
            .fontSize(fs(13, this.fontScale))
            .fontWeight(this.dimension === item.key ? FontWeight.Bold : FontWeight.Normal)
            .fontColor(this.dimension === item.key ? Color.White : $r('app.color.text_secondary'))
            .backgroundColor(this.dimension === item.key ?
              accentOf(this.themeAccent) : Color.Transparent)
            .textAlign(TextAlign.Center)
            .borderRadius(15)
            .padding({ top: 8, bottom: 8 })
            .layoutWeight(1)
            .onClick(() => { this.switchDimension(item.key); });
        });
      }
      .width('100%')
      .padding(3)
      .backgroundColor($r('app.color.surface_secondary'))
      .borderRadius(18)
      .margin({ top: 10, bottom: 10 });

      // 年 / 月 / 日 三个下拉框放同一行
      // Select 按钮文字由 value() 决定，用 $$ 双向绑定，外部改状态即可反显
      Row() {
        if (this.yearKeys.length > 0) {
          Select(this.yearLabels.map((label: string): SelectOption => ({ value: label })))
            .selected($$this.yearSelectedIndex)
            .value($$this.yearValue)
            .font({ size: fs(14, this.fontScale) })
            .fontColor($r('app.color.text_primary'))
            .backgroundColor($r('app.color.card_background'))
            .borderRadius(12)
            .layoutWeight(1)
            .height(fh(38, this.fontScale))
            .onSelect((index: number) => { this.onYearSelected(index); });
        }

        if (this.dimension !== 'year' && this.monthKeys.length > 0) {
          Select(this.monthLabels.map((label: string): SelectOption => ({ value: label })))
            .selected($$this.monthSelectedIndex)
            .value($$this.monthValue)
            .font({ size: fs(14, this.fontScale) })
            .fontColor($r('app.color.text_primary'))
            .backgroundColor($r('app.color.card_background'))
            .borderRadius(12)
            .layoutWeight(1)
            .height(fh(38, this.fontScale))
            .margin({ left: 8 })
            .onSelect((index: number) => { this.onMonthSelected(index); });
        }

        if (this.dimension === 'day' && this.dayKeys.length > 0) {
          Select(this.dayLabels.map((label: string): SelectOption => ({ value: label })))
            .selected($$this.daySelectedIndex)
            .value($$this.dayValue)
            .font({ size: fs(14, this.fontScale) })
            .fontColor($r('app.color.text_primary'))
            .backgroundColor($r('app.color.card_background'))
            .borderRadius(12)
            .layoutWeight(1)
            .height(fh(38, this.fontScale))
            .margin({ left: 8 })
            .onSelect((index: number) => { this.onDaySelected(index); });
        }
      }
      .width('100%');
    }
    .width('100%')
    .padding({ left: 16, right: 16 });
  }

  /**
   * 周期总览卡片
   */
  @Builder
  buildMonthlyOverview() {
    Stack() {
      Column()
        .width('100%')
        .height(112)
        .borderRadius(RADIUS_CARD_LARGE)
        .linearGradient({
          direction: GradientDirection.RightBottom,
          colors: [[accentDeepOf(this.themeAccent), 0], [$r('app.color.dark_card_background'), 0.6], ['#12121F', 1]]
        });

      Row()
        .width(140)
        .height(140)
        .borderRadius(70)
        .backgroundColor(accent2Of(this.themeAccent))
        .opacity(0.32)
        .position({ x: 240, y: -70 });

      Row() {
        Column() {
          Text('总支出')
            .fontSize(fs(12, this.fontScale))
            .fontColor($r('app.color.text_on_dark_secondary'))
            .margin({ bottom: 4 });
          Text(this.maskedAmount(this.displayExpense))
            .fontSize(fs(24, this.fontScale))
            .minFontSize(14)
            .maxFontSize(24)
            .maxLines(1)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.expense_red'));
        }
        .alignItems(HorizontalAlign.Center)
        .layoutWeight(1);

        Divider().vertical(true).height(fh(40, this.fontScale)).color($r('app.color.divider_on_dark'));

        Column() {
          Text('总收入')
            .fontSize(fs(12, this.fontScale))
            .fontColor($r('app.color.text_on_dark_secondary'))
            .margin({ bottom: 4 });
          Text(this.maskedAmount(this.displayIncome))
            .fontSize(fs(24, this.fontScale))
            .minFontSize(14)
            .maxFontSize(24)
            .maxLines(1)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.income_green'));
        }
        .alignItems(HorizontalAlign.Center)
        .layoutWeight(1);

        Divider().vertical(true).height(fh(40, this.fontScale)).color($r('app.color.divider_on_dark'));

        Column() {
          Text('结余')
            .fontSize(fs(12, this.fontScale))
            .fontColor($r('app.color.text_on_dark_secondary'))
            .margin({ bottom: 4 });
          Text(this.maskedAmount(this.displayIncome - this.displayExpense))
            .fontSize(fs(24, this.fontScale))
            .minFontSize(14)
            .maxFontSize(24)
            .maxLines(1)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_on_dark'));
        }
        .alignItems(HorizontalAlign.Center)
        .layoutWeight(1);
      }
      .width('100%')
      .height(112)
      .padding({ left: 12, right: 12 });
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 4 })
    .borderRadius(RADIUS_CARD_LARGE)
    .clip(true)
    .shadow({ radius: 16, color: $r('app.color.shadow_color'), offsetY: 6 });
  }

  /**
   * v6：月度对比卡（仅按月维度）
   * 环比 / 同比看支出与收入的变化（支出多了标红、少了标绿；收入反之），
   * 日均看当月每天平均花多少；本月另附一行“按当前速度，月底预计支出”。
   * 上期无数据或为 0 时显示“—”，不做除零运算。
   */
  @Builder
  buildComparisonRow() {
    Column() {
      Row() {
        // 环比
        Column() {
          Text('环比')
            .fontSize(fs(11, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .margin({ bottom: 2 });
          Text(this.comparison.hasMomExpense ? this.formatPct(this.comparison.momExpense) : '—')
            .fontSize(fs(16, this.fontScale))
            .fontWeight(FontWeight.Bold)
            .fontColor(!this.comparison.hasMomExpense ? $r('app.color.text_secondary') :
              (this.comparison.momExpense > 0 ? $r('app.color.expense_red') : $r('app.color.income_green')));
          Text(this.comparison.hasMomIncome ? `收入 ${this.formatPct(this.comparison.momIncome)}` : '收入 —')
            .fontSize(fs(11, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 2 });
        }
        .alignItems(HorizontalAlign.Center)
        .layoutWeight(1);

        Divider().vertical(true).height(fh(36, this.fontScale)).color($r('app.color.divider'));

        // 同比
        Column() {
          Text('同比')
            .fontSize(fs(11, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .margin({ bottom: 2 });
          Text(this.comparison.hasYoyExpense ? this.formatPct(this.comparison.yoyExpense) : '—')
            .fontSize(fs(16, this.fontScale))
            .fontWeight(FontWeight.Bold)
            .fontColor(!this.comparison.hasYoyExpense ? $r('app.color.text_secondary') :
              (this.comparison.yoyExpense > 0 ? $r('app.color.expense_red') : $r('app.color.income_green')));
          Text(this.comparison.hasYoyIncome ? `收入 ${this.formatPct(this.comparison.yoyIncome)}` : '收入 —')
            .fontSize(fs(11, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 2 });
        }
        .alignItems(HorizontalAlign.Center)
        .layoutWeight(1);

        Divider().vertical(true).height(fh(36, this.fontScale)).color($r('app.color.divider'));

        // 日均支出
        Column() {
          Text('日均支出')
            .fontSize(fs(11, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .margin({ bottom: 2 });
          Text(this.maskedAmount(this.comparison.dailyAvgExpense))
            .fontSize(fs(16, this.fontScale))
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis });
          Text(this.comparison.isCurrentMonth ?
            `本月已过 ${this.comparison.daysElapsed} 天` : `共 ${this.comparison.daysInMonth} 天`)
            .fontSize(fs(11, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 2 });
        }
        .alignItems(HorizontalAlign.Center)
        .layoutWeight(1);
      }
      .width('100%');

      // 本月才有“月底预计”：按当前日均 × 本月天数
      if (this.comparison.isCurrentMonth) {
        Row() {
          Text('按当前速度，月底预计支出 ')
            .fontSize(fs(12, this.fontScale))
            .fontColor($r('app.color.text_secondary'));
          Text(this.maskedAmount(this.comparison.forecastExpense))
            .fontSize(fs(12, this.fontScale))
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'));
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .margin({ top: 10 });
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(RADIUS_CARD)
    .border({ width: 1, color: $r('app.color.border_soft') })
    .shadow({ radius: 12, color: $r('app.color.shadow_color'), offsetY: 4 })
    .margin({ left: 16, right: 16, top: 4, bottom: 4 });
  }

  /**
   * v6：月度趋势卡（近 6 / 12 个月收支柱状图，锚定本月）
   * 放在总览与对比之下、环形图之上：先看本月怎么样，再看最近一年怎么走，
   * 最后看本月钱花在了哪些分类上。
   */
  @Builder
  buildTrendArea() {
    Column() {
      Row() {
        Column() {
          Text('收支趋势')
            .fontSize(fs(16, this.fontScale))
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'));
          // v15 area5 L4：趋势恒锚定近 N 个月截至本月，不随所选周期走，标明口径防误读
          Text(`近${this.trendWindow}个月 · 截至本月`)
            .fontSize(fs(11, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 2 });
        }
        .alignItems(HorizontalAlign.Start);

        Blank();

        // 6 / 12 个月切换
        Text('近6个月')
          .fontSize(fs(12, this.fontScale))
          .fontWeight(this.trendWindow === 6 ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(this.trendWindow === 6 ? Color.White : $r('app.color.text_secondary'))
          .backgroundColor(this.trendWindow === 6 ?
            accentOf(this.themeAccent) : $r('app.color.surface_secondary'))
          .borderRadius(14)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .margin({ right: 6 })
          .onClick(() => { this.switchTrendWindow(6); });
        Text('近12个月')
          .fontSize(fs(12, this.fontScale))
          .fontWeight(this.trendWindow === 12 ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(this.trendWindow === 12 ? Color.White : $r('app.color.text_secondary'))
          .backgroundColor(this.trendWindow === 12 ?
            accentOf(this.themeAccent) : $r('app.color.surface_secondary'))
          .borderRadius(14)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .onClick(() => { this.switchTrendWindow(12); });
      }
      .width('100%');

      // 图例 + 峰值
      Row() {
        Row()
          .width(8)
          .height(8)
          .borderRadius(4)
          .backgroundColor('#E5484D');
        Text('支出')
          .fontSize(fs(11, this.fontScale))
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 4, right: 12 });
        Row()
          .width(8)
          .height(8)
          .borderRadius(4)
          .backgroundColor('#22A06B');
        Text('收入')
          .fontSize(fs(11, this.fontScale))
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 4 });

        Blank();

        Text(this.trendMax > 0 ? (this.hideAmount ? '最高 ¥ ****' : `最高 ¥${this.formatAmount(this.trendMax)}`) : '')
          .fontSize(fs(11, this.fontScale))
          .fontColor($r('app.color.text_secondary'));
      }
      .width('100%')
      .margin({ top: 10, bottom: 4 });

      if (this.trendMax <= 0) {
        Column() {
          Text('📊')
            .fontSize(fs(48, this.fontScale))
            .margin({ bottom: 8 });
          Text(this.isLoading ? '加载中…' : '暂无趋势数据')
            .fontSize(fs(14, this.fontScale))
            .fontColor($r('app.color.text_secondary'));
        }
        .width('100%')
        .height(160)
        .justifyContent(FlexAlign.Center);
      } else {
        Canvas(this.trendContext)
          .width(320)
          .height(160)
          .backgroundColor(Color.Transparent)
          // v15 area4 M1 / area5 M15：节点在空/非空分支间销毁重建时，onReady 补绘，
          // 不只靠 setTimeout 猜就绪时机（定时器保留，双触发）
          .onReady(() => { this.drawTrendChart(); });

        // 月份标签（Canvas 下方，用 ArkUI Text 画，不走 Canvas 字体接口）
        Row() {
          ForEach(this.trendPoints, (p: MonthTrendPoint) => {
            Text(p.label)
              .fontSize(fs(10, this.fontScale))
              .fontWeight(p.isCurrent ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(p.isCurrent ? accentOf(this.themeAccent) : $r('app.color.text_secondary'))
              .layoutWeight(1)
              .textAlign(TextAlign.Center);
          }, (p: MonthTrendPoint) => p.key + (p.isCurrent ? '|current' : ''));
        }
        .width(320)
        .margin({ top: 2 });
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(RADIUS_CARD)
    .border({ width: 1, color: $r('app.color.border_soft') })
    .shadow({ radius: 12, color: $r('app.color.shadow_color'), offsetY: 4 })
    .margin({ left: 16, right: 16, top: 8, bottom: 4 });
  }

  /**
   * 环形图区域
   */
  @Builder
  buildRingArea() {
    Column() {
      Text(this.periodTitle + (this.rankType === 'income' ? ' 收入分布' : ' 支出分布'))
        .fontSize(fs(16, this.fontScale))
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .margin({ top: 12, bottom: 8 });

      if (this.categoryStats.length === 0) {
        Column() {
          Text('📊')
            .fontSize(fs(48, this.fontScale))
            .margin({ bottom: 8 });
          Text(this.isLoading ? '加载中…' : (this.rankType === 'income' ? '该周期暂无收入记录' : '该周期暂无支出记录'))
            .fontSize(fs(14, this.fontScale))
            .fontColor($r('app.color.text_secondary'));
        }
        .width('100%')
        .height(220)
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.card_background'))
        .borderRadius(RADIUS_CARD)
        .border({ width: 1, color: $r('app.color.border_soft') })
        .shadow({ radius: 12, color: $r('app.color.shadow_color'), offsetY: 4 });
      } else {
        Stack() {
          Canvas(this.ringContext)
            .width(320)
            .height(320)
            .backgroundColor(Color.Transparent)
            .onReady(() => { this.drawRingChart(); });

          Column() {
            Text(this.rankType === 'income' ? '总收入' : '总支出')
              .fontSize(fs(12, this.fontScale))
              .fontColor($r('app.color.text_secondary'));
            Text(this.maskedAmount(this.rankType === 'income' ? this.totalIncome : this.totalExpense))
              .fontSize(fs(20, this.fontScale))
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis });
          }
          .width(140)
          .position({ x: '50%', y: '50%' })
          .markAnchor({ x: '50%', y: '50%' });
        }
        .width('100%')
        .height(320)
        .backgroundColor($r('app.color.card_background'))
        .borderRadius(RADIUS_CARD)
        .border({ width: 1, color: $r('app.color.border_soft') })
        .shadow({ radius: 12, color: $r('app.color.shadow_color'), offsetY: 4 });
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 12 });
  }

  /**
   * v19 分类排行榜：支出/收入切换 + 分类行展开明细排行 + 双下钻。
   * 手势区分：点分类行主体 = 下钻该分类全部记录；点右侧 ⌄ = 展开/收起
   * 该分类的明细排行；点明细行 = 下钻到「项目·明细」筛选。
   */
  @Builder
  buildCategoryRanking() {
    Column() {
      Column() {
        // 标题 + 支出/收入分段切换
        Row() {
          Text(this.rankType === 'income' ? '收入分类排行' : '支出分类排行')
            .fontSize(fs(16, this.fontScale))
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'));

          Blank();

          Row() {
            Text('支出')
              .fontSize(fs(13, this.fontScale))
              .fontWeight(this.rankType === 'expense' ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.rankType === 'expense' ? Color.White : $r('app.color.text_secondary'))
              .backgroundColor(this.rankType === 'expense' ?
                accentOf(this.themeAccent) : Color.Transparent)
              .borderRadius(15)
              .padding({ left: 13, right: 13, top: 6, bottom: 6 })
              .onClick(() => { this.switchRankType('expense'); });
            Text('收入')
              .fontSize(fs(13, this.fontScale))
              .fontWeight(this.rankType === 'income' ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.rankType === 'income' ? Color.White : $r('app.color.text_secondary'))
              .backgroundColor(this.rankType === 'income' ?
                $r('app.color.income_green') : Color.Transparent)
              .borderRadius(15)
              .padding({ left: 13, right: 13, top: 6, bottom: 6 })
              .onClick(() => { this.switchRankType('income'); });
          }
          .backgroundColor($r('app.color.surface_secondary'))
          .borderRadius(18)
          .padding(3);
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ left: 16, right: 14, top: 14 });

        // 操作提示
        Text('点分类看全部记录 · 点 ▾ 展开明细排行 · 点明细行下钻')
          .fontSize(fs(11, this.fontScale))
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 16, right: 14 })
          .margin({ top: 3, bottom: 8 });

        Column() {
          // key 带内容签名 + 展开态 + 明细签名：切周期/类型/展开时必重建，不残留旧行
          ForEach(this.categoryStats, (stat: CategoryStat, index: number) => {
            this.buildRankItem(stat, index);
          }, (stat: CategoryStat, index: number) =>
            `${stat.name}|${stat.type}|${stat.icon}|${stat.amount.toFixed(2)}|` +
            `${stat.percent.toFixed(1)}|${stat.color}|${index}|${this.hideAmount ? 'h' : 's'}|` +
            `${this.expandedCategory === stat.name ? 'open' : 'closed'}|${stat.details.length}`);

          if (this.categoryStats.length === 0) {
            Text(this.isLoading ? '加载中…' :
              (this.rankType === 'income' ? '该周期暂无收入' : '暂无数据'))
              .fontSize(fs(14, this.fontScale))
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .padding({ top: 34, bottom: 36 })
              .textAlign(TextAlign.Center);
          }
        }
        .width('100%');
      }
      .width('100%')
      .backgroundColor($r('app.color.card_background'))
      .borderRadius(RADIUS_CARD)
      .border({ width: 1, color: $r('app.color.border_soft') })
      .shadow({ radius: 12, color: $r('app.color.shadow_color'), offsetY: 4 })
      .margin({ bottom: 4 });
    }
    .width('100%')
    .padding({ left: 16, right: 16 });
  }

  /** v19 排行单项：主体下钻分类，右侧 ▾ 展开明细排行，展开区明细行下钻明细 */
  @Builder
  buildRankItem(stat: CategoryStat, index: number) {
    Column() {
      Row() {
        Row() {
          // 名次徽章：固定 22 宽，保证各行名称列起点一致
          Text(`${index + 1}`)
            .fontSize(fs(12, this.fontScale))
            .fontWeight(FontWeight.Bold)
            .fontColor(index < 3 ? accentOf(this.themeAccent) : $r('app.color.text_secondary'))
            .backgroundColor(index < 3 ? accentSoftOf(this.themeAccent) : $r('app.color.surface_secondary'))
            .borderRadius(8)
            .width(22)
            .height(22)
            .textAlign(TextAlign.Center);

          // 分类图标固定 26 宽：不同 emoji 宽度不再把名称列挤歪
          Text(stat.icon)
            .fontSize(fs(18, this.fontScale))
            .width(26)
            .textAlign(TextAlign.Center)
            .margin({ left: 8, right: 8 });

          Column() {
            Row() {
              Text(categoryLabel(stat.name))
                .fontSize(fs(15, this.fontScale))
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1);

              Text(this.hideAmount ? '¥ ****' : '¥' + stat.amount.toFixed(2))
                .fontSize(fs(14, this.fontScale))
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary'))
                .margin({ left: 8 });
            }
            .width('100%');

            Row() {
              Row()
                .width(`${Math.min(stat.percent, 100)}%`)
                .height(6)
                .borderRadius(3)
                .backgroundColor(stat.color);
            }
            .width('100%')
            .height(6)
            .borderRadius(3)
            .backgroundColor($r('app.color.progress_track'))
            .margin({ top: 7 });

            // 占比居左、明细数居右：两端固定，不随文字长度漂移
            Row() {
              Text(stat.percent.toFixed(1) + '%')
                .fontSize(fs(11, this.fontScale))
                .fontColor($r('app.color.text_secondary'));
              Blank();
              Text(stat.details.length + ' 个明细')
                .fontSize(fs(11, this.fontScale))
                .fontColor($r('app.color.text_secondary'));
            }
            .width('100%')
            .margin({ top: 6 });
          }
          .layoutWeight(1);
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)
        .onClick(() => {
          const period: string = this.categoryStatsPeriod.length > 0 ?
            this.categoryStatsPeriod : this.selectedKey;
          this.onDrillDown(period, stat.name, stat.type, '');
        });

        // 展开/收起明细排行（与下钻手势分离，独立触控区）
        Text(this.expandedCategory === stat.name ? '▴' : '▾')
          .fontSize(fs(16, this.fontScale))
          .fontColor(this.expandedCategory === stat.name ?
            accentOf(this.themeAccent) : $r('app.color.text_secondary'))
          .width(32)
          .height(fh(36, this.fontScale))
          .textAlign(TextAlign.Center)
          .borderRadius(12)
          .backgroundColor(this.expandedCategory === stat.name ?
            $r('app.color.surface_secondary') : Color.Transparent)
          .margin({ left: 4 })
          .onClick(() => {
            this.toggleExpandedCategory(stat.name);
          });
      }
      .width('100%')
      .padding({ left: 16, right: 12, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)
      .onAreaChange((oldArea: Area, newArea: Area) => {
        this.rankHeaderGlobalY.set(stat.name, newArea.globalPosition.y as number);
      });

      if (this.expandedCategory === stat.name) {
        // 内嵌明细卡：左缩进到分类图标下方，右留 14；名称起点与父分类名称列对齐
        Column() {
          Column() {
            ForEach(stat.details, (d: DetailStat, dIndex: number) => {
              this.buildDetailRankItem(stat, d, dIndex);
            }, (d: DetailStat, dIndex: number) =>
              `${stat.name}|${d.name}|${d.amount.toFixed(2)}|${d.percent.toFixed(1)}|` +
              `${d.count}|${dIndex}|${this.hideAmount ? 'h' : 's'}`);
          }
          .width('100%')
          .backgroundColor($r('app.color.surface_secondary'))
          .borderRadius(14)
          .padding({ left: 8, right: 10, top: 2, bottom: 2 });
        }
        .width('100%')
        .padding({ left: 52, right: 14, bottom: 12 });
      }

      if (index < this.categoryStats.length - 1) {
        Row() {
          Divider()
            .strokeWidth(1)
            .color($r('app.color.divider'))
            .width('100%');
        }
        .width('100%')
        .padding({ left: 16, right: 16 });
      }
    }
    .width('100%');
  }

  /** v19 明细排行行：名称/占比/金额固定列宽对齐；未填明细桶下钻到分类全部 */
  @Builder
  buildDetailRankItem(stat: CategoryStat, d: DetailStat, dIndex: number) {
    Column() {
      Row() {
        // 名次列固定 14
        Text(`${dIndex + 1}`)
          .fontSize(fs(11, this.fontScale))
          .fontWeight(FontWeight.Bold)
          .fontColor(dIndex < 3 ? accentOf(this.themeAccent) : $r('app.color.text_secondary'))
          .width(14)
          .textAlign(TextAlign.Center);

        // 名称列（弹性省略）+ 笔数小字
        Row() {
          Text(d.name.length > 0 ? d.name : '未填明细')
            .fontSize(fs(13, this.fontScale))
            .fontColor(d.name.length > 0 ?
              $r('app.color.text_primary') : $r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);

          Text(`${d.count}笔`)
            .fontSize(fs(10, this.fontScale))
            .fontColor($r('app.color.text_light'))
            .margin({ left: 4 });
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)
        .margin({ left: 6 });

        // 占比列固定 48，右对齐：所有明细行的百分比落同一条竖线
        Text(d.percent.toFixed(1) + '%')
          .fontSize(fs(11, this.fontScale))
          .fontColor($r('app.color.text_secondary'))
          .width(48)
          .textAlign(TextAlign.End)
          .margin({ left: 4 });

        // 金额列固定 80，右对齐：所有明细行的金额落同一条竖线
        Text(this.hideAmount ? '¥ ****' : '¥' + d.amount.toFixed(2))
          .fontSize(fs(13, this.fontScale))
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .width(80)
          .textAlign(TextAlign.End)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 4 });
      }
      .width('100%')
      .alignItems(VerticalAlign.Center);

      // 进度条：左缩进 20（14 名次列 + 6 间距）与名称列起点对齐
      Row() {
        Row() {
          Row()
            .width(`${Math.min(d.percent, 100)}%`)
            .height(4)
            .borderRadius(2)
            .backgroundColor(stat.color)
            .opacity(0.8);
        }
        .width('100%')
        .height(4)
        .borderRadius(2)
        .backgroundColor($r('app.color.progress_track'));
      }
      .width('100%')
      .padding({ left: 20 })
      .margin({ top: 5 });
    }
    .width('100%')
    .padding({ top: 7, bottom: 7 })
    .onClick(() => {
      const period: string = this.categoryStatsPeriod.length > 0 ?
        this.categoryStatsPeriod : this.selectedKey;
      this.onDrillDown(period, stat.name, stat.type, d.name);
    });
  }

  /** v15 area4 M2：隐藏金额时统一遮罩（与 Index 的 ¥ **** 一致）；占比/百分比照常显示 */
  private maskedAmount(amount: number): string {
    return this.hideAmount ? '¥ ****' : '¥' + this.formatAmount(amount);
  }

  /** 格式化金额（千分位）：统一走 AmountUtil（保留负号，与 Index 同口径） */
  private formatAmount(amount: number): string {
    return formatAmountText(amount);
  }
}

/**
 * 统计页面（独立路由入口，保留顶部导航栏 ← 返回按钮）
 */
@Entry
@Component
struct StatsPage {
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  /** 已离开/正在退页：返回连点不二次 router.back() 弹掉下一层 */
  private leftPage: boolean = false;

  aboutToAppear(): void {
    this.leftPage = false;
  }

  onPageShow(): void {
    this.leftPage = false;
  }

  private goBack(): void {
    if (this.leftPage) {
      return;
    }
    this.leftPage = true;
    router.back();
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
        .width(40).height(fh(40, this.fontScale))
        .attributeModifier(new GlassIcon())
        .onClick(() => { this.goBack(); });

        Text('统计')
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

      StatsContent()
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
  }
}
