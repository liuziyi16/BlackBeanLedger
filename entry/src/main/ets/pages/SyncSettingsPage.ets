import { router, promptAction } from '@kit.ArkUI';
import { DateUtil } from '../utils/DateUtil';
import { common } from '@kit.AbilityKit';
import { RecordDatabase } from '../database/RecordDatabase';
import { SyncConfig, ServerEntry } from '../common/SyncConfig';
import { SyncService, SyncResult } from '../common/SyncService';
import { ServerSelector, ProbeResult } from '../common/ServerSelector';
import { GlassGhost, GlassPrimary } from '../styles/GlassButton';
import { BTN_DISABLED_OPACITY } from '../styles/DesignTokens';
import { SyncProgressHost } from '../components/SyncProgressHost';
import { accent2Of, accent2SoftOf, accentDeepOf, accentOf, accentSoftOf, fh, fs } from '../styles/AppTheme';

/**
 * 数据同步设置页
 *
 * 支持多台服务器：局域网优先 + 延迟低优先，定时探活 + 故障自动切换。
 */
@Entry
@Component
struct SyncSettingsPage {
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  /** 渲染用的服务器列表：只随「增删 / 切换 / 局域网标记变化」整体替换 */
  @State servers: ServerEntry[] = [];
  /** 探活结果（元素带 uid，展示时按 uid 查找，不按下标对位） */
  @State probes: ProbeResult[] = [];
  @State activeIndex: number = 0;
  @State autoSync: boolean = true;
  @State statusText: string = '未同步';
  @State dirtyCount: number = 0;
  @State busy: boolean = false;
  @State probing: boolean = false;

  /**
   * 编辑中的表单值（普通成员，非 @State）。
   *
   * 输入框 onChange 只写这里：一旦写 @State（或改 ForEach key），整列卡片就会重建，
   * TextInput 随之失焦、输入法反复开关 —— 这就是「新增服务器后输入框卡死」的根因。
   * servers 与 draft 的元素是同一批对象引用，所以结构刷新时读到的一定是用户刚敲的值。
   */
  private draft: ServerEntry[] = [];
  /**
   * v15（area3 M7 / area5 M10）：draft 是否有未落盘编辑。
   * loadAll（onPageShow / 立即同步后）时若 draft 脏且服务器 uid 集合
   * 没变，只刷新状态区、保留编辑；uid 集合被外部改了才全量重载。
   * draftVersion 防止 saveConfig 在途时用户继续输入、保存完成误清脏标记。
   */
  private draftDirty: boolean = false;
  private draftVersion: number = 0;
  private loadSeq: number = 0;
  /** 已离开本页：异步完成不再 toast / 写状态打扰新页面 */
  private leftPage: boolean = false;
  /** 返回退页进行中（等 saveConfig 落盘）：连点返回不二次 router.back() */
  private navigating: boolean = false;
  /** 添加服务器进行中，防连点加出多台空服务器 */
  @State addingServer: boolean = false;
  /** 删除确认框已打开，防连点叠框 */
  private deleteConfirmOpen: boolean = false;
  /** 失焦后延后刷新徽标的定时器 id，离开页面时取消 */
  private blurTimer: number = -1;
  /** saveConfig 串行队列：后入队的保存排在先入队之后执行（见 saveConfig） */
  private saveChain: Promise<void> = Promise.resolve();

  private markDraftDirty(): void {
    this.draftDirty = true;
    this.draftVersion++;
  }

  private config: SyncConfig = SyncConfig.getInstance();
  private syncService: SyncService = SyncService.getInstance();
  private selector: ServerSelector = ServerSelector.getInstance();
  private db: RecordDatabase = RecordDatabase.getInstance();

  aboutToAppear(): void {
    this.leftPage = false;
    this.navigating = false;
    // 首次显示由 onPageShow 负责加载，避免同一轮重复发起探活/查询
  }

  onPageShow(): void {
    this.leftPage = false;
    this.navigating = false;
    this.loadAll();
  }

  aboutToDisappear(): void {
    this.leftPage = true;
    if (this.blurTimer >= 0) {
      clearTimeout(this.blurTimer);
      this.blurTimer = -1;
    }
  }

