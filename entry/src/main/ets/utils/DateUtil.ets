/**
 * 日期格式化工具类
 * 日期格式: "YYYY-MM-DD HH:mm"
 */

/** 年月对象 */
class YearMonth {
  year: number = 0;
  month: number = 0;
}

export class DateUtil {
  /**
   * 将 Date 对象格式化为 "YYYY-MM-DD HH:mm" 字符串
   */
  static formatDateTime(date: Date): string {
    const year: number = date.getFullYear();
    const month: string = String(date.getMonth() + 1).padStart(2, '0');
    const day: string = String(date.getDate()).padStart(2, '0');
    const hours: string = String(date.getHours()).padStart(2, '0');
    const minutes: string = String(date.getMinutes()).padStart(2, '0');
    return `${year}-${month}-${day} ${hours}:${minutes}`;
  }

  /**
   * 将 Date 格式化为 "YYYY-MM-DD"（仅日期部分）
   */
  static formatDate(date: Date): string {
    const year: number = date.getFullYear();
    const month: string = String(date.getMonth() + 1).padStart(2, '0');
    const day: string = String(date.getDate()).padStart(2, '0');
    return `${year}-${month}-${day}`;
  }

  /**
   * 从日期字符串提取日期部分 "YYYY-MM-DD"
   */
  static extractDatePart(dateStr: string): string {
    return dateStr.substring(0, 10);
  }

  /**
   * 判断日期字符串是今天/昨天/其他，返回显示文本
   * 支持 "YYYY-MM-DD HH:mm" 和 "YYYY-MM-DD" 格式
   */
  static formatDateDisplay(dateStr: string): string {
    const datePart: string = DateUtil.extractDatePart(dateStr);
    if (DateUtil.isToday(datePart)) {
      return '今天';
    }
    if (DateUtil.isYesterday(datePart)) {
      return '昨天';
    }
    const parts: string[] = datePart.split('-');
    if (parts.length === 3) {
      const y: number = parseInt(parts[0]);
      const m: number = parseInt(parts[1]);
      const d: number = parseInt(parts[2]);
      // 残缺/非法日期不拼出 "NaN年NaN月NaN日"，原样返回
      if (!Number.isNaN(y) && !Number.isNaN(m) && !Number.isNaN(d)) {
        return `${y}年${m}月${d}日`;
      }
    }
    return dateStr;
  }

  /**
   * 格式化为 "MM月DD日"（用于日期选择器显示）
   */
  static formatMonthDay(date: Date): string {
    const month: number = date.getMonth() + 1;
    const day: number = date.getDate();
    return `${month}月${day}日`;
  }

  /**
   * 获取当前年月
   */
  static getCurrentYearMonth(): YearMonth {
    const now: Date = new Date();
    const result: YearMonth = new YearMonth();
    result.year = now.getFullYear();
    result.month = now.getMonth() + 1;
    return result;
  }

  /**
   * 判断日期字符串（"YYYY-MM-DD"）是否为今天
   */
  static isToday(dateStr: string): boolean {
    const today: string = DateUtil.formatDate(new Date());
    return dateStr === today;
  }

  /**
   * 判断日期字符串（"YYYY-MM-DD"）是否为昨天
   */
  static isYesterday(dateStr: string): boolean {
    const now: Date = new Date();
    const yesterday: Date = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1);
    const yesterdayStr: string = DateUtil.formatDate(yesterday);
    return dateStr === yesterdayStr;
  }

  /**
   * 严格解析 "YYYY-MM-DD HH:mm"（本地时间）。
   * 格式不对、月份/日期/时分越界、或不存在的日期（如 2 月 30 日）都返回 null。
   */
  static parseDateTime(str: string): Date | null {
    if (str === undefined || str === null) {
      return null;
    }
    const m: RegExpMatchArray | null = str.match(/^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$/);
    if (m === null) {
      return null;
    }
    const year: number = parseInt(m[1], 10);
    const month: number = parseInt(m[2], 10);
    const day: number = parseInt(m[3], 10);
    const hours: number = parseInt(m[4], 10);
    const minutes: number = parseInt(m[5], 10);
    if (month < 1 || month > 12 || day < 1 || day > 31 || hours > 23 || minutes > 59) {
      return null;
    }
    // new Date 会把 2 月 30 日自动进位成 3 月 2 日，用回读校验挡掉
    const date: Date = new Date(year, month - 1, day, hours, minutes);
    if (date.getFullYear() !== year || date.getMonth() !== month - 1 || date.getDate() !== day ||
      date.getHours() !== hours || date.getMinutes() !== minutes) {
      return null;
    }
    return date;
  }

  /** 是否为合法的 "YYYY-MM-DD HH:mm" */
  static isValidDateTime(str: string): boolean {
    return DateUtil.parseDateTime(str) !== null;
  }

  /**
   * 将日期时间字符串转为时间戳（毫秒）
   * 非法输入返回 NaN（调用方需自行处理，见 AddRecordPage 的校验）
   */
  static getTimestamp(dateStr: string): number {
    const date: Date | null = DateUtil.parseDateTime(dateStr);
    return date === null ? NaN : date.getTime();
  }

  /**
   * 从 "YYYY-MM-DD HH:mm" 格式提取时间部分显示 "HH:mm"
   */
  static formatTimeDisplay(dateStr: string): string {
    if (dateStr.includes(' ')) {
      return dateStr.split(' ')[1];
    }
    return '';
  }

  /**
   * 记账页日期栏显示：今天显示「今天 HH:mm」，否则「M月D日 HH:mm」
   */
  static formatDateTimeShort(date: Date): string {
    const hours: string = String(date.getHours()).padStart(2, '0');
    const minutes: string = String(date.getMinutes()).padStart(2, '0');
    const hm: string = `${hours}:${minutes}`;
    if (DateUtil.isToday(DateUtil.formatDate(date))) {
      return `今天 ${hm}`;
    }
    return `${DateUtil.formatMonthDay(date)} ${hm}`;
  }
}
