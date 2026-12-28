import { promptAction, router } from '@kit.ArkUI';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { Record } from '../model/RecordModel';
import { RecordDatabase } from '../database/RecordDatabase';
import { getCategoryIcon, categoryLabel } from '../constants/CategoryConstants';
import { DateUtil } from '../utils/DateUtil';
import { GlassDanger, GlassGhost, GlassIcon } from '../styles/GlassButton';
import { SyncConfig } from '../common/SyncConfig';
import { SyncService } from '../common/SyncService';
import { BTN_DISABLED_OPACITY } from '../styles/DesignTokens';
import { SyncProgressHost } from '../components/SyncProgressHost';
import { accent2Of, accent2SoftOf, accentDeepOf, accentOf, accentSoftOf, fh, fs } from '../styles/AppTheme';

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
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  @State record: Record | null = null;
  /** 重读进行中：期间禁用编辑/删除，避免带走旧快照覆盖新修改（area3 H5/area5 H5） */
  @State loading: boolean = false;
  /** 隐藏金额（与明细页同一 app_settings/hide_amount 开关，area4 M2）；
   *  默认先遮，偏好读到后再按开关显示，避免首帧露金额 */
  @State hideAmount: boolean = true;
  private db: RecordDatabase = RecordDatabase.getInstance();
  /** 本页展示的记录 id，onPageShow 时按它重读 */
  private recordId: number = 0;
  /** 正在删除/跳转编辑，防双击叠页与重复删除 */
  @State busy: boolean = false;
  /** 删除确认框已打开，防双击叠两个对话框（area3 M5） */
  private deleteDialogOpen: boolean = false;
  /** loadRecord 序号：旧请求晚返回不覆盖新结果 */
  private loadSeq: number = 0;
  /** 已离开/被覆盖：异步完成不再 toast/back 二次退页（area5 M11） */
  private leftPage: boolean = false;
  private settingsStore: preferences.Preferences | null = null;
  /** 同步完成（本地数据有变）时重读本条；被删则提示并返回（area3 M6） */
  private syncListener: () => void = () => {
    // 删除确认框打开时不重读：同步把本条删了也等用户先处理确认框，
    // 不在框下 toast + 退页、把确认框留在已退出的页面上
    if (!this.leftPage && !this.busy && !this.deleteDialogOpen && this.recordId > 0) {
      this.loadRecord(this.recordId, true);
    }
  };

  aboutToAppear(): void {
    this.leftPage = false;
    SyncService.getInstance().addSyncListener(this.syncListener);
    this.loadHideAmount();
    const params = router.getParams() as DetailParams;
    if (params && params.id) {
      this.recordId = params.id;
      this.loadRecord(params.id);
    } else {
      promptAction.showToast({ message: '记录不存在', duration: 2000 });
      this.leftPage = true;
      router.back();
    }
  }

  onPageHide(): void {
    this.leftPage = true;
  }

  aboutToDisappear(): void {
    this.leftPage = true;
    SyncService.getInstance().removeSyncListener(this.syncListener);
  }

  /** 读隐藏金额开关（与 Index 同一 store/key） */
  private async loadHideAmount(): Promise<void> {
    try {
      if (this.settingsStore === null) {
        const ctx: common.UIAbilityContext =
          this.getUIContext().getHostContext() as common.UIAbilityContext;
        this.settingsStore = await preferences.getPreferences(ctx, 'app_settings');
      }
      this.hideAmount = (this.settingsStore.getSync('hide_amount', false) as boolean) ?? false;
    } catch (e) {
      // 读不到保持遮罩，宁可多遮一帧
    }
  }

  private goBack(): void {
    if (this.busy) {
      promptAction.showToast({ message: '处理中，请稍候', duration: 1500 });
      return;
    }
    if (this.leftPage) {
      return;
    }
    this.leftPage = true;
    router.back();
  }

  /** 异步路径的退页：已离开则不退，避免把下一层也弹掉 */
  private finishAndBack(): void {
    if (!this.leftPage) {
      this.leftPage = true;
      router.back();
    }
  }

  /**
   * 每次回到本页都按 id 重读：从编辑页保存返回时显示最新值，
   * 不留过期快照（以前只在 aboutToAppear 加载一次，
   * 再点编辑会以旧数据整表覆盖刚保存的修改）。
   */
  onPageShow(): void {
    this.leftPage = false;
    this.loadHideAmount();
    if (this.recordId > 0 && this.record !== null) {
      this.loadRecord(this.recordId);
    }
  }

  private async loadRecord(id: number, fromSync: boolean = false): Promise<void> {
    const seq: number = ++this.loadSeq;
    this.loading = true;
    try {
      const result: Record | null = await this.db.getRecordById(id);
      if (seq !== this.loadSeq) {
        return;
      }
      if (result) {
        this.record = result;
      } else if (!this.leftPage) {
        promptAction.showToast({
          message: fromSync ? '这条记录已在其他地方删除' : '记录不存在',
          duration: 2000
        });
        this.finishAndBack();
      }
    } catch (err) {
      if (seq === this.loadSeq && !this.leftPage) {
        promptAction.showToast({ message: '加载失败', duration: 2000 });
        this.finishAndBack();
      }
    } finally {
      if (seq === this.loadSeq) {
        this.loading = false;
      }
    }
  }

  /** 编辑前再按 id 现读一次，绝不带旧快照进表单（与 loading 禁用双保险） */
  private async onEdit(): Promise<void> {
    if (!this.record || this.busy || this.loading || this.deleteDialogOpen) {
      return;
    }
    this.busy = true;
    try {
      const fresh: Record | null = await this.db.getRecordById(this.recordId);
      if (this.leftPage) {
        return;
      }
      if (!fresh) {
        promptAction.showToast({ message: '记录不存在', duration: 2000 });
        this.finishAndBack();
        return;
      }
      this.record = fresh;
      await router.pushUrl({
        url: 'pages/AddRecordPage',
        params: { record: fresh }
      });
    } catch (err) {
      if (!this.leftPage) {
        promptAction.showToast({ message: '打开编辑失败', duration: 2000 });
      }
    } finally {
      this.busy = false;
    }
  }

  private showDeleteDialog(): void {
    if (!this.record || this.busy || this.loading || this.deleteDialogOpen) {
      return;
    }
    this.deleteDialogOpen = true;
    AlertDialog.show({
      title: '确认删除',
      message: '确定要删除这条记录吗？',
      cancel: () => {
        this.deleteDialogOpen = false;
      },
      primaryButton: {
        value: '取消',
        action: () => {
          this.deleteDialogOpen = false;
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: $r('app.color.expense_red'),
        backgroundColor: $r('app.color.category_bg_expense'),
        action: () => {
          this.deleteDialogOpen = false;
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
    if (!this.record || this.busy || this.loading || this.leftPage) {
      return;
    }
    this.busy = true;
    try {
      await this.db.deleteRecord(this.record.id);
      // v13：删除和保存一样触发静默同步，墓碑尽快推到服务端；
      // 没网时墓碑留在本地，恢复网络后轮询会自动补推。
      this.autoSyncAfterDelete();
      // await 期间可能已离开：复查后再 toast/退页，不二次弹掉下一层
      if (this.leftPage) {
        return;
      }
      // v22：会触发远端同步时只由顶部浮动条报进展（回首页接续显示），
      // 未配置/自动同步关时才用 toast 报本地删除结果，不重复。
      const cfg: SyncConfig = SyncConfig.getInstance();
      if (!cfg.isReady() || !cfg.isAutoSync()) {
        promptAction.showToast({ message: '删除成功', duration: 2000 });
      }
      this.finishAndBack();
    } catch (err) {
      const e = err as Error;
      if (e.message === '记录已不存在') {
        if (!this.leftPage) {
          promptAction.showToast({ message: '这条记录已不存在', duration: 2000 });
          this.finishAndBack();
        }
      } else if (!this.leftPage) {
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
          Text('←').fontSize(fs(22, this.fontScale)).fontColor($r('app.color.text_primary'));
        }
        .type(ButtonType.Circle)
        .backgroundColor(Color.Transparent) // v16: 图标按钮去圆底
        .width(40)
        .height(fh(40, this.fontScale))
        .attributeModifier(new GlassIcon())
        .onClick(() => { this.goBack(); });

        Text('明细详情')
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

      if (this.loading) {
        Text('刷新中…')
          .fontSize(fs(12, this.fontScale))
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ top: 8 });
      }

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
              .fontSize(fs(36, this.fontScale));
          }
          .width(64)
          .height(fh(64, this.fontScale))
          .borderRadius(32)
          .backgroundColor(this.record!.type === 'expense' ?
            $r('app.color.category_bg_expense') :
            $r('app.color.category_bg_income'))
          .margin({ right: 16 });

          Column() {
            Text(categoryLabel(this.record!.category))
              .fontSize(fs(20, this.fontScale))
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'));
            Text(this.record!.type === 'expense' ? '支出' : '收入')
              .fontSize(fs(13, this.fontScale))
              .fontColor($r('app.color.text_secondary'))
              .margin({ top: 4 });
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1);
        }
        .width('100%')
        .margin({ bottom: 24 });

        // 金额
        Text(this.hideAmount ? '¥ ****' :
          `${this.record!.type === 'expense' ? '-' : '+'}¥${this.record!.amount.toFixed(2)}`)
          .fontSize(fs(44, this.fontScale))
          .fontWeight(FontWeight.Bold)
          .fontColor(this.record!.type === 'expense' ?
            $r('app.color.expense_red') :
            $r('app.color.income_green'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ bottom: 24 });

        // 分割线
        Divider().color($r('app.color.divider')).margin({ bottom: 20 });

        // 详情信息：按 key 在 builder 内直读 this.record，避免字符串参数
        // 在组件复用时不重应用、编辑返回后四行停旧值（area2 M1）
        this.buildInfoRow('date');
        this.buildInfoRow('time');

        if (this.record!.detail !== undefined && this.record!.detail !== null && this.record!.detail.length > 0) {
          this.buildInfoRow('detail');
        }

        if (this.record!.note) {
          this.buildInfoRow('note');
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
          .fontSize(fs(16, this.fontScale))
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .height(fh(52, this.fontScale))
          .backgroundColor($r('app.color.surface_secondary'))
          .margin({ right: 6 })
          .enabled(!this.loading && !this.busy)
          .attributeModifier(new GlassGhost())
          .opacity(!this.loading && !this.busy ? 1 : BTN_DISABLED_OPACITY)
          .onClick(() => { this.onEdit(); });

        Button('删除')
          .fontSize(fs(16, this.fontScale))
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.expense_red'))
          .layoutWeight(1)
          .height(fh(52, this.fontScale))
          .backgroundColor($r('app.color.category_bg_expense'))
          .margin({ left: 6 })
          .enabled(!this.loading && !this.busy)
          .attributeModifier(new GlassDanger())
          .opacity(!this.loading && !this.busy ? 1 : BTN_DISABLED_OPACITY)
          .onClick(() => { this.showDeleteDialog(); });
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 24 });

      // v22 顶部同步浮动条宿主（删除后同步/失败重试）
      SyncProgressHost()
    }
    .width('100%')
    .layoutWeight(1);
  }

  private infoLabel(key: string): string {
    if (key === 'date') {
      return '日期';
    }
    if (key === 'time') {
      return '时间';
    }
    if (key === 'detail') {
      return '明细';
    }
    return '备注';
  }

  /** 直读 @State record，依赖被追踪，重读后必然刷新 */
  private infoValue(key: string): string {
    if (!this.record) {
      return '';
    }
    if (key === 'date') {
      return DateUtil.formatDateDisplay(this.record.date);
    }
    if (key === 'time') {
      return DateUtil.formatTimeDisplay(this.record.date);
    }
    if (key === 'detail') {
      return this.record.detail ?? '';
    }
    return this.record.note ?? '';
  }

  @Builder
  buildInfoRow(key: string) {
    Row() {
      Text(this.infoLabel(key))
        .fontSize(fs(14, this.fontScale))
        .fontColor($r('app.color.text_secondary'))
        .width(60);

      Text(this.infoValue(key))
        .fontSize(fs(14, this.fontScale))
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1);
    }
    .width('100%')
    .padding({ top: 12, bottom: 12 });
  }
}
