import { CategoryStore } from '../common/CategoryStore';

/**
 * 记账分类常量定义 —— 与 NocoDB「新项目」单选字段完全一致
 *
 * 约定：category 字段在所有环节（本地库 / 同步 / NocoDB）都存 emoji 全名，
 * 这样推拉时不需要任何映射转换，从根上避免对不上。
 */

/** 分类项接口 */
export interface CategoryItem {
  name: string; // emoji 全名，如 '🍭美食'（存库/同步用，与 NocoDB 一致）
  label: string; // 短名，如 '美食'（界面显示用，避免 emoji 重复）
  icon: string; // Emoji 图标，如 '🍭'
}

/** 收入类（NocoDB INCOME_CATS 保持一致） */
export const INCOME_CATEGORY_NAMES: string[] = ['💰工资', '💴公积金', '💳奖金', '🧧红包'];

/** 支出分类（13 类去掉 4 个收入类） */
const EXPENSE_NAMES: string[] = [
  '🍭美食', '🎎大额专项', '🚗用车出行', '🛒购物日用', '🏸休闲娱乐',
  '🏠居家固定', '🏥医疗健康', '🐈猫猫狗狗', '🎁人情社交'
];

/**
 * 首码点是不是 emoji / 符号（能当分类图标剥离）。
 * 汉字、字母、数字开头的名字（如旧数据「餐饮」、新建的「餐饮外卖」）
 * 不是 emoji，不能把首字当图标截掉，否则列表里只剩「饮外卖」。
 */
function isEmojiHead(cp: number): boolean {
  return cp >= 0x1F000 || // 🍭🛒🚗 等绝大多数 emoji
    (cp >= 0x2600 && cp <= 0x27BF) || // ☀★✈❤ 等杂项符号 / 装饰符
    (cp >= 0x2B00 && cp <= 0x2BFF) || // ⭐⬛ 等
    (cp >= 0x2300 && cp <= 0x23FF) || // ⌚⏰ 等杂项技术符号
    (cp >= 0x2190 && cp <= 0x21FF); // ←↑→↓ 箭头
}

/** 从全名提取 emoji 图标：用 codePointAt 取完整码点，substring(0,2) 会截断代理对 emoji；
 *  无 emoji 前缀的名字返回默认图标 📋，整名作标签 */
function iconOf(full: string): string {
  if (full.length === 0) {
    return '📋';
  }
  const cp: number = full.codePointAt(0) as number;
  if (!isEmojiHead(cp)) {
    return '📋';
  }
  return String.fromCodePoint(cp);
}

function toItems(names: string[]): CategoryItem[] {
  const out: CategoryItem[] = [];
  for (const n of names) {
    const icon: string = iconOf(n);
    // 无 emoji 前缀时 icon 是默认 📋，标签保留全名，不能按 icon 长度截
    const label: string = icon === '📋' && n.indexOf('📋') !== 0 ? n : n.substring(icon.length);
    out.push({ name: n, label: label, icon: icon });
  }
  return out;
}

/** 支出分类列表 */
export const EXPENSE_CATEGORIES: CategoryItem[] = toItems(EXPENSE_NAMES);

/** 收入分类列表 */
export const INCOME_CATEGORIES: CategoryItem[] = toItems(INCOME_CATEGORY_NAMES);

/** 全部 13 个分类（含收入类），用于兼容旧数据 */
export const ALL_CATEGORIES: string[] = EXPENSE_NAMES.concat(INCOME_CATEGORY_NAMES);

/**
 * 根据类型获取分类列表
 *
 * 优先用 CategoryStore 里服务端下发的分类（NocoDB 新增分类后 App 无需重新编译），
 * 没配置过同步或拉取失败时，退回内置的 13 个。
 */
export function getCategoriesByType(type: 'income' | 'expense'): CategoryItem[] {
  const remote: string[] = type === 'expense'
    ? CategoryStore.getInstance().getExpense()
    : CategoryStore.getInstance().getIncome();
  if (remote.length > 0) {
    return toItems(remote);
  }
  return type === 'expense' ? EXPENSE_CATEGORIES : INCOME_CATEGORIES;
}

/**
 * 根据分类名查找图标
 */
