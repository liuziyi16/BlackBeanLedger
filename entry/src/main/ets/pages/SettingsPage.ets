import { router, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { ThemePreferences } from '../utils/ThemePreferences';
import { BudgetPreferences } from '../utils/BudgetPreferences';
import { ExportUtil } from '../utils/ExportUtil';
import { SyncConfig } from '../common/SyncConfig';
import { GlassIcon } from '../styles/GlassButton';

/** 模式显示名映射 */
function getModeLabel(mode: string): string {
  switch (mode) {
    case 'light':
      return '普通模式';
    case 'dark':
      return '深色模式';
    default:
      return '跟随系统';
  }
}

/** 数据导出格式选择弹框：与其它弹框统一（主题卡片背景 + 圆角16 + 标题栏） */
@CustomDialog
struct ExportFormatDialog {
  controller: CustomDialogController;
  onPick?: (index: number) => void;

  build() {
    Column() {
      // 标题栏
      Row() {
        Text('取消')
          .fontSize(15)
          .fontColor($r('app.color.text_secondary'))
          .width(56)
          .textAlign(TextAlign.Start)
          .onClick(() => { this.controller.close(); });
        Text('选择导出格式')
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center);
        Blank().width(56);
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 8 });

      // 选项
      Row() {
        Text('📄').fontSize(20).margin({ right: 12 });
        Text('CSV 文件').fontSize(15).fontColor($r('app.color.text_primary')).layoutWeight(1);
        Text('明细表格').fontSize(12).fontColor($r('app.color.text_secondary'));
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 14, bottom: 14 })
      .onClick(() => { this.onPick?.(0); this.controller.close(); });

      Divider().color($r('app.color.divider')).strokeWidth(0.5);

      Row() {
        Text('📊').fontSize(20).margin({ right: 12 });
        Text('图表截图').fontSize(15).fontColor($r('app.color.text_primary')).layoutWeight(1);
        Text('图片').fontSize(12).fontColor($r('app.color.text_secondary'));
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 14, bottom: 14 })
      .onClick(() => { this.onPick?.(1); this.controller.close(); });
    }
    .width('92%')
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(16)
    .padding({ bottom: 8 });
  }
}

/**
 * 设置内容组件（嵌入底部 Tab 或独立使用）
 *
 * 提供预算设置、数据导出、深色模式、数据同步等配置入口。
 * 视觉：透明背景 + 顶部星光标题 + 带线性图标的分组列表，跟随浅色/深色主题。
 */
@Component
export struct SettingsContent {
  @State colorModeLabel: string = '跟随系统';
  @State budgetLabel: string = '未设置';
  @State syncLabel: string = '未配置';
  // 内嵌 Tab 组件无 onPageShow，由 Index 切到设置页时递增此值触发刷新
  @Prop @Watch('onRefreshTickChanged') refreshTick: number = 0;
  private themePrefs: ThemePreferences = ThemePreferences.getInstance();
  private budgetPrefs: BudgetPreferences = BudgetPreferences.getInstance();
  private exportController: CustomDialogController = new CustomDialogController({
    builder: ExportFormatDialog({ onPick: (index: number): void => { this.onExportPick(index); } }),
    autoCancel: true,
    alignment: DialogAlignment.Center,
    customStyle: true,
    cornerRadius: 16
  });

  // 主题配色：跟随浅色/深色模式，不再用固定深蓝卡片
  private cardBg: ResourceColor = Color.Transparent;
  private rowBg: ResourceColor = Color.Transparent;
  private rowDivider: ResourceColor = $r('app.color.divider');
  private titleColor: ResourceColor = $r('app.color.text_primary');
  private subColor: ResourceColor = $r('app.color.text_secondary');
  private valueColor: ResourceColor = $r('app.color.text_secondary');
  private iconColor: ResourceColor = $r('app.color.accent_blue');
  /** 图标挖空色：行变透明后，月牙挖空要用页面背景色才有对比 */
  private cutoutColor: ResourceColor = $r('app.color.page_background');

  aboutToAppear(): void {
    this.refreshLabels();
  }

  onPageShow(): void {
    this.refreshLabels();
  }

  onRefreshTickChanged(): void {
    this.refreshLabels();
  }

