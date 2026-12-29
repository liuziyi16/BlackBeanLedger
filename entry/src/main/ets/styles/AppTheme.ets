/**
 * v23 主题色 + 字体大小 —— 全 App 单一 token 来源。
 *
 * 主题：设置页选一套 accent 配色，经 AppStorage('themeAccent') 广播，
 * 各组件 @StorageLink 订阅后用 accentOf()/accent2Of()/accentDeepOf()/
 * accentSoftOf() 取色，点击即全 App 生效（含嵌入 Tab / 弹窗 / 浮动卡）。
 * 默认 'aurora' = 原紫蓝渐变 + 橙色点缀，与 v22 视觉一致，不选不变化。
 * 收入绿 / 支出红是语义色，不随主题变。
 * soft 用带 alpha 的十六进制（#1A 主色），浅色深色底上都成立。
 *
 * 字号：AppStorage('fontScale') 四档（0.9 小 / 1 标准 / 1.12 大 / 1.25 特大），
 * 各组件 fontSize(fs(原字号, this.fontScale))。大字号（>24）增幅打六折，
 * 防金额大字撑爆卡片；固定高度容器用 fh() 同步放高，避免截断重叠。
 */

export const STORAGE_THEME_ACCENT: string = 'themeAccent';
export const STORAGE_FONT_SCALE: string = 'fontScale';
export const DEFAULT_THEME_ID: string = 'aurora';
export const DEFAULT_FONT_SCALE: number = 1;

export class ThemePalette {
  id: string = '';
  name: string = '';
  /** 主 accent：主按钮 / 选中态 / 链接 / 高亮（原 accent_orange 的位置） */
  primary: string = '';
  /** 副 accent：渐变另一端 / 图标 / 次级强调（原 accent_violet/blue 的位置） */
  secondary: string = '';
  /** 深色卡渐变起点（hero / 统计深卡） */
  deep: string = '';
}

export const THEME_PALETTES: ThemePalette[] = [
  { id: 'aurora', name: '紫蓝', primary: '#FF7A29', secondary: '#6C5CE7', deep: '#312A5E' },
  { id: 'teal', name: '青绿', primary: '#0E9594', secondary: '#2FBF9B', deep: '#0B3B3A' },
  { id: 'amber', name: '暖橙', primary: '#F59E0B', secondary: '#FF7A29', deep: '#4A2C0A' },
  { id: 'rose', name: '玫红', primary: '#E5487D', secondary: '#8B5CF6', deep: '#47152B' },
  { id: 'graphite', name: '墨灰', primary: '#4A4A55', secondary: '#8A8A93', deep: '#23232B' }
];

export function paletteOf(themeId: string): ThemePalette {
  for (const p of THEME_PALETTES) {
    if (p.id === themeId) {
      return p;
    }
  }
  return THEME_PALETTES[0];
}

export function themeNameOf(themeId: string): string {
  return paletteOf(themeId).name;
}

/** 主 accent 色（十六进制字符串，可直接给 fontColor/backgroundColor） */
export function accentOf(themeId: string): string {
  return paletteOf(themeId).primary;
}

/** 副 accent 色 */
export function accent2Of(themeId: string): string {
  return paletteOf(themeId).secondary;
}

/** 深色卡渐变起点 */
export function accentDeepOf(themeId: string): string {
  return paletteOf(themeId).deep;
}

/** 主 accent 淡底（选中底 / 高亮底）：10% alpha，浅深两端通用 */
export function accentSoftOf(themeId: string): string {
  return '#1A' + paletteOf(themeId).primary.substring(1);
}

/** 副 accent 淡底 */
export function accent2SoftOf(themeId: string): string {
  return '#1A' + paletteOf(themeId).secondary.substring(1);
}

/** 字号档位 */
export class FontScaleOption {
  label: string = '';
  scale: number = 1;
}

export const FONT_SCALE_OPTIONS: FontScaleOption[] = [
  { label: '小', scale: 0.9 },
  { label: '标准', scale: 1 },
  { label: '大', scale: 1.12 },
  { label: '特大', scale: 1.25 }
];

/** 主 accent 指定 alpha（两位十六进制，如 '33'=20%） */
export function accentAlphaOf(themeId: string, alpha: string): string {
  return '#' + alpha + paletteOf(themeId).primary.substring(1);
}

export function fontScaleLabelOf(scale: number): string {
  for (const o of FONT_SCALE_OPTIONS) {
    if (Math.abs(o.scale - scale) < 0.001) {
      return o.label;
    }
  }
  return '标准';
}

/** 合法化字号倍率：只认四档，非法回标准 */
export function normalizeFontScale(scale: number): number {
  for (const o of FONT_SCALE_OPTIONS) {
    if (Math.abs(o.scale - scale) < 0.001) {
      return o.scale;
    }
  }
  return DEFAULT_FONT_SCALE;
}

/**
 * 字号缩放：正文全幅跟随；展示大字（>24）增幅打六折，
 * 特大档下 34pt 结余字只涨到约 39pt，不撑爆 hero 卡。
 */
export function fs(base: number, scale: number): number {
  const s: number = normalizeFontScale(scale);
  if (base > 24) {
    return Math.round((base + base * (s - 1) * 0.6) * 10) / 10;
  }
  return Math.round(base * s * 10) / 10;
}

/**
 * 固定高度容器随字号放高：增幅七折（字涨 25% 时行高涨约 17%），
 * 配合 fs 的大字打折，行内不截断、不重叠；小字号档略收高不显空。
 */
export function fh(base: number, scale: number): number {
  const s: number = normalizeFontScale(scale);
  return Math.round(base * (1 + (s - 1) * 0.7) * 10) / 10;
}
