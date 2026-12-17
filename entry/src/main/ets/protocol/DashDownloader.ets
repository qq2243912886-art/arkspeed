// ArkSpeed 协议层 - DASH 分片下载器（设计文档 §5.5，FR-0801~0806）
// MPD 解析 → 最高带宽表示选择（FR-0801）→ 分片 URL 展开 → 并发下载 → 按序合并
// SegmentBase → E_UNSUPPORTED（FR-0802）；DRM → E_UNSUPPORTED（FR-0804）；dynamic → 不支持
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
import { makeDashExt } from '../model/ProtocolExt';
import { parseMpd, selectBestRepresentation, expandSegmentUrl, DashRepresentation } from '../parser/DashParser';
import { TaskLog } from '../model/TaskLog';

const SEGMENT_CONCURRENCY = 3;
const DASH_TIMEOUT_MS = 15000;

export class DashDownloader extends BaseDownloader {
  async start(): Promise<void> {
    this.pauseRequested = false;
    this.task.protocolExt = makeDashExt(this.task.url);

    // 1. 拉取 MPD（FR-0801）
    const mpdText = await this.fetchText(this.task.url);
    const mpd = parseMpd(mpdText);

    // 2. 支持/限制检测（FR-0802/0804）
    if (mpd.hasSegmentBase) {
      throw new AppError(AppErrCode.E_UNSUPPORTED, '该 DASH 寻址方式暂不支持', 'SegmentBase addressing');
    }
    if (mpd.hasDrm) {
      throw new AppError(AppErrCode.E_UNSUPPORTED, 'DASH 加密内容暂不支持', 'ContentProtection detected');
    }
    if (mpd.isDynamic) {
      throw new AppError(AppErrCode.E_UNSUPPORTED, '暂不支持直播流', 'MPD type=dynamic');
    }
    if (mpd.representations.length === 0) {
      throw new AppError(AppErrCode.E_PARSE, '无法识别的链接，请检查格式', 'no representation');
    }

    // 3. 选择最高带宽视频表示（FR-0801）
    const best: DashRepresentation | null = selectBestRepresentation(mpd.representations);
    if (best === null || best.mediaTemplate.length === 0) {
      throw new AppError(AppErrCode.E_PARSE, '无法识别的链接，请检查格式',
        'no media template');
    }
    await this.log(LogLevel.INFO, LogEvent.CONNECT,
      `选择表示 ${best.id}（带宽 ${best.bandwidth}，${best.segmentCount} 分片）`);

    // 4. 展开分片 URL（init + media × segmentCount）
    const urls: string[] = [];
    if (best.initialization.length > 0) {
      urls.push(expandSegmentUrl(best.initialization, this.task.url, best, 0));
    }
    for (let i = 1; i <= best.segmentCount; i++) {
      urls.push(expandSegmentUrl(best.mediaTemplate, this.task.url, best, i));
    }
    if (urls.length === 0) {
      throw new AppError(AppErrCode.E_PARSE, '无法识别的链接，请检查格式', 'no segments');
    }

    this.task.totalBytes = -1;
    this.task.protocolExt = { type: 'dash', mpdUrl: this.task.url,
      representationId: best.id, bandwidth: best.bandwidth, doneSegments: 0,
      totalSegments: urls.length, cursorIndex: -1, audioOnlyHint: best.mimeType.startsWith('audio') };
    this.task.chunks = urls.map((u: string, i: number): ChunkInfo => {
      return new ChunkInfo(i, ChunkKind.SEGMENT, -1, -1, u);
    });
    this.emit('chunks');

    // 5. 并发下载（滑动窗口）
    let cursor = 0;
    const runNext = async (): Promise<void> => {
      while (cursor < this.task.chunks.length && !this.pauseRequested && !this.destroyed) {
        const chunk = this.task.chunks[cursor++];
        chunk.status = ChunkStatus.RUNNING;
        try {
          await this.fetchSegment(chunk);
          chunk.status = ChunkStatus.DONE;
          this.task.protocolExt = { type: 'dash', mpdUrl: this.task.url,
            representationId: best.id, bandwidth: best.bandwidth,
            doneSegments: chunk.index + 1, totalSegments: urls.length,
            cursorIndex: chunk.index, audioOnlyHint: best.mimeType.startsWith('audio') };
          this.task.receivedBytes = chunk.index + 1;
          this.emit('chunks');
          this.emit('progress');
        } catch (e) {
          chunk.retryCount++;
          if (chunk.retryCount > 3) {
            chunk.status = ChunkStatus.FAILED;
            throw e;
          }
          await sleep(1000 * chunk.retryCount);
          cursor--;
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

    // 6. 合并（FR-0805）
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
        connectTimeout: DASH_TIMEOUT_MS,
        readTimeout: DASH_TIMEOUT_MS * 4,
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
        connectTimeout: DASH_TIMEOUT_MS,
        readTimeout: DASH_TIMEOUT_MS,
        usingCache: false,
      }).then((resp) => {
        try {
          req.destroy();
        } catch (e) {
          // 忽略
        }
        if (resp.responseCode < 200 || resp.responseCode >= 300) {
          reject(new AppError(AppErrCode.E_HTTP_STATUS,
            `服务器错误（HTTP ${resp.responseCode}）`, `mpd ${url}`));
          return;
        }
        resolve(resp.result as string);
      }).catch((e: Object) => {
        try {
          req.destroy();
        } catch (e2) {
          // 忽略
        }
        reject(new AppError(AppErrCode.E_NET, '网络错误，请稍后重试', `mpd: ${JSON.stringify(e)}`));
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