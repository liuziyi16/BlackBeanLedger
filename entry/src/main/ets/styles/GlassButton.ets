import {
  BTN_ICON_PRESS_OPACITY,
  BTN_ICON_PRESS_SCALE,
  BTN_PRESS_OPACITY,
  BTN_PRESS_SCALE,
  BTN_SHADOW_KEY_RADIUS,
  BTN_SHADOW_PRIMARY_RADIUS,
  BTN_SHADOW_SOFT_RADIUS
} from './DesignTokens';

/**
 * 统一按钮样式 v10 —— 基于 AttributeModifier（唯一支持跨文件导出的方案）。
 *
 * 用法：
 *   1. import { GlassPrimary, GlassGhost, GlassIcon, GlassDanger, GlassKey,
 *      GlassDialogPrimary, GlassDialogGhost, GlassDialogDanger } from '../styles/GlassButton';
 *   2. Button(...).attributeModifier(new GlassPrimary()) ...
 *
 * 为什么不用 @Styles/@Extend：二者都是编译期处理，官方明确「不支持跨文件导出复用」，
 *   export 后 import 会编译失败。AttributeModifier 支持跨文件 + 多态(按压态)。
 *
 * v10 改动（Jackie：按钮太丑，参考 Muse 的干净风格）—— 问题在 v9：
 *   1. 主按钮描边/阴影是写死的绿调十六进制（#66FFD8A8 / #33FF7A2F），
 *      套在橙色底上显脏，像一圈绿晕；弹窗主按钮、分段器选中态的同款彩色光晕一样刺眼。
 *   2. 次按钮/图标键/键盘键的描边是写死的半透明白（#47FFFFFF / #4DFFFFFF / #29FFFFFF），
 *      浅色模式下几乎看不见——按钮没有可见边缘，像飘着的文字；深色模式又看得见，两端不一致。
 *   3. 个别按钮是实色大色块：键盘「完成」是近黑整块（深色模式下反而看不见），
 *      「编辑」是实色收入绿（语义也不对），「删除」是实色大红块。
 * v10 的做法（Muse 风格：干净、克制、柔和）：
 *   - 所有描边/阴影都走 color.json 的 Token（border_soft / shadow_color），
 *     不再写死十六进制；浅色深色两端同一套，颜色只在 Token 里换。
 *   - 主按钮：纯色填充（调用方设 accent_orange），无描边，柔和中性阴影；
 *     次按钮/图标键：surface_secondary 淡底（调用方设）+ border_soft 细边 + 极轻阴影；
 *     危险操作：category_bg_expense 淡红底（调用方设）+ expense_red 文字，不再是实色红块；
 *   - 按压反馈收柔：主/次/危险 scale 0.97、图标键 0.95（v3 是 0.96/0.92，偏跳），不透明度 0.92/0.90。
 *   - 禁用态：修饰器没有禁用钩子，调用方在 .enabled(false) 的按钮上另加
 *     .opacity(BTN_DISABLED_OPACITY)（写在 .attributeModifier(...) 之后，否则会被修饰器的 opacity(1) 盖掉）。
 *
 * 尺寸系统（v3 定下，v10 不动，与 DesignTokens.ets 的 BTN_* 常量一致）：
 *   主按钮 52vp 高 / 半圆角 26；次按钮 48vp 高 / 半圆角 26；
 *   图标按钮 40vp 圆；弹窗按钮 48vp 高 / 圆角 24；键盘键 56vp 高 / 圆角 16。
 *   同一排成对的按钮共用同一高度与圆角，主按钮靠底色与字重区分层级，不靠尺寸。
 * 注意：不设 backgroundColor，调用方自带底色（否则主操作/危险操作会被统一染色）；
 *   Button 上不用 backgroundBlurStyle / 渐变（Jackie 合并 v2 时的教训），
 *   层次感只靠纯色填充 + 细边 + 柔和阴影。
 */

