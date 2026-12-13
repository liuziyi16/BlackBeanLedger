import { router, promptAction, componentSnapshot } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { Record } from '../model/RecordModel';
import { RecordDatabase } from '../database/RecordDatabase';
import { getCategoriesByType, CategoryItem, categoryLabel } from '../constants/CategoryConstants';
import { image } from '@kit.ImageKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { GlassGhost, GlassIcon } from '../styles/GlassButton';
import { BTN_DISABLED_OPACITY } from '../styles/DesignTokens';

/** 环形图颜色 */
const RING_COLORS: string[] = [
  '#FF6F00', '#FF5252', '#FF4081', '#E040FB',
  '#7C4DFF', '#448AFF', '#00BCD4', '#4CAF50',
  '#CDDC39', '#FFC107'
];

class ChartItem {
  name: string = '';
  icon: string = '';
  amount: number = 0;
  percent: number = 0;
  color: string = '';
}

/**
 * 图表导出页 —— 展示支出分类环形图，支持截图保存
 */
@Entry
@Component
struct ExportChartPage {
  @State chartItems: ChartItem[] = [];
  @State totalExpense: string = '0.00';
  @State isLoading: boolean = true;
  /** Canvas onReady 已触发（v15 起真正被读：未就绪/未绘制时禁用保存，area4 L6/area5 M15） */
  @State canvasReady: boolean = false;
  /** 当前数据已实际绘制到 Canvas（数据重载后复位，绘制完成才置 true） */
  @State chartDrawn: boolean = false;
  @State saving: boolean = false;
  private loadSeq: number = 0;
  private shownOnce: boolean = false;
  private leftPage: boolean = false;
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ringContext: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private saveTargetId: string = 'export_chart_area';

  aboutToAppear(): void {
    this.leftPage = false;
    this.loadChartData();
  }

  /** 返回本页时重读数据（area3 L2 孤儿页）；首次 show 与 aboutToAppear 重叠则跳过 */
  onPageShow(): void {
    this.leftPage = false;
    // 保存中（保存选择器盖住/返回本页）不重载：重载会销毁 Canvas、
    // 复位 chartDrawn，截图保存流程随之失效
    if (this.saving) {
      return;
    }
    if (!this.shownOnce) {
      this.shownOnce = true;
      return;
    }
    this.loadChartData();
  }

  onPageHide(): void {
    this.leftPage = true;
  }

  aboutToDisappear(): void {
    this.leftPage = true;
  }

  /** 系统返回键：保存中拦截（与顶部返回按钮同口径），其余走默认退页 */
  onBackPress(): boolean {
    if (this.saving) {
      promptAction.showToast({ message: '保存中，请稍候', duration: 1500 });
      return true;
    }
    if (this.leftPage) {
      return true;
    }
    this.leftPage = true;
    return false;
  }

  private goBack(): void {
    if (this.saving) {
      promptAction.showToast({ message: '保存中，请稍候', duration: 1500 });
      return;
    }
    if (this.leftPage) {
      return;
    }
    this.leftPage = true;
    router.back();
  }

  async loadChartData(): Promise<void> {
    const seq: number = ++this.loadSeq;
    this.isLoading = true;
    this.chartDrawn = false;
    // loading 分支会销毁 Canvas 节点，就绪态随之失效，等新节点 onReady
    this.canvasReady = false;
    try {
      const db: RecordDatabase = RecordDatabase.getInstance();
      const records: Record[] = await db.getAllRecords();
      if (seq !== this.loadSeq) {
        return;
      }
      const categoryMap: Map<string, number> = new Map();
      for (const r of records) {
        if (r.type !== 'expense') {
          continue;
        }
        categoryMap.set(r.category, (categoryMap.get(r.category) ?? 0) + r.amount);
      }

      const expenseCats: CategoryItem[] = getCategoriesByType('expense');
      const items: ChartItem[] = [];
      let total: number = 0;
      categoryMap.forEach((v, k) => {
        const cat: CategoryItem | undefined = expenseCats.find(c => c.name === k);
        const item: ChartItem = new ChartItem();
        item.name = k;
        item.icon = cat ? cat.icon : '📋';
        item.amount = v;
        total += v;
        items.push(item);
      });
      items.sort((a, b) => b.amount - a.amount);

      // 先截取 Top 10，再按 Top 10 的合计算百分比（图例 % 之和为 100%，与环形图一致）；
      // totalExpense 仍是全部支出的合计，用于顶部「总支出」显示。
      const topItems: ChartItem[] = items.slice(0, 10);
      const topTotal: number = topItems.reduce((s, item) => s + item.amount, 0);
      for (let i: number = 0; i < topItems.length; i++) {
        topItems[i].percent = topTotal > 0 ? (topItems[i].amount / topTotal) * 100 : 0;
        topItems[i].color = RING_COLORS[i % RING_COLORS.length];
      }

      this.chartItems = topItems;
      this.totalExpense = total.toFixed(2);
      this.isLoading = false;
      // Canvas 节点已存在（重载路径）时 onReady 不会再触发，直接绘制；
      // 首次/空态转有数据时节点新建，由 Canvas onReady 绘制。不再靠定时器猜就绪。
      if (this.canvasReady) {
        this.drawRingChart();
        this.chartDrawn = topItems.length > 0;
      }
    } catch (err) {
      console.error(`图表数据加载失败: ${JSON.stringify(err)}`);
      if (seq === this.loadSeq) {
        this.isLoading = false;
      }
    }
  }

