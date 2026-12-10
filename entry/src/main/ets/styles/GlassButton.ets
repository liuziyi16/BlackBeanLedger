/**
 * 统一「玻璃质感」按钮样式 —— 基于 AttributeModifier（唯一支持跨文件导出的方案）。
 *
 * 用法：
 *   1) import { GlassPrimary, GlassGhost, GlassIcon, GlassDanger, GlassKey } from '../styles/GlassButton';
 *   2) Button(...).attributeModifier(new GlassPrimary()) ...
 *
 * 为什么不用 @Styles/@Extend：二者都是编译期处理，官方明确「不支持跨文件导出复用」，
 *   export 后 import 会编译失败。AttributeModifier 支持跨文件 + 多态(按压态)。
 *
 * 视觉：半透明底 + 高光细边 + 柔和投影；动效：按压态 scale+opacity 回弹。
 * 只设置通用属性，避免用 ButtonAttribute 可能不支持的属性（如 linearGradient/backgroundBlurStyle）
 * 导致运行时抛异常。
 */

/** 主操作：保存 / 加号 / 立即同步 / 编辑 —— 橙色发光玻璃 */
export class GlassPrimary implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    // 注意：不设 backgroundColor，调用方自带底色（否则主操作/危险操作会被统一染成橙/红）
    instance.borderColor('#66FFD8A8')
      .borderWidth(1)
      .borderRadius(24)
      .shadow({ radius: 18, color: '#33FF7A2F', offsetY: 6 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: 0.93, y: 0.93 }).opacity(0.86);
  }
}

/** 次要操作：取消 / 返回 / 探活 / 重试 / 回到今天 —— 磨砂玻璃 */
export class GlassGhost implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    // 注意：不设 backgroundColor，调用方自带底色
    instance.borderColor('#47FFFFFF')
      .borderWidth(1)
      .borderRadius(22)
      .shadow({ radius: 10, color: '#14000000', offsetY: 3 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: 0.93, y: 0.93 }).opacity(0.82);
  }
}

/** 圆形图标按钮：返回 / 搜索 / 折叠 / 翻月 / 隐藏金额 / 刷新 —— 圆形玻璃 */
export class GlassIcon implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    // 注意：不设 backgroundColor，调用方自带底色（返回按钮等用透明底）
    instance.borderColor('#4DFFFFFF')
      .borderWidth(1)
      .borderRadius(20)
      .shadow({ radius: 10, color: '#1F000000', offsetY: 3 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: 0.88, y: 0.88 }).opacity(0.8);
  }
}

/** 危险操作：删除 / 确认删除 —— 红色玻璃 */
export class GlassDanger implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    // 注意：不设 backgroundColor，调用方自带底色（否则删除按钮会被统一染红，编辑/保存分不清）
    instance.borderColor('#66FFA8A8')
      .borderWidth(1)
      .borderRadius(18)
      .shadow({ radius: 16, color: '#33E53935', offsetY: 5 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: 0.93, y: 0.93 }).opacity(0.86);
  }
}

/** 键盘按键：只加高光细边 + 柔影 + 按压回弹，保留原底色 */
export class GlassKey implements AttributeModifier<ButtonAttribute> {
  applyNormalAttribute(instance: ButtonAttribute): void {
    instance.borderColor('#29FFFFFF')
      .borderWidth(1)
      .shadow({ radius: 8, color: '#14000000', offsetY: 2 })
      .scale({ x: 1, y: 1 })
      .opacity(1);
  }
  applyPressedAttribute(instance: ButtonAttribute): void {
    instance.scale({ x: 0.92, y: 0.92 }).opacity(0.8);
  }
}
