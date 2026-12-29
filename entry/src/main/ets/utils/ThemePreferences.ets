import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import {
  DEFAULT_FONT_SCALE, DEFAULT_THEME_ID, STORAGE_FONT_SCALE, STORAGE_THEME_ACCENT,
  normalizeFontScale, paletteOf
} from '../styles/AppTheme';

const STORE_NAME: string = 'app_settings';
const KEY_COLOR_MODE: string = 'color_mode';
const KEY_THEME_ACCENT: string = 'theme_accent';
const KEY_FONT_SCALE: string = 'font_scale';

/**
 * 应用设置首选项工具
 * 持久化颜色模式配置（浅色/深色/跟随系统）
 */
export class ThemePreferences {
  private static instance: ThemePreferences | null = null;
  private store: preferences.Preferences | null = null;

  private constructor() {
  }

  static getInstance(): ThemePreferences {
    if (!ThemePreferences.instance) {
      ThemePreferences.instance = new ThemePreferences();
    }
    return ThemePreferences.instance;
  }

  async init(context: common.UIAbilityContext): Promise<void> {
    this.store = await preferences.getPreferences(context, STORE_NAME);
  }

  /**
   * 保存颜色模式：'light' | 'dark' | 'system'
   * @returns true 表示已写入；模式非法或存储未初始化时返回 false，本次不写。
   * 返回 false 而不是抛错，是因为调用方 DarkModePage.onSelect 没有
   * try/catch，抛错会变成未处理异常。
   */
  async putColorMode(mode: string): Promise<boolean> {
    if (mode !== 'light' && mode !== 'dark' && mode !== 'system') {
      console.error('ThemePreferences: 颜色模式无效');
      return false;
    }
    if (!this.store) {
      console.error('ThemePreferences: 存储未初始化');
      return false;
    }
    await this.store.put(KEY_COLOR_MODE, mode);
    await this.store.flush();
    return true;
  }

  /**
   * 读取颜色模式，默认跟随系统
   */
  getColorModeSync(): string {
    return this.store?.getSync(KEY_COLOR_MODE, 'system') as string ?? 'system';
  }

  /**
   * 获取颜色模式（异步）
   */
  async getColorMode(): Promise<string> {
    const mode = await this.store?.get(KEY_COLOR_MODE, 'system');
    return (mode as string) ?? 'system';
  }

  /** v23：主题色 id，默认 aurora（原紫蓝+橙，不选不变） */
  getThemeAccentSync(): string {
    const v: string = this.store?.getSync(KEY_THEME_ACCENT, DEFAULT_THEME_ID) as string ?? DEFAULT_THEME_ID;
    return paletteOf(v).id;
  }

  async putThemeAccent(id: string): Promise<boolean> {
    if (paletteOf(id).id !== id || !this.store) {
      return false;
    }
    await this.store.put(KEY_THEME_ACCENT, id);
    await this.store.flush();
    AppStorage.setOrCreate(STORAGE_THEME_ACCENT, id);
    return true;
  }

  /** v23：字体大小倍率（四档），默认 1 标准 */
  getFontScaleSync(): number {
    const v: number = this.store?.getSync(KEY_FONT_SCALE, DEFAULT_FONT_SCALE) as number ?? DEFAULT_FONT_SCALE;
    return normalizeFontScale(v);
  }

  async putFontScale(scale: number): Promise<boolean> {
    if (!this.store) {
      return false;
    }
    const v: number = normalizeFontScale(scale);
    await this.store.put(KEY_FONT_SCALE, v);
    await this.store.flush();
    AppStorage.setOrCreate(STORAGE_FONT_SCALE, v);
    return true;
  }

  /** v23：启动时把持久化的主题色/字号灌进 AppStorage，各组件 @StorageLink 订阅 */
  publishAppearance(): void {
    AppStorage.setOrCreate(STORAGE_THEME_ACCENT, this.getThemeAccentSync());
    AppStorage.setOrCreate(STORAGE_FONT_SCALE, this.getFontScaleSync());
  }
}
