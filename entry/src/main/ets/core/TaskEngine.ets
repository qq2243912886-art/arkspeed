// ArkSpeed 核心 - 任务调度器（设计文档 §6.1，NFR-03 / FR-1201/1203 / FR-1007）
// 全局并发上限默认 3；FIFO 队列；上限收缩按 createdAt 保留最早 N 个运行任务
import { DownloadTask } from '../model/DownloadTask';
import { TaskStatus } from '../model/TaskEnums';
import { AppError } from '../model/AppError';
import { AppErrCode } from '../model/TaskEnums';
import { BaseDownloader } from '../protocol/IDownloader';
import { HttpDownloader } from '../protocol/HttpDownloader';
import { FtpDownloader } from '../protocol/FtpDownloader';
import { HlsDownloader } from '../protocol/HlsDownloader';
import { DashDownloader } from '../protocol/DashDownloader';
import { BtDownloader } from '../protocol/BtDownloader';
import { Ed2kDownloader } from '../protocol/Ed2kDownloader';
import { TaskEvent, TaskEventPayload, EventBus } from './EventBus';
import { SpeedMeter } from './SpeedMeter';
import { SettingsStore } from './SettingsStore';
import { TaskStore } from './TaskStore';
import { FileUtil } from './FileUtil';

type TaskEventBusAlias = EventBus;

export class TaskEngine {
  private downloaders: Map<string, BaseDownloader> = new Map();
  private meters: Map<string, SpeedMeter> = new Map();
  private queue: DownloadTask[] = [];            // pending 队列（FIFO）
  private tasks: DownloadTask[] = [];            // 全量任务（创建时间倒序展示）
  private speedTimerId: number = -1;
  private bus: TaskEventBusAlias | null = null;
  private store: TaskStore | null = null;
  private settings: SettingsStore | null = null;

  bind(bus: TaskEventBusAlias, store: TaskStore, settings: SettingsStore): void {
    this.bus = bus;
    this.store = store;
    this.settings = settings;
  }

  allTasks(): DownloadTask[] {
    return this.tasks;
  }

  // —— 任务创建（FR-0206）——
  submit(task: DownloadTask): void {
    this.tasks.unshift(task); // 新任务置顶
    if (task.status === TaskStatus.PENDING) {
      this.queue.push(task);
    }
    this.storeScheduleSave();
    this.emitTask(task, TaskEvent.TASK_CREATED);
    this.pump();
  }

  // 恢复场景：批量装入已持久化任务
  loadTasks(tasks: DownloadTask[]): void {
    for (const t of tasks) {
      this.tasks.push(t);
      if (t.status === TaskStatus.PENDING) {
        this.queue.push(t);
      }
    }
    // 展示按创建时间倒序
    this.tasks.sort((a: DownloadTask, b: DownloadTask) => b.createdAt - a.createdAt);
    this.pump();
  }

  // —— 调度核心：槽位空闲即取队首 pending（NFR-03）——
  private pump(): void {
    const max = this.maxConcurrentTasks();
    let running = this.countRunning();
    while (running < max && this.queue.length > 0) {
      const task = this.queue.shift();
      if (task === undefined || task.status !== TaskStatus.PENDING) {
        continue;
      }
      this.startOne(task);
      running++;
    }
  }

