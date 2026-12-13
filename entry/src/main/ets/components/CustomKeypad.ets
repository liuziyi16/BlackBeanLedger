import { GlassKey } from '../styles/GlassButton';
/**
 * 自定义数字键盘组件
 * 支持：0-9、小数点、删除、加减运算符、完成
 */
@Component
export struct CustomKeypad {
  @Link expression: string;
  @Link preview: string;
  onComplete?: (value: number) => void;
  /** 调用方保存中可关掉键盘：所有按键（含完成）一律不响应 */
  @Prop enabled: boolean = true;
  /** 已提交闩锁：完成点过一次后锁住，防连点重复提交；
   *  调用方重置 expression 后自动解锁（表达式与提交时不同即视为新一轮输入） */
  @State submitted: boolean = false;
  private submittedExpr: string = '';

  /** 闩锁是否仍生效（纯判断，供 build 的 enabled 用；表达式被重置即失效） */
  private latchActive(): boolean {
    return this.submitted && this.expression === this.submittedExpr;
  }

  private inputLocked(): boolean {
    if (!this.enabled) {
      return true;
    }
    if (this.submitted && this.expression !== this.submittedExpr) {
      this.submitted = false;
      this.submittedExpr = '';
    }
    return this.submitted;
  }

  build() {
    Column() {
      // 第 1 行: 1 2 3 ⌫
      Row() {
        this.keyBtn('1', () => this.onDigit('1'))
        this.keyBtn('2', () => this.onDigit('2'))
        this.keyBtn('3', () => this.onDigit('3'))
        this.keyBtn('⌫', () => this.onDelete(), $r('app.color.keypad_secondary_btn_bg'))
      }
      // 第 2 行: 4 5 6 +
      Row() {
        this.keyBtn('4', () => this.onDigit('4'))
        this.keyBtn('5', () => this.onDigit('5'))
        this.keyBtn('6', () => this.onDigit('6'))
        this.keyBtn('+', () => this.onOperator('+'), $r('app.color.keypad_secondary_btn_bg'))
      }
      // 第 3 行: 7 8 9 -
      Row() {
        this.keyBtn('7', () => this.onDigit('7'))
        this.keyBtn('8', () => this.onDigit('8'))
        this.keyBtn('9', () => this.onDigit('9'))
        this.keyBtn('-', () => this.onOperator('-'), $r('app.color.keypad_secondary_btn_bg'))
      }
      // 第 4 行: . 0 完成(×2)
      Row() {
        this.keyBtn('.', () => this.onDecimal())
        this.keyBtn('0', () => this.onDigit('0'))
        Button('完成')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
          .layoutWeight(2)
          .height(56)
          .margin(5)
          .borderRadius(16)
          .backgroundColor($r('app.color.accent_orange'))
          .attributeModifier(new GlassKey())
          .enabled(this.enabled && !this.latchActive())
          .onClick(() => this.onDone())
      }
    }
    .width('100%')
    .backgroundColor($r('app.color.keypad_background'))
    .borderRadius({ topLeft: 24, topRight: 24 })
    .padding({ top: 12, bottom: 20, left: 8, right: 8 })
  }

  @Builder
  keyBtn(label: string, onClick: () => void, bgColor?: ResourceColor) {
    Button(label)
      .fontSize(24)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.keypad_btn_text'))
      .layoutWeight(1)
      .height(56)
      .margin(5)
      .borderRadius(16)
      .backgroundColor(bgColor ?? $r('app.color.keypad_btn_background'))
      .attributeModifier(new GlassKey())
      .enabled(this.enabled && !this.latchActive())
      .onClick(onClick)
  }

  // ==================== 键盘事件处理 ====================

