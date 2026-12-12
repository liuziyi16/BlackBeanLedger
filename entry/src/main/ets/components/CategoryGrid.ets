import { CategoryItem } from '../constants/CategoryConstants';
import { CategoryStore } from '../common/CategoryStore';

/**
 * 分类宫格选择器（4 列）
 */
@Component
export struct CategoryGrid {
  @Prop categories: CategoryItem[] = [];
  @Link selectedCategory: string;
  /** 颜色版本号：并入 ForEach key，同步改色/改图标后强制重建（v15；本组件当前无调用方，防复活时踩 key 复用坑） */
  @Prop colorVersion: number = 0;

  build() {
    Column() {
      Grid() {
        ForEach(this.categories, (item: CategoryItem) => {
          GridItem() {
            this.buildItem(item);
          }
        }, (item: CategoryItem) => `${item.name}_${item.icon}_${item.label}_${this.colorVersion}`)
      }
      .columnsTemplate('1fr 1fr 1fr 1fr')
      .rowsGap(14)
      .columnsGap(10)
      .padding(16)
      .width('100%')
      .backgroundColor($r('app.color.card_background'))
    }
  }

  @Builder
  buildItem(item: CategoryItem) {
    Column() {
      Text(item.icon)
        .fontSize(30);

      Text(item.label)
        .fontSize(13)
        .fontColor(this.selectedCategory === item.name ?
          $r('app.color.category_text_selected') :
          $r('app.color.text_medium'))
        .fontWeight(this.selectedCategory === item.name ? FontWeight.Medium : FontWeight.Normal)
        .margin({ top: 8 });
    }
    .width('100%')
    .padding({ top: 14, bottom: 14 })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .borderRadius(16)
    .shadow(this.selectedCategory === item.name ?
      { radius: 10, color: '#33FF7A29', offsetY: 3 } :
      { radius: 0, color: Color.Transparent, offsetY: 0 })
    .backgroundColor(this.selectedCategory === item.name ?
      $r('app.color.category_bg_selected') :
      (CategoryStore.getInstance().getCatColor(item.name) ?? $r('app.color.page_background')))
    .border({
      width: this.selectedCategory === item.name ? 1.5 : 0,
      color: $r('app.color.accent_orange')
    })
    .onClick(() => {
      this.selectedCategory = item.name;
    });
  }
}
