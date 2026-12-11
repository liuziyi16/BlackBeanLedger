/**
 * 支出 / 收入 Tab 切换器 —— 现代分段胶囊（segmented pill）
 *
 * 选中态背景可能是服务端下发的任意颜色（#rrggbb），文字色必须按背景明暗
 * 自动取黑或白，避免出现「选中后文字看不清」。
 * 未配色时兜底：支出用 accent_orange，收入用 income_green。
 */
@Component
export struct TabSwitcher {
  @Prop currentType: 'expense' | 'income' = 'expense';
  onChange?: (type: 'expense' | 'income') => void;
  /** NocoDB「收支」选项配的颜色（#rrggbb）；空串表示没配，用主题色兜底 */
  @Prop incomeColor: string = '';
  @Prop expenseColor: string = '';

  /**
   * 根据背景色算一个对比度足够的文字色：
   * 亮背景用深灰文字，暗背景用白字；没配颜色时返回空串，用调用方的主题色。
   */
  private textColorFor(bg: string, fallback: ResourceColor): ResourceColor {
    if (bg.length === 0) {
      return fallback;
    }
    const hex: string = bg.replace('#', '');
    if (hex.length !== 6) {
      return fallback;
    }
    const r: number = parseInt(hex.substring(0, 2), 16);
    const g: number = parseInt(hex.substring(2, 4), 16);
    const b: number = parseInt(hex.substring(4, 6), 16);
    if (isNaN(r) || isNaN(g) || isNaN(b)) {
      return fallback;
    }
    // 感知亮度（0~255），阈值 150 以上视为浅色背景
    const luminance: number = 0.299 * r + 0.587 * g + 0.114 * b;
    return luminance > 150 ? '#FF1A1A1A' : '#FFFFFFFF';
  }

  /** 选中态背景：服务端配色优先，否则用主题色兜底 */
  private selectedBg(type: 'expense' | 'income'): ResourceColor {
    if (type === 'expense') {
      return this.expenseColor.length > 0 ? this.expenseColor : $r('app.color.accent_orange');
    }
    return this.incomeColor.length > 0 ? this.incomeColor : $r('app.color.income_green');
  }

  /** 选中态文字色：有服务端配色时按明暗取黑/白，否则白字 */
  private selectedTextColor(type: 'expense' | 'income'): ResourceColor {
    if (type === 'expense') {
      return this.textColorFor(this.expenseColor, '#FFFFFFFF');
    }
    return this.textColorFor(this.incomeColor, '#FFFFFFFF');
  }

  build() {
    Row() {
      // 支出 Tab
      Column() {
        Text('支出')
          .fontSize(16)
          .fontWeight(this.currentType === 'expense' ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.currentType === 'expense' ?
            this.selectedTextColor('expense') : $r('app.color.text_secondary'))
          .padding({ top: 12, bottom: 12 });
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Center)
      .borderRadius(20)
      .backgroundColor(this.currentType === 'expense' ? this.selectedBg('expense') : Color.Transparent)
      .shadow(this.currentType === 'expense' ?
        { radius: 10, color: $r('app.color.shadow_color'), offsetY: 3 } :
        { radius: 0, color: Color.Transparent, offsetY: 0 })
      .animation({ duration: 220, curve: Curve.EaseOut })
      .onClick(() => this.onChange?.('expense'));

      // 收入 Tab
      Column() {
        Text('收入')
          .fontSize(16)
          .fontWeight(this.currentType === 'income' ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.currentType === 'income' ?
            this.selectedTextColor('income') : $r('app.color.text_secondary'))
          .padding({ top: 12, bottom: 12 });
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Center)
      .borderRadius(20)
      .backgroundColor(this.currentType === 'income' ? this.selectedBg('income') : Color.Transparent)
      .shadow(this.currentType === 'income' ?
        { radius: 10, color: $r('app.color.shadow_color'), offsetY: 3 } :
        { radius: 0, color: Color.Transparent, offsetY: 0 })
      .animation({ duration: 220, curve: Curve.EaseOut })
      .onClick(() => this.onChange?.('income'));
    }
    .width('100%')
    .backgroundColor($r('app.color.surface_secondary'))
    .borderRadius(24)
    .padding(4)
  }
}