  private refreshLabels(): void {
    this.colorModeLabel = getModeLabel(this.themePrefs.getColorModeSync());
    const budget: number = this.budgetPrefs.getBudgetSync();
    this.budgetLabel = budget > 0 ? `¥${budget}` : '未设置';
    this.refreshSyncLabel();
  }

  private syncRetryCount: number = 0;

  private async refreshSyncLabel(): Promise<void> {
    const cfg: SyncConfig = SyncConfig.getInstance();
    // 内嵌 Tab 组件拿不到可靠的 UIAbilityContext，不能自己 init。
    // 配置由 EntryAbility 异步初始化；这里轮询等待其完成（最多 ~3s）。
    if (!cfg.isInitialized() || !cfg.isReady()) {
      if (this.syncRetryCount < 15) {
        this.syncRetryCount++;
        setTimeout((): void => {
          this.refreshSyncLabel();
        }, 200);
      } else {
        this.syncLabel = '未配置';
      }
      return;
    }
    this.syncRetryCount = 0;
    const lastAt: number = await cfg.getLastSyncAt();
    this.syncLabel = lastAt > 0 ? '已开启' : '已配置·待同步';
  }

  /** 弹出导出格式选择（自绘弹框，与其它弹框风格一致） */
  private showExportSheet(): void {
    this.exportController.open();
  }

  /** 导出格式选择回调 */
  private onExportPick(index: number): void {
    if (index === 0) {
      this.exportCSV();
    } else if (index === 1) {
      router.pushUrl({ url: 'pages/ExportChartPage' });
    }
  }

  /** 导出 CSV */
  private async exportCSV(): Promise<void> {
    const content: string = await ExportUtil.buildCSVContent();
    if (!content) {
      promptAction.showToast({ message: '暂无数据可导出', duration: 1500 });
      return;
    }
    try {
      const context: common.UIAbilityContext =
        this.getUIContext().getHostContext() as common.UIAbilityContext;
      const ok: boolean = await ExportUtil.saveTextFile(context, content, '记账明细.csv');
      if (ok) {
        promptAction.showToast({ message: 'CSV 已导出', duration: 1500 });
      }
    } catch (e) {
      console.error(`CSV 导出失败: ${JSON.stringify(e)}`);
    }
  }

  // ---------------- 线性图标 ----------------

  /**
   * 顶部星光图标（饱满四角星）：
   * Path.commands 坐标在多轮调试中始终无法撑满容器（渲染偏小且偏左上），
   * 改用 Unicode 实心四角星字符 + fontSize 直接控制大小，所见即所得、天然居中。
   */
  @Builder
  starIcon() {
    Text('✦')
      .fontSize(38)
      .fontColor(this.iconColor)
      .fontWeight(FontWeight.Bold)
  }

