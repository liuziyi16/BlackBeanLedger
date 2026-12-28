import { promptAction } from '@kit.ArkUI';
import {
  NocoClient, AdminProject, AdminDetail, AdminTreeResult, AdminOpResult
} from '../common/NocoClient';
import { CategoryStore } from '../common/CategoryStore';
import { RecordDatabase } from '../database/RecordDatabase';
import { SyncConfig } from '../common/SyncConfig';
import { SyncService } from '../common/SyncService';
import { TabSwitcher } from '../components/TabSwitcher';
import { GlassDanger, GlassDialogDanger, GlassDialogGhost, GlassDialogPrimary, GlassGhost, GlassIcon, GlassPrimary } from '../styles/GlassButton';
import { CATEGORY_CARD_GAP, CATEGORY_CARD_MARGIN_H, DETAIL_CARD_HEIGHT, DETAIL_CARD_RADIUS, PROJECT_CARD_HEIGHT, RADIUS_CARD, SHADOW_CARD_OFFSET_Y, SHADOW_CARD_RADIUS } from '../styles/DesignTokens';
import { accent2Of, accent2SoftOf, accentDeepOf, accentOf, accentSoftOf, fh, fs } from '../styles/AppTheme';

/** 服务端色值只认 #rrggbb，其它一律退回主题色（NocoDB 里可能配了非法值） */
function isHexColor(c: string): boolean {
  if (c === undefined || c === null || c.length !== 7 || c.charAt(0) !== '#') {
    return false;
  }
  const body: string = c.substring(1).toLowerCase();
  for (let i = 0; i < body.length; i++) {
    const ch: string = body.charAt(i);
    const ok: boolean = (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f');
    if (!ok) {
      return false;
    }
  }
  return true;
}

/** 弹窗要做的四种事：新建/改项目、新建/改明细 */
enum AdminFormMode {
  CreateProject = 0,
  EditProject = 1,
  CreateDetail = 2,
  EditDetail = 3
}

/**
 * 新建 / 编辑弹窗（项目与明细共用）
 *
 * 明细模式必须选项目：下拉第 0 项是「请选择项目（必选）」占位，
 * 没选就点保存只提示、不发请求 —— 这是用户的硬要求。
 */
@CustomDialog
struct AdminFormDialog {
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  controller: CustomDialogController;
  mode: AdminFormMode = AdminFormMode.CreateProject;
  initialName: string = '';
  initialFlag: string = '支出';
  initialProject: string = '';
  projectNames: string[] = [];
  onConfirm?: (name: string, flag: string, project: string, done?: (ok: boolean) => void) => void;
  onDelete?: () => void;
  /** 提交态变化通知父组件：提交中父组件拦截点外/返回关闭（autoCancel 动态关闭） */
  onSubmittingChange?: (submitting: boolean) => void;
  /** 保存中状态：显示加载动画并禁用操作，成功后关弹框、失败恢复表单 */
  @State submitting: boolean = false;
  @State nameInput: string = '';
  @State pickedFlag: string = '支出';
  @State pickedProject: string = '';
  @State projectOptions: SelectOption[] = [{ value: '请选择项目（必选）' }];
  @State projectIndex: number = 0;

  aboutToAppear(): void {
    // v15（area3 M3）：全部 @State 先重置再灌初值，弹窗实例若被复用
    // 也不会把上一轮的 submitting/所选项目串到这一轮
    this.submitting = false;
    this.nameInput = this.initialName;
    this.pickedFlag = this.initialFlag.length > 0 ? this.initialFlag : '支出';
    this.pickedProject = '';
    this.projectIndex = 0;
    const opts: SelectOption[] = [{ value: '请选择项目（必选）' }];
    for (const n of this.projectNames) {
      opts.push({ value: n });
    }
    this.projectOptions = opts;
    if (this.initialProject.length > 0) {
      const idx: number = this.projectNames.indexOf(this.initialProject);
      if (idx >= 0) {
        this.projectIndex = idx + 1;
        this.pickedProject = this.initialProject;
      }
    }
  }

  private isProjectMode(): boolean {
    return this.mode === AdminFormMode.CreateProject || this.mode === AdminFormMode.EditProject;
  }

  private isEdit(): boolean {
    return this.mode === AdminFormMode.EditProject || this.mode === AdminFormMode.EditDetail;
  }

  private title(): string {
    if (this.mode === AdminFormMode.CreateProject) {
      return '新建项目';
    }
    if (this.mode === AdminFormMode.EditProject) {
      return '编辑项目';
    }
    if (this.mode === AdminFormMode.CreateDetail) {
      return '新建明细';
    }
    return '编辑明细';
  }

  private submit(): void {
    const name: string = this.nameInput.trim();
    if (name.length === 0) {
      promptAction.showToast({ message: '请输入名称', duration: 1500 });
      return;
    }
    if (!this.isProjectMode() && this.pickedProject.length === 0) {
      promptAction.showToast({ message: '请先选择项目', duration: 1800 });
      return;
    }
    /** 进入提交态：显示加载动画；成功后关弹窗，失败恢复表单保留输入 */
    this.submitting = true;
    this.onSubmittingChange?.(true);
    this.onConfirm?.(name, this.pickedFlag, this.pickedProject, (ok: boolean): void => {
      this.onSubmittingChange?.(false);
      if (ok) {
        this.controller.close();
      } else {
        this.submitting = false;
      }
    });
  }

  @Builder
  flagChip(label: string) {
    Row() {
      Text(label)
        .fontSize(fs(14, this.fontScale))
        .fontColor(this.pickedFlag === label ? $r('app.color.text_on_dark') : $r('app.color.text_medium'))
    }
    .padding({ left: 22, right: 22, top: 9, bottom: 9 })
    .borderRadius(16)
    .backgroundColor(this.pickedFlag === label ?
      (label === '收入' ? $r('app.color.income_green') : $r('app.color.expense_red')) :
      $r('app.color.page_background'))
    .margin({ right: 10 })
    .opacity(this.submitting ? 0.5 : 1)
    .onClick(() => {
      if (this.submitting) {
        return;
      }
      this.pickedFlag = label;
    });
  }

  build() {
    Column() {
      Text(this.title())
        .fontSize(fs(17, this.fontScale))
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ bottom: 18 });

      // 名称
      Text(this.isProjectMode() ? '项目名称' : '明细名称')
        .fontSize(fs(13, this.fontScale))
        .fontColor($r('app.color.text_secondary'))
        .width('100%');
      TextInput({ placeholder: '最多 12 个字', text: this.nameInput })
        .fontSize(fs(16, this.fontScale))
        .fontColor($r('app.color.text_primary'))
        .placeholderColor($r('app.color.text_secondary'))
        .maxLength(12)
        .enabled(!this.submitting)
        .width('100%')
        .backgroundColor($r('app.color.page_background'))
        .borderRadius(16)
        .margin({ top: 6, bottom: 16 })
        .onChange((value: string) => {
          this.nameInput = value;
        });

      // 收支（项目）
      if (this.isProjectMode()) {
        Text('收支')
          .fontSize(fs(13, this.fontScale))
          .fontColor($r('app.color.text_secondary'))
          .width('100%');
        Row() {
          this.flagChip('支出')
          this.flagChip('收入')
        }
        .width('100%')
        .margin({ top: 8, bottom: 16 });
      }

      // 所属项目（明细，必选）
      if (!this.isProjectMode()) {
        Text('所属项目（必选）')
          .fontSize(fs(13, this.fontScale))
          .fontColor($r('app.color.text_secondary'))
          .width('100%');
        Select(this.projectOptions)
          .enabled(!this.submitting)
          .selected(this.projectIndex)
          .value(this.pickedProject.length > 0 ? this.pickedProject : '请选择项目（必选）')
          .fontColor(this.pickedProject.length > 0 ? $r('app.color.text_primary') : $r('app.color.text_secondary'))
          .font({ size: fs(15, this.fontScale) })
          .width('100%')
          .backgroundColor($r('app.color.page_background'))
          .margin({ top: 6, bottom: 16 })
          .onSelect((index: number) => {
            this.projectIndex = index;
            if (index <= 0) {
              this.pickedProject = '';
            } else if (index - 1 < this.projectNames.length) {
              this.pickedProject = this.projectNames[index - 1];
            }
          });
      }

      // 底部按钮
      Row() {
        if (this.isEdit() && this.onDelete !== undefined) {
          Text('删除')
            .fontSize(fs(15, this.fontScale))
            .fontColor($r('app.color.expense_red'))
            .padding({ left: 12, right: 12, top: 10, bottom: 10 })
            .onClick(() => {
              if (this.submitting) {
                return;
              }
              this.controller.close();
              this.onDelete?.();
            });
        }
        Blank();
        Button('取消')
          .fontSize(fs(15, this.fontScale))
          .fontColor($r('app.color.text_medium'))
          .backgroundColor($r('app.color.surface_secondary'))
          .layoutWeight(1)
          .height(fh(48, this.fontScale))
          .margin({ right: 12 })
          .attributeModifier(new GlassDialogGhost())
          .onClick(() => {
            if (this.submitting) {
              return;
            }
            this.controller.close();
          });
        Button() {
          if (this.submitting) {
            Row() {
              LoadingProgress()
                .width(18)
                .height(18)
                .color(Color.White);
              Text('保存中')
                .fontSize(fs(15, this.fontScale))
                .fontColor($r('app.color.text_on_dark'))
                .margin({ left: 6 });
            }
          } else {
            Text('保存')
              .fontSize(fs(15, this.fontScale))
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_on_dark'));
          }
        }
          .fontColor($r('app.color.text_on_dark'))
          .backgroundColor(accentOf(this.themeAccent))
          .layoutWeight(1)
          .height(fh(48, this.fontScale))
          .attributeModifier(new GlassDialogPrimary())
          .onClick(() => {
            if (this.submitting) {
              return;
            }
            this.submit();
          });
      }
      .width('100%')
      .alignItems(VerticalAlign.Center);
    }
    .width('92%')
    .padding({ left: 20, right: 20, top: 20, bottom: 20 })
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(24);
  }
}

