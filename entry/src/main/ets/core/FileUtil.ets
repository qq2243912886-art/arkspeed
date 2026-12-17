// ArkSpeed 核心 - 文件工具（设计文档 §5.9 统一断点续传布局）
// 临时分块文件：.arkspeed_part-{taskId}-{index}；完成后按序合并改名
import { fileIo as fs } from '@kit.CoreFileKit';

export class FileUtil {
  // 临时 part 文件路径
  static partPath(savePath: string, taskId: string, index: number): string {
    return `${savePath}/.arkspeed_part-${taskId}-${index}`;
  }

  // 最终文件路径
  static finalPath(savePath: string, name: string): string {
    return `${savePath}/${name}`;
  }

  // part 文件实际长度（用于 FR-1105 断点修正）；不存在返回 0
  static fileSize(path: string): number {
    try {
      const stat = fs.statSync(path);
      return stat.size;
    } catch (e) {
      return 0;
    }
  }

  // 文件存在性
  static exists(path: string): boolean {
    try {
      fs.accessSync(path);
      return true;
    } catch (e) {
      return false;
    }
  }

  // 打开/创建写入句柄（截断由调用方决定）
  static openWrite(path: string, truncate: boolean): number {
    if (truncate) {
      return fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    }
    return fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
  }

  // 在指定偏移写入（pwrite 语义）
  static writeAt(fd: number, offset: number, data: ArrayBuffer): void {
    fs.writeSync(fd, data, { offset: offset, length: data.byteLength });
  }

  // 在指定偏移截断文件到 len（断点修正）
  static truncate(path: string, len: number): boolean {
    try {
      const fd = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      try {
        fs.truncateSync(fd, len);
        return true;
      } finally {
        fs.closeSync(fd);
      }
    } catch (e) {
      return false;
    }
  }

  // 按序合并 part 文件 → 最终文件（返回合并字节数）
  static mergeParts(savePath: string, taskId: string, partCount: number,
    finalFile: string): number {
    const outFd = fs.openSync(finalFile, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE |
      fs.OpenMode.TRUNC);
    let total = 0;
    try {
      for (let i = 0; i < partCount; i++) {
        const part = FileUtil.partPath(savePath, taskId, i);
        const inFd = fs.openSync(part, fs.OpenMode.READ_ONLY);
        try {
          const buf = new ArrayBuffer(1024 * 512);
          while (true) {
            const readLen = fs.readSync(inFd, buf);
            if (readLen <= 0) {
              break;
            }
            fs.writeSync(outFd, buf, { length: readLen });
            total += readLen;
          }
        } finally {
          fs.closeSync(inFd);
        }
      }
    } finally {
      fs.closeSync(outFd);
    }
    return total;
  }

  // 清理任务的 part 文件
  static cleanParts(savePath: string, taskId: string, partCount: number): void {
    for (let i = 0; i < partCount; i++) {
      const part = FileUtil.partPath(savePath, taskId, i);
      try {
        fs.unlinkSync(part);
      } catch (e) {
        // 忽略
      }
    }
  }

  // 删除任意文件（安全吞错）
  static remove(path: string): void {
    try {
      fs.unlinkSync(path);
    } catch (e) {
      // 忽略
    }
  }

  // 确保目录存在
  static ensureDir(path: string): boolean {
    try {
      fs.mkdirSync(path, true);
      return true;
    } catch (e) {
      return FileUtil.exists(path);
    }
  }
}