  private drawRingChart(): void {
    const ctx: CanvasRenderingContext2D = this.ringContext;
    const size: number = 320;
    ctx.clearRect(0, 0, size, size);

    if (this.chartItems.length === 0) {
      return;
    }

    const cx: number = size / 2;
    const cy: number = size / 2;
    const outerR: number = 130;
    const innerR: number = 85;
    const lineW: number = outerR - innerR;

    ctx.lineCap = 'round';
    let startAngle: number = -Math.PI / 2;
    const total: number = this.chartItems.reduce((s, item) => s + item.amount, 0);
    for (let i = 0; i < this.chartItems.length; i++) {
      const sweep: number = total > 0 ? (this.chartItems[i].amount / total) * 2 * Math.PI : 0;
      ctx.beginPath();
      ctx.arc(cx, cy, (outerR + innerR) / 2, startAngle, startAngle + sweep);
      ctx.strokeStyle = this.chartItems[i].color;
      ctx.lineWidth = lineW;
      ctx.stroke();
      startAngle += sweep;
    }
  }

  /**
   * 截图并保存（二进制直存）。
   * 注意：不要把 PNG ArrayBuffer 转成字符串再走文本保存路径 —— 字节 >127 会被
   * UTF-8 重编码，导出的 PNG 会损坏。这里直接用 fileIo 写 ArrayBuffer 到临时文件，
   * 再用 DocumentViewPicker 二进制复制到用户选的位置（与 ExportUtil.saveTextFile
   * 里已有的二进制复制做法一致，只是入口不再经过字符串）。
   */
  private async saveChartSnapshot(): Promise<void> {
    // 未绘制完成不截图，避免导出空白环；saving 防连点叠保存选择器
    if (this.chartItems.length === 0 || this.saving || !this.canvasReady || !this.chartDrawn) {
      return;
    }
    this.saving = true;
    try {
      await this.saveChartSnapshotLocked();
    } finally {
      this.saving = false;
    }
  }

