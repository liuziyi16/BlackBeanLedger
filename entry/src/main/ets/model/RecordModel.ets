/**
 * 记账记录数据模型
 */
export interface Record {
  id: number;
  amount: number;
  type: 'income' | 'expense';
  category: string;
  note: string;
  detail: string; // 明细（NocoDB「新明细」，空串表示没有）
  date: string; // 格式 "YYYY-MM-DD HH:mm"（北京时间）
  timestamp: number; // 毫秒时间戳，用于排序
  clientUuid?: string; // 同步用本地唯一 ID
  remoteId?: number; // NocoDB 记录 ID（0 表示尚未同步）
  dirty?: boolean; // true = 本地有改动待推送
}

/**
 * 插入记录所需字段（不含 id）
 */
export class InsertRecord {
  amount: number = 0;
  type: 'income' | 'expense' = 'expense';
  category: string = '';
  note: string = '';
  detail: string = '';
  date: string = '';
  timestamp: number = 0;
  clientUuid: string = ''; // 留空由数据库层生成
  remoteId: number = 0;
  dirty: boolean = true;
}

/**
 * 月度统计结果
 */
export class MonthStats {
  totalIncome: number = 0;
  totalExpense: number = 0;
}

/**
 * 待删除同步项：本地已删，但服务端还没删
 */
export interface PendingDelete {
  clientUuid: string;
  remoteId: number;
}
