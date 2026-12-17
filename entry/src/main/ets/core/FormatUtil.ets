// ArkSpeed 核心工具 - 展示格式化与脱敏（设计文档 §6.3 / §9.4）
// FR-0303 速度显示规则；FR-0203 文件名非法字符；NFR-08 凭据脱敏
export class FormatUtil {
  // 字节大小格式化：< 1024 显示 B；< 1MiB 显示 KB；否则 MB/GB
  static formatBytes(bytes: number): string {
    if (bytes < 0) {
      return '未知大小';
    }
    if (bytes < 1024) {
      return `${bytes} B`;
    }
    const kb = bytes / 1024;
    if (kb < 1024) {
      return `${FormatUtil.trimNum(kb)} KB`;
    }
    const mb = kb / 1024;
    if (mb < 1024) {
      return `${FormatUtil.trimNum(mb)} MB`;
    }
    return `${FormatUtil.trimNum(mb / 1024)} GB`;
  }

  // 速度格式化（FR-0303）：< 1024 KB/s 整数；≥ 1024 KB/s → MB/s 保留 1 位小数
  static formatSpeed(bps: number): string {
    if (bps < 1024) {
      return `${Math.max(0, Math.floor(bps))} B/s`;
    }
    const kbps = bps / 1024;
    if (kbps < 1024) {
      return `${Math.floor(kbps)} KB/s`;
    }
    return `${(kbps / 1024).toFixed(1)} MB/s`;
  }

  // 剩余时间格式化：3661s → 「1小时1分1秒」
  static formatRemain(seconds: number): string {
    if (!isFinite(seconds) || seconds < 0) {
      return '--';
    }
    const s = Math.floor(seconds % 60);
    const m = Math.floor(seconds / 60) % 60;
    const h = Math.floor(seconds / 3600);
    if (h > 0) {
      return `${h}小时${m}分${s}秒`;
    }
    if (m > 0) {
      return `${m}分${s}秒`;
    }
    return `${s}秒`;
  }

  // 剩余秒数估算：速度 <= 0 或大小未知 → Infinity
  static remainSeconds(receivedBytes: number, totalBytes: number, speedBps: number): number {
    if (totalBytes < 0 || speedBps <= 0) {
      return Infinity;
    }
    return (totalBytes - receivedBytes) / speedBps;
  }

  // URL 凭据脱敏（NFR-08 / §9.4）：scheme://user:pass@host → scheme://***@host
  static sanitize(url: string): string {
    const schemeEnd = url.indexOf('://');
    if (schemeEnd < 0) {
      return url;
    }
    const rest = url.substring(schemeEnd + 3);
    const atIdx = rest.lastIndexOf('@');
    if (atIdx <= 0) {
      return url;
    }
    const hostPart = rest.substring(atIdx);
    return `${url.substring(0, schemeEnd + 3)}***${hostPart}`;
  }

  // 文件名非法字符判定（FR-0203）：/ \ 空字符
  static isInvalidFileName(name: string): boolean {
    if (name.length === 0) {
      return true;
    }
    return name.includes('/') || name.includes('\\') || name.includes('\0');
  }

  // 同名后缀规划（FR-0207）：a.zip → a(1).zip → a(2).zip
  // existCheck：文件存在性判定回调
  static async dedupeName(baseName: string, dir: string,
    existCheck: (path: string) => Promise<boolean>): Promise<string> {
    const dotIdx = baseName.lastIndexOf('.');
    const stem = dotIdx > 0 ? baseName.substring(0, dotIdx) : baseName;
    const ext = dotIdx > 0 ? baseName.substring(dotIdx) : '';
    let candidate = baseName;
    let counter = 1;
    while (await existCheck(`${dir}/${candidate}`)) {
      candidate = `${stem}(${counter})${ext}`;
      counter++;
      if (counter > 9999) {
        return `${stem}_${Date.now()}${ext}`;
      }
    }
    return candidate;
  }

  private static trimNum(v: number): string {
    if (v >= 100) {
      return `${Math.floor(v)}`;
    }
    return v.toFixed(1).replace(/\.0$/, '');
  }
}