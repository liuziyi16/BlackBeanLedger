import { router } from '@kit.ArkUI';
import { ThemePreferences } from '../utils/ThemePreferences';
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

/**
 * 设置内容组件（嵌入底部 Tab 或独立使用）
 *
 * 提供数据同步、深色模式两个配置入口。
 * 视觉：透明背景 + 顶部星光标题 + 带线性图标的分组列表，跟随浅色/深色主题。
 */
@Component
export struct SettingsContent {
  @State colorModeLabel: string = '跟随系统';
  @State syncLabel: string = '未配置';
  // 内嵌 Tab 组件无 onPageShow，由 Index 切到设置页时递增此值触发刷新
  @Prop @Watch('onRefreshTickChanged') refreshTick: number = 0;
  private themePrefs: ThemePreferences = ThemePreferences.getInstance();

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

  /** 预算图标（¥） */
  @Builder
  budgetIcon() {
    Text('¥')
      .fontSize(18)
      .fontColor(this.iconColor)
      .fontWeight(FontWeight.Bold)
  }

  /** 导出图标（环形图示意） */
  @Builder
  exportIcon() {
    Text('📊')
      .fontSize(17)
  }

  /**
   * 右侧状态文字：必须直接读 @State，不能经 @Builder 按值传参，
   * 否则状态变化后这里不刷新（ArkUI @Builder 参数按值传递的已知行为）。
   */
  private rowValue(key: number): string {
    if (key === 2) {
      return this.syncLabel;
    } else if (key === 3) {
      return this.colorModeLabel;
    }
    return '';
  }

  /** 单行设置项：左侧图标 + 标题，右侧状态 + 箭头 */
  @Builder
  settingRow(iconIdx: number, label: string, valueKey: number, onClick: () => void) {
    Row() {
      Stack() {
        if (iconIdx === 2) {
          this.syncIcon();
        } else if (iconIdx === 4) {
          this.budgetIcon();
        } else if (iconIdx === 5) {
          this.exportIcon();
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

      // 分组列表：4 行设置项（预算 / 导出此前是孤岛页，无入口）
      Column() {
        this.settingRow(2, '数据同步', 2, () => {
          router.pushUrl({ url: 'pages/SyncSettingsPage' });
        });
        Divider().color(this.rowDivider).strokeWidth(0.5);
        this.settingRow(3, '深色模式', 3, () => {
          router.pushUrl({ url: 'pages/DarkModePage' });
        });
        Divider().color(this.rowDivider).strokeWidth(0.5);
        this.settingRow(4, '预算设置', 0, () => {
          router.pushUrl({ url: 'pages/BudgetSetPage' });
        });
        Divider().color(this.rowDivider).strokeWidth(0.5);
        this.settingRow(5, '图表导出', 0, () => {
          router.pushUrl({ url: 'pages/ExportChartPage' });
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