/** 删除确认弹窗（级联删除 / 明细在用都走这个） */
@CustomDialog
struct AdminConfirmDialog {
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  controller: CustomDialogController;
  title: string = '';
  message: string = '';
  okText: string = '确定';
  onConfirm?: () => void;
  /** 点「取消」关闭时回调（点外/返回关闭走 controller 的 cancel） */
  onDismiss?: () => void;

  build() {
    Column() {
      Text(this.title)
        .fontSize(fs(17, this.fontScale))
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ bottom: 12 });

      Text(this.message)
        .fontSize(fs(14, this.fontScale))
        .fontColor($r('app.color.text_medium'))
        .width('100%')
        .textAlign(TextAlign.Center)
        .lineHeight(21)
        .margin({ bottom: 20 });

      Row() {
        Button('取消')
          .fontSize(fs(15, this.fontScale))
          .fontColor($r('app.color.text_medium'))
          .backgroundColor($r('app.color.surface_secondary'))
          .height(fh(48, this.fontScale))
          .layoutWeight(1)
          .margin({ right: 10 })
          .attributeModifier(new GlassDialogGhost())
          .onClick(() => {
            this.onDismiss?.();
            this.controller.close();
          });
        Button(this.okText)
          .fontSize(fs(15, this.fontScale))
          .fontColor($r('app.color.expense_red'))
          .backgroundColor($r('app.color.category_bg_expense'))
          .height(fh(48, this.fontScale))
          .layoutWeight(1)
          .attributeModifier(new GlassDialogDanger())
          .onClick(() => {
            this.onConfirm?.();
            this.controller.close();
          });
      }
      .width('100%');
    }
    .width('92%')
    .padding({ left: 20, right: 20, top: 20, bottom: 20 })
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(24);
  }
}

/**
 * 分类维护内容组件（底部 Tab 第 2 个，与统计 / 设置并列）
 *
 * 数据来自服务端 /admin/tree（项目 = 词库「项目一级」，明细 = 词库「明细二级」），
 * 增删改全部走 /admin/* 契约；每次成功都刷新 CategoryStore 缓存，
 * 记账页的下拉立刻能选到新项目 / 新明细。
 */
@Component
export struct CategoryAdminContent {
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  /**
   * v15 跨文件契约（Index 传入）：当前 Tab 下标 / 数据版本 tick /
   * 分类数据变更回调。切到分类 Tab（activeTab 变 2）或 tick 变化时
   * 按需重读树（见 maybeReloadOnEntry）；CRUD 成功后 fire onDataChanged
   * 通知明细/统计刷新（area3 H2/H4）。
   */
  @Prop @Watch('onActiveTabChanged') activeTab: number = 0;
  @Prop @Watch('onRefreshTickChanged') refreshTick: number = 0;
  onDataChanged: () => void = () => {};
  /** 当前查看的收支类型 */
  @State currentType: 'expense' | 'income' = 'expense';
  /** 服务端返回的完整树（两种收支都在里面，按 currentType 过滤显示） */
  @State allProjects: AdminProject[] = [];
  @State isLoading: boolean = true;
  @State errorMsg: string = '';
  /** 当前展开的项目 id（0 = 全部收起） */
  @State expandedId: number = 0;
  /** 数据版本：参与 ForEach key，改名 / 改色 / 换项目后强制重建 */
  @State version: number = 0;
  /** 有请求在跑，避免连点重复提交 */
  @State busy: boolean = false;

  private config: SyncConfig = SyncConfig.getInstance();
  private categoryStore: CategoryStore = CategoryStore.getInstance();
  /** 列表滚动控制器：切换收支类型时回顶（area4 L3） */
  private listScroller: Scroller = new Scroller();
  /** v15：上次成功加载时的 refreshTick / 服务器签名（active uid + url） */
  private lastLoadedTick: number = -1;
  private lastLoadedSignature: string = '';
  private hasLoadedTree: boolean = false;
  /** loadTree 序号守卫（area5 M9）：只有最新一轮能写状态 */
  private loadSeq: number = 0;
  private loadInFlight: boolean = false;
  /** 删除确认流程进行中（数记录 await + 确认框打开）：连点不叠第二个确认框 */
  private deleteConfirmOpen: boolean = false;
  /** 表单弹窗提交中：onWillDismiss 据此拦截点外/返回关闭 */
  private formSubmitting: boolean = false;
  private loadingTick: number = -1;
  private loadingSignature: string = '';
  private formController: CustomDialogController = new CustomDialogController({
    builder: AdminFormDialog({
      mode: AdminFormMode.CreateProject,
      initialName: '',
      initialFlag: '支出',
      initialProject: '',
      projectNames: []
    }),
    autoCancel: true,
    alignment: DialogAlignment.Center,
    customStyle: true,
    cornerRadius: 24
  });
  private confirmController: CustomDialogController = new CustomDialogController({
    builder: AdminConfirmDialog({
      title: '',
      message: '',
      okText: '确定'
    }),
    autoCancel: true,
    alignment: DialogAlignment.Center,
    customStyle: true,
    cornerRadius: 24
  });

  aboutToAppear(): void {
    this.loadTree(true);
  }

  onActiveTabChanged(): void {
    if (this.activeTab === 2) {
      this.maybeReloadOnEntry();
    }
  }

  onRefreshTickChanged(): void {
    if (this.activeTab === 2) {
      this.maybeReloadOnEntry();
    }
  }

