import { accent2Of, accent2SoftOf, accentDeepOf, accentOf, accentSoftOf, fh, fs } from '../styles/AppTheme';
/**
 * v20 同步进度卡（统一入口）：下拉深拉同步与本地新增/编辑/删除后的
 * 自动同步共用同一张浮动实体卡，替代 v17 的纯文字状态栏。
 *
 * 数据由 Index 从 SyncService 的进度事件转发进来（本组件只负责呈现）：
 *   stage 1=连接 2=拉取 3=推送 4=合并 5=完成 6=失败
 * percent 为 Index 平滑动画后的显示值（0~100），这里只做宽度映射，
 * 再叠一层 .animation 让宽度变化本身也连续，不跳格。
 * 失败态整卡可点重试（onRetry 由 Index 注入，再走 quickSync 同一入口）。
 */
@Component
export struct SyncProgressCard {
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  @Prop stage: number = 1;
  @Prop percent: number = 0;
  @Prop detail: string = '';
  /** 标题覆盖（空串=按阶段默认标题） */
  @Prop title: string = '';
  @Prop pushed: number = 0;
  @Prop pulled: number = 0;
  onRetry?: () => void;
  /** 入场动画开关：挂载后下一帧置 true，卡片淡入 + 轻微上浮落位 */
  @State entered: boolean = false;
  /** 同步中呼吸光晕：定时翻转，驱动图标底圈缩放/透明度 */
  @State pulse: boolean = false;
  private pulseTimer: number = -1;
  private enterTimer: number = -1;

  aboutToAppear(): void {
    this.enterTimer = setTimeout(() => {
      this.entered = true;
      this.enterTimer = -1;
    }, 30);
    this.pulseTimer = setInterval(() => {
      this.pulse = !this.pulse;
    }, 900);
  }

  aboutToDisappear(): void {
    if (this.enterTimer >= 0) {
      clearTimeout(this.enterTimer);
      this.enterTimer = -1;
    }
    if (this.pulseTimer >= 0) {
      clearInterval(this.pulseTimer);
      this.pulseTimer = -1;
    }
  }

  private stageTitle(): string {
    if (this.title.length > 0) {
      return this.title;
    }
    if (this.stage === 5) {
      return '同步完成';
    }
    if (this.stage === 6) {
      return '同步失败';
    }
    if (this.stage === 2) {
      return '正在拉取';
    }
    if (this.stage === 3) {
      return '正在推送';
    }
    if (this.stage === 4) {
      return '正在合并';
    }
    return '正在连接';
  }

  /** 阶段点阵：连接/拉取/推送/合并四步，已达步亮起，当前步放大 */
  private dotColor(step: number): ResourceColor {
    if (this.stage === 6) {
      return step <= 4 ? $r('app.color.expense_red') : $r('app.color.progress_track');
    }
    if (this.stage === 5 || step < this.stage) {
      return $r('app.color.income_green');
    }
    if (step === this.stage) {
      return accent2Of(this.themeAccent);
    }
    return $r('app.color.progress_track');
  }

  @Builder
  stageDots() {
    Row() {
      Row().width(this.stage === 1 ? 14 : 6).height(6).borderRadius(3)
        .backgroundColor(this.dotColor(1))
        .animation({ duration: 300, curve: Curve.EaseOut });
      Row().width(this.stage === 2 ? 14 : 6).height(6).borderRadius(3)
        .backgroundColor(this.dotColor(2)).margin({ left: 5 })
        .animation({ duration: 300, curve: Curve.EaseOut });
      Row().width(this.stage === 3 ? 14 : 6).height(6).borderRadius(3)
        .backgroundColor(this.dotColor(3)).margin({ left: 5 })
        .animation({ duration: 300, curve: Curve.EaseOut });
      Row().width(this.stage === 4 ? 14 : 6).height(6).borderRadius(3)
        .backgroundColor(this.dotColor(4)).margin({ left: 5 })
        .animation({ duration: 300, curve: Curve.EaseOut });
    }
    .alignItems(VerticalAlign.Center)
  }

  /** 状态图标：同步中=渐变光晕圆点（呼吸），完成=矢量对勾，失败=感叹号 */
  @Builder
  statusIcon() {
    Stack({ alignContent: Alignment.Center }) {
      // 呼吸光晕（仅同步中）：底圈随 pulse 缩放淡出
      if (this.stage < 5) {
        Row()
          .width(34)
          .height(fh(34, this.fontScale))
          .borderRadius(17)
          .backgroundColor(accent2SoftOf(this.themeAccent))
          .opacity(this.pulse ? 0.45 : 0.95)
          .scale({ x: this.pulse ? 1.12 : 0.92, y: this.pulse ? 1.12 : 0.92 })
          .animation({ duration: 850, curve: Curve.EaseInOut });
      } else {
        Row()
          .width(34)
          .height(fh(34, this.fontScale))
          .borderRadius(17)
          .backgroundColor(this.stage === 5 ?
            $r('app.color.category_bg_income') : $r('app.color.category_bg_expense'));
      }
      if (this.stage === 5) {
        // 对勾：短横 + 长横旋转拼合（与全 App 形状绘图标同一写法）
        Row().width(7).height(2.4).borderRadius(1.2)
          .backgroundColor($r('app.color.income_green'))
          .rotate({ angle: 45 }).offset({ x: -4.5, y: 1.5 });
        Row().width(12).height(2.4).borderRadius(1.2)
          .backgroundColor($r('app.color.income_green'))
          .rotate({ angle: -50 }).offset({ x: 2.5, y: -0.5 });
      } else if (this.stage === 6) {
        Column() {
          Row().width(2.6).height(9).borderRadius(1.3)
            .backgroundColor($r('app.color.expense_red'));
          Row().width(2.6).height(2.6).borderRadius(1.3)
            .backgroundColor($r('app.color.expense_red')).margin({ top: 2.5 });
        }
        .alignItems(HorizontalAlign.Center)
      } else {
        // 同步中：紫蓝渐变芯 + 白色上行箭头意象（两条斜线）
        Row()
          .width(22)
          .height(22)
          .borderRadius(11)
          .linearGradient({
            direction: GradientDirection.RightBottom,
            colors: [[accent2Of(this.themeAccent), 0], [accent2Of(this.themeAccent), 1]]
          });
        Row().width(7).height(2).borderRadius(1)
          .backgroundColor($r('app.color.text_on_dark'))
          .rotate({ angle: -45 }).offset({ x: -2.4, y: -2 });
        Row().width(7).height(2).borderRadius(1)
          .backgroundColor($r('app.color.text_on_dark'))
          .rotate({ angle: 45 }).offset({ x: 2.4, y: -2 });
        Row().width(2).height(8).borderRadius(1)
          .backgroundColor($r('app.color.text_on_dark'))
          .offset({ x: 0, y: 2.5 });
      }
    }
    .width(38)
    .height(fh(38, this.fontScale))
  }

