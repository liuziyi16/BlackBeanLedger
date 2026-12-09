import { router, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { RecordDatabase } from '../database/RecordDatabase';
import { SyncConfig, ServerEntry } from '../common/SyncConfig';
import { SyncService, SyncResult } from '../common/SyncService';
import { ServerSelector, ProbeResult } from '../common/ServerSelector';

/**
 * 数据同步设置页
 *
 * 支持多台服务器：局域网优先 + 延迟低优先，定时探活 + 故障自动切换。
 */
@Entry
@Component
struct SyncSettingsPage {
  @State servers: ServerEntry[] = [];
  @State probes: ProbeResult[] = [];
  @State activeIndex: number = 0;
  @State autoSync: boolean = true;
  @State statusText: string = '未同步';
  @State dirtyCount: number = 0;
  @State busy: boolean = false;
  @State probing: boolean = false;
  @State version: number = 0;

  private config: SyncConfig = SyncConfig.getInstance();
  private syncService: SyncService = SyncService.getInstance();
  private selector: ServerSelector = ServerSelector.getInstance();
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
    // 复制一份，避免直接改到 config 内部数组
    this.servers = this.config.getServers().map((s: ServerEntry): ServerEntry => ({
      url: s.url, key: s.key, alias: s.alias, isLan: s.isLan
    }));
    if (this.servers.length === 0) {
      this.servers = [{ url: '', key: '', alias: '', isLan: false }];
    }
    this.activeIndex = this.config.getActiveIndex();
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
    this.refreshProbes();
  }

  private refreshProbes(): void {
    this.probes = this.selector.snapshot();
    this.version++;
  }

  private async saveConfig(): Promise<void> {
    await this.config.saveServers(this.servers, this.autoSync);
  }

  /** 探活所有服务器 */
  private async onProbeAll(): Promise<void> {
    if (this.probing || this.busy) {
      return;
    }
    await this.saveConfig();
    this.probing = true;
    await this.selector.probeAll();
    this.refreshProbes();
    this.probing = false;
  }

  private async onSelectServer(index: number): Promise<void> {
    this.config.setActiveIndex(index);
    this.activeIndex = index;
    await this.config.saveServers(this.servers, this.autoSync);
    promptAction.showToast({ message: '已切换服务器', duration: 1500 });
  }

  private updateServer(index: number, field: string, value: string): void {
    if (index < 0 || index >= this.servers.length) {
      return;
    }
    const copy: ServerEntry[] = this.servers.map((s: ServerEntry): ServerEntry => ({
      url: s.url, key: s.key, alias: s.alias, isLan: s.isLan
    }));
    if (field === 'url') {
      copy[index].url = value;
      copy[index].isLan = SyncConfig.detectLan(value);
    } else if (field === 'key') {
      copy[index].key = value;
    } else if (field === 'alias') {
      copy[index].alias = value;
    }
    this.servers = copy;
    this.version++;
  }

  private async onAddServer(): Promise<void> {
    const copy: ServerEntry[] = this.servers.map((s: ServerEntry): ServerEntry => ({
      url: s.url, key: s.key, alias: s.alias, isLan: s.isLan
    }));
    copy.push({ url: '', key: '', alias: '', isLan: false });
    this.servers = copy;
    this.version++;
    await this.saveConfig();
  }

  private async onRemoveServer(index: number): Promise<void> {
    if (this.servers.length <= 1) {
      promptAction.showToast({ message: '至少保留一台服务器', duration: 1500 });
      return;
    }
    const copy: ServerEntry[] = this.servers.filter((_s: ServerEntry, i: number): boolean => i !== index);
    this.servers = copy;
    if (this.activeIndex >= copy.length) {
      this.activeIndex = 0;
    }
    this.config.setActiveIndex(this.activeIndex);
    this.version++;
    await this.saveConfig();
    this.refreshProbes();
  }

  private probeLabel(index: number): string {
    if (index < 0 || index >= this.probes.length) {
      return '未探活';
    }
    const p: ProbeResult = this.probes[index];
    if (!p.ok) {
      return p.latency >= 0 ? `失败 ${p.latency}ms` : '未探活';
    }
    return `${p.latency}ms`;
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

  /** 单台服务器卡片 */
  @Builder
  serverCard(index: number) {
    Column({ space: 10 }) {
      Row() {
        Text(`服务器 ${index + 1}`)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'));
        if (this.servers[index].isLan) {
          Text('局域网')
            .fontSize(10)
            .fontColor('#FFFFFF')
            .backgroundColor('#2E7D32')
            .borderRadius(4)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .margin({ left: 8 });
        }
        Blank();
        if (index === this.activeIndex) {
          Text('使用中')
            .fontSize(11)
            .fontColor($r('app.color.accent_orange'));
        } else {
          Text('设为当前')
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
            .onClick(() => { this.onSelectServer(index); });
        }
        Text('删除')
          .fontSize(11)
          .fontColor($r('app.color.expense_red'))
          .margin({ left: 12 })
          .onClick(() => { this.onRemoveServer(index); });
      }
      .width('100%');

      TextInput({ text: this.servers[index].url, placeholder: 'https://192.168.1.10:3000 或域名' })
        .type(InputType.Normal)
        .fontSize(14)
        .height(42)
        .onChange((v: string) => { this.updateServer(index, 'url', v); });

      TextInput({ text: this.servers[index].key, placeholder: 'API Key' })
        .type(InputType.Password)
        .fontSize(14)
        .height(42)
        .onChange((v: string) => { this.updateServer(index, 'key', v); });

      TextInput({ text: this.servers[index].alias, placeholder: '备注名（可选，如「家里」）' })
        .type(InputType.Normal)
        .fontSize(14)
        .height(42)
        .onChange((v: string) => { this.updateServer(index, 'alias', v); });

      Row() {
        Text('探活：' + this.probeLabel(index))
          .fontSize(12)
          .fontColor(index >= 0 && index < this.probes.length && this.probes[index].ok
            ? $r('app.color.income_green') : $r('app.color.text_secondary'));
        Blank();
        Text('测试这台')
          .fontSize(12)
          .fontColor($r('app.color.accent_orange'))
          .onClick(async () => {
            await this.saveConfig();
            const r: ProbeResult | null = await this.selector.probeServer(index);
            if (r !== null) {
              promptAction.showToast({
                message: r.ok ? `可用，延迟 ${r.latency}ms` : `不可用（${r.latency}ms）`,
                duration: 2000
              });
            }
            this.refreshProbes();
          });
      }
      .width('100%');
    }
    .width('100%')
    .padding(14)
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(12);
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
            Text('多服务器 · 自动选路')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'));
            Text('可添加多台服务器。局域网地址自动识别、优先使用；\n定时探活测延迟，快的优先，故障时自动切换。')
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
              .lineHeight(18);
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(16)
          .backgroundColor($r('app.color.card_background'))
          .borderRadius(12);

          // 服务器列表
          ForEach(this.servers, (s: ServerEntry, index: number) => {
            this.serverCard(index);
          }, (s: ServerEntry, index: number) => `server_${index}_${this.version}`);

          // 添加服务器
          Row() {
            Text('＋ 添加服务器')
              .fontSize(14)
              .fontColor($r('app.color.accent_orange'));
          }
          .width('100%')
          .height(44)
          .justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.card_background'))
          .borderRadius(12)
          .onClick(() => { this.onAddServer(); });

          // 自动同步 + 待同步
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
            Button(this.probing ? '探活中…' : '重新探活')
              .layoutWeight(1)
              .height(46)
              .backgroundColor($r('app.color.card_background'))
              .fontColor($r('app.color.text_primary'))
              .enabled(!this.probing && !this.busy)
              .onClick(() => { this.onProbeAll(); });

            Button(this.busy ? '处理中…' : '立即同步')
              .layoutWeight(1)
              .height(46)
              .backgroundColor($r('app.color.accent_orange'))
              .enabled(!this.busy)
              .onClick(() => { this.onSyncNow(); });
          }
          .width('100%')
          .margin({ top: 4 });

          Text('提示：地址填旁路服务域名（不带 /add 后缀），Key 填服务端 API Key。\n局域网地址（192.168/10/172.16-31）会自动识别并优先使用。')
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
