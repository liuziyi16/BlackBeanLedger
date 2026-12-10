import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { Record } from '../model/RecordModel';
import { RecordDatabase } from '../database/RecordDatabase';
import { DateUtil } from '../utils/DateUtil';
import { getCategoriesByType, CategoryItem, categoryLabel } from '../constants/CategoryConstants';
import { GlassIcon } from '../styles/GlassButton';
import { RADIUS_CARD_LARGE } from '../styles/DesignTokens';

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
  icon: string = '';
  amount: number = 0;
  percent: number = 0;
  color: string = '';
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
  @State totalExpense: number = 0;
  @State totalIncome: number = 0;
  /** 数字滚动动画显示值 */
  @State displayExpense: number = 0;
  @State displayIncome: number = 0;
  private countTimer: number = -1;
  /** 当前选中的主 Tab 索引（由外层 Index 传入），切到统计页时重播数字动画 */
  @Prop @Watch('onActiveTabChanged') activeTab: number = 0;
  @State categoryStats: CategoryStat[] = [];
  @State periodTitle: string = '';
  @State isLoading: boolean = true;
  /** Canvas 环形图空状态背景色（跟随深浅模式） */
  @State canvasRingBg: string = '#E0E0E0';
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
  /** 点击分类排行项下钻到明细：period=当前统计周期，category=分类名 */
  onDrillDown: (period: string, category: string) => void = () => {};

  aboutToAppear(): void {
    this.updateCanvasColor();
    this.initPeriods();
    this.loadStats();
  }

  onPageShow(): void {
    this.updateCanvasColor();
    this.loadStats();
  }

  onPageHide(): void {
    // 页面切后台/跳详情页时停掉数字滚动，避免继续刷 @State
    // （loadStats 里画环形图的 setTimeout 是匿名的、无 id，按原样保留）
    if (this.countTimer >= 0) {
      clearInterval(this.countTimer);
      this.countTimer = -1;
    }
  }

  /** 根据当前深浅模式更新 Canvas 使用的颜色值 */
  private updateCanvasColor(): void {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      this.canvasRingBg = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK ?
        '#3A3A3C' : '#E0E0E0';
    } catch (e) {
      this.canvasRingBg = '#E0E0E0';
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

  /** 重建年/月/日三级下拉选项，并修正当前选中值 */
  private rebuildPickers(): void {
    const dates: string[] = this.collectDates();

    // 年
    const yearSet: Set<string> = new Set<string>();
    for (const d of dates) {
      yearSet.add(d.substring(0, 4));
    }
    this.yearKeys = Array.from(yearSet).sort().reverse();
    if (this.yearKeys.indexOf(this.selectedYear) < 0) {
      this.selectedYear = this.yearKeys.length > 0 ? this.yearKeys[0] : '';
    }
    this.yearLabels = this.yearKeys.map((y: string): string => `${y}年`);

    // 月（属于当前年）
    const monthSet: Set<string> = new Set<string>();
    for (const d of dates) {
      if (d.substring(0, 4) === this.selectedYear) {
        monthSet.add(d.substring(5, 7));
      }
    }
    this.monthKeys = Array.from(monthSet).sort().reverse();
    if (this.monthKeys.indexOf(this.selectedMonth) < 0) {
      this.selectedMonth = this.monthKeys.length > 0 ? this.monthKeys[0] : '01';
    }
    this.monthLabels = this.monthKeys.map((m: string): string => `${parseInt(m)}月`);

    // 日（属于当前年月）
    const daySet: Set<string> = new Set<string>();
    const ym: string = `${this.selectedYear}-${this.selectedMonth}`;
    for (const d of dates) {
      if (d.substring(0, 7) === ym) {
        daySet.add(d.substring(8, 10));
      }
    }
    this.dayKeys = Array.from(daySet).sort().reverse();
    if (this.dayKeys.indexOf(this.selectedDay) < 0) {
      this.selectedDay = this.dayKeys.length > 0 ? this.dayKeys[0] : '01';
    }
    this.dayLabels = this.dayKeys.map((d: string): string => `${parseInt(d)}日`);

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
    return `${parts[0]}年${parseInt(parts[1])}月${parseInt(parts[2])}日`;
  }

  /** 初始化/刷新周期选择器（保留调用点） */
  private initPeriods(): void {
    this.rebuildPickers();
    this.syncSelectedKey();
  }

  /** 切换维度：下拉框数量随维度变化，并按新粒度清空更低层级的选择 */
  private switchDimension(dim: StatDimension): void {
    this.dimension = dim;
    // 按年统计不再需要月/日；按月统计不再需要日。
    // rebuildPickers 会为清空后的层级补上当前周期下的最新有效项。
    if (dim === 'year') {
      this.selectedMonth = '';
      this.selectedDay = '';
    } else if (dim === 'month') {
      this.selectedDay = '';
    }
    this.rebuildPickers();
    this.syncSelectedKey();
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
      // 改年份 → 月份、日期联动清空（rebuildPickers 会取新年份下的最新有效项）
      this.selectedMonth = '';
      this.selectedDay = '';
      this.rebuildPickers();
      this.syncSelectedKey();
      this.loadStats();
    }
  }

  private onMonthSelected(index: number): void {
    if (index >= 0 && index < this.monthKeys.length) {
      this.selectedMonth = this.monthKeys[index];
      // 改月份 → 日期联动清空（rebuildPickers 会取新月份下的最新有效项）
      this.selectedDay = '';
      this.rebuildPickers();
      this.syncSelectedKey();
      this.loadStats();
    }
  }

  private onDaySelected(index: number): void {
    if (index >= 0 && index < this.dayKeys.length) {
      this.selectedDay = this.dayKeys[index];
      this.syncSelectedKey();
      this.loadStats();
    }
  }

  /**
   * 加载统计数据：按选中周期前缀过滤本地记录
   */
  /** 外层切到统计页（index=1）时重播数字滚动 */
  onActiveTabChanged(): void {
    if (this.activeTab === 1) {
      this.animateNumbers();
    }
  }

  /** 数字滚动动画：总支出/总收入/结余从 0 缓动到目标值（easeOutCubic，约 700ms） */
  private animateNumbers(): void {
    if (this.countTimer >= 0) {
      clearInterval(this.countTimer);
      this.countTimer = -1;
    }
    const targetExpense: number = this.totalExpense;
    const targetIncome: number = this.totalIncome;
    this.displayExpense = 0;
    this.displayIncome = 0;
    const duration: number = 700;
    const stepMs: number = 16;
    const totalSteps: number = Math.max(1, Math.floor(duration / stepMs));
    let step: number = 0;
    this.countTimer = setInterval(() => {
      step++;
      const progress: number = Math.min(step / totalSteps, 1);
      const eased: number = 1 - Math.pow(1 - progress, 3);
      this.displayExpense = targetExpense * eased;
      this.displayIncome = targetIncome * eased;
      if (step >= totalSteps) {
        clearInterval(this.countTimer);
        this.countTimer = -1;
        this.displayExpense = targetExpense;
        this.displayIncome = targetIncome;
      }
    }, stepMs);
  }

  async loadStats(): Promise<void> {
    this.isLoading = true;
    try {
      this.allRecords = await this.db.getAllRecords();
      this.rebuildPickers();
      this.syncSelectedKey();
      const prefix: string = this.selectedKey;
      const inPeriod: Record[] = prefix.length > 0
        ? this.allRecords.filter((r: Record): boolean => r.date.startsWith(prefix))
        : this.allRecords;

      this.periodTitle = this.keyLabel(prefix);

      let income: number = 0;
      let expense: number = 0;
      const expenseRecords: Record[] = [];
      for (const r of inPeriod) {
        if (r.type === 'income') {
          income += r.amount;
        } else {
          expense += r.amount;
          expenseRecords.push(r);
        }
      }
      this.totalExpense = expense;
      this.totalIncome = income;
      this.animateNumbers();
      this.categoryStats = this.buildCategoryStats(expenseRecords);

      setTimeout(() => {
        this.drawRingChart();
      }, 100);
    } catch (err) {
      console.error(`统计页数据加载失败: ${JSON.stringify(err)}`);
    } finally {
      this.isLoading = false;
    }
  }

  /**
   * 构建分类统计数据
   */
  private buildCategoryStats(records: Record[]): CategoryStat[] {
    const categoryMap: Map<string, number> = new Map();
    let totalAll: number = 0;

    for (const record of records) {
      const current: number = categoryMap.get(record.category) || 0;
      categoryMap.set(record.category, current + record.amount);
      totalAll += record.amount;
    }

    const stats: CategoryStat[] = [];
    const expenseCategories: CategoryItem[] = getCategoriesByType('expense');

    categoryMap.forEach((amount: number, category: string) => {
      const catItem: CategoryItem | undefined = expenseCategories.find(c => c.name === category);
      const stat: CategoryStat = new CategoryStat();
      stat.name = category;
      stat.icon = catItem ? catItem.icon : '📋';
      stat.amount = amount;
      stat.percent = totalAll > 0 ? (amount / totalAll) * 100 : 0;
      stats.push(stat);
    });

    stats.sort((a: CategoryStat, b: CategoryStat) => b.amount - a.amount);
    // 颜色按金额排行顺序分配（金额最大的拿第一个颜色），与环形图绘制顺序一致
    stats.forEach((s: CategoryStat, i: number) => {
      s.color = RING_COLORS[i % RING_COLORS.length];
    });
    return stats;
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

    if (this.categoryStats.length === 0) {
      ctx.clearRect(0, 0, 320, 320);
      ctx.beginPath();
      ctx.arc(centerX, centerY, (outerRadius + innerRadius) / 2, 0, 2 * Math.PI);
      ctx.strokeStyle = this.canvasRingBg;
      ctx.lineWidth = lineWidth;
      ctx.lineCap = 'round';
      ctx.stroke();
      return;
    }

    ctx.clearRect(0, 0, 320, 320);
    ctx.lineCap = 'round';

    let totalAll: number = 0;
    for (const stat of this.categoryStats) {
      totalAll += stat.amount;
    }

    let startAngle: number = -Math.PI / 2;

    for (let i: number = 0; i < this.categoryStats.length; i++) {
      const stat: CategoryStat = this.categoryStats[i];
      const sweepAngle: number = totalAll > 0 ? (stat.amount / totalAll) * 2 * Math.PI : 0;

      ctx.beginPath();
      ctx.arc(centerX, centerY, (outerRadius + innerRadius) / 2, startAngle, startAngle + sweepAngle);
      ctx.strokeStyle = stat.color;
      ctx.lineWidth = lineWidth;
      ctx.stroke();

      startAngle += sweepAngle;
    }
  }

  build() {
    Column() {
      // 维度 + 周期选择器
      this.buildPeriodSelector();

      Scroll() {
        Column() {
          // 周期总览
          this.buildMonthlyOverview();

          // 环形图
          this.buildRingArea();

          // 分类排行榜
          this.buildCategoryRanking();

          // 底部留白，避免悬浮导航条（约 62vp）遮盖分类排行榜末项
          Blank().height(88);
        }
        .width('100%');
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring);
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
  }

  /** 维度切换 + 周期下拉 */
  @Builder
  buildPeriodSelector() {
    Column() {
      Row() {
        ForEach(this.dimOptions, (item: DimOption) => {
            Text(item.label)
              .fontSize(14)
              .fontWeight(this.dimension === item.key ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.dimension === item.key ? Color.White : $r('app.color.text_secondary'))
              .backgroundColor(this.dimension === item.key ?
                $r('app.color.accent_orange') : $r('app.color.surface_secondary'))
              .borderRadius(20)
              .padding({ left: 16, right: 16, top: 8, bottom: 8 })
              .shadow(this.dimension === item.key ?
                { radius: 10, color: '#33FF7A29', offsetY: 3 } :
                { radius: 0, color: Color.Transparent, offsetY: 0 })
              .margin({ right: 8 })
              .onClick(() => { this.switchDimension(item.key); });
          });
      }
      .width('100%')
      .margin({ top: 12, bottom: 10 });

      // 年 / 月 / 日 三个下拉框放同一行
      // Select 按钮文字由 value() 决定，用 $$ 双向绑定，外部改状态即可反显
      Row() {
        if (this.yearKeys.length > 0) {
          Select(this.yearLabels.map((label: string): SelectOption => ({ value: label })))
            .selected($$this.yearSelectedIndex)
            .value($$this.yearValue)
            .font({ size: 14 })
            .fontColor($r('app.color.text_primary'))
            .backgroundColor($r('app.color.card_background'))
            .layoutWeight(1)
            .height(40)
            .onSelect((index: number) => { this.onYearSelected(index); });
        }

        if (this.dimension !== 'year' && this.monthKeys.length > 0) {
          Select(this.monthLabels.map((label: string): SelectOption => ({ value: label })))
            .selected($$this.monthSelectedIndex)
            .value($$this.monthValue)
            .font({ size: 14 })
            .fontColor($r('app.color.text_primary'))
            .backgroundColor($r('app.color.card_background'))
            .layoutWeight(1)
            .height(40)
            .margin({ left: 6 })
            .onSelect((index: number) => { this.onMonthSelected(index); });
        }

        if (this.dimension === 'day' && this.dayKeys.length > 0) {
          Select(this.dayLabels.map((label: string): SelectOption => ({ value: label })))
            .selected($$this.daySelectedIndex)
            .value($$this.dayValue)
            .font({ size: 14 })
            .fontColor($r('app.color.text_primary'))
            .backgroundColor($r('app.color.card_background'))
            .layoutWeight(1)
            .height(40)
            .margin({ left: 6 })
            .onSelect((index: number) => { this.onDaySelected(index); });
        }
      }
      .width('100%')
      .margin({ top: 2 });
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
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
          colors: [[$r('app.color.dark_card_gradient_start'), 0], [$r('app.color.dark_card_background'), 0.6], ['#12121F', 1]]
        });

      Row()
        .width(140)
        .height(140)
        .borderRadius(70)
        .backgroundColor($r('app.color.hero_glow_violet'))
        .opacity(0.32)
        .position({ x: 240, y: -70 });

      Row() {
        Column() {
          Text('总支出')
            .fontSize(12)
            .fontColor($r('app.color.text_on_dark_secondary'))
            .margin({ bottom: 4 });
          Text('¥' + this.formatAmount(this.displayExpense))
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.expense_red'));
        }
        .alignItems(HorizontalAlign.Center)
        .layoutWeight(1);

        Divider().vertical(true).height(40).color($r('app.color.divider_on_dark'));

        Column() {
          Text('总收入')
            .fontSize(12)
            .fontColor($r('app.color.text_on_dark_secondary'))
            .margin({ bottom: 4 });
          Text('¥' + this.formatAmount(this.displayIncome))
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.income_green'));
        }
        .alignItems(HorizontalAlign.Center)
        .layoutWeight(1);

        Divider().vertical(true).height(40).color($r('app.color.divider_on_dark'));

        Column() {
          Text('结余')
            .fontSize(12)
            .fontColor($r('app.color.text_on_dark_secondary'))
            .margin({ bottom: 4 });
          Text('¥' + this.formatAmount(this.displayIncome - this.displayExpense))
            .fontSize(24)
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
    .shadow({ radius: 16, color: '#3317171C', offsetY: 6 });
  }

  /**
   * 环形图区域
   */
  @Builder
  buildRingArea() {
    Column() {
      Text(this.periodTitle + ' 支出分布')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .margin({ top: 12, bottom: 8 });

      if (this.categoryStats.length === 0) {
        Column() {
          Text('📊')
            .fontSize(48)
            .margin({ bottom: 8 });
          Text(this.isLoading ? '加载中…' : '该周期暂无支出记录')
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'));
        }
        .width('100%')
        .height(220)
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.card_background'))
        .borderRadius(20)
        .shadow({ radius: 12, color: $r('app.color.shadow_color'), offsetY: 4 });
      } else {
        Stack() {
          Canvas(this.ringContext)
            .width(320)
            .height(320)
            .backgroundColor(Color.Transparent);

          Column() {
            Text('总支出')
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'));
            Text('¥' + this.formatAmount(this.totalExpense))
              .fontSize(20)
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
        .borderRadius(20)
        .shadow({ radius: 12, color: $r('app.color.shadow_color'), offsetY: 4 });
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 12 });
  }

  /**
   * 分类排行榜（带进度条）
   */
  @Builder
  buildCategoryRanking() {
    Column() {
      Text('分类排行')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .margin({ top: 4, bottom: 8 })
        .padding({ left: 2 });

      Column() {
        ForEach(this.categoryStats, (stat: CategoryStat, index: number) => {
          this.buildRankItem(stat, index);
        }, (stat: CategoryStat) => stat.name);

        if (this.categoryStats.length === 0) {
          Text(this.isLoading ? '加载中…' : '暂无数据')
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .padding({ top: 30, bottom: 30 })
            .textAlign(TextAlign.Center);
        }
      }
      .width('100%')
      .backgroundColor($r('app.color.card_background'))
      .borderRadius(20)
      .shadow({ radius: 12, color: $r('app.color.shadow_color'), offsetY: 4 });
    }
    .width('100%')
    .padding({ left: 16, right: 16 });
  }

  /**
   * 排行单项
   */
  @Builder
  buildRankItem(stat: CategoryStat, index: number) {
    Row() {
      Text(`${index + 1}`)
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(index < 3 ? $r('app.color.accent_orange') : $r('app.color.text_secondary'))
        .width(24);

      Text(stat.icon)
        .fontSize(20)
        .margin({ left: 8, right: 10 });

      Column() {
        Row() {
          Text(stat.name)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'));

          Blank();

          Text('¥' + stat.amount.toFixed(2))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'));
        }
        .width('100%')
        .margin({ bottom: 4 });

        Row() {
          Row()
            .width(`${Math.min(stat.percent, 100)}%`)
            .height(8)
            .borderRadius(4)
            .backgroundColor(stat.color);
        }
        .width('100%')
        .height(8)
        .borderRadius(4)
        .backgroundColor($r('app.color.progress_track'));

        Text(stat.percent.toFixed(1) + '%')
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .textAlign(TextAlign.Start)
          .margin({ top: 2 });
      }
      .layoutWeight(1);

      Text('›')
        .fontSize(22)
        .fontColor($r('app.color.text_secondary'))
        .margin({ left: 6 });
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 16, bottom: 16 })
    .onClick(() => {
      // 下钻：把当前统计周期与分类带到明细页
      this.onDrillDown(this.selectedKey, stat.name);
    });
  }

  /** 格式化金额（千分位） */
  private formatAmount(amount: number): string {
    // 保留符号：结余为负时要显示负号（与 Index 的 formatAmount 一致）
    const absAmount: number = Math.abs(amount);
    const parts: string[] = absAmount.toFixed(2).split('.');
    parts[0] = parts[0].replace(/\B(?=(\d{3})+(?!\d))/g, ',');
    const sign: string = amount < 0 ? '-' : '';
    return sign + parts.join('.');
  }
}

/**
 * 统计页面（独立路由入口，保留顶部导航栏 ← 返回按钮）
 */
@Entry
@Component
struct StatsPage {
  build() {
    Column() {
      // 导航栏
      Row() {
        Button() {
          Text('←').fontSize(22).fontColor($r('app.color.text_primary'));
        }
        .type(ButtonType.Circle)
        .backgroundColor(Color.Transparent)
        .width(40).height(40)
        .attributeModifier(new GlassIcon())
        .onClick(() => { router.back(); });

        Text('统计')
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

      StatsContent()
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
  }
}
