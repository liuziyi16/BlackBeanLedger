import { SyncService, SyncProgress } from '../common/SyncService';
import { SyncProgressCard } from './SyncProgressCard';
import { accent2Of, accent2SoftOf, accentDeepOf, accentOf, accentSoftOf, fh, fs } from '../styles/AppTheme';

/**
 * v22 同步浮动条宿主（路由页用）：同步设置 / 记录详情 / 独立记账页
 * 不在 Index 的 Stack 之内，旧版这些页触发的同步只能靠 toast 或回
 * 首页补显。宿主自带进度监听、百分比平滑、自动收起与失败重试，
 * 与 Index 内同一张 SyncProgressCard 同族同语义；挂载时读服务快照
 * 补显进行中/刚结束的进度，卸载注销监听并清定时器不残留。
 * 30 秒轮询静默同步不发进度事件，这里天然不打扰。
 */
@Component
export struct SyncProgressHost {
  @StorageLink('themeAccent') themeAccent: string = 'aurora';
  @StorageLink('fontScale') fontScale: number = 1;
  @State stage: number = 0;
  @State displayPercent: number = 0;
  @State detail: string = '';
  @State title: string = '';
  @State pushed: number = 0;
  @State pulled: number = 0;
  private percent: number = 0;
  private bannerTimer: number = -1;
  private percentTimer: number = -1;
  private listener: (p: SyncProgress) => void = (p: SyncProgress): void => {
    this.apply(p);
  };

  aboutToAppear(): void {
    SyncService.getInstance().removeProgressListener(this.listener);
    SyncService.getInstance().addProgressListener(this.listener);
    const last: SyncProgress | null = SyncService.getInstance().getLastProgress();
    if (last !== null && last.stage >= 1 && last.stage <= 4) {
      this.apply(last);
    } else if (last !== null && last.stage >= 5 &&
      Date.now() - last.updatedAt < 8000) {
      this.apply(last);
    }
  }

  aboutToDisappear(): void {
    SyncService.getInstance().removeProgressListener(this.listener);
    if (this.bannerTimer >= 0) {
      clearTimeout(this.bannerTimer);
      this.bannerTimer = -1;
    }
    if (this.percentTimer >= 0) {
      clearInterval(this.percentTimer);
      this.percentTimer = -1;
    }
  }

  private apply(p: SyncProgress): void {
    if (this.bannerTimer >= 0) {
      clearTimeout(this.bannerTimer);
      this.bannerTimer = -1;
    }
    if (p.stage === 1 && (this.stage === 0 || this.stage >= 5)) {
      this.displayPercent = 0;
    }
    this.stage = p.stage;
    this.percent = (p.stage === 1 || p.stage === 6) ?
      p.percent : Math.max(this.percent, p.percent);
    this.detail = p.detail;
    this.title = p.title;
    this.pushed = p.pushed;
    this.pulled = p.pulled;
    this.animatePercent();
    if (p.stage >= 5) {
      this.bannerTimer = setTimeout(() => {
        this.bannerTimer = -1;
        this.stage = 0;
        this.detail = '';
        this.title = '';
        this.pushed = 0;
        this.pulled = 0;
        this.percent = 0;
        this.displayPercent = 0;
      }, this.stage === 5 ? 3200 : 6500);
    }
  }

  private animatePercent(): void {
    if (this.percentTimer >= 0) {
      clearInterval(this.percentTimer);
      this.percentTimer = -1;
    }
    const target: number = this.percent;
    const start: number = this.displayPercent;
    if (start === target) {
      return;
    }
    const totalSteps: number = 30;
    let step: number = 0;
    this.percentTimer = setInterval(() => {
      step++;
      const progress: number = Math.min(step / totalSteps, 1);
      const eased: number = 1 - Math.pow(1 - progress, 3);
      this.displayPercent = start + (target - start) * eased;
      if (step >= totalSteps) {
        clearInterval(this.percentTimer);
        this.percentTimer = -1;
        this.displayPercent = target;
      }
    }, 16);
  }

  private retry(): void {
    if (SyncService.getInstance().isRunning()) {
      return;
    }
    SyncService.getInstance().quickSync().catch(() => {
      // 失败已由进度事件呈现为失败卡
    });
  }

  build() {
    if (this.stage > 0) {
      Column() {
        SyncProgressCard({
          stage: this.stage,
          percent: this.displayPercent,
          detail: this.detail,
          title: this.title,
          pushed: this.pushed,
          pulled: this.pulled,
          onRetry: (): void => {
            this.retry();
          }
        })
      }
      .width('100%')
      .padding({ left: 30, right: 30 })
      .position({ x: 0, y: 10 })
    }
  }
}