/** 主操作：保存 / 加号 / 立即同步 —— 52vp 半圆角，纯色填充 + 柔和中性阴影，无描边 */
export class GlassPrimary implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderRadius(26)
      .shadow({ radius: BTN_SHADOW_PRIMARY_RADIUS, color: $r('app.color.shadow_color'), offsetY: 3 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: BTN_PRESS_SCALE, y: BTN_PRESS_SCALE }).opacity(BTN_PRESS_OPACITY);
  }
}

/** 次要操作：取消 / 返回 / 探活 / 重试 / 回到今天 —— 48vp 半圆角，淡底 + 细边 + 极轻阴影 */
export class GlassGhost implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor($r('app.color.border_soft'))
      .borderWidth(1)
      .borderRadius(26)
      .shadow({ radius: BTN_SHADOW_SOFT_RADIUS, color: $r('app.color.shadow_color'), offsetY: 1 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: BTN_PRESS_SCALE, y: BTN_PRESS_SCALE }).opacity(BTN_PRESS_OPACITY);
  }
}

/** 圆形图标按钮：返回 / 搜索 / 折叠 / 翻月 / 隐藏金额 / 刷新 —— 40vp 圆，淡底 + 细边 */
export class GlassIcon implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor($r('app.color.border_soft'))
      .borderWidth(1)
      .borderRadius(20)
      .shadow({ radius: BTN_SHADOW_SOFT_RADIUS, color: $r('app.color.shadow_color'), offsetY: 1 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: BTN_ICON_PRESS_SCALE, y: BTN_ICON_PRESS_SCALE }).opacity(BTN_ICON_PRESS_OPACITY);
  }
}

/** 危险操作：删除 / 确认删除 —— 52vp 半圆角，淡红底（调用方设）+ 细边，不再是实色红块 */
export class GlassDanger implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor($r('app.color.border_soft'))
      .borderWidth(1)
      .borderRadius(26)
      .shadow({ radius: 10, color: $r('app.color.shadow_color'), offsetY: 3 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: BTN_PRESS_SCALE, y: BTN_PRESS_SCALE }).opacity(BTN_PRESS_OPACITY);
  }
}

/** 键盘按键：只加细边 + 柔影 + 按压回弹，保留原底色（圆角 16 由调用方设） */
export class GlassKey implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor($r('app.color.border_soft'))
      .borderWidth(1)
      .shadow({ radius: BTN_SHADOW_KEY_RADIUS, color: $r('app.color.shadow_color'), offsetY: 1 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: BTN_PRESS_SCALE, y: BTN_PRESS_SCALE }).opacity(BTN_ICON_PRESS_OPACITY);
  }
}

/** 弹窗主按钮：48vp 高 / 圆角 24，与 GlassPrimary 同款按压回弹 */
export class GlassDialogPrimary implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderRadius(24)
      .shadow({ radius: 10, color: $r('app.color.shadow_color'), offsetY: 3 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: BTN_PRESS_SCALE, y: BTN_PRESS_SCALE }).opacity(BTN_PRESS_OPACITY);
  }
}

/** 弹窗次按钮：48vp 高 / 圆角 24，淡底 + 细边 */
export class GlassDialogGhost implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor($r('app.color.border_soft'))
      .borderWidth(1)
      .borderRadius(24)
      .shadow({ radius: BTN_SHADOW_SOFT_RADIUS, color: $r('app.color.shadow_color'), offsetY: 1 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: BTN_PRESS_SCALE, y: BTN_PRESS_SCALE }).opacity(BTN_PRESS_OPACITY);
  }
}

/** 弹窗危险按钮：48vp 高 / 圆角 24，淡红底（调用方设）+ 细边 */
export class GlassDialogDanger implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor($r('app.color.border_soft'))
      .borderWidth(1)
      .borderRadius(24)
      .shadow({ radius: 10, color: $r('app.color.shadow_color'), offsetY: 3 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: BTN_PRESS_SCALE, y: BTN_PRESS_SCALE }).opacity(BTN_PRESS_OPACITY);
  }
}
