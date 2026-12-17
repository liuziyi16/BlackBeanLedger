import { relationalStore } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { Record, InsertRecord, MonthStats, PendingDelete } from '../model/RecordModel';

const DB_NAME: string = 'AccountBook.db';
const TABLE_NAME: string = 'records';
const DEL_TABLE: string = 'pending_deletes';

const SQL_CREATE_TABLE: string = `
  CREATE TABLE IF NOT EXISTS ${TABLE_NAME} (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    amount REAL NOT NULL,
    type TEXT CHECK(type IN ('income', 'expense')) NOT NULL,
    category TEXT NOT NULL,
    note TEXT DEFAULT '',
    detail TEXT DEFAULT '',
    date TEXT NOT NULL,
    timestamp INTEGER NOT NULL,
    client_uuid TEXT DEFAULT '',
    remote_id INTEGER DEFAULT 0,
    dirty INTEGER DEFAULT 1
  )
`;

const SQL_CREATE_DEL: string = `
  CREATE TABLE IF NOT EXISTS ${DEL_TABLE} (
    client_uuid TEXT PRIMARY KEY,
    remote_id INTEGER DEFAULT 0
  )
`;

/** 老库升级：补三列（已存在会报错，忽略即可） */
const SQL_MIGRATE: string[] = [
  `ALTER TABLE ${TABLE_NAME} ADD COLUMN client_uuid TEXT DEFAULT ''`,
  `ALTER TABLE ${TABLE_NAME} ADD COLUMN remote_id INTEGER DEFAULT 0`,
  `ALTER TABLE ${TABLE_NAME} ADD COLUMN dirty INTEGER DEFAULT 1`,
  `ALTER TABLE ${TABLE_NAME} ADD COLUMN detail TEXT DEFAULT ''`
];

const STORE_CONFIG: relationalStore.StoreConfig = {
  name: DB_NAME,
  securityLevel: relationalStore.SecurityLevel.S1
};

const COLUMNS: string[] =
  ['id', 'amount', 'type', 'category', 'note', 'detail', 'date', 'timestamp', 'client_uuid', 'remote_id', 'dirty'];

/**
 * 关系型数据库封装（单例模式）
 *
 * 本地库是主存储：写入永远先落本地，联网时再异步推给服务端。
 * 每条记录带 client_uuid，服务端按它做幂等去重，重复推送不会重复入账。
 */
export class RecordDatabase {
  private static instance: RecordDatabase | null = null;
  private rdbStore: relationalStore.RdbStore | null = null;

  private constructor() {
  }

  static getInstance(): RecordDatabase {
    if (!RecordDatabase.instance) {
      RecordDatabase.instance = new RecordDatabase();
    }
    return RecordDatabase.instance;
  }

  async initDatabase(context: Context): Promise<void> {
    try {
      this.rdbStore = await relationalStore.getRdbStore(context, STORE_CONFIG);
      await this.rdbStore.executeSql(SQL_CREATE_TABLE);
      await this.rdbStore.executeSql(SQL_CREATE_DEL);
      for (const sql of SQL_MIGRATE) {
        try {
          await this.rdbStore.executeSql(sql);
        } catch (e) {
          // 列已存在，正常忽略
        }
      }
      // 老记录没有 client_uuid，补一个，保证能参与同步
      await this.backfillUuids();
      console.info('RecordDatabase: 数据库初始化成功');
    } catch (err) {
      console.error(`RecordDatabase: 数据库初始化失败, ${JSON.stringify(err)}`);
      throw new Error('数据库初始化失败');
    }
  }

  /** 给历史记录补 client_uuid */
  private async backfillUuids(): Promise<void> {
    if (!this.rdbStore) {
      return;
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.beginWrap().equalTo('client_uuid', '').or().isNull('client_uuid').endWrap();
    const rows: Record[] = await this.executeQuery(predicates);
    for (const r of rows) {
      const bucket: relationalStore.ValuesBucket = { 'client_uuid': this.newUuid() };
      const p: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_NAME);
      p.equalTo('id', r.id);
      await this.rdbStore.update(bucket, p);
    }
    if (rows.length > 0) {
      console.info(`RecordDatabase: 已为 ${rows.length} 条历史记录补齐 client_uuid`);
    }
  }