  /** 当前服务器签名：active uid + url，任一变了旧树就不能再操作 */
  private configSignature(): string {
    return `${this.config.getActiveUid()}|${this.config.getServerUrl()}`;
  }

  /** 树是否来自另一台服务器（换台后未重读完）：此时禁止增删改 */
  private isStaleTree(): boolean {
    return this.hasLoadedTree && this.configSignature() !== this.lastLoadedSignature;
  }

  /**
   * v15（area3 H2/H4）：切入分类 Tab / tick 变化时按需重读。
   * tick 变了、处于错误态、或服务器签名变了才拉；同 tick 同签名
   * 且已加载则跳过，避免每次切 Tab 都打网络（reload storm）。
   * 签名变了走全屏加载（旧树不可见不可操作），其余后台刷新保留旧树。
   */
  private maybeReloadOnEntry(): void {
    const signature: string = this.configSignature();
    const signatureChanged: boolean = this.hasLoadedTree &&
      signature !== this.lastLoadedSignature;
    const tickChanged: boolean = this.refreshTick !== this.lastLoadedTick;
    if (this.hasLoadedTree && !signatureChanged && !tickChanged &&
      this.errorMsg.length === 0) {
      return;
    }
    // 同一 tick+签名已有一轮在拉（activeTab 与 tick 两个 Watch 同帧触发）不重复发
    if (this.loadInFlight && this.loadingTick === this.refreshTick &&
      this.loadingSignature === signature) {
      return;
    }
    this.loadTree(signatureChanged || this.errorMsg.length > 0 || !this.hasLoadedTree);
  }

  /**
   * 写操作前置检查：busy（CRUD/刷新收尾中）或旧树（已换服务器）
   * 时给明确提示并挡住，不静默吞掉（area3 M3）。
   * 返回 true 表示可以继续。
   */
  private writeGuard(): boolean {
    if (this.isStaleTree()) {
      this.toast('服务器已切换，正在刷新分类，请稍候');
      this.maybeReloadOnEntry();
      return false;
    }
    if (this.busy || this.isLoading || this.loadInFlight) {
      this.toast('正在刷新，请稍候');
      return false;
    }
    return true;
  }

  // ---------------- 数据 ----------------

  private toast(msg: string): void {
    promptAction.showToast({ message: msg, duration: 2000 });
  }

  private makeClient(): NocoClient | null {
    if (!this.config.isReady()) {
      return null;
    }
    return new NocoClient(this.config.getServerUrl(), this.config.getApiKey());
  }

  private flagWord(): string {
    return this.currentType === 'income' ? '收入' : '支出';
  }

  /** 名字对齐（去 emoji 的别名），认不出就原样返回 */
  private alignKey(name: string, order: string[]): string {
    for (const o of order) {
      if (o === name) {
        return o;
      }
    }
    for (const o of order) {
      if (this.aliasOf(o) === this.aliasOf(name)) {
        return o;
      }
    }
    return name;
  }

  private aliasOf(name: string): string {
    let out: string = '';
    for (let i = 0; i < name.length; i++) {
      const ch: string = name[i];
      const code: number = ch.charCodeAt(0);
      if (code > 0x2E80) {
        out += ch;
      }
    }
    return out;
  }

  /**
   * 重名校验用的别名键：只留汉字与字母数字（与 CategoryStore 的对齐口径一致）。
   * 「🛒购物日用」与「购物日用」别名相同，筛选/排序对齐时永远命中第一个，
   * 必须当重名挡住，不能只比精确字符串。
   */
  private aliasKeyOf(name: string): string {
    let out: string = '';
    for (let i = 0; i < name.length; i++) {
      const ch: string = name.charAt(i);
      const code: number = name.charCodeAt(i);
      const isDigit: boolean = code >= 48 && code <= 57;
      const isUpper: boolean = code >= 65 && code <= 90;
      const isLower: boolean = code >= 97 && code <= 122;
      const isCjk: boolean = code >= 0x4e00 && code <= 0x9fa5;
      if (isDigit || isUpper || isLower || isCjk) {
        out += ch;
      }
    }
    return out.toLowerCase();
  }

  /** 两个名字是否算重名：精确相同，或别名键相同（别名为空时只比精确） */
  private isSameName(a: string, b: string): boolean {
    if (a.trim().toLowerCase() === b.trim().toLowerCase()) {
      return true;
    }
    const ka: string = this.aliasKeyOf(a);
    const kb: string = this.aliasKeyOf(b);
    return ka.length > 0 && ka === kb;
  }

  /** 按名字顺序表重排字符串数组 */
  private sortNames(names: string[], order: string[]): string[] {
    if (order.length === 0) {
      return names.slice();
    }
    const out: string[] = [];
    for (const o of order) {
      for (const n of names) {
        if (this.alignKey(n, order) === o && out.indexOf(n) < 0) {
          out.push(n);
        }
      }
    }
    for (const n of names) {
      if (this.alignKey(n, order) === n && out.indexOf(n) < 0) {
        out.push(n);
      }
    }
    return out;
  }

  /** 按 CategoryStore 里保存的顺序重排本地项目树（含每个项目的明细） */
  private applySavedOrder(): void {
    const store: CategoryStore = CategoryStore.getInstance();
    const pOrder: string[] = store.getProjectOrder();
    if (pOrder.length > 0) {
      const pNames: string[] = this.allProjects.map((p: AdminProject): string => p.name);
      const sorted: string[] = this.sortNames(pNames, pOrder);
      const arranged: AdminProject[] = [];
      for (const n of sorted) {
        for (const p of this.allProjects) {
          if (p.name === n) {
            arranged.push(p);
            break;
          }
        }
      }
      this.allProjects = arranged;
    }
    for (const p of this.allProjects) {
      const dOrder: string[] = store.getDetailOrder(p.name);
      if (dOrder.length > 0) {
        const dNames: string[] = p.details.map((d: AdminDetail): string => d.name);
        const sortedD: string[] = this.sortNames(dNames, dOrder);
        const arrangedD: AdminDetail[] = [];
        for (const n of sortedD) {
          for (const d of p.details) {
            if (d.name === n) {
              arrangedD.push(d);
              break;
            }
          }
        }
        p.details = arrangedD;
      }
    }
  }

  /** 项目上移/下移：在当前支出/收入分组内交换位置并持久化顺序 */
  private async moveProject(p: AdminProject, delta: number): Promise<void> {
    if (!this.writeGuard()) {
      return;
    }
    this.busy = true;
    try {
      const visible: AdminProject[] = this.filteredProjects();
      const idx: number = visible.findIndex((one: AdminProject): boolean => one.id === p.id);
      const target: number = idx + delta;
      if (idx < 0 || target < 0 || target >= visible.length) {
        return;
      }
      const arr: AdminProject[] = visible.slice();
      const tmp: AdminProject = arr[idx];
      arr[idx] = arr[target];
      arr[target] = tmp;
      // 全局顺序 = 当前可见的新顺序 + 另一类项目保持原相对位置
      const want: string = this.flagWord();
      const others: string[] = [];
      for (const one of this.allProjects) {
        if (one.flag !== want) {
          others.push(one.name);
        }
      }
      const visibleNames: string[] = arr.map((one: AdminProject): string => one.name);
      const globalOrder: string[] = want === '支出' ? visibleNames.concat(others) : others.concat(visibleNames);
      await CategoryStore.getInstance().setProjectOrder(globalOrder);
      this.applySavedOrder();
      this.version++;
    } finally {
      this.busy = false;
    }
  }