export function getCategoryIcon(category: string, type: 'income' | 'expense'): string {
  const categories: CategoryItem[] = getCategoriesByType(type);
  for (const cat of categories) {
    if (cat.name === category) {
      return cat.icon;
    }
  }
  // 旧数据兼容：分类可能没有 emoji 前缀（餐饮/交通 等）
  return iconOf(category);
}

/**
 * 去掉分类名开头的 emoji，返回纯文字（界面已有图标时用它，避免 emoji 重复显示）
 */
export function categoryLabel(full: string): string {
  if (!full) {
    return '未分类';
  }
  const cp: number = full.codePointAt(0) as number;
  // 无 emoji 前缀（旧数据「餐饮」/ 新建「餐饮外卖」）：整名就是标签，不截首字
  if (!isEmojiHead(cp)) {
    return full;
  }
  const head: string = String.fromCodePoint(cp);
  if (full.length > head.length) {
    return full.substring(head.length);
  }
  return full;
}

/**
 * 这个分类名是否是「已知分类」。
 *
 * 先查 CategoryStore 里服务端下发过的全量分类（NocoDB 新增的分类天然在内），
 * 没拉到过缓存时再查内置的 13 个。
 * normalizeCategory 只在名字未知时才做兜底映射 —— 否则服务端下发的分类会被改写。
 */
export function isKnownCategory(name: string): boolean {
  if (name === undefined || name === null || name.length === 0) {
    return false;
  }
  const full: string[] = CategoryStore.getInstance().getFull();
  if (full.length > 0) {
    return full.indexOf(name) >= 0;
  }
  return ALL_CATEGORIES.indexOf(name) >= 0;
}

/**
 * 旧分类名 → 新分类名（历史数据兜底映射）
 * 保证老记录也能正确显示和同步。
 */
export function normalizeCategory(raw: string, type: 'income' | 'expense'): string {
  if (!raw) {
    return type === 'income' ? '🧧红包' : '🛒购物日用';
  }
  // 服务端下发过的分类一律原样返回，不做任何改写
  if (isKnownCategory(raw) || ALL_CATEGORIES.indexOf(raw) >= 0) {
    return raw;
  }
  const s: string = raw.trim();
  if (s.indexOf('工资') >= 0) {
    return '💰工资';
  }
  if (s.indexOf('公积金') >= 0) {
    return '💴公积金';
  }
  if (s.indexOf('奖金') >= 0) {
    return '💳奖金';
  }
  if (s.indexOf('红包') >= 0) {
    return '🧧红包';
  }
  if (s.indexOf('餐') >= 0 || s.indexOf('饭') >= 0 || s.indexOf('美食') >= 0) {
    return '🍭美食';
  }
  if (s.indexOf('交通') >= 0 || s.indexOf('车') >= 0 || s.indexOf('油') >= 0) {
    return '🚗用车出行';
  }
  if (s.indexOf('医') >= 0 || s.indexOf('药') >= 0 || s.indexOf('健康') >= 0) {
    return '🏥医疗健康';
  }
  if (s.indexOf('猫') >= 0 || s.indexOf('狗') >= 0 || s.indexOf('宠物') >= 0) {
    return '🐈猫猫狗狗';
  }
  if (s.indexOf('人情') >= 0 || s.indexOf('社交') >= 0 || s.indexOf('礼') >= 0) {
    return '🎁人情社交';
  }
  if (s.indexOf('娱乐') >= 0 || s.indexOf('游戏') >= 0 || s.indexOf('休闲') >= 0) {
    return '🏸休闲娱乐';
  }
  if (s.indexOf('购物') >= 0 || s.indexOf('日用') >= 0 || s.indexOf('买') >= 0) {
    return '🛒购物日用';
  }
  if (s.indexOf('房') >= 0 || s.indexOf('居家') >= 0 || s.indexOf('水电') >= 0 || s.indexOf('物业') >= 0) {
    return '🏠居家固定';
  }
  if (s.indexOf('装修') >= 0 || s.indexOf('婚礼') >= 0 || s.indexOf('大额') >= 0 || s.indexOf('专项') >= 0) {
    return '🎎大额专项';
  }
  return type === 'income' ? '🧧红包' : '🛒购物日用';
}