  private newUuid(): string {
    try {
      return util.generateRandomUUID(false);
    } catch (e) {
      // 兜底：时间戳 + 随机数
      return `u${Date.now().toString(36)}${Math.floor(Math.random() * 1e9).toString(36)}`;
    }
  }

  /**
   * 写库前校验：金额必须有限且 >= 0，分类/日期非空，类型只能是 income/expense。
   * 不合法直接抛错，调用方（记账页）会 catch 并 toast，不会把脏数据写进库。
   */
  private static validateRecord(record: InsertRecord): void {
    if (!Number.isFinite(record.amount) || record.amount < 0) {
      throw new Error('金额无效');
    }
    if (record.type !== 'income' && record.type !== 'expense') {
      throw new Error('类型无效');
    }
    if (record.category === undefined || record.category === null ||
      record.category.trim().length === 0) {
      throw new Error('分类为空');
    }
    if (record.date === undefined || record.date === null || record.date.trim().length === 0) {
      throw new Error('日期为空');
    }
  }

  /** 远端下发的记录只做校验，不抛错：不合法返回 true，调用方记 'skipped' */
  private static isInvalidRemote(payload: InsertRecord): boolean {
    try {
      RecordDatabase.validateRecord(payload);
      return false;
    } catch (e) {
      return true;
    }
  }

  async insertRecord(record: InsertRecord): Promise<number> {
    if (!this.rdbStore) {
      throw new Error('数据库未初始化');
    }
    RecordDatabase.validateRecord(record);
    try {
      const uuid: string = record.clientUuid !== undefined && record.clientUuid !== null &&
        record.clientUuid.length > 0 ? record.clientUuid : this.newUuid();
      const valueBucket: relationalStore.ValuesBucket = {
        'amount': record.amount,
        'type': record.type,
        'category': record.category,
        'note': record.note,
        'detail': record.detail,
        'date': record.date,
        'timestamp': record.timestamp,
        'client_uuid': uuid,
        'remote_id': record.remoteId,
        'dirty': 1
      };
      const rowId: number = await this.rdbStore.insert(TABLE_NAME, valueBucket);
      console.info(`RecordDatabase: 插入记录成功, rowId=${rowId}`);
      return rowId;
    } catch (err) {
      console.error(`RecordDatabase: 插入记录失败, ${JSON.stringify(err)}`);
      throw new Error('插入记录失败');
    }
  }

  async updateRecord(id: number, record: InsertRecord): Promise<void> {
    if (!this.rdbStore) {
      throw new Error('数据库未初始化');
    }
    RecordDatabase.validateRecord(record);
    const valueBucket: relationalStore.ValuesBucket = {
      'amount': record.amount,
      'type': record.type,
      'category': record.category,
      'note': record.note,
      'detail': record.detail,
      'date': record.date,
      'timestamp': record.timestamp,
      'dirty': 1
    };
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('id', id);
    try {
      const rows: number = await this.rdbStore.update(valueBucket, predicates);
      if (rows <= 0) {
        // 记录已被删除（同步拉取 / 另一入口）：不能报假成功，修改没有落到任何记录上
        throw new Error('记录已不存在');
      }
      console.info(`RecordDatabase: 更新记录成功, id=${id}`);
    } catch (err) {
      const e = err as Error;
      if (e.message === '记录已不存在') {
        throw new Error('记录已不存在');
      }
      console.error(`RecordDatabase: 更新记录失败, ${JSON.stringify(err)}`);
      throw new Error('更新记录失败');
    }
  }

