// ArkSpeed 核心 - 任务持久化与恢复（设计文档 §7，FR-1101~1107）
// 双层键：task_list（元数据）+ progress_{taskId}（明细）；状态变更节流 1s；进度 5s 周期
import preferences from '@ohos.data.preferences';
import { common } from '@kit.AbilityKit';
import { DownloadTask } from '../model/DownloadTask';
import { ProtocolExt } from '../model/ProtocolExt';
import { ChunkStatus, TaskStatus, TaskType } from '../model/TaskEnums';

const STORE_NAME = 'arkspeed_store';
const TASK_LIST_KEY = 'task_list';

interface TaskListEntry {
  v: number;
  id: string;
  url: string;
  type: string;
  name: string;
  savePath: string;
  totalBytes: number;
  receivedBytes: number;
  status: string;
  createdAt: number;
  completedAt: number | null;
  errorMsg: string | null;
  netFail: boolean;
  ext: string;              // ProtocolExt 的 JSON 字符串（避免 Record 转换）
}

export interface ChunkEntry {
  index: number;
  kind: string;
  startByte: number;
  endByte: number;
  segUrl: string;
  downloaded: number;
  status: string;
  retryCount: number;
}

export interface ProgressEntry {
  v: number;
  receivedBytes: number;
  chunks: ChunkEntry[];
  bitfieldHex: string;
}

export interface FtpCredentials {
  user: string;
  pass: string;
}

export class TaskStore {
  private prefs: preferences.Preferences | null = null;
  private saveTimerId: number = -1;       // 状态变更节流 1s（FR-1102）
  private progressTimerId: number = -1;   // 进度周期 5s（FR-1103）
  private tasks: DownloadTask[] = [];

  async init(appContext: common.Context): Promise<void> {
    this.prefs = await preferences.getPreferences(appContext, STORE_NAME);
  }

  // —— 恢复（FR-1104/1105/1107，NFR-02）——
  async loadAll(): Promise<DownloadTask[]> {
    this.tasks = [];
    let raw = '';
    if (this.prefs !== null) {
      const v: preferences.ValueType = await this.prefs.get(TASK_LIST_KEY, '');
      if (typeof v === 'string') {
        raw = v;
      }
    }
    if (raw.length === 0) {
      return this.tasks;
    }
    let entries: TaskListEntry[] = [];
    try {
      entries = JSON.parse(raw) as TaskListEntry[];
      if (!Array.isArray(entries)) {
        return this.tasks;
      }
    } catch (err) {
      // FR-1107：整体损坏 → 起点为空，不崩溃
      console.warn('[TaskStore] task_list corrupted, start empty');
      return this.tasks;
    }
    for (const entry of entries) {
      try {
        const task = this.restoreTask(entry);
        if (task !== null) {
          this.tasks.push(task);
        }
      } catch (err) {
        // FR-1107：单条损坏仅跳过该任务
        console.warn('[TaskStore] skip corrupted task entry');
      }
    }
    return this.tasks;
  }

  private restoreTask(entry: TaskListEntry): DownloadTask | null {
    if (entry.id === undefined || entry.id === null || entry.url === undefined) {
      return null;
    }
    const task = new DownloadTask(entry.id, entry.url, entry.type as TaskType,
      entry.name, entry.savePath);
    task.totalBytes = entry.totalBytes;
    task.receivedBytes = entry.receivedBytes;
    // 状态映射（FR-1104）：running/pending → pending 自动续传；completed/paused/failed 保持
    if (entry.status === 'completed') {
      task.status = TaskStatus.COMPLETED;
    } else if (entry.status === 'paused') {
      task.status = TaskStatus.PAUSED;
    } else if (entry.status === 'failed') {
      task.status = TaskStatus.FAILED;
      task.errorMsg = entry.errorMsg ?? '';
    } else {
      task.status = TaskStatus.PENDING; // running / pending
    }
    task.createdAt = entry.createdAt;
    task.completedAt = entry.completedAt ?? 0;
    task.netFail = entry.netFail === true;
    if (entry.ext !== undefined && entry.ext !== null && entry.ext.length > 0) {
      try {
        task.protocolExt = JSON.parse(entry.ext) as ProtocolExt;
      } catch (err) {
        // ext 损坏：保留默认 ext
      }
    }
    task.recalcProgress();
    return task;
  }

  // —— 写入 ——
  // 状态变更节流：1s 内多次变更只写最终值（FR-1102）
  scheduleSave(tasks: DownloadTask[]): void {
    this.tasks = tasks;
    if (this.saveTimerId >= 0) {
      clearTimeout(this.saveTimerId);
    }
    this.saveTimerId = setTimeout(() => {
      this.saveTimerId = -1;
      this.saveNow();
    }, 1000);
  }

