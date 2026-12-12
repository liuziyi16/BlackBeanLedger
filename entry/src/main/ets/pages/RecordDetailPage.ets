import { promptAction, router } from '@kit.ArkUI';
import { Record } from '../model/RecordModel';
import { RecordDatabase } from '../database/RecordDatabase';
import { getCategoryIcon, categoryLabel } from '../constants/CategoryConstants';
import { DateUtil } from '../utils/DateUtil';
import { GlassDanger, GlassGhost, GlassIcon } from '../styles/GlassButton';
import { SyncConfig } from '../common/SyncConfig';
import { SyncService } from '../common/SyncService';

/** 详情页路由参数 */
class DetailParams {
  id: number = 0;
}

/**
 * 明细详情页——展示单条记录完整信息，提供编辑/删除操作
 */
@Entry
@Component
struct RecordDetailPage {
  @State record: Record | null = null;
  private db: RecordDatabase = RecordDatabase.getInstance();
  /** 本页展示的记录 id，onPageShow 时按它重读 */
  private recordId: number = 0;
  /** 正在加载/删除/跳转编辑，防双击叠页与重复删除 */
  private busy: boolean = false;

  aboutToAppear(): void {
    const params = router.getParams() as DetailParams;
    if (params && params.id) {
      this.recordId = params.id;
      this.loadRecord(params.id);
    } else {
      promptAction.showToast({ message: '记录不存在', duration: 2000 });
      router.back();
    }
  }

  /**
   * 每次回到本页都按 id 重读：从编辑页保存返回时显示最新值，
   * 不留过期快照（以前只在 aboutToAppear 加载一次，
   * 再点编辑会以旧数据整表覆盖刚保存的修改）。
   */
  onPageShow(): void {
    if (this.recordId > 0 && this.record !== null) {
      this.loadRecord(this.recordId);
    }
  }

  private async loadRecord(id: number): Promise<void> {
    try {
      const result: Record | null = await this.db.getRecordById(id);
      if (result) {
        this.record = result;
      } else {
        promptAction.showToast({ message: '记录不存在', duration: 2000 });
        router.back();
      }
    } catch (err) {
      promptAction.showToast({ message: '加载失败', duration: 2000 });
      router.back();
    }
  }

  private onEdit(): void {
    if (this.record && !this.busy) {
      this.busy = true;
      router.pushUrl({
        url: 'pages/AddRecordPage',
        params: { record: this.record }
      }).then(() => {
        this.busy = false;
      }).catch(() => {
        this.busy = false;
      });
    }
  }

  private showDeleteDialog(): void {
    AlertDialog.show({
      title: '确认删除',
      message: '确定要删除这条记录吗？',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: $r('app.color.expense_red'),
        backgroundColor: $r('app.color.category_bg_expense'),
        action: () => {
          this.deleteRecord();
        }
      }
    });
  }

  /** 删除后静默同步（自动同步关掉时不跑，墓碑等手动同步/下次开启） */
  private async autoSyncAfterDelete(): Promise<void> {
    try {
      const config: SyncConfig = SyncConfig.getInstance();
      if (!config.isReady() || !config.isAutoSync()) {
        return;
      }
      await SyncService.getInstance().quickSync();
    } catch (e) {
      // 同步失败不打扰用户，墓碑已在本地，轮询会补推
    }
  }

  private async deleteRecord(): Promise<void> {
    if (!this.record || this.busy) {
      return;
    }
    this.busy = true;
    try {
      await this.db.deleteRecord(this.record.id);
      promptAction.showToast({ message: '删除成功', duration: 2000 });
      // v13：删除和保存一样触发静默同步，墓碑尽快推到服务端；
      // 没网时墓碑留在本地，恢复网络后轮询会自动补推。
      this.autoSyncAfterDelete();
      router.back();
    } catch (err) {
      const e = err as Error;
      if (e.message === '记录已不存在') {
        promptAction.showToast({ message: '这条记录已不存在', duration: 2000 });
        router.back();
      } else {
        promptAction.showToast({ message: '删除失败', duration: 2000 });
      }
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column() {
      // 导航栏
      Row() {
        Button() {
          Text('←').fontSize(22).fontColor($r('app.color.text_primary'));
        }
        .type(ButtonType.Circle)
        .backgroundColor($r('app.color.surface_secondary'))
        .width(40)
        .height(40)
        .attributeModifier(new GlassIcon())
        .onClick(() => { router.back(); });

        Text('明细详情')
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

      if (this.record) {
        this.buildContent();
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'))
  }

  @Builder
  buildContent() {
    Column() {
      // 信息卡片
      Column() {
        // 图标 + 类型
        Row() {
          Stack() {
            Text(getCategoryIcon(this.record!.category, this.record!.type))
              .fontSize(36);
          }
          .width(64)
          .height(64)
          .borderRadius(32)
          .backgroundColor(this.record!.type === 'expense' ?
            $r('app.color.category_bg_expense') :
            $r('app.color.category_bg_income'))
          .margin({ right: 16 });

          Column() {
            Text(categoryLabel(this.record!.category))
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'));
            Text(this.record!.type === 'expense' ? '支出' : '收入')
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .margin({ top: 4 });
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1);
        }
        .width('100%')
        .margin({ bottom: 24 });

        // 金额
        Text(`${this.record!.type === 'expense' ? '-' : '+'}¥${this.record!.amount.toFixed(2)}`)
          .fontSize(44)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.record!.type === 'expense' ?
            $r('app.color.expense_red') :
            $r('app.color.income_green'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ bottom: 24 });

        // 分割线
        Divider().color($r('app.color.divider')).margin({ bottom: 20 });

        // 详情信息
        this.buildInfoRow('日期', DateUtil.formatDateDisplay(this.record!.date));
        this.buildInfoRow('时间', DateUtil.formatTimeDisplay(this.record!.date));

        if (this.record!.detail !== undefined && this.record!.detail !== null && this.record!.detail.length > 0) {
          this.buildInfoRow('明细', this.record!.detail);
        }

        if (this.record!.note) {
          this.buildInfoRow('备注', this.record!.note);
        }
      }
      .width('100%')
      .padding(20)
      .backgroundColor($r('app.color.card_background'))
      .borderRadius(20)
      .shadow({ radius: 12, color: $r('app.color.shadow_color'), offsetY: 4 })
      .margin(16);

      Blank();

      // 底部操作按钮
      Row() {
        Button('编辑')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .height(52)
          .backgroundColor($r('app.color.surface_secondary'))
          .margin({ right: 6 })
          .attributeModifier(new GlassGhost())
          .onClick(() => { this.onEdit(); });

        Button('删除')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.expense_red'))
          .layoutWeight(1)
          .height(52)
          .backgroundColor($r('app.color.category_bg_expense'))
          .margin({ left: 6 })
          .attributeModifier(new GlassDanger())
          .onClick(() => { this.showDeleteDialog(); });
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 24 });
    }
    .width('100%')
    .layoutWeight(1);
  }

  @Builder
  buildInfoRow(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(14)
        .fontColor($r('app.color.text_secondary'))
        .width(60);

      Text(value)
        .fontSize(14)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1);
    }
    .width('100%')
    .padding({ top: 12, bottom: 12 });
  }
}
