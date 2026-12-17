// ArkSpeed 数据模型 - 分段/分片/piece 通用进度对象（设计文档 §4.4.1）
import { ChunkKind, ChunkStatus } from './TaskEnums';

export class ChunkInfo {
  index: number;               // 序号：HTTP=分段号；HLS/DASH=分片清单序号；BT=piece 序号
  kind: ChunkKind;
  startByte: number;           // 字节闭区间起点；segment 非 BYTERANGE 场景为 -1
  endByte: number;             // 字节闭区间终点；segment 非 BYTERANGE 场景为 -1
  segUrl: string;              // 分片绝对 URL（segment 专用，其余空串）
  downloaded: number;          // 该 chunk 已写字节数
  status: ChunkStatus;
  retryCount: number;          // 已重试次数（上限 3）
  lastError: string;           // 最近一次失败简述

  constructor(index: number, kind: ChunkKind, startByte: number, endByte: number, segUrl: string = '') {
    this.index = index;
    this.kind = kind;
    this.startByte = startByte;
    this.endByte = endByte;
    this.segUrl = segUrl;
    this.downloaded = 0;
    this.status = ChunkStatus.PENDING;
    this.retryCount = 0;
    this.lastError = '';
  }
}