  /** 系统返回键：与顶部返回同路（先落盘再退、连按不二次退页） */
  onBackPress(): boolean {
    this.goBack();
    return true;
  }

  /** 返回：先 await 落盘未保存编辑再退；进行中连点直接忽略 */
  private async goBack(): Promise<void> {
    if (this.navigating || this.leftPage) {
      return;
    }
    this.navigating = true;
    try {
      // 没编辑就不写，避免覆盖另一个实例刚保存的新配置
      if (this.draftDirty) {
        await this.saveConfig();
      }
    } catch (e) {
      // 落盘失败也照常退页，draft 仍在内存里，下次进入 loadAll 会以配置为准
      console.error(`返回前保存同步配置失败: ${JSON.stringify(e)}`);
    }
    if (!this.leftPage) {
      this.leftPage = true;
      router.back();
    }
  }

  /** 异步完成后的 toast：已离开本页就不弹到新页面上 */
  private toastIfPresent(message: string, duration: number): void {
    if (!this.leftPage) {
      promptAction.showToast({ message: message, duration: duration });
    }
  }

  /** 离开页面时落盘，避免「改完地址直接返回」丢改动
   * 注意：onPageHide 是同步生命周期回调，改成 async 也不能保证框架等它完成，
   * 所以这里仍是 fire-and-forget；返回按钮处已改为 await saveConfig 再 back。 */
  onPageHide(): void {
    this.leftPage = true;
    // v15（area3 L5）：只在有未落盘编辑时保存，避免用旧 draft
    // 覆盖另一个实例刚保存的新配置
    if (this.draftDirty) {
      this.saveConfig();
    }
  }

