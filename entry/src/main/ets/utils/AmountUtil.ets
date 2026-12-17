/**
 * 金额工具（无依赖）
 *
 * 记账金额必须严格校验：输入法/粘贴可能带入 "12.34.56"、"12.345"、"0.001"、
 * 超大值等，parseFloat 会静默截断，不能直接用。
 */

/** 金额校验结果（ArkTS 要求具名接口，不能用内联对象字面量类型） */
export interface AmountParseResult {
  ok: boolean;
  value: number;
  error: string;
}

export function parseAmountStrict(s: string): AmountParseResult {
  const t: string = s.trim();
  if (t.length === 0) {
    const r: AmountParseResult = { ok: false, value: 0, error: '请输入金额' };
    return r;
  }
  // 仅允许整数或最多两位小数的正数写法
  if (!/^\d+(\.\d{1,2})?$/.test(t)) {
    const r: AmountParseResult = { ok: false, value: 0, error: '金额格式不正确，最多两位小数' };
    return r;
  }
  const v: number = parseFloat(t);
  if (v <= 0) {
    const r: AmountParseResult = { ok: false, value: 0, error: '金额须大于 0' };
    return r;
  }
  if (v > 9999999.99) {
    const r: AmountParseResult = { ok: false, value: 0, error: '金额过大，最大 9999999.99' };
    return r;
  }
  const ok: AmountParseResult = { ok: true, value: Math.round(v * 100) / 100, error: '' };
  return ok;
}

/** 四舍五入到分 */
export function roundToCents(n: number): number {
  return Math.round(n * 100) / 100;
}

/** 带符号的金额字符串，保留负号，保留两位小数，如 "-12.34" / "12.34" */
export function formatSigned(amount: number): string {
  return amount.toFixed(2);
}

/**
 * 格式化金额（千分位 + 两位小数，保留负号）：1234.5 → "1,234.50"。
 * 统一收口此前 Index / StatsPage 各一份的重复实现（口径必须完全一致）。
 */
export function formatAmount(amount: number): string {
  const absAmount: number = Math.abs(amount);
  const parts: string[] = absAmount.toFixed(2).split('.');
  parts[0] = parts[0].replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  const sign: string = amount < 0 ? '-' : '';
  return sign + parts.join('.');
}