  /** 明细上移/下移：在项目内交换位置并持久化该项目下的明细顺序 */
  private async moveDetail(p: AdminProject, d: AdminDetail, delta: number): Promise<void> {
    if (!this.writeGuard()) {
      return;
    }
    this.busy = true;
    try {
      const idx: number = p.details.findIndex((one: AdminDetail): boolean => one.id === d.id);
      const target: number = idx + delta;
      if (idx < 0 || target < 0 || target >= p.details.length) {
        return;
      }
      const arr: AdminDetail[] = p.details.slice();
      const tmp: AdminDetail = arr[idx];
      arr[idx] = arr[target];
      arr[target] = tmp;
      const names: string[] = arr.map((one: AdminDetail): string => one.name);
      await CategoryStore.getInstance().setDetailOrder(p.name, names);
      this.applySavedOrder();
      this.version++;
    } finally {
      this.busy = false;
    }
  }

  private filteredProjects(): AdminProject[] {
    const want: string = this.flagWord();
    const out: AdminProject[] = [];
    for (const p of this.allProjects) {
      if (p.flag === want) {
        out.push(p);
      }
    }
    return out;
  }

  private detailTotal(): number {
    let n: number = 0;
    for (const p of this.filteredProjects()) {
      n += p.details.length;
    }
    return n;
  }

  /** 明细可以挂到任意项目下，所以下拉给全部项目名 */
  private allProjectNames(): string[] {
    const names: string[] = [];
    for (const p of this.allProjects) {
      names.push(p.name);
    }
    return names;
  }

  /** 明细下拉只给当前收支类型的项目（flag 数据就在 allProjects 里） */
  private projectNamesForDetail(): string[] {
    const want: string = this.flagWord();
    const names: string[] = [];
    for (const p of this.allProjects) {
      if (p.flag === want) {
        names.push(p.name);
      }
    }
    return names;
  }

  /** 找到某条明细所属的项目名（编辑明细且未改项目时用） */
  private projectOfDetail(detailId: number): string {
    for (const p of this.allProjects) {
      for (const d of p.details) {
        if (d.id === detailId) {
          return p.name;
        }
      }
    }
    return '';
  }

  private projectByName(name: string): AdminProject | null {
    for (const p of this.allProjects) {
      if (p.name === name) {
        return p;
      }
    }
    return null;
  }

  /** 展开的项目是否仍在当前收支类型下（area5 L5：改收支后不残留展开态） */
  private expandedStillValid(): boolean {
    const want: string = this.flagWord();
    for (const p of this.allProjects) {
      if (p.id === this.expandedId) {
        return p.flag === want;
      }
    }
    return false;
  }

  async loadTree(showLoading: boolean): Promise<void> {
    // v15（area5 M9）：序号守卫，手动刷新与 CRUD 后刷新并发时
    // 只有最新一轮能写树/错误态，finally 也只关自己那轮的 loading
    const seq: number = ++this.loadSeq;
    const tickAtStart: number = this.refreshTick;
    const signatureAtStart: string = this.configSignature();
    this.loadInFlight = true;
    this.loadingTick = tickAtStart;
    this.loadingSignature = signatureAtStart;
    if (showLoading) {
      this.isLoading = true;
    }
    this.errorMsg = '';
    const client: NocoClient | null = this.makeClient();
    if (client === null) {
      if (seq === this.loadSeq) {
        this.loadInFlight = false;
        if (showLoading) {
          // 首屏加载：清列表并显示错误页（错误态下次切入会自动重试）
          this.allProjects = [];
          this.isLoading = false;
          this.errorMsg = '未配置同步服务器，请先到「设置 → 数据同步」填写地址与 API Key';
        } else {
          // 后台刷新：保留旧数据，只提示，不换成错误页
          this.isLoading = false;
          if (this.activeTab === 2) {
            this.toast('未配置同步服务器，已保留旧数据');
          }
          console.error('分类后台刷新失败：未配置同步服务器');
        }
      }
      return;
    }
    try {
      const res: AdminTreeResult = await client.adminTree();
      if (seq !== this.loadSeq) {
        return;
      }
      if (!res.ok) {
        const msg: string = res.error.length > 0 ? res.error : '加载分类失败';
        if (showLoading) {
          this.errorMsg = msg;
        } else {
          // 后台刷新失败：保留旧数据，只提示；不更新 lastLoadedTick，
          // 下次切入还会重试。已切走分类 Tab 时不 toast 打扰其他页
          if (this.activeTab === 2) {
            this.toast('刷新失败，已保留旧数据');
          }
          console.error(`分类后台刷新失败：${msg}`);
        }
      } else {
        this.allProjects = res.projects;
        // 应用本地手动排序（服务端顺序作为新项的默认顺序）
        this.applySavedOrder();
        this.version++;
        if (this.expandedId > 0 && !this.expandedStillValid()) {
          this.expandedId = 0;
        }
        this.hasLoadedTree = true;
        this.lastLoadedTick = tickAtStart;
        this.lastLoadedSignature = signatureAtStart;
        this.errorMsg = '';
      }
    } catch (e) {
      if (seq !== this.loadSeq) {
        return;
      }
      const err = e as Error;
      if (showLoading) {
        this.errorMsg = `加载分类失败：${err.message}`;
      } else {
        if (this.activeTab === 2) {
          this.toast('刷新失败，已保留旧数据');
        }
        console.error(`分类后台刷新失败：${err.message}`);
      }
    } finally {
      if (seq === this.loadSeq) {
        this.isLoading = false;
        this.loadInFlight = false;
      }
    }
  }

  /** CRUD 成功后的统一收尾：刷新全局分类缓存 + 重拉树 + 通知其他 Tab */
  private async afterChange(): Promise<void> {
    try {
      // 同一份 CategoryStore.apply 链路（服务端 catsDetail -> 缓存），
      // 记账页 / 明细页下次读到的就是最新分类与颜色
      await SyncService.getInstance().refreshCategories();
    } catch (e) {
      // 缓存刷新失败不阻塞：本页的树已经是最新的
    }
    await this.loadTree(false);
    // v15（area3 H4）：通知 Index 递增数据 tick，明细/统计立刻跟随
    // 改名/改收支，不再等轮询或重启；回调抛错不影响本页收尾
    try {
      this.onDataChanged();
    } catch (e) {
      console.error('CategoryAdmin: onDataChanged 回调失败');
    }
  }

  // ---------------- 颜色 ----------------

  private flagColor(word: string): string {
    const c: string | undefined = this.categoryStore.getFlagColor(word);
    return c === undefined ? '' : c;
  }

  private bgOf(color: string, fallback: ResourceColor): ResourceColor {
    return isHexColor(color) ? color : fallback;
  }

  /** 服务端色值是动态值，文字色只能按亮度取黑或白（与 TabSwitcher 同一套规则） */
  private textOn(color: string): ResourceColor {
    if (!isHexColor(color)) {
      return $r('app.color.text_primary');
    }
    const hex: string = color.substring(1);
    const r: number = parseInt(hex.substring(0, 2), 16);
    const g: number = parseInt(hex.substring(2, 4), 16);
    const b: number = parseInt(hex.substring(4, 6), 16);
    const lum: number = 0.299 * r + 0.587 * g + 0.114 * b;
    return lum > 150 ? '#FF1A1A1A' : '#FFFFFFFF';
  }

  // ---------------- 弹窗 ----------------