  private async loadAll(): Promise<void> {
    const seq: number = ++this.loadSeq;
    const ctx = getContext(this) as common.UIAbilityContext;
    await this.config.init(ctx);
    if (seq !== this.loadSeq || this.leftPage) {
      return;
    }
    // 配置就绪就确保定时探活在跑（start 幂等；首次配好走 saveConfig 同样会启动）
    if (this.config.isReady()) {
      this.selector.start();
    }
    // 复制一份，避免直接改到 config 内部数组
    const list: ServerEntry[] = this.config.getServers().map((s: ServerEntry): ServerEntry => ({
      uid: s.uid, url: s.url, key: s.key, alias: s.alias, isLan: s.isLan
    }));
    if (list.length === 0) {
      list.push({ uid: SyncConfig.newUid(), url: '', key: '', alias: '', isLan: false });
    }
    // v15：draft 脏且 uid 集合未变 -> 保留编辑中的 draft/servers，
    // 只刷新下面的状态字段与探活；uid 集合被外部改动（增删台）才全量重载并清脏。
    const preserveDraft: boolean = this.draftDirty && this.draft.length > 0 &&
      this.sameUidSet(list);
    if (preserveDraft) {
      // 顺序也一致时顺带刷新「使用中/自动同步」状态（同步选路可能切了台）；
      // 顺序被外部改过则下标口径不可靠，只刷新状态文案与探活
      let sameOrder: boolean = list.length === this.servers.length;
      if (sameOrder) {
        for (let i: number = 0; i < list.length; i++) {
          if (list[i].uid !== this.servers[i].uid) {
            sameOrder = false;
            break;
          }
        }
      }
      if (sameOrder) {
        this.activeIndex = this.config.getActiveIndex();
        this.autoSync = this.config.isAutoSync();
      }
    }
    if (!preserveDraft) {
      // draft 与 servers 各存一份对象，输入只改 draft，完全不碰 @State 数据
      this.draft = list.map((s: ServerEntry): ServerEntry => ({
        uid: s.uid, url: s.url, key: s.key, alias: s.alias, isLan: s.isLan
      }));
      this.servers = list.map((s: ServerEntry): ServerEntry => ({
        uid: s.uid, url: s.url, key: s.key, alias: s.alias, isLan: s.isLan
      }));
      this.activeIndex = this.config.getActiveIndex();
      this.autoSync = this.config.isAutoSync();
      this.draftDirty = false;
    }
    const lastAt: number = await this.config.getLastSyncAt();
    const lastMsg: string = await this.config.getLastSyncMsg();
    if (seq !== this.loadSeq || this.leftPage) {
      return;
    }
    if (lastAt > 0) {
      const d: Date = new Date(lastAt);
      const t: string = `${d.getMonth() + 1}-${d.getDate()} ${DateUtil.weekdayLabel(d)} ` +
        `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
      this.statusText = `${t}  ${lastMsg}`;
    } else {
      this.statusText = '尚未同步过';
    }
    const dirty: number = await this.db.countDirty();
    if (seq !== this.loadSeq || this.leftPage) {
      return;
    }
    this.dirtyCount = dirty;
    this.refreshProbes();
  }

  /** draft 与配置列表的 uid 集合是否一致（不看顺序，卡片一律按 uid 定位） */
  private sameUidSet(list: ServerEntry[]): boolean {
    if (list.length !== this.draft.length) {
      return false;
    }
    for (const s of list) {
      let found: boolean = false;
      for (const d of this.draft) {
        if (d.uid === s.uid) {
          found = true;
          break;
        }
      }
      if (!found) {
        return false;
      }
    }
    return true;
  }

  /** 按 uid 现查渲染列表下标（卡片闭包只带 uid，删行移位后不串台） */
  private indexOfUid(uid: string): number {
    for (let i: number = 0; i < this.servers.length; i++) {
      if (this.servers[i].uid === uid) {
        return i;
      }
    }
    return -1;
  }

  private draftIndexOfUid(uid: string): number {
    for (let i: number = 0; i < this.draft.length; i++) {
      if (this.draft[i].uid === uid) {
        return i;
      }
    }
    return -1;
  }

  private isLanOf(uid: string): boolean {
    const idx: number = this.indexOfUid(uid);
    return idx >= 0 && this.servers[idx].isLan;
  }

  private isActiveUid(uid: string): boolean {
    const idx: number = this.indexOfUid(uid);
    return idx >= 0 && idx === this.activeIndex;
  }

  /** 同步/探活进行中挡结构编辑（增删/设为当前），给明确提示不静默吞掉 */
  private structuralBlocked(): boolean {
    if (this.busy || this.probing) {
      promptAction.showToast({ message: '同步/探活进行中，请稍候', duration: 1500 });
      return true;
    }
    return false;
  }

  private refreshProbes(): void {
    this.probes = this.selector.snapshot();
  }

  /**
   * 以 draft 为准保存（draft 才是用户最新输入），串行队列 + 最新为准：
   * 失焦/开关/增删/返回多处并发调用时排队逐个执行，每轮执行时才
   * 快照 draft/autoSync——后入队的轮次存的一定是更新的值，
   * 不会被先启动、后完成的旧快照覆盖回去。单轮失败不堵死队列。
   */
  private saveConfig(): Promise<void> {
    const task: Promise<void> = this.saveChain.then((): Promise<void> => {
      return this.saveConfigLocked();
    });
    this.saveChain = task.then((): void => {
    }, (): void => {
    });
    return task;
  }

  private async saveConfigLocked(): Promise<void> {
    const versionAtSave: number = this.draftVersion;
    const copy: ServerEntry[] = this.draft.map((s: ServerEntry): ServerEntry => ({
      uid: s.uid, url: s.url, key: s.key, alias: s.alias, isLan: s.isLan
    }));
    await this.config.saveServers(copy, this.autoSync);
    // 保存期间没有新编辑才清脏；期间敲了字则仍是脏，下次 loadAll 不覆盖
    if (this.draftVersion === versionAtSave) {
      this.draftDirty = false;
    }
    // v15（area3 M12）：首次配好服务器后立刻启动定时探活，
    // 不再等重启 App（start 幂等，重复保存无副作用）
    if (this.config.isReady()) {
      this.selector.start();
    }
  }

  /** 把 draft 的结构变化同步到渲染列表（只用于增删/标记变化，不在输入过程中调用） */
  private syncServersFromDraft(): void {
    this.servers = this.draft.map((s: ServerEntry): ServerEntry => ({
      uid: s.uid, url: s.url, key: s.key, alias: s.alias, isLan: s.isLan
    }));
  }

  /** 探活所有服务器 */
  private async onProbeAll(): Promise<void> {
    if (this.probing || this.busy) {
      return;
    }
    this.probing = true;
    try {
      await this.saveConfig();
      await this.selector.probeAll();
      this.refreshProbes();
    } catch (e) {
      const err = e as Error;
      this.toastIfPresent(`探活失败：${err.message}`, 2000);
    } finally {
      this.probing = false;
    }
  }

  private async onSelectServer(uid: string): Promise<void> {
    if (this.structuralBlocked()) {
      return;
    }
    const index: number = this.indexOfUid(uid);
    if (index < 0) {
      return;
    }
    this.activeIndex = index;
    // 先更新内存索引（界面立即切到目标服务器），再通过 setActiveIndex 持久化
    this.config.setActiveIndex(index);
    this.markDraftDirty();
    await this.saveConfig();
    this.toastIfPresent('已切换服务器', 1500);
  }

  /** 输入框回调：只写 draft，绝不触发渲染刷新（否则输入框失焦、键盘反复开关） */
  private onFieldChange(uid: string, field: string, value: string): void {
    // 同步/探活进行中输入框已禁用，这里再挡一层：期间改 draft 会让
    // 正在保存/探活的那份配置与屏幕不一致
    if (this.busy || this.probing) {
      return;
    }
    const index: number = this.draftIndexOfUid(uid);
    if (index < 0) {
      return;
    }
    if (field === 'url') {
      this.draft[index].url = value;
    } else if (field === 'key') {
      this.draft[index].key = value;
    } else if (field === 'alias') {
      this.draft[index].alias = value;
    } else {
      return;
    }
    this.markDraftDirty();
  }

  /** 地址框失焦：重算局域网标记并落盘 */
  private onUrlBlur(uid: string): void {
    const index: number = this.draftIndexOfUid(uid);
    if (index < 0) {
      return;
    }
    const lan: boolean = SyncConfig.detectLan(this.draft[index].url);
    this.draft[index].isLan = lan;
    this.markDraftDirty();
    this.saveConfig();
    const renderIndex: number = this.indexOfUid(uid);
    if (renderIndex >= 0 && this.servers[renderIndex].isLan !== lan) {
      // 延后一拍刷新徽标：失焦和用户的下一次点击（删除/设为当前）常在同一帧，
      // 立刻重建会把那一次点击吃掉，表现为「点了没反应」。
      // 定时器存 id：连续失焦只留最后一轮，离开页面时取消（aboutToDisappear）
      if (this.blurTimer >= 0) {
        clearTimeout(this.blurTimer);
      }
      this.blurTimer = setTimeout(() => {
        this.blurTimer = -1;
        if (!this.leftPage) {
          this.syncServersFromDraft();
        }
      }, 120);
    }
  }

  private textValue(uid: string, field: string): string {
    const index: number = this.draftIndexOfUid(uid);
    if (index < 0) {
      return '';
    }
    const s: ServerEntry = this.draft[index];
    if (field === 'url') {
      return s.url;
    }
    if (field === 'key') {
      return s.key;
    }
    return s.alias;
  }

  private async onAddServer(): Promise<void> {
    if (this.addingServer || this.structuralBlocked()) {
      return;
    }
    this.addingServer = true;
    try {
      const entry: ServerEntry = {
        uid: SyncConfig.newUid(), url: '', key: '', alias: '', isLan: false
      };
      this.draft.push(entry);
      this.syncServersFromDraft();
      this.markDraftDirty();
      await this.saveConfig();
    } finally {
      this.addingServer = false;
    }
  }

  /** 删除先确认（连同地址/Key 一并删，误删恢复成本高）；确认框防连点叠框 */
  private onRemoveServer(uid: string): void {
    if (this.deleteConfirmOpen || this.structuralBlocked()) {
      return;
    }
    if (this.servers.length <= 1) {
      promptAction.showToast({ message: '至少保留一台服务器', duration: 1500 });
      return;
    }
    this.deleteConfirmOpen = true;
    AlertDialog.show({
      title: '删除服务器',
      message: '确定要删除这台服务器的配置吗？地址与 API Key 将一并删除。',
      cancel: () => {
        this.deleteConfirmOpen = false;
      },
      primaryButton: {
        value: '取消',
        action: () => {
          this.deleteConfirmOpen = false;
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: $r('app.color.expense_red'),
        backgroundColor: $r('app.color.category_bg_expense'),
        action: () => {
          this.deleteConfirmOpen = false;
          this.doRemoveServer(uid);
        }
      }
    });
  }

  private async doRemoveServer(uid: string): Promise<void> {
    if (this.structuralBlocked()) {
      return;
    }
    if (this.servers.length <= 1) {
      promptAction.showToast({ message: '至少保留一台服务器', duration: 1500 });
      return;
    }
    const index: number = this.indexOfUid(uid);
    if (index < 0 || this.draftIndexOfUid(uid) < 0) {
      return;
    }
    this.draft = this.draft.filter((s: ServerEntry): boolean => s.uid !== uid);
    this.servers = this.servers.filter((s: ServerEntry): boolean => s.uid !== uid);
    if (this.activeIndex > index) {
      this.activeIndex--;
    } else if (this.activeIndex >= this.servers.length) {
      this.activeIndex = Math.max(0, this.servers.length - 1);
    }
    this.config.setActiveIndex(this.activeIndex);
    // 删掉这台的探活结果，其余按 uid 存取不受移位影响
    this.selector.forgetServer(uid);
    this.markDraftDirty();
    await this.saveConfig();
    if (!this.leftPage) {
      this.refreshProbes();
      this.toastIfPresent('已删除', 1200);
    }
  }

  private probeOf(uid: string): ProbeResult | null {
    for (const p of this.probes) {
      if (p.uid === uid) {
        return p;
      }
    }
    return null;
  }

  private probeLabel(uid: string): string {
    const p: ProbeResult | null = this.probeOf(uid);
    if (p === null) {
      return '未探活';
    }
    if (!p.ok) {
      return p.latency >= 0 ? `失败 ${p.latency}ms` : '未探活';
    }
    return `${p.latency}ms`;
  }

  private probeOk(uid: string): boolean {
    const p: ProbeResult | null = this.probeOf(uid);
    return p !== null && p.ok;
  }

  private async onTest(): Promise<void> {
    if (this.busy || this.probing) {
      return;
    }
    this.busy = true;
    try {
      await this.saveConfig();
      const ctx = getContext(this) as common.UIAbilityContext;
      const msg: string = await this.syncService.testConnection(ctx);
      this.toastIfPresent(msg, 2500);
    } catch (e) {
      const err = e as Error;
      this.toastIfPresent(`测试失败：${err.message}`, 2500);
    } finally {
      this.busy = false;
    }
  }

  private async onSyncNow(): Promise<void> {
    if (this.busy || this.probing) {
      return;
    }
    this.busy = true;
    // v22：进展/完成/失败统一顶部浮动条（本页 SyncProgressHost），不再叠 toast
    try {
      await this.saveConfig();
      const r: SyncResult = await this.syncService.quickSync();
      if (!this.leftPage) {
        this.statusText = r.message;
        await this.loadAll();
      }
    } catch (e) {
      const err = e as Error;
      this.syncService.reportProgress(6, 0, err.message, '同步失败');
    } finally {
      this.busy = false;
    }
  }

  /** 单台探活（按 uid；探活期间挡结构编辑，防删行后结果落错台） */
  private async onProbeOne(uid: string): Promise<void> {
    if (this.busy || this.probing) {
      promptAction.showToast({ message: '同步/探活进行中，请稍候', duration: 1500 });
      return;
    }
    if (this.indexOfUid(uid) < 0) {
      return;
    }
    this.probing = true;
    try {
      await this.saveConfig();
      promptAction.showToast({ message: '测试中…', duration: 1000 });
      const r: ProbeResult | null = await this.selector.probeServerByUid(uid);
      if (r !== null) {
        this.toastIfPresent(
          r.ok ? `可用，延迟 ${r.latency}ms` : `不可用（${r.latency}ms）`, 2000);
      }
      if (!this.leftPage) {
        this.refreshProbes();
      }
    } finally {
      this.probing = false;
    }
  }

  /**
   * 单台服务器卡片（v15 area1 F1 / area3 H3）：
   * 闭包只带稳定 uid，标题序号/徽标/使用中/探活在渲染时按 uid 现查，
   * 编辑/删除/设为当前/探活/失焦在点击时按 uid 现查下标；
   * 删除靠前服务器后剩余卡片组件被复用也不会串到下一台。
   * ForEach key 仍只用 uid（key 带 index 会让输入时整列重建卡死）。
   */
  @Builder
  serverCard(uid: string) {
    Column({ space: 10 }) {
      Row() {
        Text(this.indexOfUid(uid) >= 0 ? `服务器 ${this.indexOfUid(uid) + 1}` : '服务器')
          .fontSize(fs(14, this.fontScale))
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'));
        if (this.isLanOf(uid)) {
          Text('局域网')
            .fontSize(fs(10, this.fontScale))
            .fontColor($r('app.color.text_on_dark'))
            .backgroundColor($r('app.color.lan_badge_bg'))
            .borderRadius(4)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .margin({ left: 8 });
        }
        Blank();
        if (this.isActiveUid(uid)) {
          Text('使用中')
            .fontSize(fs(11, this.fontScale))
            .fontColor(accentOf(this.themeAccent))
            .padding({ left: 8, right: 8, top: 6, bottom: 6 });
        } else {
          Text('设为当前')
            .fontSize(fs(11, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 8, right: 8, top: 6, bottom: 6 })
            .onClick(() => { this.onSelectServer(uid); });
        }
        Text('删除')
          .fontSize(fs(11, this.fontScale))
          .fontColor($r('app.color.expense_red'))
          .padding({ left: 8, right: 4, top: 6, bottom: 6 })
          .margin({ left: 4 })
          .onClick(() => { this.onRemoveServer(uid); });
      }
      .width('100%');

      TextInput({ text: this.textValue(uid, 'url'), placeholder: 'https://192.168.1.10:3000 或域名' })
        .type(InputType.Normal)
        .fontSize(fs(14, this.fontScale))
        .height(fh(42, this.fontScale))
        .enabled(!this.busy && !this.probing)
        .onChange((v: string) => { this.onFieldChange(uid, 'url', v); })
        .onBlur(() => { this.onUrlBlur(uid); });

      TextInput({ text: this.textValue(uid, 'key'), placeholder: 'API Key' })
        .type(InputType.Password)
        .fontSize(fs(14, this.fontScale))
        .height(fh(42, this.fontScale))
        .enabled(!this.busy && !this.probing)
        .onChange((v: string) => { this.onFieldChange(uid, 'key', v); })
        .onBlur(() => { if (this.draftDirty) { this.saveConfig(); } });

      TextInput({ text: this.textValue(uid, 'alias'), placeholder: '备注名（可选，如「家里」）' })
        .type(InputType.Normal)
        .fontSize(fs(14, this.fontScale))
        .height(fh(42, this.fontScale))
        .enabled(!this.busy && !this.probing)
        .onChange((v: string) => { this.onFieldChange(uid, 'alias', v); })
        .onBlur(() => { if (this.draftDirty) { this.saveConfig(); } });

      Row() {
        Text('探活：' + this.probeLabel(uid))
          .fontSize(fs(12, this.fontScale))
          .fontColor(this.probeOk(uid)
            ? $r('app.color.income_green') : $r('app.color.text_secondary'));
        Blank();
        Text('测试这台')
          .fontSize(fs(12, this.fontScale))
          .fontColor(accentOf(this.themeAccent))
          .padding({ left: 8, right: 4, top: 6, bottom: 6 })
          .onClick(() => { this.onProbeOne(uid); });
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
          .fontSize(fs(22, this.fontScale))
          .fontColor($r('app.color.text_primary'))
          .width(40)
          .height(fh(40, this.fontScale))
          .textAlign(TextAlign.Center)
          .onClick(() => { this.goBack(); });

        Text('数据同步')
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

      Scroll() {
        Column({ space: 12 }) {
          // 说明
          Column({ space: 6 }) {
            Text('多服务器 · 自动选路')
              .fontSize(fs(14, this.fontScale))
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'));
            Text('可添加多台服务器。局域网地址自动识别、优先使用；\n定时探活测延迟，快的优先，故障时自动切换。')
              .fontSize(fs(12, this.fontScale))
              .fontColor($r('app.color.text_secondary'))
              .lineHeight(18);
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(16)
          .backgroundColor($r('app.color.card_background'))
          .borderRadius(12);

          // 服务器列表：key 只用稳定 uid，不能用 index/version（否则输入时整列重建 → 卡死）
          ForEach(this.servers, (s: ServerEntry) => {
            this.serverCard(s.uid);
          }, (s: ServerEntry) => s.uid);

          // 添加服务器
          Row() {
            Text('＋ 添加服务器')
              .fontSize(fs(14, this.fontScale))
              .fontColor(accentOf(this.themeAccent));
          }
          .width('100%')
          .height(fh(44, this.fontScale))
          .justifyContent(FlexAlign.Center)
          .backgroundColor($r('app.color.card_background'))
          .borderRadius(12)
          .enabled(!this.busy && !this.probing && !this.addingServer)
          .opacity(!this.busy && !this.probing && !this.addingServer ? 1 : BTN_DISABLED_OPACITY)
          .onClick(() => { this.onAddServer(); });

          // 自动同步 + 待同步
          Column() {
            Row() {
              Text('自动同步')
                .fontSize(fs(16, this.fontScale))
                .fontColor($r('app.color.text_primary'));
              Blank();
              Toggle({ type: ToggleType.Switch, isOn: this.autoSync })
                .enabled(!this.busy && !this.probing)
                .onChange((on: boolean) => {
                  if (this.busy || this.probing) {
                    return;
                  }
                  this.autoSync = on;
                  this.saveConfig();
                });
            }
            .width('100%')
            .height(fh(52, this.fontScale));

            Divider().strokeWidth(0.5).color($r('app.color.divider'));

            Row() {
              Text('待同步')
                .fontSize(fs(16, this.fontScale))
                .fontColor($r('app.color.text_primary'));
              Blank();
              Text(this.dirtyCount > 0 ? `${this.dirtyCount} 条` : '无')
                .fontSize(fs(14, this.fontScale))
                .fontColor(this.dirtyCount > 0 ? accentOf(this.themeAccent) : $r('app.color.text_secondary'));
            }
            .width('100%')
            .height(fh(52, this.fontScale));
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
          .backgroundColor($r('app.color.card_background'))
          .borderRadius(12);

          // 状态
          Column({ space: 4 }) {
            Text('上次同步')
              .fontSize(fs(14, this.fontScale))
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .textAlign(TextAlign.Start);
            Text(this.statusText)
              .fontSize(fs(13, this.fontScale))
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
              .fontSize(fs(15, this.fontScale))
              .fontWeight(FontWeight.Medium)
              .layoutWeight(1)
              .height(fh(48, this.fontScale))
              .backgroundColor($r('app.color.surface_secondary'))
              .fontColor($r('app.color.text_primary'))
              .enabled(!this.probing && !this.busy)
              .attributeModifier(new GlassGhost())
              .opacity(!this.probing && !this.busy ? 1 : BTN_DISABLED_OPACITY)
              .onClick(() => { this.onProbeAll(); });

            Button(this.busy ? '处理中…' : '立即同步')
              .fontSize(fs(15, this.fontScale))
              .fontWeight(FontWeight.Medium)
              .layoutWeight(1)
              .height(fh(48, this.fontScale))
              .backgroundColor(accentOf(this.themeAccent))
              .fontColor(Color.White)
              .enabled(!this.busy && !this.probing)
              .attributeModifier(new GlassPrimary())
              .opacity(!this.busy && !this.probing ? 1 : BTN_DISABLED_OPACITY)
              .onClick(() => { this.onSyncNow(); });
          }
          .width('100%')
          .margin({ top: 4 });

          Text('提示：地址填旁路服务域名（不带 /add 后缀），Key 填服务端 API Key。\n局域网地址（192.168/10/172.16-31）会自动识别并优先使用。')
            .fontSize(fs(11, this.fontScale))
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

      // v22 顶部同步浮动条宿主（立即同步/失败重试共用）
      SyncProgressHost()
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'));
  }
}
