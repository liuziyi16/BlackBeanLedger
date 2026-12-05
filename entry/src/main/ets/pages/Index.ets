import { router } from '@kit.ArkUI';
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
    this.groups = groups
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
  private db: RecordDatabase = RecordDatabase.getInstance();
  private dataSource: RecordGroupDataSource = new RecordGroupDataSource();
  private tabTitles: string[] = ['明细', '统计'];
  private pollTimer: number = -1;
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

  aboutToAppear(): void {
    // 重新创建 dialogController，绑定正确的 this 上下文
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

  /**
   * 记账弹窗保存成功后的回调
   */
  async onRecordSaved(): Promise<void> {
    await this.loadData();
  }

  /**
   * 加载统计数据与记录列表
   */
  async loadData(): Promise<void> {
    try {
      const currentYM = DateUtil.getCurrentYearMonth();
      const year: number = currentYM.year;
      const month: number = currentYM.month;
      this.monthTitle = `${year}年${String(month).padStart(2, '0')}月`;

      // 使用 getMonthStats 一次性获取月度统计
      const stats = await this.db.getMonthStats(year, month);
      this.monthlyIncome = stats.totalIncome;
      this.monthlyExpense = stats.totalExpense;
      this.monthlyBalance = this.monthlyIncome - this.monthlyExpense;

      // 加载全部记录并分组，dataVersion 递增使 LazyForEach 键值变化触发刷新
      const allRecords: Record[] = await this.db.getAllRecords();
      const groups: RecordGroup[] = this.groupRecordsByDate(allRecords);
      this.dataSource.setData(groups);
      this.dataVersion++;
      this.isEmpty = groups.length === 0;
    } catch (err) {
      console.error(`首页数据加载失败: ${JSON.stringify(err)}`);
    }
  }

  /**
   * 将记录按日期分组
   */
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
      group.dateLabel = DateUtil.formatDateDisplay(datePart);
      group.records = recs;
      groups.push(group);
    });
    return groups;
  }

  /**
   * 下拉刷新
   */
  async onRefresh(): Promise<void> {
    this.isRefreshing = true;
    await this.loadData();
    setTimeout(() => {
      this.isRefreshing = false;
    }, 500);
  }

  build() {
    Tabs({ index: this.currentTabIndex }) {
      // Tab 0: 明细
      TabContent() {
        Stack({ alignContent: Alignment.Bottom }) {
          Column() {
            // 月份标题
            Row() {
              Text(this.monthTitle)
                .fontSize(18)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.text_primary'))
                .layoutWeight(1);

              Button() {
                Text('⚙️')
                  .fontSize(20);
              }
              .type(ButtonType.Circle)
              .backgroundColor(Color.Transparent)
              .width(40).height(40)
              .onClick(() => {
                router.pushUrl({ url: 'pages/SettingsPage' });
              });
            }
            .width('100%')
            .padding({ left: 16, top: 16, bottom: 12 });

            // 黑色统计卡片
            this.buildStatsCard();

            // 记录列表
            Refresh({ refreshing: $$this.isRefreshing }) {
              List() {
                if (this.isEmpty) {
                  ListItem() {
                    this.buildEmptyState();
                  }
                }
                LazyForEach(this.dataSource, (group: RecordGroup, groupIndex: number) => {
                  ListItemGroup({ header: this.buildGroupHeader(group.dateLabel) }) {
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
                }, (group: RecordGroup, groupIndex: number) => `${this.dataVersion}_${groupIndex}`)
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

          // 黑色圆形加号按钮（底部居中悬浮）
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

  /**
   * 黑色渐变统计卡片
   */
  @Builder
  buildStatsCard() {
    Stack() {
      // 渐变背景
      Column()
        .width('100%')
        .height(140)
        .borderRadius(16)
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [[$r('app.color.dark_card_gradient_start'), 0], [$r('app.color.dark_card_background'), 1]]
        });

      // 内容层
      Column() {
        // 本月结余 - 大号数字
        Text('¥' + this.formatAmount(this.monthlyBalance))
          .fontSize(36)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_on_dark'))
          .fontFamily('HarmonyOS Sans')
          .margin({ bottom: 12 });

        // 收入支出行
        Row() {
          // 本月收入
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

          // 本月支出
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

  /**
   * 分组头部
   */
  @Builder
  buildGroupHeader(label: string) {
    Text(label)
      .fontSize(13)
      .fontColor($r('app.color.text_secondary'))
      .fontWeight(FontWeight.Medium)
      .padding({ left: 16, top: 14, bottom: 6 })
      .backgroundColor($r('app.color.page_background'))
  }

  /**
   * 单条记录行
   */
  @Builder
  buildRecordRow(record: Record) {
    Row() {
      // 分类图标（Emoji）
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

      // 分类名和备注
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
              // 明细跟在备注后面，灰色小字，不换行不撑破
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

      // 金额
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

  /**
   * 空状态
   */
  @Builder
  buildEmptyState() {
    Column() {
      Text('📋')
        .fontSize(56)
        .margin({ bottom: 16 });
      Text('暂无记录')
        .fontSize(16)
        .fontColor($r('app.color.text_secondary'))
        .margin({ bottom: 4 });
      Text('点击右下角 + 按钮开始记账')
        .fontSize(14)
        .fontColor($r('app.color.text_light'));
    }
    .width('100%')
    .height(300)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  /**
   * 格式化金额（千分位）
   */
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