  private onDigit(digit: string): void {
    if (this.inputLocked()) {
      return;
    }
    // 表达式总长上限 12，避免无限输入；每段数字最多 2 位小数（与 onDecimal 同一套分段规则）
    if (this.expression.length >= 12) {
      return;
    }
    let lastOpIndex: number = -1;
    for (let i: number = this.expression.length - 1; i >= 0; i--) {
      if (this.expression[i] === '+' || this.expression[i] === '-') {
        lastOpIndex = i;
        break;
      }
    }
    const currentNum: string = this.expression.substring(lastOpIndex + 1);
    const dotAt: number = currentNum.indexOf('.');
    if (dotAt >= 0 && currentNum.length - dotAt - 1 >= 2) {
      return;
    }
    this.expression += digit;
    this.updatePreview();
  }

  private onOperator(op: string): void {
    if (this.inputLocked() || this.expression === '') {
      return;
    }
    const lastChar = this.expression[this.expression.length - 1];
    if (lastChar === '+' || lastChar === '-') {
      this.expression = this.expression.substring(0, this.expression.length - 1) + op;
    } else if (lastChar === '.') {
      this.expression = this.expression.substring(0, this.expression.length - 1) + op;
    } else if (this.expression.length < 12) {
      // 与 onDigit 同一总长上限；替换末尾运算符不增长，上面两支不受限
      this.expression += op;
    } else {
      return;
    }
    this.preview = '';
  }

  private onDecimal(): void {
    if (this.inputLocked()) {
      return;
    }
    let lastOpIndex = -1;
    for (let i = this.expression.length - 1; i >= 0; i--) {
      if (this.expression[i] === '+' || this.expression[i] === '-') {
        lastOpIndex = i;
        break;
      }
    }
    const currentNum = this.expression.substring(lastOpIndex + 1);
    if (currentNum.includes('.')) {
      return;
    }
    if (currentNum === '') {
      // '0.' 一次加 2 个字符，总长上限 12 同样要守
      if (this.expression.length + 2 > 12) {
        return;
      }
      this.expression += '0.';
    } else {
      if (this.expression.length >= 12) {
        return;
      }
      this.expression += '.';
    }
    this.preview = '';
  }

  private onDelete(): void {
    if (this.inputLocked()) {
      return;
    }
    if (this.expression.length > 0) {
      this.expression = this.expression.substring(0, this.expression.length - 1);
      this.updatePreview();
    }
  }

  private onDone(): void {
    if (this.inputLocked()) {
      return;
    }
    let expr = this.expression;
    if (expr === '') {
      return;
    }
    while (expr.endsWith('+') || expr.endsWith('-') || expr.endsWith('.')) {
      expr = expr.substring(0, expr.length - 1);
    }
    if (expr === '') {
      return;
    }
    const result = this.evaluate(expr);
    // 负数结果不提交：不调 onComplete、表达式保持原样（组件无 toast 导入，不在此处弹提示）
    if (result < 0) {
      return;
    }
    // 先上闩再回调：回调里连点/重入都不会二次提交
    this.submitted = true;
    this.submittedExpr = this.expression;
    this.onComplete?.(result);
  }

  private evaluate(expr: string): number {
    let result = 0;
    let currentNum = '';
    let currentOp = '+';

    for (let i = 0; i <= expr.length; i++) {
      const ch = i < expr.length ? expr[i] : '';
      if (ch === '+' || ch === '-' || i === expr.length) {
        const num = parseFloat(currentNum) || 0;
        if (currentOp === '+') {
          result += num;
        } else if (currentOp === '-') {
          result -= num;
        }
        currentOp = ch;
        currentNum = '';
      } else {
        currentNum += ch;
      }
    }
    return result;
  }

  private updatePreview(): void {
    const expr = this.expression;
    if (expr === '' || expr.endsWith('+') || expr.endsWith('-') || expr.endsWith('.')) {
      this.preview = '';
      return;
    }
    if (expr.includes('+') || expr.includes('-')) {
      const result = this.evaluate(expr);
      this.preview = this.formatAmount(result);
    } else {
      this.preview = '';
    }
  }

  private formatAmount(n: number): string {
    let s = n.toFixed(2);
    if (s.includes('.')) {
      s = s.replace(/\.?0+$/, '');
    }
    return s;
  }
}
