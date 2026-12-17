// ArkSpeed 协议层 - HLS 分片下载器（设计文档 §5.4，FR-0701~0708）
// 清单拉取 → 主清单变体选择 → 分片并发下载（闸门）→ 按序合并（FR-0705/0706）
// AES-128 加密 → E_UNSUPPORTED（FR-0703）；直播流 → E_UNSUPPORTED（FR-0704）
import { http } from '@ohos.net.http';
import { fileIo as fs } from '@kit.CoreFileKit';
import { DownloadTask } from '../model/DownloadTask';
import { ChunkInfo } from '../model/ChunkInfo';
import { BaseDownloader } from './IDownloader';
import { ChunkKind, ChunkStatus, TaskStatus, AppErrCode } from '../model/TaskEnums';
import { AppError } from '../model/AppError';
import { FileUtil } from '../core/FileUtil';
import { FormatUtil } from '../core/FormatUtil';
import { LogEvent, LogLevel } from '../model/TaskEnums';
import { makeHlsExt } from '../model/ProtocolExt';
import { HlsParser, isMasterPlaylist, selectBestVariant, parseMediaPlaylist,
  HlsMediaPlaylist } from '../parser/HlsParser';
import { TaskLog } from '../model/TaskLog';

const SEGMENT_CONCURRENCY = 3;
const HLS_TIMEOUT_MS = 15000;

export class HlsDownloader extends BaseDownloader {
  async start(): Promise<void> {
    this.pauseRequested = false;
    this.task.protocolExt = makeHlsExt(this.task.url);

    // 1. 拉取清单（FR-0701）
    let content = await this.fetchText(this.task.url);
    let manifestUrl = this.task.url;

    // 2. 主清单 → 选最高带宽变体（FR-0701；TC-H01）
    if (isMasterPlaylist(content)) {
      const variants = HlsParser.parseMasterPlaylist(content, manifestUrl);
      const best = selectBestVariant(variants);
      if (best === null) {
        throw new AppError(AppErrCode.E_PARSE, '无法识别的链接，请检查格式', 'no variant');
      }
      await this.log(LogLevel.INFO, LogEvent.CONNECT,
        `主清单含 ${variants.length} 个变体，选择带宽 ${best.bandwidth}`);
      manifestUrl = best.url;
      content = await this.fetchText(manifestUrl);
      this.task.protocolExt = { type: 'hls', manifestUrl: manifestUrl,
        variantBandwidth: best.bandwidth, doneSegments: 0, totalSegments: 0,
        cursorIndex: -1, encrypted: false, live: false };
    }

    // 3. 媒体清单解析（FR-0702）
    const media: HlsMediaPlaylist = parseMediaPlaylist(content, manifestUrl);
    if (media.segments.length === 0) {
      throw new AppError(AppErrCode.E_PARSE, '无法识别的链接，请检查格式', 'no segments');
    }

    // 4. 支持/限制检测（FR-0703/0704）
    if (media.encrypted) {
      throw new AppError(AppErrCode.E_UNSUPPORTED, 'HLS 加密流暂不支持', 'AES-128 KEY detected');
    }
    if (media.live) {
      throw new AppError(AppErrCode.E_UNSUPPORTED, '暂不支持直播流', 'no ENDLIST');
    }

    this.task.totalBytes = -1; // 分片总大小未知，仅展示已下载量（FR-0301）
    this.task.protocolExt = { type: 'hls', manifestUrl: manifestUrl,
      variantBandwidth: this.task.protocolExt.type === 'hls' ? this.task.protocolExt.variantBandwidth : 0,
      doneSegments: 0, totalSegments: media.segments.length, cursorIndex: -1,
      encrypted: false, live: false };
    this.task.chunks = media.segments.map((seg, i: number): ChunkInfo => {
      return new ChunkInfo(i, ChunkKind.SEGMENT, seg.startByte, seg.endByte, seg.url);
    });
    this.emit('chunks');
    await this.log(LogLevel.INFO, LogEvent.CONNECT, `媒体清单解析完成，共 ${media.segments.length} 个分片`);

    // 5. 分片并发下载（滑动窗口闸门，FR-0706）
    let cursor = 0;
    const runNext = async (): Promise<void> => {
      while (cursor < this.task.chunks.length && !this.pauseRequested && !this.destroyed) {
        const chunk = this.task.chunks[cursor++];
        chunk.status = ChunkStatus.RUNNING;
        try {
          await this.fetchSegment(chunk);
          chunk.status = ChunkStatus.DONE;
          this.task.protocolExt = { type: 'hls', manifestUrl: manifestUrl,
            variantBandwidth: 0, doneSegments: chunk.index + 1, totalSegments: media.segments.length,
            cursorIndex: chunk.index, encrypted: false, live: false };
          this.task.receivedBytes = chunk.index + 1; // 已完成分片数
          this.emit('chunks');
          this.emit('progress');
        } catch (e) {
          chunk.retryCount++;
          if (chunk.retryCount > 3) {
            chunk.status = ChunkStatus.FAILED;
            throw e;
          }
          await sleep(1000 * chunk.retryCount);
          cursor--; // 重试该分片
        }
      }
    };
    const runners: Promise<void>[] = [];
    for (let i = 0; i < SEGMENT_CONCURRENCY; i++) {
      runners.push(runNext().catch((e: Object) => {
        if (!this.pauseRequested && !this.destroyed) {
          throw e;
        }
      }));
    }
    await Promise.all(runners);
    if (this.pauseRequested || this.destroyed) {
      return;
    }

    // 6. 按序合并（FR-0705/0707）
    await this.log(LogLevel.INFO, LogEvent.VERIFY, '全部分片下载完成，开始按序合并');
    const finalFile = FileUtil.finalPath(this.task.savePath, this.task.name);
    const merged = FileUtil.mergeParts(this.task.savePath, this.task.id,
      this.task.chunks.length, finalFile);
    FileUtil.cleanParts(this.task.savePath, this.task.id, this.task.chunks.length);
    this.task.receivedBytes = merged;
    await this.log(LogLevel.INFO, LogEvent.VERIFY,
      `合并完成：${FormatUtil.sanitize(finalFile)}（${merged} 字节）`);
    this.setStatus(TaskStatus.COMPLETED);
  }