  private openForm(mode: AdminFormMode, targetId: number, name: string, flag: string,
    project: string, onDelete?: () => void): void {
    // busy/旧树期间不打开表单：避免拿旧名编辑把刚改好的名字改回去
    if (!this.writeGuard()) {
      return;
    }
    this.formSubmitting = false;
    this.formController = new CustomDialogController({
      builder: AdminFormDialog({
        mode: mode,
        initialName: name,
        initialFlag: flag,
        initialProject: project,
        projectNames: this.projectNamesForDetail(),
        // v15（area3 M3）：编辑目标 id 随闭包捕获，不再读共享 editingId 字段
        onConfirm: (n: string, f: string, pj: string, done?: (ok: boolean) => void): void => {
          this.submitForm(mode, targetId, n, f, pj, done);
        },
        onDelete: onDelete,
        onSubmittingChange: (submitting: boolean): void => {
          this.formSubmitting = submitting;
        }
      }),
      autoCancel: true,
      // 提交中不许点外/返回关掉表单（等效 autoCancel=false，autoCancel 本身
      // 是构造期固定值，动态拦截走 onWillDismiss）；非提交中照常关闭
      onWillDismiss: (action: DismissDialogAction): void => {
        if (!this.formSubmitting) {
          action.dismiss();
        }
      },
      alignment: DialogAlignment.Center,
      customStyle: true,
      cornerRadius: 24
    });
    this.formController.open();
  }

  private newProject(): void {
    this.openForm(AdminFormMode.CreateProject, 0, '', this.flagWord(), '', undefined);
  }

  private editProject(p: AdminProject): void {
    this.openForm(AdminFormMode.EditProject, p.id, p.name, p.flag, '', (): void => {
      this.askDeleteProject(p);
    });
  }

  /** 从项目里加明细：项目已预选 */
  private newDetailOf(projectName: string): void {
    this.openForm(AdminFormMode.CreateDetail, 0, '', this.flagWord(), projectName, undefined);
  }

  private editDetail(d: AdminDetail, p: AdminProject): void {
    this.openForm(AdminFormMode.EditDetail, d.id, d.name, p.flag, p.name, (): void => {
      this.askDeleteDetail(d, p);
    });
  }

  private openConfirm(title: string, message: string, okText: string, onOk: () => void,
    onDismiss?: () => void): void {
    this.confirmController = new CustomDialogController({
      builder: AdminConfirmDialog({
        title: title,
        message: message,
        okText: okText,
        onConfirm: onOk,
        onDismiss: onDismiss
      }),
      autoCancel: true,
      // 点外/返回关闭同样通知（删除确认据此清防重入标志）
      cancel: (): void => {
        onDismiss?.();
      },
      alignment: DialogAlignment.Center,
      customStyle: true,
      cornerRadius: 24
    });
    this.confirmController.open();
  }

  // ---------------- 写操作 ----------------

  private async submitForm(mode: AdminFormMode, targetId: number, name: string, flag: string,
    project: string, done?: (ok: boolean) => void): Promise<void> {
    if (!this.writeGuard()) {
      // 不静默失败：writeGuard 已 toast，表单恢复可编辑
      done?.(false);
      return;
    }
    // 本地重名校验（发请求前；编辑时排除自己）：
    // 按别名键比对 —— 「🛒购物日用」与「购物日用」算重名，
    // 否则筛选/排序对齐永远命中第一个，记录按名存更是两堆。
    // 与服务端返回的明细重名错误用同一个确认弹窗展示，避免 toast 一闪而过。
    if (mode === AdminFormMode.CreateProject || mode === AdminFormMode.EditProject) {
      for (const p of this.allProjects) {
        if (p.id !== targetId && this.isSameName(p.name, name)) {
          this.openConfirm('保存失败', `已存在同名项目「${p.name}」`, '知道了', (): void => {
          });
          done?.(false);
          return;
        }
      }
    } else {
      // 明细重名范围是「项目 + 明细」；未改项目时按编辑中的明细原属项目算
      const targetName: string = project.length > 0 ? project : this.projectOfDetail(targetId);
      const target: AdminProject | null = targetName.length > 0 ? this.projectByName(targetName) : null;
      if (target !== null) {
        // 明细所属项目的收支 flag 必须与所选收支一致（下拉已按当前类型过滤，这里是兜底校验）
        if (target.flag !== flag) {
          this.toast('明细所属项目与收支类型不一致');
          done?.(false);
          return;
        }
        for (const d of target.details) {
          if (d.id !== targetId && this.isSameName(d.name, name)) {
            this.openConfirm('保存失败', `项目「${target.name}」下已有明细「${d.name}」`, '知道了', (): void => {
            });
            done?.(false);
            return;
          }
        }
      }
    }
    const client: NocoClient | null = this.makeClient();
    if (client === null) {
      this.toast('未配置同步服务器，请先到「设置 → 数据同步」填写');
      done?.(false);
      return;
    }
    // 编辑前先记下旧值：服务端改名成功后，本地历史记录要跟随改名（见 followRename）
    let oldProjectName: string = '';
    let oldProjectFlag: string = '';
    let oldDetailName: string = '';
    let oldDetailProject: string = '';
    if (mode === AdminFormMode.EditProject) {
      for (const p of this.allProjects) {
        if (p.id === targetId) {
          oldProjectName = p.name;
          oldProjectFlag = p.flag;
          break;
        }
      }
    } else if (mode === AdminFormMode.EditDetail) {
      for (const p of this.allProjects) {
        for (const d of p.details) {
          if (d.id === targetId) {
            oldDetailName = d.name;
            oldDetailProject = p.name;
            break;
          }
        }
        if (oldDetailName.length > 0) {
          break;
        }
      }
    }
    this.busy = true;
    // v22：分类写操作统一顶部浮动条报进展，不再只靠 toast
    SyncService.getInstance().reportProgress(1, 15,
      '正在提交到服务器…', '正在同步分类');
    // 保证 done 只通知一次：成功后立即关弹窗，后台刷新失败也不能再回头改表单态
    let notified: boolean = false;
    try {
      let res: AdminOpResult = new AdminOpResult();
      if (mode === AdminFormMode.CreateProject) {
        res = await client.adminCreateProject(name, flag);
      } else if (mode === AdminFormMode.EditProject) {
        res = await client.adminUpdateProject(targetId, name, flag);
      } else if (mode === AdminFormMode.CreateDetail) {
        if (project.length === 0) {
          SyncService.getInstance().reportProgress(0, 0, '', '');
          this.toast('请先选择项目');
          done?.(false);
          notified = true;
          return;
        }
        res = await client.adminCreateDetail(project, name);
      } else if (project.length > 0) {
        res = await client.adminUpdateDetail(targetId, name, project);
      } else {
        res = await client.adminUpdateDetail(targetId, name);
      }
      if (!res.ok) {
        const msg: string = res.error.length > 0 ? res.error : '保存失败';
        if (mode === AdminFormMode.CreateDetail || mode === AdminFormMode.EditDetail) {
          /**
           * 明细的查重范围是「项目 + 明细」，服务端会回
           * 「项目「X」下已有明细「Y」」这类文案 —— 原样展示，不在本地改写。
           * 用弹窗而不是 2 秒 toast：这类文案带两个名字比较长，toast 容易漏看。
           */
          SyncService.getInstance().reportProgress(0, 0, '', '');
          this.openConfirm('保存失败', msg, '知道了', (): void => {
          });
        } else {
          SyncService.getInstance().reportProgress(6, 15, msg, '分类同步失败');
        }
        done?.(false);
        notified = true;
        return;
      }
      // 服务端已确认成功：本地历史记录跟随改名/换项目/改收支，并标脏待推送，
      // 否则新旧分类并存、按新名筛选筛不到，编辑旧记录还会把旧名推回服务端复活
      let followed: number = 0;
      let followFailed: boolean = false;
      try {
        followed = await this.followRename(mode, name, flag, project,
          oldProjectName, oldProjectFlag, oldDetailName, oldDetailProject);
      } catch (e) {
        followFailed = true;
        console.error(`分类改名本地跟随失败: ${JSON.stringify(e)}`);
      }
      // 先提示、立即关弹窗，不让本地刷新阻塞用户
      let tip: string = (mode === AdminFormMode.EditProject || mode === AdminFormMode.EditDetail) ?
        '已保存' : '已添加';
      if (followed > 0) {
        tip = `${tip}，${followed} 条历史记录已跟随更新`;
      }
      if (followFailed) {
        tip = `${tip}（本地记录跟随更新失败，请同步后核对）`;
      }
      SyncService.getInstance().reportProgress(4, 80,
        '正在刷新分类与本地记录…', '正在同步分类');
      notified = true;
      done?.(true);
      // 项目改了收支类型：展开态清掉，切回原类型不残留（area5 L5）
      if (mode === AdminFormMode.EditProject && flag !== oldProjectFlag &&
        this.expandedId === targetId) {
        this.expandedId = 0;
      }
      // 后台刷新分类缓存与树，网络慢/失败都不影响弹窗已关闭
      await this.afterChange();
      if (followed > 0 && this.config.isReady() && this.config.isAutoSync()) {
        // 改名跟随的本地记录已标脏：立即走统一同步浮动条推送到服务端
        await SyncService.getInstance().quickSync();
      } else {
        SyncService.getInstance().reportProgress(5, 100, tip, '分类已同步');
      }
    } catch (e) {
      const err = e as Error;
      SyncService.getInstance().reportProgress(6, 15,
        `请求失败：${err.message}`, '分类同步失败');
      if (!notified) {
        done?.(false);
      }
    } finally {
      this.busy = false;
    }
  }

