// ArkSpeed 核心 - 文件工具（设计文档 §5.9 统一断点续传布局）
// 临时分块文件：.arkspeed_part-{taskId}-{index}；完成后按序合并改名
// fs API 语义：openSync 返回 File 对象；writeSync/readSync/truncateSync 收 number fd；
// closeSync 收 File（官方 @ohos.file.fs 签名，经云端编译错误反查确认）
import { fileIo as fs, WriteOptions } from '@kit.CoreFileKit';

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
      const stat: fs.Stat = fs.statSync(path);
      return stat.size;
    } catch (err) {
      return 0;
    }
  }

  // 文件存在性
  static exists(path: string): boolean {
    try {
      fs.accessSync(path);
      return true;
    } catch (err) {
      return false;
    }
  }

  // 打开/创建写入句柄（截断由调用方决定）
  static openWrite(path: string, truncate: boolean): fs.File {
    if (truncate) {
      return fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    }
    return fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
  }

  // 在指定偏移写入（pwrite 语义）
  static writeAt(file: fs.File, offset: number, data: ArrayBuffer): void {
    const options: WriteOptions = { offset: offset, length: data.byteLength };
    fs.writeSync(file.fd, data, options);
  }

  // 关闭句柄（安全吞错）
  static close(file: fs.File): void {
    try {
      fs.closeSync(file);
    } catch (err) {
      // 忽略
    }
  }

  // 在指定偏移截断文件到 len（断点修正）
  static truncate(path: string, len: number): boolean {
    try {
      const file: fs.File = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
      try {
        fs.truncateSync(file.fd, len);
        return true;
      } finally {
        fs.closeSync(file);
      }
    } catch (err) {
      return false;
    }
  }

  // 按序合并 part 文件 → 最终文件（返回合并字节数）
  static mergeParts(savePath: string, taskId: string, partCount: number,
    finalFile: string): number {
    const outFile: fs.File = fs.openSync(finalFile, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE |
      fs.OpenMode.TRUNC);
    let total = 0;
    try {
      for (let i = 0; i < partCount; i++) {
        const part = FileUtil.partPath(savePath, taskId, i);
        const inFile: fs.File = fs.openSync(part, fs.OpenMode.READ_ONLY);
        try {
          const buf = new ArrayBuffer(1024 * 512);
          while (true) {
            const readLen = fs.readSync(inFile.fd, buf);
            if (readLen <= 0) {
              break;
            }
            const opts: WriteOptions = { length: readLen };
            fs.writeSync(outFile.fd, buf, opts);
            total += readLen;
          }
        } finally {
          fs.closeSync(inFile);
        }
      }
    } finally {
      fs.closeSync(outFile);
    }
    return total;
  }

  // 同名后缀规划（FR-0207）：a.zip → a(1).zip；existCheck 由调用方注入（可单测）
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

  // 清理任务的 part 文件
  static cleanParts(savePath: string, taskId: string, partCount: number): void {
    for (let i = 0; i < partCount; i++) {
      const part = FileUtil.partPath(savePath, taskId, i);
      try {
        fs.unlinkSync(part);
      } catch (err) {
        // 忽略
      }
    }
  }

  // 删除任意文件（安全吞错）
  static remove(path: string): void {
    try {
      fs.unlinkSync(path);
    } catch (err) {
      // 忽略
    }
  }

  // 确保目录存在
  static ensureDir(path: string): boolean {
    try {
      fs.mkdirSync(path, true);
      return true;
    } catch (err) {
      return FileUtil.exists(path);
    }
  }
}
