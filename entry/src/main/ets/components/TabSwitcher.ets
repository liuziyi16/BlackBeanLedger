/**
 * 支出 / 收入 Tab 切换器
 *
 * 选中态背景可能是服务端下发的任意颜色（#rrggbb），文字色必须按背景明暗
 * 自动取黑或白，避免出现「选中后文字看不清」。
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

  build() {
    Row() {
      // 支出 Tab
      Column() {
        Text('支出')
          .fontSize(18)
          .fontWeight(this.currentType === 'expense' ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(this.currentType === 'expense' ?
            this.textColorFor(this.expenseColor, $r('app.color.text_primary')) :
            $r('app.color.text_secondary'))
          .padding({ top: 16, bottom: 12 });
        if (this.currentType === 'expense') {
          Divider().width(28).height(3).color($r('app.color.accent_orange')).borderRadius(2);
        } else {
          Divider().width(28).height(3).color(Color.Transparent);
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Center)
      .borderRadius(12)
      .margin({ left: 6, right: 6, top: 6, bottom: 6 })
      .backgroundColor(this.currentType === 'expense' && this.expenseColor.length > 0 ?
        this.expenseColor : Color.Transparent)
      .onClick(() => this.onChange?.('expense'));

      // 收入 Tab
      Column() {
        Text('收入')
          .fontSize(18)
          .fontWeight(this.currentType === 'income' ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(this.currentType === 'income' ?
            this.textColorFor(this.incomeColor, $r('app.color.income_green')) :
            $r('app.color.text_secondary'))
          .padding({ top: 16, bottom: 12 });
        if (this.currentType === 'income') {
          Divider().width(28).height(3).color($r('app.color.income_green')).borderRadius(2);
        } else {
          Divider().width(28).height(3).color(Color.Transparent);
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Center)
      .borderRadius(12)
      .margin({ left: 6, right: 6, top: 6, bottom: 6 })
      .backgroundColor(this.currentType === 'income' && this.incomeColor.length > 0 ?
        this.incomeColor : Color.Transparent)
      .onClick(() => this.onChange?.('income'));
    }
    .width('100%')
    .backgroundColor($r('app.color.card_background'))
    .padding({ left: 40, right: 40 });
  }
}
