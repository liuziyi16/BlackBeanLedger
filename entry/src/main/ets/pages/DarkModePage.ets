import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { promptAction, router } from '@kit.ArkUI';
import { ThemePreferences } from '../utils/ThemePreferences';
import { GlassIcon } from '../styles/GlassButton';
import { accent2Of, accent2SoftOf, accentDeepOf, accentOf, accentSoftOf, fh, fs } from '../styles/AppTheme';

/** 模式选项 */
class ModeOption {
  label: string = '';
  desc: string = '';
  mode: string = '';
}

/**
 * 深色模式设置页 —— 单选：普通模式 / 深色模式 / 跟随系统
 */
@Entry
@Component
struct DarkModePage {
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  @State selectedMode: string = 'system';
  /** putColorMode 进行中：连点不同选项时串行化，避免乱序完成导致选中态与实际模式不一致（area5 L8） */
  @State applying: boolean = false;
  private selectSeq: number = 0;
  /** 已离开/正在退页：返回连点不二次 router.back() 弹掉下一层 */
  private leftPage: boolean = false;
  private options: ModeOption[] = [
    { label: '普通模式', desc: '始终使用浅色外观', mode: 'light' },
    { label: '深色模式', desc: '始终使用深色外观', mode: 'dark' },
    { label: '跟随系统', desc: '跟随系统深浅色设置自动切换', mode: 'system' }
  ];
  private prefs: ThemePreferences = ThemePreferences.getInstance();

  aboutToAppear(): void {
    this.leftPage = false;
    this.selectedMode = this.prefs.getColorModeSync();
  }

  private goBack(): void {
    if (this.leftPage) {
      return;
    }
    this.leftPage = true;
    router.back();
  }

  /** 从子页/后台返回时重读选中态（双击叠页时下层不再过期，area3 M5 本页侧） */
  onPageShow(): void {
    this.leftPage = false;
    if (!this.applying) {
      this.selectedMode = this.prefs.getColorModeSync();
    }
  }

  private async onSelect(mode: string): Promise<void> {
    if (mode === this.selectedMode || this.applying) {
      return;
    }
    const seq: number = ++this.selectSeq;
    this.applying = true;
    try {
      // 先持久化，成功后再应用 + 刷新选中态；持久化失败不应用、不改选中态
      // 注意：putColorMode 失败时返回 false 而不是抛错，必须检查返回值
      const saved: boolean = await this.prefs.putColorMode(mode);
      if (seq !== this.selectSeq) {
        return;
      }
      if (!saved) {
        promptAction.showToast({ message: '切换失败', duration: 1500 });
        return;
      }
      this.selectedMode = mode;
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const appCtx: common.ApplicationContext = ctx.getApplicationContext();

      switch (mode) {
        case 'light':
          appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
          break;
        case 'dark':
          appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
          break;
        default:
          appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
          break;
      }

      promptAction.showToast({ message: '已切换', duration: 1000 });
    } finally {
      if (seq === this.selectSeq) {
        this.applying = false;
      }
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
        .width(40).height(fh(40, this.fontScale))
        .attributeModifier(new GlassIcon())
        .onClick(() => { this.goBack(); });

        Text('深色模式')
          .fontSize(fs(18, this.fontScale))
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center);

        Blank().width(40).height(fh(40, this.fontScale));
      }
      .width('100%')
      .height(fh(56, this.fontScale))
      .padding({ left: 8, right: 8 })
      .backgroundColor($r('app.color.card_background'));

      // 选项列表
      List() {
        ForEach(this.options, (option: ModeOption, index: number) => {
          ListItem() {
            Row() {
              Column() {
                Text(option.label)
                  .fontSize(fs(16, this.fontScale))
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary'));

                Text(option.desc)
                  .fontSize(fs(12, this.fontScale))
                  .fontColor($r('app.color.text_secondary'))
                  .margin({ top: 4 });
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1);

              // 选中标记
              Text(this.selectedMode === option.mode ? '✓' : '')
                .fontSize(fs(20, this.fontScale))
                .fontColor(accent2Of(this.themeAccent))
                .margin({ left: 12 });
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 16, bottom: 16 });
          }
          .opacity(this.applying ? 0.6 : 1)
          .onClick(() => { this.onSelect(option.mode); });
        }, (option: ModeOption) => option.mode);
      }
      .width('100%')
      .layoutWeight(1)
      .backgroundColor($r('app.color.card_background'))
      .divider({ strokeWidth: 0.5, color: $r('app.color.divider'), startMargin: 16 });
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'));
  }
}
