// ArkSpeed 数据模型 - DownloadTask 领域对象（设计文档 §4.2）
import { ChunkInfo } from './ChunkInfo';
import { PeerInfo } from './PeerInfo';
import { TaskLog } from './TaskLog';
import { ProtocolExt } from './ProtocolExt';
import { TaskStatus, TaskType } from './TaskEnums';
import { RingBuffer } from '../core/RingBuffer';

export const LOG_BUFFER_CAPACITY = 500; // TaskLog 环形缓冲上限（§9.3）

export class DownloadTask {
  id: string;              // task_ + 时间戳毫秒 + 4 位随机
  url: string;             // 原始链接（展示层一律脱敏）
  type: TaskType;
  name: string;            // 最终文件名
  savePath: string;        // 目标目录
  totalBytes: number;      // 未知为 -1
  receivedBytes: number;
  status: TaskStatus;
  progress: number;        // 0~100；totalBytes=-1 时恒为 -1
  speedBps: number;        // SpeedMeter 写入
  avgSpeedBps: number;     // receivedBytes / 有效下载时长
  errorMsg: string;        // 仅 failed 时非空
  chunks: ChunkInfo[];
  peers: PeerInfo[];       // 仅 bt 类型填充
  logs: RingBuffer<TaskLog>;
  createdAt: number;
  completedAt: number;     // 未完成为 0
  protocolExt: ProtocolExt;
  netFail: boolean;        // 网络不可用类失败标记（FR-0312）

  constructor(id: string, url: string, type: TaskType, name: string, savePath: string) {
    this.id = id;
    this.url = url;
    this.type = type;
    this.name = name;
    this.savePath = savePath;
    this.totalBytes = -1;
    this.receivedBytes = 0;
    this.status = TaskStatus.PENDING;
    this.progress = -1;
    this.speedBps = 0;
    this.avgSpeedBps = 0;
    this.errorMsg = '';
    this.chunks = [];
    this.peers = [];
    this.logs = new RingBuffer<TaskLog>(LOG_BUFFER_CAPACITY);
    this.createdAt = Date.now();
    this.completedAt = 0;
    this.protocolExt = { type: 'http', acceptRanges: false, contentLength: -1, redirects: 0 };
    this.netFail = false;
  }

  // 进度重算（每 tick 调用）
  recalcProgress(): void {
    if (this.totalBytes > 0) {
      this.progress = Math.min(100, Math.floor(this.receivedBytes * 100 / this.totalBytes));
    } else {
      this.progress = -1;
    }
  }
}

// 生成任务 ID（时间戳 + 4 位随机，避免引入 UUID 依赖）
export function genTaskId(): string {
  const rand = Math.floor(Math.random() * 65536).toString(16).padStart(4, '0');
  return `task_${Date.now()}_${rand}`;
}