  async getRecordById(id: number): Promise<Record | null> {
    if (!this.rdbStore) {
      throw new Error('数据库未初始化');
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('id', id);
    const records: Record[] = await this.executeQuery(predicates);
    return records.length > 0 ? records[0] : null;
  }

  async getRecordByUuid(uuid: string): Promise<Record | null> {
    if (!this.rdbStore) {
      throw new Error('数据库未初始化');
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('client_uuid', uuid);
    const records: Record[] = await this.executeQuery(predicates);
    return records.length > 0 ? records[0] : null;
  }

  async getRecordByRemoteId(remoteId: number): Promise<Record | null> {
    if (!this.rdbStore || remoteId <= 0) {
      return null;
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('remote_id', remoteId);
    const records: Record[] = await this.executeQuery(predicates);
    return records.length > 0 ? records[0] : null;
  }

  /**
   * 删除记录：本地立即删，同时在待删表里记一笔墓碑，
   * 等下次同步时通知服务端删除。
   *
   * v13：只要有 client_uuid 就写墓碑，不再要求 remote_id>0。
   * 新记录推送超时但服务端其实已落库时，本地 remote_id 还是 0，
   * 旧逻辑不写墓碑，下一轮拉取会把已删记录复活。服务端按 uuid
   * 幂等删除，从没落库的回 noop，墓碑照样能清掉。
   * 墓碑写失败（非重复）时中止删除并抛错，避免本地删了、
   * 服务端永远不知道的孤儿。
   */
  async deleteRecord(id: number): Promise<void> {
    if (!this.rdbStore) {
      throw new Error('数据库未初始化');
    }
    const target: Record | null = await this.getRecordById(id);
    // v20 审计修复：只有本次新建的墓碑才可回滚（删除失败/记录已不存在时清掉，
    // 否则残留墓碑会在下次同步时误删服务端记录，而本地这条并未被删掉）
    let tombstoneNew: boolean = false;
    let tombstoneUuid: string = '';
    let tombstoneRid: number = 0;
    if (target) {
      const uuid: string = target.clientUuid !== undefined && target.clientUuid !== null ?
        target.clientUuid : '';
      const rid: number = target.remoteId !== undefined && target.remoteId !== null ?
        target.remoteId : 0;
      if (uuid.length > 0 || rid > 0) {
        const existed: boolean = await this.hasPendingDelete(uuid, rid);
        await this.addPendingDelete(uuid, rid);
        tombstoneNew = !existed;
        tombstoneUuid = uuid;
        tombstoneRid = rid;
      }
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('id', id);
    try {
      const rows: number = await this.rdbStore.delete(predicates);
      if (rows <= 0) {
        // 记录已经不在了：如实告知，而不是报「删除成功」
        throw new Error('记录已不存在');
      }
      console.info(`RecordDatabase: 删除记录成功, id=${id}`);
    } catch (err) {
      if (tombstoneNew) {
        try {
          await this.removePendingDelete(tombstoneUuid, tombstoneRid);
        } catch (rollbackErr) {
          console.error(`RecordDatabase: 回滚待删墓碑失败, ${JSON.stringify(rollbackErr)}`);
        }
      }
      const e = err as Error;
      if (e.message === '记录已不存在') {
        throw new Error('记录已不存在');
      }
      console.error(`RecordDatabase: 删除记录失败, ${JSON.stringify(err)}`);
      throw new Error('删除记录失败');
    }
  }

  // ---------- 分类维护跟随更新 ----------
  // 记录以名字字符串存分类/明细。分类页改名/换项目/改收支后，
  // 本地历史记录必须跟随改名并标 dirty，否则新旧两堆、筛选筛不到，
  // 且编辑旧记录同步时旧名还会被推回服务端「复活」。

  /** 项目改名：本地记录的 category 跟随，并标脏待推送。返回受影响条数 */
  async renameCategoryInRecords(oldName: string, newName: string): Promise<number> {
    if (!this.rdbStore || oldName.length === 0 || newName.length === 0 || oldName === newName) {
      return 0;
    }
    const bucket: relationalStore.ValuesBucket = { 'category': newName, 'dirty': 1 };
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('category', oldName);
    const rows: number = await this.rdbStore.update(bucket, predicates);
    console.info(`RecordDatabase: 项目改名跟随 ${oldName} -> ${newName}, ${rows} 条`);
    return rows;
  }

  /** 项目改收支：该项目下 type 不一致的记录跟随，并标脏。返回受影响条数 */
  async changeCategoryTypeInRecords(category: string, newType: 'income' | 'expense'): Promise<number> {
    if (!this.rdbStore || category.length === 0) {
      return 0;
    }
    const bucket: relationalStore.ValuesBucket = { 'type': newType, 'dirty': 1 };
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('category', category);
    predicates.notEqualTo('type', newType);
    const rows: number = await this.rdbStore.update(bucket, predicates);
    console.info(`RecordDatabase: 项目改收支跟随 ${category} -> ${newType}, ${rows} 条`);
    return rows;
  }

  /**
   * 明细改名 / 换项目：匹配「旧项目 + 旧明细」的记录跟随到新组合，并标脏。
   * 同名明细挂在别的项目下不受影响（明细唯一性是项目+明细组合）。
   * 返回受影响条数。
   */
  async renameDetailInRecords(oldProject: string, oldDetail: string,
    newProject: string, newDetail: string): Promise<number> {
    if (!this.rdbStore || oldProject.length === 0 || oldDetail.length === 0 ||
      newProject.length === 0 || newDetail.length === 0) {
      return 0;
    }
    if (oldProject === newProject && oldDetail === newDetail) {
      return 0;
    }
    const bucket: relationalStore.ValuesBucket = {
      'category': newProject,
      'detail': newDetail,
      'dirty': 1
    };
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('category', oldProject);
    predicates.equalTo('detail', oldDetail);
    const rows: number = await this.rdbStore.update(bucket, predicates);
    console.info(`RecordDatabase: 明细跟随 ${oldProject}/${oldDetail} -> ${newProject}/${newDetail}, ${rows} 条`);
    return rows;
  }

  /** 使用某项目名的本地记录条数（删除项目前提示影响范围） */
  async countRecordsByCategory(category: string): Promise<number> {
    if (!this.rdbStore || category.length === 0) {
      return 0;
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('category', category);
    const set: relationalStore.ResultSet =
      await this.rdbStore.query(predicates, ['id']);
    try {
      const n: number = set.rowCount;
      return n > 0 ? n : 0;
    } finally {
      set.close();
    }
  }

  /** 使用某「项目 + 明细」组合的本地记录条数（删除明细前提示影响范围） */
  async countRecordsByCategoryDetail(category: string, detail: string): Promise<number> {
    if (!this.rdbStore || category.length === 0 || detail.length === 0) {
      return 0;
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('category', category);
    predicates.equalTo('detail', detail);
    const set: relationalStore.ResultSet =
      await this.rdbStore.query(predicates, ['id']);
    try {
      const n: number = set.rowCount;
      return n > 0 ? n : 0;
    } finally {
      set.close();
    }
  }

  async getAllRecords(): Promise<Record[]> {
    if (!this.rdbStore) {
      throw new Error('数据库未初始化');
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.orderByDesc('timestamp');
    return this.executeQuery(predicates);
  }

  async getMonthStats(year: number, month: number): Promise<MonthStats> {
    if (!this.rdbStore) {
      throw new Error('数据库未初始化');
    }
    const stats: MonthStats = new MonthStats();
    if (!Number.isInteger(month) || month < 1 || month > 12) {
      // 月份非法：返回 0，不查库
      return stats;
    }
    const monthStr: string = `${year}-${String(month).padStart(2, '0')}`;

    const incomePredicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    incomePredicates.equalTo('type', 'income');
    incomePredicates.like('date', `${monthStr}%`);
    const incomeRecords: Record[] = await this.executeQuery(incomePredicates);
    const totalIncome: number = incomeRecords.reduce((sum: number, r: Record) => sum + r.amount, 0);

    const expensePredicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    expensePredicates.equalTo('type', 'expense');
    expensePredicates.like('date', `${monthStr}%`);
    const expenseRecords: Record[] = await this.executeQuery(expensePredicates);
    const totalExpense: number = expenseRecords.reduce((sum: number, r: Record) => sum + r.amount, 0);

    // 浮点累加抹零到分，避免 0.1 + 0.2 式的尾差进界面
    stats.totalIncome = Math.round(totalIncome * 100) / 100;
    stats.totalExpense = Math.round(totalExpense * 100) / 100;
    return stats;
  }

  async queryByMonth(year: number, month: number): Promise<Record[]> {
    if (!this.rdbStore) {
      throw new Error('数据库未初始化');
    }
    const monthStr: string = `${year}-${String(month).padStart(2, '0')}`;
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.like('date', `${monthStr}%`);
    predicates.orderByDesc('timestamp');
    return this.executeQuery(predicates);
  }

  async queryByTypeAndMonth(type: 'income' | 'expense', year: number, month: number): Promise<Record[]> {
    if (!this.rdbStore) {
      throw new Error('数据库未初始化');
    }
    const monthStr: string = `${year}-${String(month).padStart(2, '0')}`;
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('type', type);
    predicates.like('date', `${monthStr}%`);
    return this.executeQuery(predicates);
  }

  // ---------- 以下为同步支撑 ----------

  /** 待推送的记录（本地新增或改过的） */
  async getDirtyRecords(): Promise<Record[]> {
    if (!this.rdbStore) {
      throw new Error('数据库未初始化');
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('dirty', 1);
    predicates.orderByAsc('timestamp');
    return this.executeQuery(predicates);
  }

  /** 待通知服务端删除的项 */
  async getPendingDeletes(): Promise<PendingDelete[]> {
    if (!this.rdbStore) {
      return [];
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(DEL_TABLE);
    const resultSet: relationalStore.ResultSet =
      await this.rdbStore.query(predicates, ['client_uuid', 'remote_id']);
    const out: PendingDelete[] = [];
    try {
      while (resultSet.goToNextRow()) {
        out.push({
          clientUuid: resultSet.getString(resultSet.getColumnIndex('client_uuid')),
          remoteId: resultSet.getLong(resultSet.getColumnIndex('remote_id'))
        });
      }
    } finally {
      resultSet.close();
    }
    return out;
  }

  async clearPendingDelete(uuid: string): Promise<void> {
    if (!this.rdbStore) {
      return;
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(DEL_TABLE);
    predicates.equalTo('client_uuid', uuid);
    await this.rdbStore.delete(predicates);
  }

  /**
   * 写一条待删墓碑（已存在同 uuid 时更新 remote_id，不重复）。
   * 写失败抛错，调用方据此中止本地删除，避免孤儿。
   */
  async addPendingDelete(uuid: string, remoteId: number): Promise<void> {
    if (!this.rdbStore) {
      throw new Error('数据库未初始化');
    }
    if (uuid.length === 0 && remoteId <= 0) {
      return;
    }
    const existing: PendingDelete[] = await this.getPendingDeletes();
    for (const p of existing) {
      // uuid 优先；老数据没有 uuid 时按 remote_id 去重，避免每次删除插入重复墓碑
      const sameUuid: boolean = uuid.length > 0 && p.clientUuid === uuid;
      const sameRid: boolean = uuid.length === 0 && remoteId > 0 && p.remoteId === remoteId;
      if (sameUuid || sameRid) {
        if (sameUuid && remoteId > 0 && p.remoteId !== remoteId) {
          const bucket: relationalStore.ValuesBucket = { 'remote_id': remoteId };
          const predicates: relationalStore.RdbPredicates =
            new relationalStore.RdbPredicates(DEL_TABLE);
          predicates.equalTo('client_uuid', uuid);
          await this.rdbStore.update(bucket, predicates);
        }
        return;
      }
    }
    const bucket: relationalStore.ValuesBucket = {
      'client_uuid': uuid,
      'remote_id': remoteId
    };
    await this.rdbStore.insert(DEL_TABLE, bucket);
  }

  /** 是否已有对应墓碑（uuid 优先；无 uuid 的老记录按 remote_id 匹配） */
  private async hasPendingDelete(uuid: string, remoteId: number): Promise<boolean> {
    const all: PendingDelete[] = await this.getPendingDeletes();
    for (const p of all) {
      if (uuid.length > 0) {
        if (p.clientUuid === uuid) {
          return true;
        }
      } else if (remoteId > 0 && p.remoteId === remoteId) {
        return true;
      }
    }
    return false;
  }

  /** 回滚本次新建的墓碑（删本地记录失败或记录已不存在时调用） */
  private async removePendingDelete(uuid: string, remoteId: number): Promise<void> {
    if (!this.rdbStore) {
      return;
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(DEL_TABLE);
    if (uuid.length > 0) {
      predicates.equalTo('client_uuid', uuid);
    } else if (remoteId > 0) {
      predicates.equalTo('remote_id', remoteId);
    } else {
      return;
    }
    await this.rdbStore.delete(predicates);
  }

  /** 待删墓碑条数（轮询判断本地是否有未推送变更） */
  async countPendingDeletes(): Promise<number> {
    const all: PendingDelete[] = await this.getPendingDeletes();
    return all.length;
  }

  /** 推送成功：写回 remote_id 并清脏标记 */
  async markSynced(localId: number, remoteId: number): Promise<void> {
    if (!this.rdbStore) {
      return;
    }
    const bucket: relationalStore.ValuesBucket = { 'remote_id': remoteId, 'dirty': 0 };
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('id', localId);
    await this.rdbStore.update(bucket, predicates);
  }

  /**
   * 推送成功后有条件清脏（v13 修同步途中编辑被清脏丢失）：
   * 只有当前本地内容与推送快照完全一致时才清 dirty；
   * 推送期间用户又改过这条，则只回写 remote_id、保留 dirty，
   * 新编辑下一轮继续推送，不会被服务端旧值覆盖。
   * @returns true 表示已清脏；false 表示内容已变、仍待推送
   */
  async markSyncedIfUnchanged(localId: number, remoteId: number,
    snapshot: Record): Promise<boolean> {
    if (!this.rdbStore) {
      return false;
    }
    const current: Record | null = await this.getRecordById(localId);
    if (current === null) {
      return false;
    }
    const unchanged: boolean =
      Math.round(current.amount * 100) === Math.round(snapshot.amount * 100) &&
      current.type === snapshot.type &&
      current.category === snapshot.category &&
      (current.detail !== undefined && current.detail !== null ? current.detail : '') ===
        (snapshot.detail !== undefined && snapshot.detail !== null ? snapshot.detail : '') &&
      (current.note !== undefined && current.note !== null ? current.note : '') ===
        (snapshot.note !== undefined && snapshot.note !== null ? snapshot.note : '') &&
      current.date === snapshot.date;
    const bucket: relationalStore.ValuesBucket = unchanged ?
      { 'remote_id': remoteId, 'dirty': 0 } : { 'remote_id': remoteId };
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('id', localId);
    await this.rdbStore.update(bucket, predicates);
    return unchanged;
  }

  /**
   * 远端删除对账用：仅当记录此刻仍是干净的已同步记录时才删本地行。
   * 拉取期间用户刚编辑过（dirty=1）的记录绝不删。
   * @returns true 表示已删除
   */
  async deleteSyncedIfClean(localId: number): Promise<boolean> {
    if (!this.rdbStore) {
      return false;
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('id', localId);
    predicates.equalTo('dirty', 0);
    const rows: number = await this.rdbStore.delete(predicates);
    return rows > 0;
  }

  /**
   * 从服务端拉下来的记录写入本地。
   * 策略：本地 dirty=1 的记录不覆盖（本地优先，避免用户刚记的被冲掉）；
   * force=true 仅用于冲突处理——本地版本已另存为冲突副本，
   * 原记录接受远端版本。
   * 匹配顺序 v13 改为 client_uuid 优先、remote_id 辅助，
   * 并在本地 uuid 为空或 srv- 假 uuid 时回写服务端真 uuid。
   * @returns 'inserted' | 'updated' | 'skipped'
   */
  async upsertFromRemote(uuid: string, remoteId: number, payload: InsertRecord,
    force?: boolean): Promise<string> {
    if (!this.rdbStore) {
      return 'skipped';
    }
    // 远端脏数据不入库：金额/分类/日期/类型任一非法直接跳过
    if (RecordDatabase.isInvalidRemote(payload)) {
      return 'skipped';
    }
    let local: Record | null = null;
    if (uuid.length > 0) {
      local = await this.getRecordByUuid(uuid);
    }
    if (local === null && remoteId > 0) {
      local = await this.getRecordByRemoteId(remoteId);
    }
    if (local) {
      if (local.dirty === true && force !== true) {
        return 'skipped';
      }
      const localUuid: string = local.clientUuid !== undefined && local.clientUuid !== null ?
        local.clientUuid : '';
      const writeUuid: boolean = uuid.length > 0 &&
        (localUuid.length === 0 || localUuid.startsWith('srv-'));
      const bucket: relationalStore.ValuesBucket = writeUuid ? {
        'amount': payload.amount,
        'type': payload.type,
        'category': payload.category,
        'note': payload.note,
        'detail': payload.detail,
        'date': payload.date,
        'timestamp': payload.timestamp,
        'client_uuid': uuid,
        'remote_id': remoteId,
        'dirty': 0
      } : {
        'amount': payload.amount,
        'type': payload.type,
        'category': payload.category,
        'note': payload.note,
        'detail': payload.detail,
        'date': payload.date,
        'timestamp': payload.timestamp,
        'remote_id': remoteId,
        'dirty': 0
      };
      const predicates: relationalStore.RdbPredicates =
        new relationalStore.RdbPredicates(TABLE_NAME);
      predicates.equalTo('id', local.id);
      await this.rdbStore.update(bucket, predicates);
      return 'updated';
    }
    const bucket: relationalStore.ValuesBucket = {
      'amount': payload.amount,
      'type': payload.type,
      'category': payload.category,
      'note': payload.note,
      'detail': payload.detail,
      'date': payload.date,
      'timestamp': payload.timestamp,
      'client_uuid': uuid.length > 0 ? uuid : `srv-${remoteId}`,
      'remote_id': remoteId,
      'dirty': 0
    };
    await this.rdbStore.insert(TABLE_NAME, bucket);
    return 'inserted';
  }

  /** 本地脏记录条数，用于界面提示 */
  async countDirty(): Promise<number> {
    if (!this.rdbStore) {
      return 0;
    }
    const predicates: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates(TABLE_NAME);
    predicates.equalTo('dirty', 1);
    const set: relationalStore.ResultSet =
      await this.rdbStore.query(predicates, ['id']);
    try {
      const n: number = set.rowCount;
      return n > 0 ? n : 0;
    } finally {
      set.close();
    }
  }

  private async executeQuery(predicates: relationalStore.RdbPredicates): Promise<Record[]> {
    const resultSet: relationalStore.ResultSet =
      await this.rdbStore!.query(predicates, COLUMNS);
    const records: Record[] = [];
    try {
      while (resultSet.goToNextRow()) {
        const remoteId: number = resultSet.getLong(resultSet.getColumnIndex('remote_id'));
        const dirtyInt: number = resultSet.getLong(resultSet.getColumnIndex('dirty'));
        const record: Record = {
          id: resultSet.getLong(resultSet.getColumnIndex('id')),
          amount: resultSet.getDouble(resultSet.getColumnIndex('amount')),
          type: resultSet.getString(resultSet.getColumnIndex('type')) as 'income' | 'expense',
          category: resultSet.getString(resultSet.getColumnIndex('category')),
          note: resultSet.getString(resultSet.getColumnIndex('note')),
          detail: resultSet.getString(resultSet.getColumnIndex('detail')),
          date: resultSet.getString(resultSet.getColumnIndex('date')),
          timestamp: resultSet.getLong(resultSet.getColumnIndex('timestamp')),
          clientUuid: resultSet.getString(resultSet.getColumnIndex('client_uuid')),
          remoteId: remoteId,
          dirty: dirtyInt === 1
        };
        records.push(record);
      }
    } finally {
      resultSet.close();
    }
    return records;
  }
}
