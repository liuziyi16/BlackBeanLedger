import { router, promptAction } from '@kit.ArkUI';
import { Record } from '../model/RecordModel';
import { RecordDatabase } from '../database/RecordDatabase';
import { DateUtil } from '../utils/DateUtil';
import { getCategoryIcon, categoryLabel } from '../constants/CategoryConstants';
import { AddRecordContent } from './AddRecordPage';
import { StatsContent } from './StatsPage';
import { SyncService } from '../common/SyncService';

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

  private db: RecordDatabase = RecordDatabase.getInstance();
  private dataSource: RecordGroupDataSource = new RecordGroupDataSource();
  private listScroller: Scroller = new Scroller();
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
      this.applyFilter();
    } catch (err) {
      console.error(`首页数据加载失败: ${JSON.stringify(err)}`);
    }
  }

  /** 按当前搜索词过滤 → 分组 → 刷新列表（不查库，纯内存） */
  private applyFilter(): void {
    const q: string = this.searchText.trim().toLowerCase();
    let list: Record[] = this.allRecords;
    if (q.length > 0) {
      list = this.allRecords.filter((r: Record): boolean => this.matchRecord(r, q));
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
    Tabs({ index: this.currentTabIndex }) {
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

      // Tab 1: 统计
      TabContent() {
        StatsContent()
      }
      .tabBar('📊 统计')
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
          this.searchText = '';
          this.selectedDate = '';
          this.applyFilter();
        }
      })

      Button() {
        Text('⚙️')
          .fontSize(19);
      }
      .type(ButtonType.Circle)
      .backgroundColor(Color.Transparent)
      .width(40)
      .height(40)
      .onClick(() => {
        router.pushUrl({ url: 'pages/SettingsPage' });
      })
    }
    .width('100%')
    .padding({ left: 16, right: 8, top: 16, bottom: 10 })
  }

  /** 搜索输入栏 */
  @Builder
  buildSearchBar() {
    Row() {
      TextInput({ text: this.searchText, placeholder: '搜索金额 / 项目 / 明细 / 备注' })
        .layoutWeight(1)
        .height(40)
        .fontSize(14)
        .backgroundColor($r('app.color.card_background'))
        .borderRadius(20)
        .padding({ left: 16, right: 16 })
        .onChange((v: string) => {
          this.searchText = v;
          this.applyFilter();
        });

      if (this.searchText.length > 0) {
        Text('清空')
          .fontSize(14)
          .fontColor($r('app.color.accent_orange'))
          .margin({ left: 12 })
          .onClick(() => {
            this.searchText = '';
            this.applyFilter();
          });
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 10 });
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
            if (record.note) {
              Text(record.note)
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(1);
            }
            if (record.detail !== undefined && record.detail !== null && record.detail.length > 0) {
              Text(`·${record.detail}`)
                .fontSize(12)
                .fontColor($r('app.color.text_light'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(0)
                .margin({ left: record.note ? 4 : 0 });
            }
          }
          .width('100%')
          .margin({ top: 2 });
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
    }
    .width('92%')
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(16)
  }
}