  /**
   * 服务端改名/换项目/改收支成功后，本地跟随：
   * 1) 历史记录的 category/detail/type 跟随更新并标 dirty，下次同步把新名推上去；
   * 2) CategoryStore 里的顺序表/缓存旧名迁移（改名不掉排序位置）。
   * 返回跟随更新的记录条数。新建模式无事可做，返回 0。
   */
  private async followRename(mode: AdminFormMode, name: string, flag: string, project: string,
    oldProjectName: string, oldProjectFlag: string,
    oldDetailName: string, oldDetailProject: string): Promise<number> {
    const db: RecordDatabase = RecordDatabase.getInstance();
    let rows: number = 0;
    if (mode === AdminFormMode.EditProject && oldProjectName.length > 0) {
      if (name !== oldProjectName) {
        rows += await db.renameCategoryInRecords(oldProjectName, name);
        await this.categoryStore.renameProjectCache(oldProjectName, name);
      }
      if (flag !== oldProjectFlag && (flag === '收入' || flag === '支出')) {
        // 项目改收支：该项目下记录的 type 跟随（明细名保留，不删用户数据）
        rows += await db.changeCategoryTypeInRecords(name, flag === '收入' ? 'income' : 'expense');
      }
    } else if (mode === AdminFormMode.EditDetail && oldDetailName.length > 0 &&
      oldDetailProject.length > 0) {
      const newProject: string = project.length > 0 ? project : oldDetailProject;
      if (name !== oldDetailName || newProject !== oldDetailProject) {
        rows += await db.renameDetailInRecords(oldDetailProject, oldDetailName, newProject, name);
        await this.categoryStore.renameDetailCache(oldDetailProject, oldDetailName, newProject, name);
      }
    }
    return rows;
  }

  /** 删除确认统一入口：确认/取消/点外关闭都清防重入标志 */
  private openDeleteConfirm(title: string, message: string, okText: string,
    onOk: () => void): void {
    this.deleteConfirmOpen = true;
    this.openConfirm(title, message, okText, (): void => {
      this.deleteConfirmOpen = false;
      onOk();
    }, (): void => {
      this.deleteConfirmOpen = false;
    });
  }

  private async askDeleteProject(p: AdminProject): Promise<void> {
    if (this.deleteConfirmOpen || !this.writeGuard()) {
      return;
    }
    // 数记录的 await 期间就占住标志，连点不并发开两个确认框
    this.deleteConfirmOpen = true;
    const n: number = p.details.length;
    // 删除前先数本地有多少条记录在用这个项目名，确认时说清楚影响范围。
    // 产品选择（最不破坏数据）：记录不删除、不改写，保留原项目名，
    // 仍能在明细里查看、按原名筛选、计入统计；只是记账页下拉里不再有这个项目。
    let recordCount: number = 0;
    try {
      recordCount = await RecordDatabase.getInstance().countRecordsByCategory(p.name);
    } catch (e) {
      recordCount = 0;
    }
    // await 期间切走了分类 Tab：不再把确认框弹到其他页上
    if (this.activeTab !== 2) {
      this.deleteConfirmOpen = false;
      return;
    }
    const recordNote: string = recordCount > 0 ?
      `有 ${recordCount} 条历史记录使用该项目名，记录不会被删除，会保留原项目名，仍可查看和筛选。` : '';
    if (n > 0) {
      this.openDeleteConfirm('删除项目',
        `该项目下有 ${n} 个明细，将一并删除。${recordNote}`,
        '确认删除', (): void => {
          this.doDeleteProject(p.id, true);
        });
    } else if (recordCount > 0) {
      this.openDeleteConfirm('删除项目',
        `确认删除项目「${p.name}」？${recordNote}`,
        '确认删除', (): void => {
          this.doDeleteProject(p.id, false);
        });
    } else {
      this.openDeleteConfirm('删除项目', `确认删除项目「${p.name}」？`, '确认删除', (): void => {
        this.doDeleteProject(p.id, false);
      });
    }
  }

  private async doDeleteProject(id: number, force: boolean): Promise<void> {
    if (!this.writeGuard()) {
      // 确认框已关但删除没执行时必须让用户知道（area3 M3）
      return;
    }
    const client: NocoClient | null = this.makeClient();
    if (client === null) {
      this.toast('未配置同步服务器，请先到「设置 → 数据同步」填写');
      return;
    }
    this.busy = true;
    SyncService.getInstance().reportProgress(1, 15,
      '正在提交到服务器…', '正在同步分类');
    try {
      const res: AdminOpResult = await client.adminDeleteProject(id, force);
      if (!res.ok) {
        if (res.needCascade && !force) {
          SyncService.getInstance().reportProgress(0, 0, '', '');
          // 本地树过期（别处刚加了明细）时以服务端数字为准，再确认一次
          this.openDeleteConfirm('删除项目',
            `该项目下有 ${res.detailCount} 个明细，将一并删除`, '仍然删除', (): void => {
              this.doDeleteProject(id, true);
            });
        } else {
          SyncService.getInstance().reportProgress(6, 15,
            res.error.length > 0 ? res.error : '删除失败', '分类同步失败');
        }
        return;
      }
      if (this.expandedId === id) {
        this.expandedId = 0;
      }
      SyncService.getInstance().reportProgress(4, 80,
        '正在刷新分类与本地记录…', '正在同步分类');
      await this.afterChange();
      SyncService.getInstance().reportProgress(5, 100,
        res.recordsAffected > 0 ?
          `已删除，${res.recordsAffected} 条历史记录受影响` : '已删除',
        '分类已同步');
    } catch (e) {
      const err = e as Error;
      SyncService.getInstance().reportProgress(6, 15,
        `请求失败：${err.message}`, '分类同步失败');
    } finally {
      this.busy = false;
    }
  }

  private async askDeleteDetail(d: AdminDetail, p: AdminProject): Promise<void> {
    if (this.deleteConfirmOpen || !this.writeGuard()) {
      return;
    }
    this.deleteConfirmOpen = true;
    // 同项目删除：记录保留原明细名，不删除、不改写；先数清本地影响条数再确认
    let recordCount: number = 0;
    try {
      recordCount = await RecordDatabase.getInstance()
        .countRecordsByCategoryDetail(p.name, d.name);
    } catch (e) {
      recordCount = 0;
    }
    if (this.activeTab !== 2) {
      this.deleteConfirmOpen = false;
      return;
    }
    const message: string = recordCount > 0 ?
      `确认删除明细「${d.name}」？有 ${recordCount} 条历史记录使用了该明细，记录不会被删除，会保留原明细名。` :
      `确认删除明细「${d.name}」？`;
    this.openDeleteConfirm('删除明细', message, '确认删除', (): void => {
      this.doDeleteDetail(d.id, false);
    });
  }