  private async saveChartSnapshotLocked(): Promise<void> {
    const ctx: common.UIAbilityContext =
      this.getUIContext().getHostContext() as common.UIAbilityContext;
    const tmpPath: string = `${ctx.tempDir}/export_chart_${Date.now()}.png`;
    try {
      const pixelMap: image.PixelMap | undefined =
        await componentSnapshot.get(this.saveTargetId);
      if (!pixelMap) {
        promptAction.showToast({ message: '截图失败', duration: 1500 });
        return;
      }

      // 编码为 PNG（二进制 ArrayBuffer，全程不转字符串）
      const packer: image.ImagePacker = image.createImagePacker();
      const packOpts: image.PackingOption = { format: 'image/png', quality: 90 };
      const data: ArrayBuffer = await packer.packing(pixelMap, packOpts);
      packer.release();

      // 写临时文件（二进制）
      const tmpFile: fileIo.File = fileIo.openSync(tmpPath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(tmpFile.fd, data);
      } finally {
        fileIo.closeSync(tmpFile);
      }

      // 弹出选择器前复查：截图/编码期间已离开本页就不再弹选择器盖住新页面
      if (this.leftPage) {
        fileIo.unlinkSync(tmpPath);
        return;
      }
      // 弹出保存选择器
      const saveOptions: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      saveOptions.newFileNames = ['支出统计图.png'];
      const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
      const uris: string[] = await docPicker.save(saveOptions);
      if (uris.length === 0) {
        fileIo.unlinkSync(tmpPath);
        promptAction.showToast({ message: '已取消', duration: 1500 });
        return;
      }

      // 二进制复制临时文件到目标位置
      const srcFile: fileIo.File = fileIo.openSync(tmpPath, fileIo.OpenMode.READ_ONLY);
      const destFile: fileIo.File = fileIo.openSync(uris[0],
        fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try {
        const stat = fileIo.statSync(tmpPath);
        const buf: ArrayBuffer = new ArrayBuffer(stat.size);
        fileIo.readSync(srcFile.fd, buf);
        fileIo.writeSync(destFile.fd, buf);
      } finally {
        fileIo.closeSync(srcFile);
        fileIo.closeSync(destFile);
      }
      fileIo.unlinkSync(tmpPath);
      promptAction.showToast({ message: '图表已保存', duration: 1500 });
    } catch (err) {
      try {
        fileIo.unlinkSync(tmpPath);
      } catch (e) {
        // 临时文件可能还没建出来，忽略清理失败
      }
      console.error(`图表截图保存失败: ${JSON.stringify(err)}`);
      promptAction.showToast({ message: '保存失败', duration: 1500 });
    }
  }

  private canSave(): boolean {
    return this.chartItems.length > 0 && !this.isLoading && this.canvasReady &&
      this.chartDrawn && !this.saving;
  }

  build() {
    Column() {
      // 导航栏
      Row() {
        Button() {
          Text('←').fontSize(22).fontColor($r('app.color.text_primary'));
        }
        .type(ButtonType.Circle)
        .backgroundColor(Color.Transparent) // v16: 图标按钮去圆底
        .width(40).height(40)
        .attributeModifier(new GlassIcon())
        .onClick(() => { this.goBack(); });

        Text('图表导出')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center);

        Button() {
          Text('保存')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.canSave() ? $r('app.color.accent_blue') : $r('app.color.text_light'));
        }
        .backgroundColor($r('app.color.surface_secondary'))
        .height(40)
        .padding({ left: 16, right: 16 })
        .enabled(this.canSave())
        .attributeModifier(new GlassGhost())
        .opacity(this.canSave() ? 1 : BTN_DISABLED_OPACITY)
        .onClick(() => { this.saveChartSnapshot(); });
      }
      .width('100%')
      .height(56)
      .padding({ left: 8, right: 8 })
      .backgroundColor($r('app.color.card_background'));

      if (this.isLoading) {
        Column() {
          Text('⏳')
            .fontSize(48)
            .margin({ bottom: 8 });
          Text('加载中…')
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'));
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center);
      } else if (this.chartItems.length === 0) {
        Column() {
          Text('📊')
            .fontSize(48)
            .margin({ bottom: 8 });
          Text('暂无支出数据')
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'));
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center);
      } else {
        Scroll() {
          Column() {
            // 图表区（截图目标）
            Column() {
              Stack() {
                Canvas(this.ringContext)
                  .width(320)
                  .height(320)
                  .backgroundColor(Color.Transparent)
                  .onReady(() => {
                    this.canvasReady = true;
                    this.drawRingChart();
                    this.chartDrawn = this.chartItems.length > 0;
                  });

                Column() {
                  Text('总支出')
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'));
                  Text('¥' + this.totalExpense)
                    .fontSize(20)
                    .fontWeight(FontWeight.Bold)
                    .fontColor($r('app.color.text_primary'));
                }
                .width(140)
                .position({ x: '50%', y: '50%' })
                .markAnchor({ x: '50%', y: '50%' });
              }
              .width('100%')
              .height(320)
              .alignContent(Alignment.Center);
            }
            .id(this.saveTargetId)
            .width('100%')
            .padding({ top: 16, bottom: 8 })
            .backgroundColor($r('app.color.card_background'))
            .borderRadius(12)
            .margin({ left: 16, right: 16, top: 16 });

            // 图例
            Column() {
              Text('分类明细')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary'))
                .margin({ bottom: 10 });

              ForEach(this.chartItems, (item: ChartItem, index: number) => {
                Row() {
                  Row()
                    .width(16).height(16)
                    .borderRadius(4)
                    .backgroundColor(item.color)
                    .margin({ right: 10 });

                  Text(item.icon)
                    .fontSize(18)
                    .margin({ right: 6 });

                  // v16: 左侧已有独立图标，名称用去 emoji 短名，避免图标出现两次
                  Text(categoryLabel(item.name))
                    .fontSize(14)
                    .fontColor($r('app.color.text_primary'))
                    .layoutWeight(1);

                  Text('¥' + item.amount.toFixed(2))
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary'))
                    .margin({ right: 6 });

                  Text(item.percent.toFixed(1) + '%')
                    .fontSize(12)
                    .fontColor($r('app.color.text_secondary'));
                }
                .width('100%')
                .padding({ top: 8, bottom: 8 });
              }, (item: ChartItem) => `${item.name}_${item.amount}_${item.percent}_${item.color}`);
            }
            .width('100%')
            .padding({ left: 20, right: 20, top: 16, bottom: 16 })
            .backgroundColor($r('app.color.card_background'))
            .borderRadius(12)
            .margin({ left: 16, right: 16, top: 8, bottom: 32 });
          }
          .width('100%');
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off);
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'));
  }
}