  private startOne(task: DownloadTask): void {
    const downloader = this.createDownloader(task);
    if (downloader === null) {
      task.status = TaskStatus.FAILED;
      task.errorMsg = '内部错误';
      return;
    }
    this.downloaders.set(task.id, downloader);
    const meter = new SpeedMeter();
    meter.reset(task.receivedBytes);
    this.meters.set(task.id, meter);
    task.status = TaskStatus.RUNNING;
    this.storeScheduleSave();
    this.emitTask(task, TaskEvent.TASK_STATUS_CHANGED);

    downloader.on('status', (p: TaskEventPayload) => {
      this.emitTask(task, TaskEvent.TASK_STATUS_CHANGED, p.detail);
      this.storeScheduleSave();
      if (task.status === TaskStatus.COMPLETED) {
        this.emitTask(task, TaskEvent.TASK_COMPLETED);
        this.finishTask(task.id);
      } else if (task.status === TaskStatus.PAUSED) {
        this.finishTask(task.id);
        // 暂停任务回到 pending 等待继续（FR-0305 由 resume 重新入队）
      }
      this.pump();
    });
    downloader.on('progress', () => {
      this.emitTask(task, TaskEvent.TASK_PROGRESS);
    });
    downloader.on('log', (p: TaskEventPayload) => {
      this.emitTask(task, TaskEvent.TASK_LOG_APPEND, p.detail);
    });
    downloader.on('chunks', () => {
      this.emitTask(task, TaskEvent.TASK_CHUNKS_UPDATED);
    });
    downloader.on('peers', () => {
      this.emitTask(task, TaskEvent.TASK_PEERS_UPDATED);
    });

    // 顶层兜底（NFR-09）：downloader 异常 → 任务 failed，引擎不崩溃
    downloader.start().catch((e: Object) => {
      const msg = e instanceof AppError ? (e as AppError).messageZh : '内部错误';
      task.status = TaskStatus.FAILED;
      task.errorMsg = msg;
      this.emitTask(task, TaskEvent.TASK_STATUS_CHANGED);
      this.storeScheduleSave();
      this.finishTask(task.id);
      this.pump();
    });
  }

  private createDownloader(task: DownloadTask): BaseDownloader | null {
    switch (task.type) {
      case 'http':
      case 'https':
        return new HttpDownloader(task, this.settingsPerTask());
      case 'ftp':
      case 'ftps':
        return new FtpDownloader(task);
      case 'hls':
        return new HlsDownloader(task);
      case 'dash':
        return new DashDownloader(task);
      case 'bt':
        return new BtDownloader(task);
      case 'ed2k':
        return new Ed2kDownloader(task);
      default:
        return null;
    }
  }

  private settingsPerTask(): number {
    if (this.settings !== null) {
      return this.settings.get().perTaskConcurrency;
    }
    return 4;
  }

  private finishTask(taskId: string): void {
    this.downloaders.delete(taskId);
    this.meters.delete(taskId);
  }

  private countRunning(): number {
    let n = 0;
    for (const t of this.tasks) {
      if (t.status === TaskStatus.RUNNING) {
        n++;
      }
    }
    return n;
  }

  maxConcurrentTasks(): number {
    if (this.settings !== null) {
      return this.settings.get().maxConcurrentTasks;
    }
    return 3;
  }

  // —— 用户操作 ——
  pause(taskId: string): void {
    const task = this.find(taskId);
    if (task === null || task.status !== TaskStatus.RUNNING) {
      return;
    }
    const d = this.downloaders.get(taskId);
    if (d !== undefined) {
      d.pause().catch((e: Object) => {
        console.warn(`[TaskEngine] pause error: ${JSON.stringify(e)}`);
      });
    } else {
      task.status = TaskStatus.PAUSED;
      this.storeScheduleSave();
      this.emitTask(task, TaskEvent.TASK_STATUS_CHANGED);
    }
  }

  resume(taskId: string): void {
    const task = this.find(taskId);
    if (task === null) {
      return;
    }
    if (task.status === TaskStatus.PAUSED || task.status === TaskStatus.FAILED) {
      task.status = TaskStatus.PENDING;
      task.errorMsg = '';
      task.netFail = false;
      this.queue.push(task);
      this.storeScheduleSave();
      this.emitTask(task, TaskEvent.TASK_STATUS_CHANGED);
      this.pump();
    }
  }

  retry(taskId: string): void {
    // 重试 = 重置错误计数后按 resume 路径续传（FR-0306）
    const task = this.find(taskId);
    if (task !== null && task.status === TaskStatus.FAILED) {
      this.resume(taskId);
    }
  }