  private async doDeleteDetail(id: number, force: boolean): Promise<void> {
    if (!this.writeGuard()) {
      return;
    }
    const client: NocoClient | null = this.makeClient();
    if (client === null) {
      this.toast('未配置同步服务器，请先到「设置 → 数据同步」填写');
      return;
    }
    this.busy = true;
    SyncService.getInstance().reportProgress(1, 15,
      '正在提交到服务器…', '正在同步分类');
    try {
      const res: AdminOpResult = await client.adminDeleteDetail(id, force);
      if (!res.ok) {
        if (res.inUse > 0 && !force) {
          SyncService.getInstance().reportProgress(0, 0, '', '');
          this.openDeleteConfirm('删除明细',
            `有 ${res.inUse} 条记账记录使用了该明细，确认后仍要删除？`, '仍然删除', (): void => {
              this.doDeleteDetail(id, true);
            });
        } else {
          SyncService.getInstance().reportProgress(6, 15,
            res.error.length > 0 ? res.error : '删除失败', '分类同步失败');
        }
        return;
      }
      SyncService.getInstance().reportProgress(4, 80,
        '正在刷新分类与本地记录…', '正在同步分类');
      await this.afterChange();
      SyncService.getInstance().reportProgress(5, 100,
        res.recordsAffected > 0 ?
          `已删除，${res.recordsAffected} 条记录受影响` : '已删除',
        '分类已同步');
    } catch (e) {
      const err = e as Error;
      SyncService.getInstance().reportProgress(6, 15,
        `请求失败：${err.message}`, '分类同步失败');
    } finally {
      this.busy = false;
    }
  }

  // ---------------- 视图 ----------------

