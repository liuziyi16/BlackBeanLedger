/**
 * 现代设计 Token（Modern Design Tokens）—— 黑豆记账
 *
 * 用途：跨文件共享的“数字”常量（圆角 / 间距 / 阴影），与 color.json 里的
 * 颜色 Token 配合使用。ArkTS 的 @Styles / @Extend 不能跨文件导出，
 * 所以这里只放纯常量；按钮的跨文件复用仍走 styles/GlassButton.ets 的
 * AttributeModifier 模式（GlassPrimary / GlassGhost / GlassIcon / ...）。
 *
 * 设计方向（参考 Muse 的干净风格）：
 * - 页面底色是带一点蓝紫 tint 的浅灰（light #F6F7FB / dark #0E0E13），
 *   卡片纯白/深灰，靠柔和阴影 + 细边区分层级，而不是靠生硬的灰底。
 * - 主视觉是深墨 + 紫蓝的 aurora 渐变卡片，橙色只做点缀（主按钮 / 选中态），
 *   收入绿、支出红都收敛为更克制的现代色。
 * - 圆角统一 20 / 24 / 28 三档，卡片 20，胶囊导航 28，弹窗 24。
 */

/** 圆角（vp） */
export const RADIUS_CARD: number = 20;
export const RADIUS_CARD_LARGE: number = 24;
export const RADIUS_PILL: number = 28;
export const RADIUS_CHIP: number = 16;
export const RADIUS_TILE: number = 12;

/** 明细记录卡（v5：64vp；v9：56vp）—— 每条记录一张独立浮卡：圆角 20、左右边距 16、卡间 6vp；
 * v9 收矮：图标 40→36、图标字 19→18pt，卡片内容约 40vp（分类 15pt + 明细/备注行），56vp 仍有约 16vp 余量 */
export const RECORD_CARD_HEIGHT: number = 56;
export const RECORD_CARD_ICON_SIZE: number = 36;
export const RECORD_CARD_GAP: number = 6;
export const RECORD_CARD_MARGIN_H: number = 16;

/** 记录卡阴影（v5）：卡片变矮后旧阴影显重，收轻到 10 */
export const SHADOW_RECORD_RADIUS: number = 10;

/** 分类页卡片（v5）—— 项目一张浮卡（卡头 64vp），明细一张小卡（48vp） */
export const PROJECT_CARD_HEIGHT: number = 64;
export const DETAIL_CARD_HEIGHT: number = 48;
export const DETAIL_CARD_RADIUS: number = 16;
export const CATEGORY_CARD_GAP: number = 6;
export const CATEGORY_CARD_MARGIN_H: number = 16;

/** 间距（vp） */
export const SPACE_PAGE: number = 16;
export const SPACE_CARD: number = 20;
export const SPACE_SECTION: number = 12;

/** 卡片柔和阴影（配合 $r('app.color.shadow_color') 使用） */
export const SHADOW_CARD_RADIUS: number = 12;
export const SHADOW_CARD_OFFSET_Y: number = 4;
export const SHADOW_FLOAT_RADIUS: number = 20;
export const SHADOW_FLOAT_OFFSET_Y: number = 8;

/** 首页统计卡片高度（vp）—— v8：208→192；v9：192→168（结余大字 42→34pt、下边距 16→10，
 * 胶囊内边距 10→8、胶囊金额 17→16pt、卡片内边距 14/12→12/10）；
 * 内容约 130vp（结余行 19 + 大字 55 + 胶囊 56）+ 内边距 22vp ≈ 152vp，仍有约 16vp 余量；有预算时 +40 不变 */
export const HERO_CARD_HEIGHT: number = 168;

/** 按钮尺寸系统（v3，与 GlassButton.ets 的修饰器一致） */
export const BTN_PRIMARY_HEIGHT: number = 52;
export const BTN_SECONDARY_HEIGHT: number = 48;
export const BTN_ICON_SIZE: number = 40;
export const BTN_RADIUS_PRIMARY: number = 26;
export const BTN_RADIUS_SECONDARY: number = 26;
export const BTN_RADIUS_ICON: number = 20;
export const BTN_FONT_PRIMARY: number = 16;
export const BTN_FONT_SECONDARY: number = 15;

/** 按钮按压与阴影（v10，与 GlassButton.ets 的修饰器一致）—— 按压收柔（v3 是 0.96/0.92，偏跳）；
 * 阴影一律用 $r('app.color.shadow_color') 中性色，不再用彩色光晕；
 * 禁用态：修饰器没有禁用钩子，调用方在 .enabled(false) 的按钮上另加
 * .opacity(BTN_DISABLED_OPACITY)，写在 .attributeModifier(...) 之后 */
export const BTN_PRESS_SCALE: number = 0.97;
export const BTN_ICON_PRESS_SCALE: number = 0.95;
export const BTN_PRESS_OPACITY: number = 0.92;
export const BTN_ICON_PRESS_OPACITY: number = 0.90;
export const BTN_SHADOW_PRIMARY_RADIUS: number = 12;
export const BTN_SHADOW_SOFT_RADIUS: number = 6;
export const BTN_SHADOW_KEY_RADIUS: number = 4;
export const BTN_DISABLED_OPACITY: number = 0.45;

/** 弹窗尺寸系统（v3）—— 卡片圆角 24，标题 17pt 粗体，正文 14pt 次要色，按钮 48vp 高、等宽、间距 12 */
export const DIALOG_RADIUS: number = 24;
export const DIALOG_PADDING: number = 20;
export const DIALOG_TITLE_SIZE: number = 17;
export const DIALOG_BODY_SIZE: number = 14;
export const DIALOG_BUTTON_HEIGHT: number = 48;
export const DIALOG_BUTTON_RADIUS: number = 24;
export const DIALOG_BUTTON_GAP: number = 12;

/** 小控件：筛选 chip / 迷你操作 chip 的最小触摸高度（vp） */
export const CHIP_MIN_HEIGHT: number = 36;
