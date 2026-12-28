import { AbilityConstant, common, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { RecordDatabase } from '../database/RecordDatabase';
import { ThemePreferences } from '../utils/ThemePreferences';
import { BudgetPreferences } from '../utils/BudgetPreferences';
import { SyncConfig } from '../common/SyncConfig';
import { ServerSelector } from '../common/ServerSelector';
import { CategoryStore } from '../common/CategoryStore';
import { SyncService, SyncResult } from '../common/SyncService';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // 初始化偏好设置：主题和预算共用同一存储文件，需分别 init
    ThemePreferences.getInstance().init(this.context).then(() => {
      ThemePreferences.getInstance().publishAppearance();
      const mode: string = ThemePreferences.getInstance().getColorModeSync();
      try {
        const appCtx: common.ApplicationContext = this.context.getApplicationContext();
        switch (mode) {
          case 'light':
            appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT);
            break;
          case 'dark':
            appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
            break;
          default:
            appCtx.setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
            break;
        }
      } catch (err) {
        hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
      }
    }).catch((err: Error) => {
      hilog.error(DOMAIN, 'testTag', 'ThemePreferences init failed: %{public}s', err.message);
    });

    // 初始化预算偏好（与主题共用 app_settings 文件，不同 key）
    BudgetPreferences.getInstance().init(this.context).catch((err: Error) => {
      hilog.error(DOMAIN, 'testTag', 'BudgetPreferences init failed: %{public}s', err.message);
    });

    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
  }

  onDestroy(): void {
    // v15（area3 M12）：销毁时停掉定时探活，别让 interval 活过 Ability
    ServerSelector.getInstance().stop();
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    // 先初始化数据库，完成后再加载页面（onCreate不支持async，必须在此等待）
    RecordDatabase.getInstance().initDatabase(this.context).then(() => {
      hilog.info(DOMAIN, 'testTag', '数据库初始化成功');
      this.loadIndex(windowStage);
      // 页面先渲染，同步配置和自动同步放到后台，不阻塞启动
      this.startAutoSync();
    }).catch((err: Error) => {
      hilog.error(DOMAIN, 'testTag', '数据库初始化失败: %{public}s', err.message);
      // 即使DB失败也尝试加载页面（Index内部有错误处理）
      this.loadIndex(windowStage);
    });
  }

  /** 加载首页（数据库成功/失败两路共用，保持行为一致） */
  private loadIndex(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });
  }

  /** 后台初始化同步配置，满足条件时静默同步一次 */
  private startAutoSync(): void {
    const cfg: SyncConfig = SyncConfig.getInstance();
    CategoryStore.getInstance().init(this.context).catch((err: Error) => {
      hilog.error(DOMAIN, 'testTag', 'CategoryStore 初始化失败: %{public}s', err.message);
    });
    cfg.init(this.context).then(() => {
      // 有配置服务器就启动定时探活（局域网优先选路 & 故障切换用）
      if (cfg.isReady()) {
        ServerSelector.getInstance().start();
      }
      if (!cfg.isAutoSync() || !cfg.isReady()) {
        hilog.info(DOMAIN, 'testTag', '自动同步未开启或未配置，跳过');
        return;
      }
      SyncService.getInstance().quickSync().then((r: SyncResult) => {
        hilog.info(DOMAIN, 'testTag', '自动同步完成: %{public}s', r.message);
      }).catch((err: Error) => {
        hilog.error(DOMAIN, 'testTag', '自动同步异常: %{public}s', err.message);
      });
    }).catch((err: Error) => {
      hilog.error(DOMAIN, 'testTag', 'SyncConfig 初始化失败: %{public}s', err.message);
    });
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
    // v15（area3 M12）：回前台恢复定时探活（start 幂等；
    // 冷启动时配置可能还没初始化完，那时由 startAutoSync 负责启动）
    if (SyncConfig.getInstance().isReady()) {
      ServerSelector.getInstance().start();
    }
  }

  onBackground(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
    // v15（area3 M12）：切后台停探活，省电也避免后台定时器行为不确定
    ServerSelector.getInstance().stop();
  }
}
