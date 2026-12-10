import { fileIo, picker } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { Record } from '../model/RecordModel';
import { RecordDatabase } from '../database/RecordDatabase';

/**
 * 数据导出工具
 * 支持 CSV 文件生成与保存
 */
export class ExportUtil {
  private static db: RecordDatabase = RecordDatabase.getInstance();

  /**
   * CSV 转义：字段含 , " \n \r 之一才加引号，内部引号翻倍；
   * 其余原样输出，避免无意义引号。
   */
  private static escapeCsv(value: string): string {
    const v: string = value !== undefined && value !== null ? value : '';
    if (v.includes(',') || v.includes('"') || v.includes('\n') || v.includes('\r')) {
      return `"${v.replace(/"/g, '""')}"`;
    }
    return v;
  }

  /**
   * 读取所有记录，生成 CSV 字符串
   * 无记录时返回只有表头的 CSV（而不是空串，调用方直接保存也有内容）
   */
  static async buildCSVContent(): Promise<string> {
    const records: Record[] = await ExportUtil.db.getAllRecords();
    // BOM 保证 Excel 正确识别 UTF-8
    const bom: string = '\uFEFF';
    const header: string = '日期,类型,分类,明细,金额,备注';
    if (records.length === 0) {
      return bom + header;
    }
    const rows: string[] = records.map(r => {
      const typeLabel: string = r.type === 'income' ? '收入' : '支出';
      const detail: string = r.detail !== undefined && r.detail !== null ? r.detail : '';
      const note: string = r.note !== undefined && r.note !== null ? r.note : '';
      // 金额非法（NaN/Infinity）写 0.00，不让脏数据污染整列
      const amountText: string = Number.isFinite(r.amount) ? r.amount.toFixed(2) : '0.00';
      return `${ExportUtil.escapeCsv(r.date)},${typeLabel},${ExportUtil.escapeCsv(r.category)},` +
        `${ExportUtil.escapeCsv(detail)},${amountText},${ExportUtil.escapeCsv(note)}`;
    });
    return bom + header + '\n' + rows.join('\n');
  }

  /**
   * 将文本内容通过 DocumentViewPicker 保存到用户选择的目录
   * @returns true 表示保存成功
   */
  static async saveTextFile(
    context: common.UIAbilityContext,
    content: string,
    defaultName: string
  ): Promise<boolean> {
    try {
      // 写入沙箱临时文件
      const tmpPath: string = `${context.tempDir}/export_${Date.now()}_${defaultName}`;
      const tmpFile: fileIo.File = fileIo.openSync(tmpPath,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(tmpFile.fd, content);
      } catch (e) {
        // 写失败不留半截临时文件
        try {
          fileIo.unlinkSync(tmpPath);
        } catch (ignored) {
        }
        // ArkTS 要求具名 Error 重抛，不能直接 throw e（API 20 编译错误，v2 合并时已修过同类问题）
        throw new Error(`导出写临时文件失败: ${String(e)}`);
      } finally {
        fileIo.closeSync(tmpFile);
      }

      // 弹出保存选择器
      const saveOptions: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
      saveOptions.newFileNames = [defaultName];
      const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
      const uris: string[] = await docPicker.save(saveOptions);
      if (uris.length === 0) {
        fileIo.unlinkSync(tmpPath);
        return false;
      }

      // 复制临时文件到目标
      const destUri: string = uris[0];
      const srcFile: fileIo.File = fileIo.openSync(tmpPath, fileIo.OpenMode.READ_ONLY);
      const destFile: fileIo.File = fileIo.openSync(destUri,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try {
        const stat = fileIo.statSync(tmpPath);
        const buf: ArrayBuffer = new ArrayBuffer(stat.size);
        fileIo.readSync(srcFile.fd, buf);
        fileIo.writeSync(destFile.fd, buf);
      } finally {
        // 两边句柄一定关掉，临时文件一定删掉（成功/失败都一样）
        try {
          fileIo.closeSync(srcFile);
        } catch (ignored) {
        }
        try {
          fileIo.closeSync(destFile);
        } catch (ignored) {
        }
        try {
          fileIo.unlinkSync(tmpPath);
        } catch (ignored) {
        }
      }
      return true;
    } catch (e) {
      console.error(`文件保存失败: ${JSON.stringify(e)}`);
      return false;
    }
  }
}
