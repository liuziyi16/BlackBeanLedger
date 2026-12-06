import { router, promptAction } from '@kit.ArkUI';
import { Record } from '../model/RecordModel';
import { RecordDatabase } from '../database/RecordDatabase';
import { DateUtil } from '../utils/DateUtil';
import { getCategoryIcon, categoryLabel } from '../constants/CategoryConstants';
import { AddRecordContent } from './AddRecordPage';
import { StatsContent } from './StatsPage';
import { SettingsContent } from './SettingsPage';
import { CategoryAdminContent } from './CategoryAdminPage';
import { SyncService } from '../common/SyncService';
import { CategoryStore } from '../common/CategoryStore';

/**
 * 「项目·明细」复合标识的分隔符（中点 U+00B7）。
 *
 * 明细的唯一性是「项目 + 明细」组合：购物·线上 与 居家·线上 是两条不同的明细，
 * 筛选/摘要都必须带项目前缀才区分得开。
 */
const DETAIL_SEP: string = '·';

/** 分组后的记录结构 —— @Observed 使 records 属性变化可被框架追踪 */
@Observed
class RecordGroup {
  dateLabel: string = '';
  datePart: string = '';
  records: Record[] = [];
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
  @State monthTitle: string = '';
  @State monthlyIncome: number = 0;
  @State monthlyExpense: number = 0;
  @State monthlyBalance: number = 0;
  @State isRefreshing: boolean = false;
  @State isEmpty: boolean = false;
  @State currentTabIndex: number = 0;
  @State private dataVersion: number = 0;
  /** 搜索关键词（金额 / 分类项目 / 明细 / 备注 / 日期） */
  @State searchText: string = '';
  @State searchMode: boolean = false;
  /** 搜索命中的记录条数 */
  @State resultCount: number = 0;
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
  @State filterCategoryLabel: string = '';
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
  private dataSource: RecordGroupDataSource = new RecordGroupDataSource();
  private listScroller: Scroller = new Scroller();
  private tabsController: TabsController = new TabsController();
  private tabTitles: string[] = ['明细', '统计'];
  private pollTimer: number = -1;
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
    cornerRadius: 20
  });

  private dateDialogController: CustomDialogController = new CustomDialogController({
    builder: DatePickDialog({
      onAccept: (d: Date) => {
      }
    }),
    autoCancel: true,
    alignment: DialogAlignment.Center,
    customStyle: true,
    cornerRadius: 16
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
    cornerRadius: 16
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
    cornerRadius: 16
  });

  aboutToAppear(): void {
    this.addDialogController = new CustomDialogController({
      builder: AddRecordDialog({
        onSaved: () => {
          this.onRecordSaved();
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Bottom,
      customStyle: true,
      cornerRadius: 20
    });
    this.dateDialogController = new CustomDialogController({
      builder: DatePickDialog({
        initial: this.selectedDate.length > 0 ? this.toDate(this.selectedDate) : new Date(),
        onAccept: (d: Date) => {
          this.jumpToDate(d);
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      customStyle: true,
      cornerRadius: 16
    });
    this.loadData();
  }

  onPageShow(): void {
    this.loadData();
    this.startPoll();
  }

  onPageHide(): void {
    this.stopPoll();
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

  async onRecordSaved(): Promise<void> {
    await this.loadData();
  }

  /** 加载统计数据与记录列表 */
  async loadData(): Promise<void> {
    try {
      const currentYM = DateUtil.getCurrentYearMonth();
      const year: number = currentYM.year;
      const month: number = currentYM.month;
      this.monthTitle = `${year}年${String(month).padStart(2, '0')}月`;

      const stats = await this.db.getMonthStats(year, month);
      this.monthlyIncome = stats.totalIncome;
      this.monthlyExpense = stats.totalExpense;
      this.monthlyBalance = this.monthlyIncome - this.monthlyExpense;

      this.allRecords = await this.db.getAllRecords();
      this.refreshDatePickers();
      this.rebuildDetailFilterOptions();
      this.rebuildProjectOptions();
      this.rebuildDetailOptions();
      this.updateFilterSummaries();
      this.applyFilter();
    } catch (err) {
      console.error(`首页数据加载失败: ${JSON.stringify(err)}`);
    }
  }

  /** 按当前搜索词 + 组合筛选条件过滤 → 分组 → 刷新列表（不查库，纯内存） */
  private applyFilter(): void {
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
    this.resultCount = list.length;
    this.dataSource.setData(groups);
    this.dataVersion++;
    this.isEmpty = groups.length === 0;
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

  /** 下拉刷新 */
  async onRefresh(): Promise<void> {
    this.isRefreshing = true;
    await this.loadData();
    setTimeout(() => {
      this.isRefreshing = false;
    }, 500);
  }

  /** "YYYY-MM-DD" → Date（不用 new Date(str) 以避免各版本解析差异） */
  private toDate(ds: string): Date {
    const parts: string[] = ds.split('-');
    if (parts.length === 3) {
      return new Date(parseInt(parts[0]), parseInt(parts[1]) - 1, parseInt(parts[2]));
    }
    return new Date();
  }

  /** 打开日期选择器（自绘弹窗，只用 DatePicker 基础组件，无 API 版本风险） */
  private openDatePicker(): void {
    this.dateDialogController.open();
  }

  /** 跳转到指定日期的分组 */
  private jumpToDate(d: Date): void {
    const key: string = DateUtil.formatDate(d);
    const idx: number = this.groupDateParts.indexOf(key);
    if (idx >= 0) {
      this.selectedDate = key;
      // 分组头高亮依赖 key 变化，滚动放到下一帧更可靠
      setTimeout(() => {
        this.listScroller.scrollToIndex(idx, true, ScrollAlign.START);
      }, 80);
      promptAction.showToast({ message: `已定位到 ${DateUtil.formatDateDisplay(key)}`, duration: 1500 });
    } else {
      this.selectedDate = '';
      promptAction.showToast({
        message: `${DateUtil.formatDateDisplay(key)} 没有记账记录`,
        duration: 2000
      });
    }
  }

  build() {
    Tabs({ index: this.currentTabIndex, controller: this.tabsController }) {
      // Tab 0: 明细
      TabContent() {
        Stack({ alignContent: Alignment.Bottom }) {
          Column() {
            // 顶部：可点日期 + 搜索 + 设置
            this.buildTitleBar();

            // 搜索栏（开启搜索时出现）
            if (this.searchMode) {
              this.buildSearchBar();
            }

            // 黑色统计卡片（搜索时隐藏，把空间留给结果）
            if (!this.searchMode) {
              this.buildStatsCard();
            } else {
              Row() {
                Text(`共 ${this.resultCount} 条匹配`)
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'));
              }
              .width('100%')
              .padding({ left: 16, right: 16, bottom: 8 });
            }

            // 记录列表
            Refresh({ refreshing: $$this.isRefreshing }) {
              List({ scroller: this.listScroller }) {
                if (this.isEmpty) {
                  ListItem() {
                    this.buildEmptyState();
                  }
                }
                LazyForEach(this.dataSource, (group: RecordGroup, groupIndex: number) => {
                  ListItemGroup({ header: this.buildGroupHeader(group.dateLabel, group.datePart) }) {
                    ForEach(group.records, (record: Record, recordIndex: number) => {
                      ListItem() {
                        this.buildRecordRow(record);
                      }
                      .onClick(() => {
                        router.pushUrl({
                          url: 'pages/RecordDetailPage',
                          params: { id: record.id }
                        });
                      })
                    }, (record: Record) => record.id.toString())
                  }
                }, (group: RecordGroup, groupIndex: number) =>
                    `${this.dataVersion}_${groupIndex}_${group.datePart}_${this.selectedDate}`)
              }
              .width('100%')
              .layoutWeight(1)
              .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: 60 })
            }
            .onRefreshing(() => {
              this.onRefresh();
            })
            .refreshOffset(64)
            .layoutWeight(1)
          }
          .width('100%')
          .height('100%')

          // 黑色圆形加号按钮
          Button() {
            Text('+')
              .fontSize(32)
              .fontColor($r('app.color.text_on_dark'))
          }
          .type(ButtonType.Circle)
          .width(56)
          .height(56)
          .backgroundColor($r('app.color.dark_card_background'))
          .shadow({ radius: 12, color: $r('app.color.shadow_color'), offsetY: 4 })
          .margin({ bottom: 16 })
          .onClick(() => {
            this.addDialogController.open();
          })
        }
        .width('100%')
        .height('100%')
        .backgroundColor($r('app.color.page_background'))
      }
      .tabBar('📋 明细')

      // Tab 1: 统计（点击分类项下钻到明细）
      TabContent() {
        StatsContent({
          onDrillDown: (period: string, category: string): void => {
            this.handleDrillDown(period, category);
          }
        })
      }
      .tabBar('📊 统计')

      // Tab 2: 分类维护（项目 / 明细的增删改，在统计之后、设置之前）
      TabContent() {
        CategoryAdminContent()
      }
      .tabBar('🏷️ 分类')

      // Tab 3: 设置
      TabContent() {
        SettingsContent()
      }
      .tabBar('⚙️ 设置')
    }
    .barWidth('100%')
    .barHeight(56)
    .barPosition(BarPosition.End)
    .vertical(false)
    .width('100%')
    .height('100%')
  }

  /** 顶部标题栏：左侧日期可点开选择器，右侧搜索 / 设置 */
  @Builder
  buildTitleBar() {
    Row() {
      Row() {
        Text(this.monthTitle)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'));
        Text('🗓')
          .fontSize(13)
          .margin({ left: 6 });
      }
      .layoutWeight(1)
      .height(40)
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.openDatePicker();
      })

      Button() {
        Text(this.searchMode ? '✕' : '🔍')
          .fontSize(this.searchMode ? 18 : 17);
      }
      .type(ButtonType.Circle)
      .backgroundColor(Color.Transparent)
      .width(40)
      .height(40)
      .onClick(() => {
        this.searchMode = !this.searchMode;
        if (!this.searchMode) {
          this.clearAllFilters();
        }
      })
    }
    .width('100%')
    .padding({ left: 16, right: 8, top: 16, bottom: 10 })
  }

  /** 组合筛选面板：日期范围 + 明细 + 收支类型 + 关键词，可任意叠加 */
  @Builder
  buildSearchBar() {
    Column() {
      // 统计下钻条件提示（可单独清除，也可点「重置」全部清空）
      if (this.filterCategory.length > 0) {
        Row() {
          Text(`🔍 统计下钻：${this.filterCategoryLabel}`)
            .fontSize(13)
            .fontColor($r('app.color.accent_orange'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          Text('清除 ✕')
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 8 })
            .onClick(() => { this.clearDrillDown(); });
        }
        .width('100%')
        .padding({ bottom: 8 });
      }

      // 关键词搜索
      TextInput({ text: this.searchText, placeholder: '搜索内容：金额 / 项目 / 明细 / 备注' })
        .width('100%')
        .height(40)
        .fontSize(14)
        .backgroundColor($r('app.color.card_background'))
        .borderRadius(20)
        .padding({ left: 16, right: 16 })
        .onChange((v: string) => {
          this.searchText = v;
          this.applyFilter();
        });

      // 第一行筛选：年 / 月 / 日 + 收支类型
      // 关键：Select 按钮文字由 value() 决定，selected() 只控制展开菜单的高亮。
      // value 与 selected 都用 $$ 双向绑定状态变量，外部（下钻/联动清空）改状态即可反显。
      Row() {
        Select(this.yearLabels.map((label: string): SelectOption => ({ value: label })))
          .selected($$this.yearSelectedIndex)
          .value($$this.yearValue)
          .font({ size: 12 })
          .fontColor($r('app.color.text_primary'))
          .backgroundColor($r('app.color.card_background'))
          .layoutWeight(1)
          .height(36)
          .onSelect((index: number) => { this.onFilterYearSelected(index); });

        Blank().width(4);

        Select(this.monthLabels.map((label: string): SelectOption => ({ value: label })))
          .selected($$this.monthSelectedIndex)
          .value($$this.monthValue)
          .font({ size: 12 })
          .fontColor($r('app.color.text_primary'))
          .backgroundColor($r('app.color.card_background'))
          .layoutWeight(1)
          .height(36)
          .onSelect((index: number) => { this.onFilterMonthSelected(index); });

        Blank().width(4);

        Select(this.dayLabels.map((label: string): SelectOption => ({ value: label })))
          .selected($$this.daySelectedIndex)
          .value($$this.dayValue)
          .font({ size: 12 })
          .fontColor($r('app.color.text_primary'))
          .backgroundColor($r('app.color.card_background'))
          .layoutWeight(1)
          .height(36)
          .onSelect((index: number) => { this.onFilterDaySelected(index); });

        Blank().width(6);

        Select([{ value: '全部收支' }, { value: '仅支出' }, { value: '仅收入' }])
          .selected($$this.typeSelectedIndex)
          .value($$this.typeValue)
          .font({ size: 13 })
          .fontColor($r('app.color.text_primary'))
          .backgroundColor($r('app.color.card_background'))
          .width(96)
          .height(36)
          .onSelect((index: number) => {
            this.filterType = index === 1 ? 'expense' : (index === 2 ? 'income' : '');
            this.typeValue = index === 1 ? '仅支出' : (index === 2 ? '仅收入' : '全部收支');
            this.applyFilter();
          });

        Blank().width(8);

        Text('重置')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.accent_orange'))
          .padding({ left: 8, right: 8, top: 5, bottom: 5 })
          .borderRadius(12)
          .backgroundColor($r('app.color.card_background'))
          .onClick(() => { this.clearAllFilters(); });
      }
      .width('100%')
      .margin({ top: 8 });

      // 第二行：项目 + 明细 多选筛选框（并排一行，均支持多选，选项目后明细选项联动）
      Row() {
        // 项目多选框
        Row() {
          Text(this.projectSummary)
            .fontSize(13)
            .fontColor(this.filterProjects.length > 0 ?
              $r('app.color.accent_orange') : $r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          Text('▾')
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 4 });
        }
        .layoutWeight(1)
        .height(36)
        .padding({ left: 12, right: 10 })
        .backgroundColor($r('app.color.card_background'))
        .borderRadius(18)
        .onClick(() => { this.openProjectPicker(); });

        Blank().width(8);

        // 明细多选框（选项随项目联动）
        Row() {
          Text(this.detailSummary)
            .fontSize(13)
            .fontColor(this.filterDetails.length > 0 ?
              $r('app.color.accent_orange') : $r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          Text('▾')
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 4 });
        }
        .layoutWeight(1)
        .height(36)
        .padding({ left: 12, right: 10 })
        .backgroundColor($r('app.color.card_background'))
        .borderRadius(18)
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
    this.projectDialogController = new CustomDialogController({
      builder: MultiSelectDialog({
        title: '选择项目（可多选）',
        options: this.projectOptions.slice(),
        selected: this.filterProjects.slice(),
        onConfirm: (values: string[]) => { this.onProjectsConfirmed(values); }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      customStyle: true,
      cornerRadius: 16
    });
    this.projectDialogController.open();
  }

  /** 打开明细多选弹窗 */
  private openDetailPicker(): void {
    this.detailDialogController = new CustomDialogController({
      builder: MultiSelectDialog({
        title: '选择明细（可多选）',
        options: this.detailOptions.slice(),
        selected: this.filterDetails.slice(),
        onConfirm: (values: string[]) => { this.onDetailsConfirmed(values); }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      customStyle: true,
      cornerRadius: 16
    });
    this.detailDialogController.open();
  }

  /** 项目选择确认：更新选中项 → 联动重算明细选项 → 过滤 */
  private onProjectsConfirmed(values: string[]): void {
    this.filterProjects = values.slice();
    this.rebuildDetailOptions();
    this.updateFilterSummaries();
    this.applyFilter();
  }

  /** 明细选择确认 */
  private onDetailsConfirmed(values: string[]): void {
    this.filterDetails = values.slice();
    this.updateFilterSummaries();
    this.applyFilter();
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
    this.filterYear = index >= 0 && index < this.yearKeys.length ? this.yearKeys[index] : '';
    // 改年份 → 月份、日期联动清空
    this.filterMonth = '';
    this.filterDay = '';
    this.refreshDatePickers();
    this.syncDatePrefix();
    this.applyFilter();
  }

  private onFilterMonthSelected(index: number): void {
    this.filterMonth = index >= 0 && index < this.monthKeys.length ? this.monthKeys[index] : '';
    // 改月份 → 日期联动清空
    this.filterDay = '';
    this.refreshDatePickers();
    this.syncDatePrefix();
    this.applyFilter();
  }

  private onFilterDaySelected(index: number): void {
    this.filterDay = index >= 0 && index < this.dayKeys.length ? this.dayKeys[index] : '';
    this.syncDatePrefix();
    this.applyFilter();
  }

  /** 统计页下钻：带周期 + 分类条件切到明细页并筛选 */
  private handleDrillDown(period: string, category: string): void {
    this.searchMode = true;
    this.searchText = '';
    // 按统计周期粒度反显：年→只填年；年月→填年月、日为空；年月日→全填
    this.filterYear = period.length >= 4 ? period.substring(0, 4) : '';
    this.filterMonth = period.length >= 7 ? period.substring(5, 7) : '';
    this.filterDay = period.length >= 10 ? period.substring(8, 10) : '';
    this.filterCategory = category;
    this.filterCategoryLabel = category;
    this.filterDetail = '';
    // 下钻走独立的分类条件，清空多选项目/明细，避免叠加筛选
    this.filterProjects = [];
    this.filterDetails = [];
    this.updateFilterSummaries();
    // 统计排行按支出统计，下钻固定反显「仅支出」（须在 refresh 之前设置）
    this.filterType = 'expense';
    this.refreshDatePickers();
    this.syncDatePrefix();
    this.currentTabIndex = 0;
    this.tabsController.changeIndex(0);
    this.applyFilter();
  }

  /** 只清除统计下钻的分类条件，保留其它筛选 */
  private clearDrillDown(): void {
    this.filterCategory = '';
    this.filterCategoryLabel = '';
    this.applyFilter();
  }

  /** 关闭搜索时清空全部筛选条件 */
  private clearAllFilters(): void {
    this.searchText = '';
    this.filterDatePrefix = '';
    this.filterDetail = '';
    this.filterType = '';
    this.filterCategory = '';
    this.filterCategoryLabel = '';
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
    this.applyFilter();
  }

  /** 黑色渐变统计卡片 */
  @Builder
  buildStatsCard() {
    Stack() {
      Column()
        .width('100%')
        .height(140)
        .borderRadius(16)
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [[$r('app.color.dark_card_gradient_start'), 0], [$r('app.color.dark_card_background'), 1]]
        });

      Column() {
        Text('¥' + this.formatAmount(this.monthlyBalance))
          .fontSize(36)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_on_dark'))
          .fontFamily('HarmonyOS Sans')
          .margin({ bottom: 12 });

        Row() {
          Column() {
            Text('收入')
              .fontSize(12)
              .fontColor($r('app.color.text_on_dark_secondary'))
              .margin({ bottom: 2 });
            Text('¥' + this.formatAmount(this.monthlyIncome))
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.income_green'));
          }
          .alignItems(HorizontalAlign.Start);

          Blank();

          Column() {
            Text('支出')
              .fontSize(12)
              .fontColor($r('app.color.text_on_dark_secondary'))
              .margin({ bottom: 2 });
            Text('¥' + this.formatAmount(this.monthlyExpense))
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.expense_red'));
          }
          .alignItems(HorizontalAlign.End);
        }
        .width('100%');
      }
      .width('100%')
      .height(140)
      .padding({ left: 20, right: 20, top: 20, bottom: 16 })
      .justifyContent(FlexAlign.Center);
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 12 })
  }

  /** 分组头部（被日期选择器定位到的那天高亮） */
  @Builder
  buildGroupHeader(label: string, datePart: string) {
    Row() {
      Text(label)
        .fontSize(13)
        .fontColor(datePart === this.selectedDate ?
          $r('app.color.accent_orange') : $r('app.color.text_secondary'))
        .fontWeight(datePart === this.selectedDate ? FontWeight.Bold : FontWeight.Medium);
      if (datePart === this.selectedDate) {
        Text('📍 已定位')
          .fontSize(11)
          .fontColor($r('app.color.accent_orange'))
          .margin({ left: 8 });
      }
    }
    .width('100%')
    .padding({ left: 16, top: 14, bottom: 6 })
    .backgroundColor(datePart === this.selectedDate ?
      $r('app.color.category_bg_selected') : $r('app.color.page_background'))
  }

  /** 单条记录行 */
  @Builder
  buildRecordRow(record: Record) {
    Row() {
      Stack() {
        Text(getCategoryIcon(record.category, record.type))
          .fontSize(22);
      }
      .width(42)
      .height(42)
      .borderRadius(21)
      .backgroundColor(record.type === 'expense' ?
        $r('app.color.category_bg_expense') :
        $r('app.color.category_bg_income'))
      .margin({ right: 12 });

      Column() {
        Text(categoryLabel(record.category))
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'));
        if (record.note || (record.detail !== undefined && record.detail !== null && record.detail.length > 0)) {
          Row() {
            // 明细在前：带底色胶囊框，用服务端下发的明细色兜底
            if (record.detail !== undefined && record.detail !== null && record.detail.length > 0) {
              Text(record.detail)
                .fontSize(11)
                .fontColor(this.detailChipColor(record.detail))
                .backgroundColor($r('app.color.category_bg_selected'))
                .borderRadius(4)
                .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(0);
            }
            // 备注在后
            if (record.note) {
              Text(record.note)
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(1)
                .margin({ left: 6 });
            }
          }
          .width('100%')
          .margin({ top: 3 });
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1);

      Text(`${record.type === 'expense' ? '-' : '+'}¥${record.amount.toFixed(2)}`)
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor(record.type === 'expense' ?
          $r('app.color.expense_red') :
          $r('app.color.income_green'));
    }
    .width('100%')
    .height(64)
    .padding({ left: 16, right: 16 })
    .backgroundColor($r('app.color.card_background'))
    .alignItems(VerticalAlign.Center)
  }

  /** 空状态（区分"没有记录"与"搜不到") */
  @Builder
  buildEmptyState() {
    Column() {
      Text(this.searchText.trim().length > 0 ? '🔍' : '📋')
        .fontSize(56)
        .margin({ bottom: 16 });
      Text(this.searchText.trim().length > 0 ? '没有匹配的记录' : '暂无记录')
        .fontSize(16)
        .fontColor($r('app.color.text_secondary'))
        .margin({ bottom: 4 });
      Text(this.searchText.trim().length > 0 ?
        '换个关键词试试，支持金额、项目、明细、备注' : '点击右下角 + 按钮开始记账')
        .fontSize(14)
        .fontColor($r('app.color.text_light'))
        .textAlign(TextAlign.Center);
    }
    .width('100%')
    .height(300)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /** 明细胶囊文字色：优先服务端下发色，兜底主题橙 */
  private detailChipColor(detail: string): ResourceColor {
    const c: string | undefined = CategoryStore.getInstance().getDetailColor(detail);
    return c !== undefined && c.length > 0 ? c : $r('app.color.accent_orange');
  }

  /** 格式化金额（千分位） */
  private formatAmount(amount: number): string {
    const absAmount: number = Math.abs(amount);
    const parts: string[] = absAmount.toFixed(2).split('.');
    parts[0] = parts[0].replace(/\B(?=(\d{3})+(?!\d))/g, ',');
    const sign: string = amount < 0 ? '-' : '';
    return sign + parts.join('.');
  }
}

/**
 * 记账弹窗（底部弹出，嵌入 AddRecordContent 表单）
 */
@CustomDialog
struct AddRecordDialog {
  controller: CustomDialogController;
  onSaved?: () => void;

  build() {
    Column() {
      AddRecordContent({
        onCancel: () => {
          this.controller.close();
        },
        onSaved: () => {
          this.onSaved?.();
          this.controller.close();
        }
      })
    }
    .width('100%')
    .height('80%')
    .borderRadius({ topLeft: 20, topRight: 20 })
    .backgroundColor($r('app.color.page_background'))
  }
}

/**
 * 日期选择弹窗
 *
 * 只用 DatePicker 基础组件（API 8+ 稳定），不依赖 UIContext.showDatePickerDialog，
 * 避免不同 SDK 版本的接口差异导致编译失败。
 */
@CustomDialog
struct DatePickDialog {
  controller: CustomDialogController;
  initial?: Date;
  onAccept?: (d: Date) => void;
  @State picked: Date = new Date();

  aboutToAppear(): void {
    if (this.initial !== undefined && this.initial !== null) {
      this.picked = this.initial;
    }
  }

  build() {
    Column() {
      Row() {
        Text('取消')
          .fontSize(15)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Start)
          .onClick(() => {
            this.controller.close();
          });
        Text('选择日期')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center);
        Text('确定')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.accent_orange'))
          .layoutWeight(1)
          .textAlign(TextAlign.End)
          .onClick(() => {
            this.onAccept?.(this.picked);
            this.controller.close();
          });
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 8 });

      DatePicker({
        start: new Date(2000, 0, 1),
        end: new Date(2100, 11, 31),
        selected: this.picked
      })
        .onDateChange((value: Date) => {
          this.picked = value;
        })
        .width('100%')
        .height(210)
        .margin({ bottom: 8 });

      // 回到今天：直接定位到今天的分组并关闭弹窗
      Button('回到今天')
        .fontSize(14)
        .fontColor($r('app.color.accent_orange'))
        .backgroundColor($r('app.color.page_background'))
        .width('100%')
        .height(40)
        .margin({ bottom: 16 })
        .onClick(() => {
          this.onAccept?.(new Date());
          this.controller.close();
        });
    }
    .width('92%')
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(16)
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
  controller: CustomDialogController;
  title: string = '';
  options: string[] = [];
  selected: string[] = [];
  onConfirm?: (values: string[]) => void;
  @State picked: string[] = [];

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
          .fontSize(15)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Start)
          .onClick(() => { this.controller.close(); });
        Text(this.title)
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center);
        Text('确定')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.accent_orange'))
          .layoutWeight(1)
          .textAlign(TextAlign.End)
          .onClick(() => {
            this.onConfirm?.(this.picked.slice());
            this.controller.close();
          });
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 8 });

      // 全选 / 清空
      Row() {
        Text('全选')
          .fontSize(13)
          .fontColor($r('app.color.accent_orange'))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .onClick(() => { this.picked = this.options.slice(); });
        Text('清空')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .margin({ left: 8 })
          .onClick(() => { this.picked = []; });
        Blank();
        Text(`已选 ${this.picked.length}`)
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'));
      }
      .width('100%')
      .padding({ left: 6, right: 16, bottom: 6 });

      // 选项列表
      Scroll() {
        Column() {
          if (this.options.length === 0) {
            Text('暂无可选项')
              .fontSize(14)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 30, bottom: 30 });
          } else {
            ForEach(this.options, (option: string) => {
              Row() {
                Checkbox()
                  .select(this.picked.indexOf(option) >= 0)
                  .selectedColor($r('app.color.accent_orange'))
                  .onChange((checked: boolean) => { this.toggle(option, checked); });
                Text(option)
                  .fontSize(15)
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
    .borderRadius(16)
    .padding({ bottom: 8 })
  }
}