  saveNow(): void {
    if (this.prefs === null) {
      return;
    }
    const entries: TaskListEntry[] = [];
    for (const t of this.tasks) {
      const entry: TaskListEntry = {
        v: 1,
        id: t.id,
        url: t.url,
        type: t.type,
        name: t.name,
        savePath: t.savePath,
        totalBytes: t.totalBytes,
        receivedBytes: t.receivedBytes,
        status: t.status,
        createdAt: t.createdAt,
        completedAt: t.completedAt > 0 ? t.completedAt : null,
        errorMsg: t.errorMsg.length > 0 ? t.errorMsg : null,
        netFail: t.netFail,
        ext: JSON.stringify(t.protocolExt),
      };
      entries.push(entry);
    }
    this.prefs.put(TASK_LIST_KEY, JSON.stringify(entries)).then((): Promise<void> => {
      return this.prefs!.flush();
    }).catch((err: Object) => {
      console.warn(`[TaskStore] save failed: ${JSON.stringify(err)}`);
    });
  }

  // 进度明细周期写入（FR-1103）：下载期间 5s 定时
  startProgressTimer(tasks: () => DownloadTask[]): void {
    this.progressTimerId = setInterval(() => {
      const list = tasks();
      for (const t of list) {
        if (t.status === TaskStatus.RUNNING) {
          this.writeProgress(t);
        }
      }
    }, 5000);
  }

  stopProgressTimer(): void {
    if (this.progressTimerId >= 0) {
      clearInterval(this.progressTimerId);
      this.progressTimerId = -1;
    }
  }

  writeProgress(task: DownloadTask): void {
    if (this.prefs === null) {
      return;
    }
    const chunks: ChunkEntry[] = [];
    for (const c of task.chunks) {
      const ce: ChunkEntry = {
        index: c.index,
        kind: c.kind,
        startByte: c.startByte,
        endByte: c.endByte,
        segUrl: c.segUrl,
        downloaded: c.downloaded,
        status: c.status,
        retryCount: c.retryCount,
      };
      chunks.push(ce);
    }
    const entry: ProgressEntry = {
      v: 1,
      receivedBytes: task.receivedBytes,
      chunks: chunks,
      bitfieldHex: '',
    };
    if (task.type === TaskType.BT && task.protocolExt.type === 'bt') {
      entry.bitfieldHex = task.protocolExt.bitfieldHex;
    }
    this.prefs.put(`progress_${task.id}`, JSON.stringify(entry)).then((): Promise<void> => {
      return this.prefs!.flush();
    }).catch((err: Object) => {
      console.warn(`[TaskStore] progress write failed: ${JSON.stringify(err)}`);
    });
  }

  // 读取进度明细（启动偏移修正 FR-1105 时使用）；无记录返回 null
  async readProgress(taskId: string): Promise<ProgressEntry | null> {
    if (this.prefs === null) {
      return null;
    }
    const v: preferences.ValueType = await this.prefs.get(`progress_${taskId}`, '');
    if (typeof v !== 'string' || v.length === 0) {
      return null;
    }
    try {
      return JSON.parse(v) as ProgressEntry;
    } catch (err) {
      return null;
    }
  }

  // 删除清理（FR-1106）：task_list 条目 + progress + 凭据键
  async removeTask(taskId: string): Promise<void> {
    if (this.prefs === null) {
      return;
    }
    await this.prefs.delete(`progress_${taskId}`);
    await this.prefs.delete(`credentials_${taskId}`);
    await this.prefs.flush();
  }

  // FTP 凭据独立存储（NFR-08）
  async saveCredentials(taskId: string, cred: FtpCredentials): Promise<void> {
    if (this.prefs === null) {
      return;
    }
    await this.prefs.put(`credentials_${taskId}`, JSON.stringify(cred));
    await this.prefs.flush();
  }

  async loadCredentials(taskId: string): Promise<FtpCredentials> {
    const dft: FtpCredentials = { user: '', pass: '' };
    if (this.prefs === null) {
      return dft;
    }
    const v: preferences.ValueType = await this.prefs.get(`credentials_${taskId}`, '');
    if (typeof v !== 'string' || v.length === 0) {
      return dft;
    }
    try {
      return JSON.parse(v) as FtpCredentials;
    } catch (err) {
      return dft;
    }
  }

  // 退出强制 flush（§7.2 第 3 条）
  async flushAll(): Promise<void> {
    if (this.saveTimerId >= 0) {
      clearTimeout(this.saveTimerId);
      this.saveTimerId = -1;
    }
    this.saveNow();
  }
}

// ChunkStatus 引用占位（保持 import 一致性，供后续 restore 使用）
export const CHUNK_STATUS_PENDING: ChunkStatus = ChunkStatus.PENDING;