  // 删除任务（FR-0307/1106）
  async remove(taskId: string, withFile: boolean): Promise<void> {
    const idx = this.tasks.findIndex((t: DownloadTask) => t.id === taskId);
    if (idx < 0) {
      return;
    }
    const task = this.tasks[idx];
    const d = this.downloaders.get(taskId);
    if (d !== undefined) {
      await d.destroy();
      this.downloaders.delete(taskId);
    }
    this.queue = this.queue.filter((t: DownloadTask) => t.id !== taskId);
    if (withFile) {
      FileUtil.remove(`${task.savePath}/${task.name}`);
      FileUtil.cleanParts(task.savePath, task.id, task.chunks.length);
    }
    if (this.store !== null) {
      await this.store.removeTask(taskId);
    }
    this.tasks.splice(idx, 1);
    this.storeScheduleSave();
    this.emitTask(task, TaskEvent.TASK_STATUS_CHANGED);
    this.pump();
  }

  // —— 并发上限收缩（FR-1203）：按 createdAt 升序保留最早 N 个运行任务 ——
  applyConcurrencyChange(): void {
    const max = this.maxConcurrentTasks();
    const running = this.tasks
      .filter((t: DownloadTask) => t.status === TaskStatus.RUNNING)
      .sort((a: DownloadTask, b: DownloadTask) => a.createdAt - b.createdAt);
    for (let i = max; i < running.length; i++) {
      this.pause(running[i].id);
    }
    this.pump();
  }

  // —— 网络恢复批量回置（FR-0312，仅 netFail 任务）——
  restoreNetFailTasks(): void {
    for (const t of this.tasks) {
      if (t.status === TaskStatus.FAILED && t.netFail) {
        t.status = TaskStatus.PENDING;
        t.netFail = false;
        t.errorMsg = '';
        this.queue.push(t);
        this.emitTask(t, TaskEvent.TASK_STATUS_CHANGED);
      }
    }
    this.storeScheduleSave();
    this.pump();
  }

  // 网络断开：running → failed(netFail)（§6.5）
  markAllNetFail(): void {
    for (const t of this.tasks) {
      if (t.status === TaskStatus.RUNNING) {
        const d = this.downloaders.get(t.id);
        if (d !== undefined) {
          d.pause().catch(() => {
            // 已由下方状态覆写
          });
        }
        t.status = TaskStatus.FAILED;
        t.netFail = true;
        t.errorMsg = '网络不可用';
        this.emitTask(t, TaskEvent.TASK_STATUS_CHANGED);
      }
    }
    this.storeScheduleSave();
  }

  // —— 1s 速度采样（FR-0303 ≤1s 刷新）——
  startSpeedTimer(): void {
    this.speedTimerId = setInterval(() => {
      for (const t of this.tasks) {
        if (t.status === TaskStatus.RUNNING) {
          const meter = this.meters.get(t.id);
          if (meter !== undefined) {
            meter.sample(t.receivedBytes);
            t.speedBps = meter.currentBps();
          }
        } else if (t.speedBps !== 0 && t.status !== TaskStatus.COMPLETED) {
          t.speedBps = 0;
        }
      }
    }, 1000);
  }

  stopSpeedTimer(): void {
    if (this.speedTimerId >= 0) {
      clearInterval(this.speedTimerId);
      this.speedTimerId = -1;
    }
  }

  private find(taskId: string): DownloadTask | null {
    const t = this.tasks.find((x: DownloadTask) => x.id === taskId);
    return t !== undefined ? t : null;
  }

  private storeScheduleSave(): void {
    if (this.store !== null) {
      this.store.scheduleSave(this.tasks);
    }
  }

  private emitTask(task: DownloadTask, event: TaskEvent, detail: string = ''): void {
    if (this.bus !== null) {
      const payload: TaskEventPayload = { taskId: task.id, detail: detail };
      this.bus.emit(event, payload);
    }
  }
}