  private fetchSegment(chunk: ChunkInfo): Promise<void> {
    return new Promise<void>((resolve: (v: void) => void, reject: (e: Object) => void) => {
      const partPath = FileUtil.partPath(this.task.savePath, this.task.id, chunk.index);
      const req = http.createHttp();
      req.request(chunk.segUrl, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: HLS_TIMEOUT_MS,
        readTimeout: HLS_TIMEOUT_MS * 4,
        usingCache: false,
      }).then((resp) => {
        try {
          req.destroy();
        } catch (e) {
          // 忽略
        }
        if (resp.responseCode < 200 || resp.responseCode >= 300) {
          reject(new AppError(AppErrCode.E_HTTP_STATUS,
            `服务器错误（HTTP ${resp.responseCode}）`, `segment#${chunk.index}`));
          return;
        }
        const data = resp.result as ArrayBuffer;
        const fd = FileUtil.openWrite(partPath, true);
        try {
          FileUtil.writeAt(fd, 0, data);
        } finally {
          fsClose(fd);
        }
        resolve();
      }).catch((e: Object) => {
        try {
          req.destroy();
        } catch (e2) {
          // 忽略
        }
        reject(new AppError(AppErrCode.E_NET, '网络错误，请稍后重试',
          `segment#${chunk.index}: ${JSON.stringify(e)}`));
      });
    });
  }

  private fetchText(url: string): Promise<string> {
    return new Promise<string>((resolve: (v: string) => void, reject: (e: Object) => void) => {
      const req = http.createHttp();
      req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: HLS_TIMEOUT_MS,
        readTimeout: HLS_TIMEOUT_MS,
        usingCache: false,
      }).then((resp) => {
        try {
          req.destroy();
        } catch (e) {
          // 忽略
        }
        if (resp.responseCode < 200 || resp.responseCode >= 300) {
          reject(new AppError(AppErrCode.E_HTTP_STATUS,
            `服务器错误（HTTP ${resp.responseCode}）`, `manifest ${url}`));
          return;
        }
        resolve(resp.result as string);
      }).catch((e: Object) => {
        try {
          req.destroy();
        } catch (e2) {
          // 忽略
        }
        reject(new AppError(AppErrCode.E_NET, '网络错误，请稍后重试', `manifest: ${JSON.stringify(e)}`));
      });
    });
  }

  async pause(): Promise<void> {
    this.pauseRequested = true;
    this.setStatus(TaskStatus.PAUSED);
  }

  async resume(): Promise<void> {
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
    FileUtil.cleanParts(this.task.savePath, this.task.id, this.task.chunks.length);
  }

  private async log(level: LogLevel, event: LogEvent, message: string): Promise<void> {
    this.task.logs.push(new TaskLog(level, event, FormatUtil.sanitize(message)));
    this.emit('log', `${level}:${event}:${message}`);
  }
}

function fsClose(fd: number): void {
  try {
    fs.closeSync(fd);
  } catch (e) {
    // 忽略
  }
}

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: (v: void) => void) => {
    setTimeout(() => {
      resolve();
    }, ms);
  });
}