  /** 预算图标（钱包：圆角方框 + 横向开口） */
  @Builder
  budgetIcon() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(13)
        .height(11)
        .border({ width: 1.5, color: this.iconColor })
        .borderRadius(2);
      Row()
        .width(4)
        .height(1.5)
        .backgroundColor(this.iconColor)
        .borderRadius(1)
        .offset({ x: 4, y: 0 });
    }
    .width(18)
    .height(18)
  }

  /** 导出图标（方框 + 向上箭头） */
  @Builder
  exportIcon() {
    Stack({ alignContent: Alignment.Center }) {
      Path()
        .commands('M 3 9 L 3 15 L 15 15 L 15 9')
        .stroke(this.iconColor)
        .strokeWidth(1.8)
        .fill(Color.Transparent);
      Path()
        .commands('M 9 11 L 9 3 M 6 6 L 9 3 L 12 6')
        .stroke(this.iconColor)
        .strokeWidth(1.8)
        .fill(Color.Transparent);
    }
    .width(18)
    .height(18)
    .scale({ x: 1.45, y: 1.45 })
  }

  /** 同步图标（开口环 + 箭头） */
  @Builder
  syncIcon() {
    Stack({ alignContent: Alignment.Center }) {
      Path()
        .commands('M 13 5 A 6 6 0 1 0 14 10')
        .stroke(this.iconColor)
        .strokeWidth(1.8)
        .fill(Color.Transparent);
      Path()
        .commands('M 10 2 L 14 3 L 14 7')
        .stroke(this.iconColor)
        .strokeWidth(1.8)
        .fill(Color.Transparent);
    }
    .width(18)
    .height(18)
    .scale({ x: 1.45, y: 1.45 })
  }

  /** 深色模式图标（月牙）：两圆叠加，覆盖圆用行背景色挖出弯月，天然居中不跑偏；大小与预算图标一致 */
  @Builder
  themeIcon() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(13)
        .height(13)
        .borderRadius(7)
        .backgroundColor(this.iconColor);
      Row()
        .width(11)
        .height(11)
        .borderRadius(6)
        .backgroundColor(this.cutoutColor)
        .offset({ x: 3, y: -2 });
    }
    .width(18)
    .height(18)
  }

  /**
   * 右侧状态文字：必须直接读 @State，不能经 @Builder 按值传参，
   * 否则状态变化后这里不刷新（ArkUI @Builder 参数按值传递的已知行为）。
   */
  private rowValue(key: number): string {
    if (key === 0) {
      return this.budgetLabel;
    } else if (key === 2) {
      return this.syncLabel;
    } else if (key === 3) {
      return this.colorModeLabel;
    }
    return 'CSV / 图表';
  }

  /** 单行设置项：左侧图标 + 标题，右侧状态 + 箭头 */
  @Builder
  settingRow(iconIdx: number, label: string, valueKey: number, onClick: () => void) {
    Row() {
      Stack() {
        if (iconIdx === 0) {
          this.budgetIcon();
        } else if (iconIdx === 1) {
          this.exportIcon();
        } else if (iconIdx === 2) {
          this.syncIcon();
        } else {
          this.themeIcon();
        }
      }
      .width(28)
      .height(28)
      .margin({ right: 12 });

      Text(label)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.titleColor)
        .layoutWeight(1);

      Text(this.rowValue(valueKey))
        .fontSize(13)
        .fontColor(this.valueColor)
        .margin({ right: 6 });

      Text('›')
        .fontSize(20)
        .fontColor(this.subColor);
    }
    .width('100%')
    .height(58)
    .padding({ left: 16, right: 16 })
    .backgroundColor(this.rowBg)
    .onClick(onClick)
  }

  build() {
    Column() {
      // 顶部深蓝卡片：星光图标 + 标题 + 副标题
      Column() {
        Stack({ alignContent: Alignment.Center }) {
          Row()
            .width(56)
            .height(56)
            .borderRadius(28)
            .backgroundColor(Color.Transparent)
            .border({ width: 1, color: this.iconColor });
          this.starIcon();
        }
        .width(56)
        .height(56)
        .margin({ bottom: 10 });

        Text('星记账')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.titleColor);

        Text('让每一笔收支都清晰可见')
          .fontSize(12)
          .fontColor(this.subColor)
          .margin({ top: 5 });
      }
      .width('100%')
      .padding({ top: 28, bottom: 22 })
      .backgroundColor(this.cardBg)
      .borderRadius({ topLeft: 18, topRight: 18 })

      // 分组列表：4 行设置项
      Column() {
        this.settingRow(0, '每月预算', 0, () => {
          router.pushUrl({ url: 'pages/BudgetSetPage' });
        });
        Divider().color(this.rowDivider).strokeWidth(0.5);
        this.settingRow(1, '数据导出', 1, () => {
          this.showExportSheet();
        });
        Divider().color(this.rowDivider).strokeWidth(0.5);
        this.settingRow(2, '数据同步', 2, () => {
          router.pushUrl({ url: 'pages/SyncSettingsPage' });
        });
        Divider().color(this.rowDivider).strokeWidth(0.5);
        this.settingRow(3, '深色模式', 3, () => {
          router.pushUrl({ url: 'pages/DarkModePage' });
        });
      }
      .width('100%')
      .backgroundColor(this.cardBg)
      .borderRadius({ bottomLeft: 18, bottomRight: 18 })
      .padding({ bottom: 8 })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: 20, bottom: 16 })
    .backgroundColor($r('app.color.page_background'))
  }
}

/**
 * 设置页面（独立路由入口，保留顶部导航栏 ← 返回按钮）
 */
@Entry
@Component
struct SettingsPage {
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

        Text('设置')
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

      SettingsContent()
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'));
  }
}
