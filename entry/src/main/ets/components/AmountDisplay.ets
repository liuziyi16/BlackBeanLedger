/**
 * 金额展示区——表达式 + 计算结果预览
 * 现代样式：更大的金额字号、更克制的次级文字、圆角卡片。
 */
@Component
export struct AmountDisplay {
  @Prop expression: string = '';
  @Prop preview: string = '';

  build() {
    Column() {
      Row() {
        Text('¥')
          .fontSize(34)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .margin({ right: 4 });

        Text(this.expression || '0')
          .fontSize(52)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .textAlign(TextAlign.Start)
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis });
      }
      .justifyContent(FlexAlign.Start)
      .alignItems(VerticalAlign.Center)
      .width('100%');

      if (this.preview !== '') {
        Text(`= ${this.preview}`)
          .fontSize(20)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .padding({ top: 8 });
      }
    }
    .width('100%')
    .padding({ left: 24, right: 24, top: 24, bottom: 24 })
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(20)
    .shadow({ radius: 12, color: $r('app.color.shadow_color'), offsetY: 4 })
    .alignItems(HorizontalAlign.Start)
  }
}
