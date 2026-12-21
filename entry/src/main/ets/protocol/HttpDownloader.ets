// ArkSpeed 协议层 - HTTP/HTTPS 多连接分段下载器（设计文档 §5.2，FR-0501~0510）
// probe（HEAD → GET Range 0-0 降级）→ 分段规划（并发闸门）→ 流式写盘 → 重试退避 → 合并
import http from '@ohos.net.http';
import { fileIo as fs } from '@kit.CoreFileKit';
import { DownloadTask } from '../model/DownloadTask';
import { ChunkInfo } from '../model/ChunkInfo';
import { BaseDownloader } from './IDownloader';
import { ChunkKind, ChunkStatus, TaskStatus, AppErrCode, LogEvent, LogLevel } from '../model/TaskEnums';
import { AppError } from '../model/AppError';
import { FileUtil } from '../core/FileUtil';
import { FormatUtil } from '../core/FormatUtil';
import { makeHttpExt } from '../model/ProtocolExt';
import { TaskLog } from '../model/TaskLog';

const CHUNK_MIN_SIZE = 1024 * 1024; // 分段下限 1 MiB
const RETRY_DELAYS_MS = [1000, 2000, 4000]; // FR-0504 退避

export interface HttpProbeOutcome {
  acceptRanges: boolean;
  contentLength: number;
  fileName: string;
}

interface AbortFlag {
  value: boolean;
}

// arkts-limited-throw：仅允许抛 Error 系类型
function toError(e: Object): Error {
  if (e instanceof Error) {
    return e;
  }
  return new Error(JSON.stringify(e));
}

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: (v: void) => void) => {
    setTimeout(() => {
      resolve();
    }, ms);
  });
}

function headerField(header: Object, key: string): string {
  const map = header as Record<string, Object>;
  const direct = map[key];
  if (direct !== undefined && direct !== null) {
    return String(direct);
  }
  const lowerKey = key.toLowerCase();
  const lower = map[lowerKey];
  if (lower !== undefined && lower !== null) {
    return String(lower);
  }
  for (const k of Object.keys(map)) {
    if (k.toLowerCase() === lowerKey) {
      const value = map[k];
      if (value !== undefined && value !== null) {
        return String(value);
      }
    }
  }
  return '';
}

function extractFileName(contentDisposition: string): string {
  const starMatch = /filename\*\s*=\s*([^;]+)/i.exec(contentDisposition);
  if (starMatch !== null) {
    const v = starMatch[1].trim();
    const quoteIdx = v.indexOf("''");
    const encoded = quoteIdx >= 0 ? v.substring(quoteIdx + 2) : v;
    try {
      return decodeURIComponent(encoded.replace(/^"|"$/g, ''));
    } catch (err) {
      return encoded.replace(/^"|"$/g, '');
    }
  }
  const plain = /filename\s*=\s*"?([^";]+)"?/i.exec(contentDisposition);
  return plain !== null ? plain[1].trim() : '';
}

export class HttpDownloader extends BaseDownloader {
  private perTaskConcurrency: number;
  private requesters: Map<number, http.HttpRequest> = new Map(); // chunk index → 请求

  constructor(task: DownloadTask, perTaskConcurrency: number) {
    super(task);
    this.perTaskConcurrency = Math.max(1, Math.min(16, perTaskConcurrency));
  }