  build() {
    Column() {
      Row() {
        this.statusIcon()
        Column() {
          Row() {
            Text(this.stageTitle())
              .fontSize(fs(15, this.fontScale))
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
              .maxLines(1);
            Blank();
            if (this.stage < 5) {
              Text(`${Math.round(this.percent)}%`)
                .fontSize(fs(13, this.fontScale))
                .fontWeight(FontWeight.Medium)
                .fontColor(accent2Of(this.themeAccent));
            } else if (this.stage === 6) {
              Text('点按重试')
                .fontSize(fs(12, this.fontScale))
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.expense_red'))
                .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                .backgroundColor($r('app.color.category_bg_expense'))
                .borderRadius(10);
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          // 副文案：阶段说明 / 完成计数 / 失败原因（两行封顶，不撑高卡片）
          Text(this.detail.length > 0 ? this.detail : ' ')
            .fontSize(fs(12, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 2 });

          // 推送/拉取计数胶囊：有数才出现，同步中途也能看到已推条数
          if (this.pushed > 0 || this.pulled > 0) {
            Row() {
              if (this.pushed > 0) {
                Text(`↑ 已推送 ${this.pushed} 条`)
                  .fontSize(fs(11, this.fontScale))
                  .fontColor(accent2Of(this.themeAccent))
                  .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                  .backgroundColor(accent2SoftOf(this.themeAccent))
                  .borderRadius(9);
              }
              if (this.pulled > 0) {
                Text(`↓ 已拉取 ${this.pulled} 条`)
                  .fontSize(fs(11, this.fontScale))
                  .fontColor(accent2Of(this.themeAccent))
                  .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                  .backgroundColor($r('app.color.surface_secondary'))
                  .borderRadius(9)
                  .margin({ left: this.pushed > 0 ? 6 : 0 });
              }
            }
            .margin({ top: 6 })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 10 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 渐变进度条：轨道 + 填充（填充宽度随 percent 平滑动画）
      Stack({ alignContent: Alignment.Start }) {
        Row()
          .width('100%')
          .height(6)
          .borderRadius(3)
          .backgroundColor($r('app.color.progress_track'));
        if (this.stage === 5) {
          Row()
            .width(`${Math.max(0, Math.min(100, this.percent))}%`)
            .height(6)
            .borderRadius(3)
            .linearGradient({
              direction: GradientDirection.RightBottom,
              colors: [[$r('app.color.income_green'), 0], [accent2Of(this.themeAccent), 1]]
            })
            .animation({ duration: 420, curve: Curve.EaseOut });
        } else if (this.stage === 6) {
          Row()
            .width(`${Math.max(0, Math.min(100, this.percent))}%`)
            .height(6)
            .borderRadius(3)
            .linearGradient({
              direction: GradientDirection.RightBottom,
              colors: [[$r('app.color.expense_red'), 0], [accentOf(this.themeAccent), 1]]
            })
            .animation({ duration: 420, curve: Curve.EaseOut });
        } else {
          Row()
            .width(`${Math.max(0, Math.min(100, this.percent))}%`)
            .height(6)
            .borderRadius(3)
            .linearGradient({
              direction: GradientDirection.RightBottom,
              colors: [[accent2Of(this.themeAccent), 0], [accent2Of(this.themeAccent), 0.65],
                [accentOf(this.themeAccent), 1]]
            })
            .animation({ duration: 420, curve: Curve.EaseOut });
        }
      }
      .width('100%')
      .margin({ top: 12 })

      Row() {
        this.stageDots()
        Blank();
        Text(this.stage === 5 ? '已与服务端一致' :
          (this.stage === 6 ? '本地数据已保存，不会丢失' : '连接 · 拉取 · 推送 · 合并'))
          .fontSize(fs(10, this.fontScale))
          .fontColor($r('app.color.text_light'));
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 8 })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 13, bottom: 11 })
    .backgroundColor($r('app.color.card_background'))
    .border({ width: 1, color: $r('app.color.border_soft') })
    .borderRadius(20)
    .shadow({ radius: 28, color: $r('app.color.shadow_color'), offsetY: 12 })
    .opacity(this.entered ? 1 : 0)
    .offset({ y: this.entered ? 0 : -14 })
    .animation({ duration: 320, curve: Curve.EaseOut })
    .onClick(() => {
      if (this.stage === 6) {
        this.onRetry?.();
      }
    })
  }
}
