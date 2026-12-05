import { router, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { RecordDatabase } from '../database/RecordDatabase';
import { SyncConfig } from '../common/SyncConfig';
import { SyncService, SyncResult } from '../common/SyncService';

/**
 * 数据同步设置页
 *
 * 服务器地址和 API Key 都运行时配置，换服务器不用重新编译。
 */
@Entry
@Component
struct SyncSettingsPage {
  @State serverUrl: string = '';
  @State serverKey: string = '';
  @State autoSync: boolean = true;
  @State statusText: string = '未同步';
  @State dirtyCount: number = 0;
  @State busy: boolean = false;

  private config: SyncConfig = SyncConfig.getInstance();
  private syncService: SyncService = SyncService.getInstance();
  private db: RecordDatabase = RecordDatabase.getInstance();

  aboutToAppear(): void {
    this.loadAll();
  }

  onPageShow(): void {
    this.loadAll();
  }

  private async loadAll(): Promise<void> {
    const ctx = getContext(this) as common.UIAbilityContext;
    await this.config.init(ctx);
    this.serverUrl = this.config.getServerUrl();
    this.serverKey = this.config.getApiKey();
    this.autoSync = this.config.isAutoSync();
    const lastAt: number = await this.config.getLastSyncAt();
    const lastMsg: string = await this.config.getLastSyncMsg();
    if (lastAt > 0) {
      const d: Date = new Date(lastAt);
      const t: string = `${d.getMonth() + 1}-${d.getDate()} ` +
        `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
      this.statusText = `${t}  ${lastMsg}`;
    } else {
      this.statusText = '尚未同步过';
    }
    this.dirtyCount = await this.db.countDirty();
  }

  private async saveConfig(): Promise<void> {
    await this.config.save(this.serverUrl, this.serverKey, this.autoSync);
  }

  private async onTest(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      await this.saveConfig();
      const ctx = getContext(this) as common.UIAbilityContext;
      const msg: string = await this.syncService.testConnection(ctx);
      promptAction.showToast({ message: msg, duration: 2500 });
    } catch (e) {
      const err = e as Error;
      promptAction.showToast({ message: `测试失败：${err.message}`, duration: 2500 });
    } finally {
      this.busy = false;
    }
  }

  private async onSyncNow(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    promptAction.showToast({ message: '正在同步…', duration: 1500 });
    try {
      await this.saveConfig();
      const r: SyncResult = await this.syncService.quickSync();
      this.statusText = r.message;
      promptAction.showToast({ message: r.message, duration: 2500 });
      await this.loadAll();
    } catch (e) {
      const err = e as Error;
      promptAction.showToast({ message: `同步失败：${err.message}`, duration: 2500 });
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column() {
      // 顶部栏
      Row() {
        Text('←')
          .fontSize(22)
          .fontColor($r('app.color.text_primary'))
          .width(40)
          .height(40)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            router.back();
          });

        Text('数据同步')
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

      Scroll() {
        Column({ space: 12 }) {
          // 说明
          Column({ space: 6 }) {
            Text('本地优先，联网后自动推拉')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'));
            Text('记账先写本机，断网也能用；有网时把改动推到服务端，\n并把服务端的新记录拉回来。')
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
              .lineHeight(18);
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(16)
          .backgroundColor($r('app.color.card_background'))
          .borderRadius(12);

          // 服务器地址
          Column({ space: 8 }) {
            Text('服务器地址')
              .fontSize(14)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .textAlign(TextAlign.Start);
            TextInput({ text: this.serverUrl, placeholder: 'https://tab.lzylj.kdns.fr' })
              .type(InputType.Normal)
              .fontSize(15)
              .height(46)
              .onChange((v: string) => {
                this.serverUrl = v;
              });
          }
          .width('100%')
          .padding(16)
          .backgroundColor($r('app.color.card_background'))
          .borderRadius(12);

          // API Key
          Column({ space: 8 }) {
            Text('API Key')
              .fontSize(14)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .textAlign(TextAlign.Start);
            TextInput({ text: this.serverKey, placeholder: '服务端配置里的 key' })
              .type(InputType.Password)
              .fontSize(15)
              .height(46)
              .onChange((v: string) => {
                this.serverKey = v;
              });
          }
          .width('100%')
          .padding(16)
          .backgroundColor($r('app.color.card_background'))
          .borderRadius(12);

          // 开关 + 状态
          Column() {
            Row() {
              Text('自动同步')
                .fontSize(16)
                .fontColor($r('app.color.text_primary'));
              Blank();
              Toggle({ type: ToggleType.Switch, isOn: this.autoSync })
                .onChange((on: boolean) => {
                  this.autoSync = on;
                  this.saveConfig();
                });
            }
            .width('100%')
            .height(52);

            Divider().strokeWidth(0.5).color($r('app.color.divider'));

            Row() {
              Text('待同步')
                .fontSize(16)
                .fontColor($r('app.color.text_primary'));
              Blank();
              Text(this.dirtyCount > 0 ? `${this.dirtyCount} 条` : '无')
                .fontSize(14)
                .fontColor(this.dirtyCount > 0 ? $r('app.color.accent_orange') : $r('app.color.text_secondary'));
            }
            .width('100%')
            .height(52);
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
          .backgroundColor($r('app.color.card_background'))
          .borderRadius(12);

          // 状态
          Column({ space: 4 }) {
            Text('上次同步')
              .fontSize(14)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .textAlign(TextAlign.Start);
            Text(this.statusText)
              .fontSize(13)
              .fontColor($r('app.color.text_primary'))
              .width('100%')
              .textAlign(TextAlign.Start);
          }
          .width('100%')
          .padding(16)
          .backgroundColor($r('app.color.card_background'))
          .borderRadius(12);

          // 按钮
          Row({ space: 12 }) {
            Button(this.busy ? '处理中…' : '测试连接')
              .layoutWeight(1)
              .height(46)
              .backgroundColor($r('app.color.card_background'))
              .fontColor($r('app.color.text_primary'))
              .enabled(!this.busy)
              .onClick(() => {
                this.onTest();
              });

            Button(this.busy ? '处理中…' : '立即同步')
              .layoutWeight(1)
              .height(46)
              .backgroundColor($r('app.color.accent_orange'))
              .enabled(!this.busy)
              .onClick(() => {
                this.onSyncNow();
              });
          }
          .width('100%')
          .margin({ top: 4 });

          Text('提示：服务端就是 NocoDB 旁路服务（/add 那个），\n地址填它前面那段域名，Key 填服务端配置里的 API Key。')
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
            .lineHeight(17)
            .width('100%')
            .textAlign(TextAlign.Start)
            .padding({ left: 4, top: 4 });
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 12, bottom: 24 });
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off);
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'));
  }
}
