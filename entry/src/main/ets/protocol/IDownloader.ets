// ArkSpeed 协议层 - 六协议统一契约（设计文档 §5.1）
import { DownloadTask } from '../model/DownloadTask';
import { TaskStatus } from '../model/TaskEnums';
import { TaskEventPayload } from '../core/EventBus';

export type DownloaderEvent =
  'status' | 'progress' | 'log' | 'chunks' | 'peers' | 'completed' | 'failed';

export type DownloaderCallback = (payload: TaskEventPayload) => void;

// IDownloader 实现基类：提供事件派发与状态转移公共逻辑 + 生命周期抽象方法
export abstract class BaseDownloader {
  protected task: DownloadTask;
  private listeners: Map<string, DownloaderCallback[]> = new Map();
  protected pauseRequested: boolean = false;
  protected destroyed: boolean = false;

  constructor(task: DownloadTask) {
    this.task = task;
  }

  getTask(): DownloadTask {
    return this.task;
  }

  // —— 生命周期抽象方法（TaskEngine 经 BaseDownloader 静态类型调用）——
  abstract start(): Promise<void>;
  abstract pause(): Promise<void>;
  abstract resume(): Promise<void>;
  abstract retry(): Promise<void>;
  abstract destroy(): Promise<void>;

  on(event: DownloaderEvent, cb: DownloaderCallback): void {
    let arr = this.listeners.get(event);
    if (arr === undefined) {
      arr = [];
      this.listeners.set(event, arr);
    }
    arr.push(cb);
  }

  protected emit(event: DownloaderEvent, detail: string = ''): void {
    const arr = this.listeners.get(event);
    if (arr === undefined) {
      return;
    }
    const payload: TaskEventPayload = { taskId: this.task.id, detail: detail };
    for (const cb of arr) {
      try {
        cb(payload);
      } catch (err) {
        console.warn(`[Downloader] listener error: ${JSON.stringify(err)}`);
      }
    }
  }

  protected setStatus(status: TaskStatus, detail: string = ''): void {
    if (this.task.status === status) {
      return;
    }
    this.task.status = status;
    if (status === TaskStatus.COMPLETED) {
      this.task.completedAt = Date.now();
    }
    this.emit('status', detail);
  }
}