  // —— 元数据探测（FR-0107/0108 复用，R-01 三级降级）——
  async probe(): Promise<HttpProbeOutcome> {
    const outcome: HttpProbeOutcome = { acceptRanges: false, contentLength: -1, fileName: '' };
    // 1. HEAD：仅用于文件名与初步长度（不据此判定 Range 支持）
    const headOptions: http.HttpRequestOptions = {
      method: http.RequestMethod.HEAD,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 15000,
      readTimeout: 15000,
      usingCache: false,
    };
    try {
      const req = http.createHttp();
      try {
        const resp: http.HttpResponse = await req.request(this.task.url, headOptions);
        if (resp.responseCode >= 200 && resp.responseCode < 300) {
          const cl = headerField(resp.header, 'Content-Length');
          if (cl.length > 0) {
            const n = parseInt(cl, 10);
            if (!isNaN(n) && n > 0) {
              outcome.contentLength = n;
            }
          }
          const cd = headerField(resp.header, 'Content-Disposition');
          outcome.fileName = cd.length > 0 ? extractFileName(cd) : this.task.name;
        }
      } finally {
        req.destroy();
      }
    } catch (err) {
      // HEAD 失败 → 继续 Range 测试
    }

    // 2. GET Range: bytes=0-0（实测 Range 是否生效；206 → 支持 Range；Content-Range 提取总长）
    const rangeOptions: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      header: { 'Range': 'bytes=0-0' } as Record<string, string>,
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      connectTimeout: 15000,
      readTimeout: 15000,
      usingCache: false,
    };
    try {
      const req = http.createHttp();
      try {
        const resp: http.HttpResponse = await req.request(this.task.url, rangeOptions);
        if (resp.responseCode === 206) {
          outcome.acceptRanges = true;
          const cr = headerField(resp.header, 'Content-Range');
          const m = /bytes\s+\d+-\d+\/(\d+)/.exec(cr);
          if (m !== null) {
            const n = parseInt(m[1], 10);
            if (!isNaN(n) && n > 0) {
              outcome.contentLength = n;
            }
          }
        } else if (resp.responseCode >= 200 && resp.responseCode < 300) {
          outcome.acceptRanges = false;
          const cl = headerField(resp.header, 'Content-Length');
          if (cl.length > 0) {
            const n = parseInt(cl, 10);
            if (!isNaN(n) && n > 0) {
              outcome.contentLength = n;
            }
          }
        }
        return outcome;
      } finally {
        req.destroy();
      }
    } catch (err) {
      return outcome;
    }
  }

  // —— 主流程 ——
  async start(): Promise<void> {
    this.pauseRequested = false;
    const probe = await this.probe();
    if (this.pauseRequested || this.destroyed) {
      return;
    }
    this.task.protocolExt = makeHttpExt(probe.contentLength, probe.acceptRanges);
    if (probe.fileName.length > 0 && this.task.name.length === 0) {
      this.task.name = probe.fileName;
    }
    this.task.totalBytes = probe.contentLength;
    this.task.recalcProgress();

    if (!probe.acceptRanges || probe.contentLength <= 0) {
      // 降级单连接顺序下载（FR-0502），不产生分段记录
      await this.runSingleConnection();
      return;
    }

    // 分段规划（FR-0501）：N = min(并发数, max(1, ceil(size/1MiB)))
    const size = probe.contentLength;
    const nChunks = Math.min(this.perTaskConcurrency,
      Math.max(1, Math.ceil(size / CHUNK_MIN_SIZE)));
    const chunkSize = Math.floor(size / nChunks);
    this.task.chunks = [];
    for (let i = 0; i < nChunks; i++) {
      const start = i * chunkSize;
      const end = i === nChunks - 1 ? size - 1 : (i + 1) * chunkSize - 1;
      const chunk = new ChunkInfo(i, ChunkKind.RANGE, start, end);
      // 断点续传：以本地 part 文件实际长度修正偏移（FR-1105）
      const partLen = FileUtil.fileSize(FileUtil.partPath(this.task.savePath, this.task.id, i));
      if (partLen > 0 && partLen < end - start + 1) {
        chunk.downloaded = partLen;
      } else if (partLen >= end - start + 1) {
        chunk.downloaded = end - start + 1;
        chunk.status = ChunkStatus.DONE;
      }
      this.task.chunks.push(chunk);
    }
    this.task.receivedBytes = this.task.chunks.reduce((acc: number, c: ChunkInfo): number =>
      acc + c.downloaded, 0);
    this.task.recalcProgress();
    this.emit('chunks');

    // 并发闸门：活跃连接数 ≤ perTaskConcurrency（NFR-03）
    const pending = this.task.chunks.filter((c: ChunkInfo): boolean => c.status !== ChunkStatus.DONE);
    let cursor = 0;
    const runNext = async (): Promise<void> => {
      while (cursor < pending.length && !this.pauseRequested && !this.destroyed) {
        const chunk = pending[cursor++];
        try {
          await this.runChunk(chunk);
        } catch (err) {
          if (!this.pauseRequested && !this.destroyed) {
            throw toError(err);
          }
        }
      }
    };
    const runners: Promise<void>[] = [];
    for (let i = 0; i < this.perTaskConcurrency; i++) {
      const p = runNext().catch((err: Object) => {
        if (!this.pauseRequested && !this.destroyed) {
          throw toError(err);
        }
      });
      runners.push(p);
    }
    await Promise.all(runners);

    if (this.pauseRequested || this.destroyed) {
      return; // pause 路径：状态由 pause() 设置
    }

    // 长度校验（FR-0509）
    const totalWritten = this.task.chunks.reduce((acc: number, c: ChunkInfo): number => acc + c.downloaded, 0);
    if (totalWritten !== size) {
      throw new AppError(AppErrCode.E_SIZE_CHECK, '文件大小校验失败',
        `written=${totalWritten} expect=${size}`);
    }
    await this.mergeAndComplete(nChunks);
  }

  // 单分块执行 + 重试退避（FR-0504：1s/2s/4s ≤3 次；4xx 不重试 FR-0508）
  private async runChunk(chunk: ChunkInfo): Promise<void> {
    while (!this.pauseRequested && !this.destroyed) {
      chunk.status = ChunkStatus.RUNNING;
      try {
        await this.downloadChunk(chunk);
        chunk.status = ChunkStatus.DONE;
        this.emit('chunks');
        return;
      } catch (err) {
        if (this.pauseRequested || this.destroyed) {
          return;
        }
        if (err instanceof AppError && ((err as AppError).code === AppErrCode.E_HTTP_STATUS ||
          (err as AppError).code === AppErrCode.E_SSL)) {
          chunk.status = ChunkStatus.FAILED;
          this.failTask(err as AppError);
          throw err;
        }
        chunk.retryCount++;
        chunk.lastError = `${JSON.stringify(err)}`;
        if (chunk.retryCount > RETRY_DELAYS_MS.length) {
          chunk.status = ChunkStatus.FAILED;
          const failure = new AppError(AppErrCode.E_NET, '网络错误，请稍后重试',
            `chunk#${chunk.index} retries exhausted`);
          this.failTask(failure);
          throw failure;
        }
        await this.log(LogLevel.WARN, LogEvent.RETRY,
          `分段 ${chunk.index} 第 ${chunk.retryCount} 次重试`);
        await sleep(RETRY_DELAYS_MS[chunk.retryCount - 1]);
      }
    }
  }

  // 单连接 Range 流式下载（requestInStream + dataReceive 写盘）
  private downloadChunk(chunk: ChunkInfo): Promise<void> {
    return new Promise<void>((resolve: (v: void) => void, reject: (e: Object) => void) => {
      const partPath = FileUtil.partPath(this.task.savePath, this.task.id, chunk.index);
      const requestStart = chunk.downloaded;
      let file: fs.File | null = null;
      try {
        file = FileUtil.openWrite(partPath, requestStart === 0);
      } catch (err) {
        reject(new AppError(AppErrCode.E_FILE, '文件读写失败', `open part failed: ${JSON.stringify(err)}`));
        return;
      }
      const opened: fs.File = file;

      const req = http.createHttp();
      this.requesters.set(chunk.index, req);
      const reqRangeStart = chunk.startByte + requestStart;
      let writeOffset = requestStart;
      const aborted: AbortFlag = { value: false };
      let settled = false;

      const settleReject = (err: Object): void => {
        if (settled) {
          return;
        }
        settled = true;
        reject(err);
      };
      const settleResolve = (): void => {
        if (settled) {
          return;
        }
        settled = true;
        resolve();
      };

      req.on('dataReceive', (data: ArrayBuffer) => {
        if (aborted.value || settled || data.byteLength === 0) {
          return;
        }
        try {
          FileUtil.writeAt(opened, writeOffset, data);
          writeOffset += data.byteLength;
          chunk.downloaded += data.byteLength;
          this.task.receivedBytes += data.byteLength;
          this.task.recalcProgress();
          this.emit('progress');
        } catch (err) {
          aborted.value = true;
          settleReject(new AppError(AppErrCode.E_FILE, '文件读写失败', `write failed: ${JSON.stringify(err)}`));
        }
      });
      req.on('dataEnd', () => {
        FileUtil.close(opened);
        this.requesters.delete(chunk.index);
        if (aborted.value || settled) {
          return;
        }
        if (chunk.endByte >= 0) {
          const expectLen = chunk.endByte - chunk.startByte + 1;
          if (chunk.downloaded > expectLen) {
            settleReject(new AppError(AppErrCode.E_PROTO, '协议错误', `chunk#${chunk.index} overrun`));
            return;
          }
        }
        settleResolve();
      });

      const headers: Record<string, string> = {};
      if (chunk.endByte >= 0) {
        headers['Range'] = `bytes=${reqRangeStart}-${chunk.endByte}`;
      }
      const streamOptions: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: 15000,
        readTimeout: 60000,
        usingCache: false,
      };
      req.requestInStream(this.task.url, streamOptions).then((code: number) => {
        if (code === 206 || code === 200) {
          if (code === 200 && reqRangeStart > chunk.startByte) {
            // 服务器忽略 Range 返回 200 全量 → 从头写入
            chunk.downloaded = 0;
            writeOffset = 0;
          }
          return;
        }
        aborted.value = true;
        try {
          req.destroy();
        } catch (err) {
          // 忽略
        }
        FileUtil.close(opened);
        this.requesters.delete(chunk.index);
        settleReject(new AppError(AppErrCode.E_HTTP_STATUS, `服务器错误（HTTP ${code}）`, `chunk#${chunk.index}`));
      }).catch((err: Object) => {
        aborted.value = true;
        FileUtil.close(opened);
        this.requesters.delete(chunk.index);
        settleReject(new AppError(AppErrCode.E_NET, '网络错误，请稍后重试',
          `chunk#${chunk.index}: ${JSON.stringify(err)}`));
      });
    });
  }

  // 单连接降级路径（FR-0502）
  private async runSingleConnection(): Promise<void> {
    const chunk = new ChunkInfo(0, ChunkKind.RANGE, 0, this.task.totalBytes > 0 ? this.task.totalBytes - 1 : -1);
    const partLen = FileUtil.fileSize(FileUtil.partPath(this.task.savePath, this.task.id, 0));
    if (partLen > 0 && (this.task.totalBytes <= 0 || partLen < this.task.totalBytes)) {
      chunk.downloaded = partLen;
    }
    this.task.receivedBytes = chunk.downloaded;
    this.task.recalcProgress();
    this.task.chunks = [chunk];
    this.emit('chunks');
    let done = false;
    while (!this.pauseRequested && !this.destroyed && !done) {
      try {
        await this.downloadChunk(chunk);
        chunk.status = ChunkStatus.DONE;
        done = true;
      } catch (err) {
        if (this.pauseRequested || this.destroyed) {
          return;
        }
        chunk.retryCount++;
        if (chunk.retryCount > RETRY_DELAYS_MS.length) {
          throw toError(err);
        }
        await sleep(RETRY_DELAYS_MS[chunk.retryCount - 1]);
      }
    }
    if (this.pauseRequested || this.destroyed) {
      return;
    }
    await this.mergeAndComplete(1);
  }

  private async mergeAndComplete(partCount: number): Promise<void> {
    try {
      await this.log(LogLevel.INFO, LogEvent.VERIFY, '全部分段完成，开始合并文件');
      const finalFile = FileUtil.finalPath(this.task.savePath, this.task.name);
      const merged = FileUtil.mergeParts(this.task.savePath, this.task.id, partCount, finalFile);
      if (this.task.totalBytes > 0 && merged !== this.task.totalBytes) {
        FileUtil.remove(finalFile);
        throw new AppError(AppErrCode.E_SIZE_CHECK, '文件大小校验失败',
          `merged=${merged} expect=${this.task.totalBytes}`);
      }
      FileUtil.cleanParts(this.task.savePath, this.task.id, partCount);
      this.task.receivedBytes = merged;
      this.task.recalcProgress();
      await this.log(LogLevel.INFO, LogEvent.VERIFY, `文件合并完成：${FormatUtil.sanitize(this.task.name)}`);
      this.setStatus(TaskStatus.COMPLETED);
    } catch (err) {
      if (err instanceof AppError) {
        throw err;
      }
      throw new AppError(AppErrCode.E_FILE, '文件读写失败', `merge: ${JSON.stringify(err)}`);
    }
  }

  private failTask(err: AppError): void {
    if (this.task.status !== TaskStatus.RUNNING) {
      return;
    }
    this.task.errorMsg = err.messageZh;
    this.setStatus(TaskStatus.FAILED, err.cause);
  }

  private async log(level: LogLevel, event: LogEvent, message: string): Promise<void> {
    this.task.logs.push(new TaskLog(level, event, FormatUtil.sanitize(message)));
    this.emit('log', `${level}:${event}:${message}`);
  }

  async pause(): Promise<void> {
    this.pauseRequested = true;
    // 全连接 abort（FR-0304）
    this.requesters.forEach((req: http.HttpRequest, idx: number) => {
      try {
        req.destroy();
      } catch (err) {
        // 忽略
      }
    });
    this.requesters.clear();
    this.setStatus(TaskStatus.PAUSED);
  }

  async resume(): Promise<void> {
    // 由 TaskEngine 以 pending → running 重新调度（FR-0305）
    this.setStatus(TaskStatus.PENDING);
  }

  async retry(): Promise<void> {
    for (const c of this.task.chunks) {
      if (c.status === ChunkStatus.FAILED) {
        c.retryCount = 0;
        c.status = ChunkStatus.PENDING;
      }
    }
    this.task.errorMsg = '';
    this.setStatus(TaskStatus.PENDING);
  }

  async destroy(): Promise<void> {
    this.destroyed = true;
    this.pauseRequested = true;
    this.requesters.forEach((req: http.HttpRequest) => {
      try {
        req.destroy();
      } catch (err) {
        // 忽略
      }
    });
    this.requesters.clear();
  }
}