  /** 标签线性图标（菱形外框 + 中心圆孔） */
  @Builder
  tagIconView() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(10)
        .height(10)
        .border({ width: 1.5, color: $r('app.color.text_primary') })
        .borderRadius(2)
        .rotate({ angle: 45 });
      Row()
        .width(3)
        .height(3)
        .borderRadius(1.5)
        .backgroundColor($r('app.color.text_primary'));
    }
    .width(16)
    .height(16)
  }

  /** 刷新线性图标（开口圆弧 + 箭头）；用 scale 整体放大，避免 Path 坐标超出绘制区 */
  @Builder
  refreshIconView() {
    Stack({ alignContent: Alignment.Center }) {
      Path()
        .commands('M 13 5 A 6 6 0 1 0 14 10')
        .stroke($r('app.color.text_primary'))
        .strokeWidth(1.5)
        .fill(Color.Transparent);
      Path()
        .commands('M 10 2 L 14 3 L 14 7')
        .stroke($r('app.color.text_primary'))
        .strokeWidth(1.5)
        .fill(Color.Transparent);
    }
    .width(16)
    .height(16)
    .scale({ x: 2.1, y: 2.1 })
  }

  /** 编辑线性图标（铅笔：斜杆 + 笔尖） */
  @Builder
  editIconView() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(9)
        .height(1.6)
        .backgroundColor($r('app.color.text_primary'))
        .borderRadius(1)
        .rotate({ angle: -45 })
        .offset({ y: -2 });
      Path()
        .commands('M 4 12 L 4 14 L 6 14 L 13 7 L 11 5 Z')
        .stroke($r('app.color.text_primary'))
        .strokeWidth(1.3)
        .fill(Color.Transparent);
    }
    .width(16)
    .height(16)
  }

  /** 删除线性图标（垃圾箱：盖子 + 箱体 + 两条竖纹） */
  @Builder
  deleteIconView() {
    Column() {
      Row()
        .width(4)
        .height(1.4)
        .backgroundColor($r('app.color.text_primary'))
        .borderRadius(1);
      Row()
        .width(11)
        .height(1.4)
        .backgroundColor($r('app.color.text_primary'))
        .borderRadius(1)
        .margin({ top: 3 });
      Row() {
        Row().width(1.3).height(7).backgroundColor($r('app.color.text_primary')).borderRadius(1);
        Row().width(1.3).height(7).backgroundColor($r('app.color.text_primary')).borderRadius(1);
        Row().width(1.3).height(7).backgroundColor($r('app.color.text_primary')).borderRadius(1);
      }
      .width(9)
      .height(7)
      .justifyContent(FlexAlign.SpaceBetween)
      .margin({ top: 2 });
    }
    .width(16)
    .height(16)
    .alignItems(HorizontalAlign.Center)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  buildHeader() {
    Row() {
      Row() {
        this.tagIconView();
        Text('分类维护')
          .fontSize(fs(18, this.fontScale))
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .margin({ left: 8 });
      }

      Blank();

      Row() {
        Text('＋ 项目')
          .fontSize(fs(13, this.fontScale))
          .fontColor(accentOf(this.themeAccent));
      }
      .padding({ left: 14, right: 14, top: 10, bottom: 10 })
      .borderRadius(18)
      .backgroundColor(accentSoftOf(this.themeAccent))
      .margin({ right: 8 })
      .onClick(() => {
        this.newProject();
      });

      Button() {
        this.refreshIconView();
      }
      .type(ButtonType.Circle)
      .backgroundColor(Color.Transparent) // v16: 图标按钮去圆底
      .width(40)
      .height(fh(40, this.fontScale))
      .attributeModifier(new GlassIcon())
      .onClick(() => {
        this.loadTree(true);
      });
    }
    .width('100%')
    .height(fh(66, this.fontScale))
    .padding({ left: 16, right: 12 })
    .alignItems(VerticalAlign.Center);
  }

  @Builder
  buildLoading() {
    Column() {
      LoadingProgress()
        .width(36)
        .height(fh(36, this.fontScale))
        .color(accentOf(this.themeAccent));
      Text('加载中…')
        .fontSize(fs(13, this.fontScale))
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 10 });
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center);
  }

  @Builder
  buildError() {
    Column() {
      Text('⚠️').fontSize(fs(38, this.fontScale));
      Text(this.errorMsg)
        .fontSize(fs(14, this.fontScale))
        .fontColor($r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)
        .margin({ top: 12, left: 32, right: 32 });
      Button('重试')
        .fontSize(fs(15, this.fontScale))
        .fontColor(accentOf(this.themeAccent))
        .backgroundColor($r('app.color.surface_secondary'))
        .height(fh(48, this.fontScale))
        .padding({ left: 20, right: 20 })
        .margin({ top: 16 })
        .attributeModifier(new GlassGhost())
        .onClick(() => {
          this.loadTree(true);
        });
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center);
  }

  @Builder
  buildEmpty() {
    Column() {
      Text('🗂').fontSize(fs(40, this.fontScale));
      Text(this.currentType === 'income' ? '还没有收入项目' : '还没有支出项目')
        .fontSize(fs(14, this.fontScale))
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 10 });
      Text('点右上角「＋ 项目」添加')
        .fontSize(fs(12, this.fontScale))
        .fontColor($r('app.color.text_light'))
        .margin({ top: 6 });
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center);
  }

  /** 排序按钮样式：浅色圆角底 + 简洁 chevron（34vp 大尺寸） */
  @Builder
  sortChevron(up: boolean, enabled: boolean) {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(34)
        .height(fh(34, this.fontScale))
        .borderRadius(9)
        .backgroundColor(enabled ? $r('app.color.page_background') : Color.Transparent);
      Path()
        .commands(up ? 'M 10 21 L 17 12 L 24 21' : 'M 10 13 L 17 22 L 24 13')
        .stroke(enabled ? accentOf(this.themeAccent) : $r('app.color.text_light'))
        .strokeWidth(2.4)
        .strokeLineCap(LineCapStyle.Round)
        .strokeLineJoin(LineJoinStyle.Round)
        .fill(Color.Transparent);
    }
    .width(34)
    .height(fh(34, this.fontScale))
    .opacity(enabled ? 1 : 0.45)
  }

  /** 明细列表（一行一个，支持上移/下移排序） */
  @Builder
  buildDetailChips(p: AdminProject) {
    Column() {
      if (p.details.length === 0) {
        Text('暂无明细')
          .fontSize(fs(12, this.fontScale))
          .fontColor($r('app.color.text_light'))
          .padding({ top: 8, bottom: 8 });
      }
      ForEach(p.details, (d: AdminDetail, index: number) => {
        Row() {
          // 明细名（带颜色 chip），点击编辑
          Text(d.name)
            .fontSize(fs(13, this.fontScale))
            .fontColor(this.textOn(d.color.length > 0 ? d.color : p.color))
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(8)
            .backgroundColor(this.bgOf(d.color.length > 0 ? d.color : p.color,
              $r('app.color.page_background')))
            .onClick(() => {
              this.editDetail(d, p);
            });

          Blank();

          // 上移 / 下移（第一行禁上移、末行禁下移，禁用态保留位置）
          Stack() { this.sortChevron(true, index > 0); }
            .width(40).height(fh(40, this.fontScale))
            .margin({ right: 2 })
            .onClick(() => { if (index > 0) { this.moveDetail(p, d, -1); } });
          Stack() { this.sortChevron(false, index < p.details.length - 1); }
            .width(40).height(fh(40, this.fontScale))
            .margin({ right: 2 })
            .onClick(() => { if (index < p.details.length - 1) { this.moveDetail(p, d, 1); } });

          Stack() { this.editIconView(); }
            .width(40).height(fh(40, this.fontScale))
            .onClick(() => { this.editDetail(d, p); });
          Stack() { this.deleteIconView(); }
            .width(40).height(fh(40, this.fontScale))
            .onClick(() => { this.askDeleteDetail(d, p); });
        }
        .width('100%')
        .height(fh(DETAIL_CARD_HEIGHT, this.fontScale))
        .alignItems(VerticalAlign.Center)
        .padding({ left: 12, right: 4 })
        .backgroundColor($r('app.color.surface_secondary'))
        .borderRadius(DETAIL_CARD_RADIUS)
        .border({ width: 1, color: $r('app.color.border_soft') })
        .margin({ bottom: index === p.details.length - 1 ? 0 : CATEGORY_CARD_GAP });
      }, (d: AdminDetail) => `${p.id}_${d.id}_${this.version}_${d.name}_${d.color}`);

      // 添加明细
      Text('＋ 添加明细')
        .fontSize(fs(12, this.fontScale))
        .fontColor(accentOf(this.themeAccent))
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .borderRadius(18)
        .backgroundColor(accentSoftOf(this.themeAccent))
        .margin({ top: 6 })
        .onClick(() => {
          this.newDetailOf(p.name);
        });
    }
    .width('100%')
    .padding({ top: 4 });
  }

  @Builder
  buildProjectCard(p: AdminProject) {
    Column() {
      Row() {
        Row() {
          Text(p.name)
            .fontSize(fs(15, this.fontScale))
            .fontWeight(FontWeight.Medium)
            .fontColor(this.textOn(p.color))
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .borderRadius(8)
            .backgroundColor(this.bgOf(p.color, $r('app.color.page_background')));
          Text(`${p.details.length} 个明细`)
            .fontSize(fs(12, this.fontScale))
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 8 });
          Blank();
        }
        .layoutWeight(1)
        .height(fh(40, this.fontScale))
        .alignItems(VerticalAlign.Center)
        .onClick(() => {
          this.expandedId = this.expandedId === p.id ? 0 : p.id;
        });

        // 项目上移 / 下移排序（禁用态保留位置）
        Stack() { this.sortChevron(true, this.filteredProjects().findIndex((one: AdminProject): boolean => one.id === p.id) > 0); }
          .width(40).height(fh(40, this.fontScale))
          .margin({ right: 2 })
          .onClick(() => {
            if (this.filteredProjects().findIndex((one: AdminProject): boolean => one.id === p.id) > 0) {
              this.moveProject(p, -1);
            }
          });
        Stack() { this.sortChevron(false, this.filteredProjects().findIndex((one: AdminProject): boolean => one.id === p.id) < this.filteredProjects().length - 1); }
          .width(40).height(fh(40, this.fontScale))
          .margin({ right: 2 })
          .onClick(() => {
            if (this.filteredProjects().findIndex((one: AdminProject): boolean => one.id === p.id) < this.filteredProjects().length - 1) {
              this.moveProject(p, 1);
            }
          });

        Stack() { this.editIconView(); }
          .width(40).height(fh(40, this.fontScale))
          .onClick(() => {
            this.editProject(p);
          });
        Stack() { this.deleteIconView(); }
          .width(40).height(fh(40, this.fontScale))
          .onClick(() => {
            this.askDeleteProject(p);
          });
      }
      .width('100%')
      .height(fh(PROJECT_CARD_HEIGHT, this.fontScale))
      .alignItems(VerticalAlign.Center);

      if (this.expandedId === p.id) {
        Divider()
          .color($r('app.color.divider'))
          .margin({ top: 2, bottom: 8 });
        this.buildDetailChips(p);
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 0, bottom: this.expandedId === p.id ? 12 : 0 })
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(RADIUS_CARD)
    .border({ width: 1, color: $r('app.color.border_soft') })
    .shadow({ radius: SHADOW_CARD_RADIUS, color: $r('app.color.shadow_color'), offsetY: SHADOW_CARD_OFFSET_Y })
    .margin({ left: CATEGORY_CARD_MARGIN_H, right: CATEGORY_CARD_MARGIN_H, top: CATEGORY_CARD_GAP / 2, bottom: CATEGORY_CARD_GAP / 2 });
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        this.buildHeader();

        TabSwitcher({
          currentType: this.currentType,
          onChange: (t: 'expense' | 'income'): void => {
            if (this.currentType !== t) {
              this.currentType = t;
              this.expandedId = 0;
              // 切换收支回顶，不停留在上一类型的滚动偏移（area4 L3）
              this.listScroller.scrollEdge(Edge.Top);
            }
          },
          incomeColor: this.flagColor('收入'),
          expenseColor: this.flagColor('支出')
        });

        Row() {
          Text(`${this.filteredProjects().length} 个项目 · ${this.detailTotal()} 个明细`)
            .fontSize(fs(12, this.fontScale))
            .fontColor($r('app.color.text_secondary'));
          Blank();
          Text('点项目展开 · 在项目里加明细')
            .fontSize(fs(11, this.fontScale))
            .fontColor($r('app.color.text_light'));
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 2 });

        if (this.isLoading) {
          this.buildLoading();
        } else if (this.errorMsg.length > 0) {
          this.buildError();
        } else if (this.filteredProjects().length === 0) {
          this.buildEmpty();
        } else {
          Scroll(this.listScroller) {
            Column() {
              ForEach(this.filteredProjects(), (p: AdminProject) => {
                this.buildProjectCard(p);
              }, (p: AdminProject) =>
                  `${p.id}_${this.version}_${this.expandedId === p.id ? 'open' : 'close'}_${p.flag}_${p.name}_${p.details.length}_${p.color}`);
            }
            .width('100%')
            // 底部留白，避免悬浮导航条（约 62vp）遮盖最后一个项目
            .padding({ bottom: 88 });
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Off);
        }
      }
      .width('100%')
      .height('100%');
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_background'));
  }
}
