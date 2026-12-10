/**
 * 统一「玻璃质感」按钮样式 —— 基于 AttributeModifier（唯一支持跨文件导出的方案）。
 *
 * 用法：
 *   1) import { GlassPrimary, GlassGhost, GlassIcon, GlassDanger, GlassKey,
 *      GlassDialogPrimary, GlassDialogGhost, GlassDialogDanger } from '../styles/GlassButton';
 *   2) Button(...).attributeModifier(new GlassPrimary()) ...
 *
 * 为什么不用 @Styles/@Extend：二者都是编译期处理，官方明确「不支持跨文件导出复用」，
 *   export 后 import 会编译失败。AttributeModifier 支持跨文件 + 多态(按压态)。
 *
 * 尺寸系统（v3，与 DesignTokens.ets 的 BTN_* 常量一致）：
 *   主按钮 52vp 高 / 半圆角 26；次按钮 48vp 高 / 半圆角 26；
 *   图标按钮 40vp 圆；弹窗按钮 48vp 高 / 圆角 24；键盘键 56vp 高 / 圆角 16。
 *   同一排成对的按钮共用同一高度与圆角，主按钮靠底色与字重区分层级，不靠尺寸。
 * 视觉：半透明底 + 高光细边 + 柔和投影；动效：按压态 scale ~0.96 轻回弹（图标 0.92）。
 * 只设置通用属性，避免用 ButtonAttribute 可能不支持的属性（如 linearGradient/backgroundBlurStyle）
 * 导致运行时抛异常。注意：不设 backgroundColor，调用方自带底色（否则主操作/危险操作会被统一染色）。
 */

/** 主操作：保存 / 加号 / 立即同步 / 编辑 —— 52vp 半圆角，橙色发光玻璃 */
export class GlassPrimary implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor('#66FFD8A8')
      .borderWidth(1)
      .borderRadius(26)
      .shadow({ radius: 16, color: '#33FF7A2F', offsetY: 5 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: 0.96, y: 0.96 }).opacity(0.9);
  }
}

/** 次要操作：取消 / 返回 / 探活 / 重试 / 回到今天 —— 48vp 半圆角，磨砂玻璃 */
export class GlassGhost implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor('#47FFFFFF')
      .borderWidth(1)
      .borderRadius(26)
      .shadow({ radius: 8, color: '#14000000', offsetY: 2 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: 0.96, y: 0.96 }).opacity(0.9);
  }
}

/** 圆形图标按钮：返回 / 搜索 / 折叠 / 翻月 / 隐藏金额 / 刷新 —— 40vp 圆形玻璃 */
export class GlassIcon implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor('#4DFFFFFF')
      .borderWidth(1)
      .borderRadius(20)
      .shadow({ radius: 8, color: '#1F000000', offsetY: 2 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: 0.92, y: 0.92 }).opacity(0.85);
  }
}

/** 危险操作：删除 / 确认删除 —— 52vp 半圆角，红色玻璃 */
export class GlassDanger implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor('#66FFA8A8')
      .borderWidth(1)
      .borderRadius(26)
      .shadow({ radius: 14, color: '#33E53935', offsetY: 4 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: 0.96, y: 0.96 }).opacity(0.9);
  }
}

/** 键盘按键：只加高光细边 + 柔影 + 按压回弹，保留原底色 */
export class GlassKey implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor('#29FFFFFF')
      .borderWidth(1)
      .shadow({ radius: 6, color: '#14000000', offsetY: 2 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: 0.96, y: 0.96 }).opacity(0.85);
  }
}

/** 弹窗主按钮：48vp 高 / 圆角 24，与 GlassPrimary 同款按压回弹 */
export class GlassDialogPrimary implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor('#66FFD8A8')
      .borderWidth(1)
      .borderRadius(24)
      .shadow({ radius: 12, color: '#33FF7A2F', offsetY: 4 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: 0.96, y: 0.96 }).opacity(0.9);
  }
}

/** 弹窗次按钮：48vp 高 / 圆角 24，磨砂玻璃 */
export class GlassDialogGhost implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor('#47FFFFFF')
      .borderWidth(1)
      .borderRadius(24)
      .shadow({ radius: 8, color: '#14000000', offsetY: 2 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: 0.96, y: 0.96 }).opacity(0.9);
  }
}

/** 弹窗危险按钮：48vp 高 / 圆角 24，红色玻璃 */
export class GlassDialogDanger implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor('#66FFA8A8')
      .borderWidth(1)
      .borderRadius(24)
      .shadow({ radius: 12, color: '#33E53935', offsetY: 4 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: 0.96, y: 0.96 }).opacity(0.9);
  }
}
