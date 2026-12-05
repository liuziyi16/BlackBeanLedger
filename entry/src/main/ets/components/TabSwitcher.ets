/**
 * 支出 / 收入 Tab 切换器
 */
@Component
export struct TabSwitcher {
  @Prop currentType: 'expense' | 'income' = 'expense';
  onChange?: (type: 'expense' | 'income') => void;
  /** NocoDB「收支」选项配的颜色（#rrggbb）；空串表示没配，用原有高亮色兜底 */
  @Prop incomeColor: string = '';
  @Prop expenseColor: string = '';

  build() {
    Row() {
      // 支出 Tab
      Column() {
        Text('支出')
          .fontSize(18)
          .fontWeight(this.currentType === 'expense' ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(this.currentType === 'expense' ?
            $r('app.color.text_primary') :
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
            $r('app.color.income_green') :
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
