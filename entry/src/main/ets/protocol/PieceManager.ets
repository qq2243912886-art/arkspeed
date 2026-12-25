// ArkSpeed 协议层 - BT piece 调度与校验（设计文档 §5.6.5，FR-0907/0909/0913）
// 顺序 piece 选择（V1 策略）；块拼装 → SHA-1 校验 → 写 part 文件；位图维护
import { ChunkInfo } from '../model/ChunkInfo';
import { ChunkKind, ChunkStatus } from '../model/TaskEnums';
import { DownloadTask } from '../model/DownloadTask';
import { FileUtil } from '../core/FileUtil';
import { NativeBridge } from '../native/NativeBridge';
import { fileIo as fs } from '@kit.CoreFileKit';

const BLOCK_SIZE = 16384; // 16 KiB 标准块
const REQUEST_STALE_MS = 20000; // 块请求超时未回 → 允许重新派给其它 peer

// 块请求描述（peer 会话经此向 PieceManager 申请块）
export interface BlockRequest {
  pieceIndex: number;
  begin: number;
  length: number;
}

interface PieceState {
  index: number;
  expectedLength: number;
  received: number;
  blocks: Map<number, Uint8Array>; // begin → block
  requested: Map<number, number>; // begin → 请求时间戳（避免重复请求同一块，超时可重派）
  requestedBy: Map<number, string>; // begin → 请求方标识（断开时释放）
}

function hasBit(bits: Uint8Array, index: number): boolean {
  return (bits[index >> 3] & (0x80 >> (index & 7))) !== 0;
}

function setBit(bits: Uint8Array, index: number): void {
  bits[index >> 3] = bits[index >> 3] | (0x80 >> (index & 7));
}

function bytesToHex(bytes: Uint8Array): string {
  let out = '';
  for (let i = 0; i < bytes.length; i++) {
    out += bytes[i].toString(16).padStart(2, '0');
  }
  return out;
}

export class PieceManager {
  private pieceCount: number;
  private pieceLength: number;
  private totalSize: number;
  private bitfield: Uint8Array;         // 本地 piece 位图
  private doneCount: number = 0;
  private current: PieceState | null = null;
  private task: DownloadTask;
  private file: fs.File | null = null;

  constructor(task: DownloadTask, pieceCount: number, pieceLength: number, totalSize: number) {
    this.task = task;
    this.pieceCount = pieceCount;
    this.pieceLength = pieceLength;
    this.totalSize = totalSize;
    const byteLen = Math.ceil(pieceCount / 8);
    this.bitfield = new Uint8Array(byteLen);
    // 从任务位图 hex 恢复（FR-0913 断点恢复）
    let saved = '';
    if (task.protocolExt.type === 'bt') {
      saved = task.protocolExt.bitfieldHex;
    }
    if (saved.length > 0) {
      for (let i = 0; i < byteLen && i < saved.length / 2; i++) {
        this.bitfield[i] = parseInt(saved.substring(i * 2, i * 2 + 2), 16);
      }
      for (let i = 0; i < pieceCount; i++) {
        if (hasBit(this.bitfield, i)) {
          this.doneCount++;
        }
      }
    }
  }

  openFile(): void {
    const partPath = FileUtil.partPath(this.task.savePath, this.task.id, 0);
    this.file = FileUtil.openWrite(partPath, this.doneCount === 0);
  }

  closeFile(): void {
    if (this.file !== null) {
      FileUtil.close(this.file);
      this.file = null;
    }
  }

  hasAll(): boolean {
    return this.doneCount >= this.pieceCount;
  }

  donePieces(): number {
    return this.doneCount;
  }

  bitfieldHex(): string {
    let out = '';
    for (let i = 0; i < this.bitfield.length; i++) {
      out += this.bitfield[i].toString(16).padStart(2, '0');
    }
    return out;
  }

  // 当前待下载 piece（顺序选择）；无待下载返回 -1
  nextNeededPiece(): number {
    if (this.current !== null) {
      return this.current.index;
    }
    for (let i = 0; i < this.pieceCount; i++) {
      if (!hasBit(this.bitfield, i)) {
        return i;
      }
    }
    return -1;
  }

  // piece 期望长度
  pieceLengthOf(index: number): number {
    if (index < this.pieceCount - 1) {
      return this.pieceLength;
    }
    return this.totalSize - this.pieceLength * (this.pieceCount - 1);
  }

  // 生成对当前 piece 的下一个块请求（返回 null 表示该 piece 已收满/在途待校验）
  // requester：请求方标识（ip:port），用于断开时释放名下在途块
  nextBlockRequest(requester: string = ''): BlockRequest | null {
    if (this.current === null) {
      const idx = this.nextNeededPiece();
      if (idx < 0) {
        return null;
      }
      const st: PieceState = {
        index: idx,
        expectedLength: this.pieceLengthOf(idx),
        received: 0,
        blocks: new Map<number, Uint8Array>(),
        requested: new Map<number, number>(),
        requestedBy: new Map<number, string>(),
      };
      this.current = st;
    }
    const c = this.current;
    let begin = 0;
    const now = Date.now();
    while (c !== null && begin < c.expectedLength) {
      if (!c.blocks.has(begin)) {
        const reqAt = c.requested.get(begin);
        if (reqAt === undefined || now - reqAt >= REQUEST_STALE_MS) {
          // 未请求过，或请求已超时未回（原 peer 卡住/断开）→ 重新派发
          c.requested.set(begin, now);
          c.requestedBy.set(begin, requester);
          const req: BlockRequest = {
            pieceIndex: c.index,
            begin: begin,
            length: Math.min(BLOCK_SIZE, c.expectedLength - begin),
          };
          return req;
        }
      }
      begin += BLOCK_SIZE;
    }
    return null; // 全部块已收或在途 → 待校验/等待
  }

  // 请求方断开/关闭时释放它名下尚未回传的块请求，供其它 peer 立即接手
  releaseRequester(requester: string): void {
    const c = this.current;
    if (c === null) {
      return;
    }
    for (let begin = 0; begin < c.expectedLength; begin += BLOCK_SIZE) {
      if (c.requestedBy.get(begin) === requester) {
        c.requested.delete(begin);
        c.requestedBy.delete(begin);
      }
    }
  }

  // 收到块：暂存；收满返回 'verify'，否则 'collecting'
  addBlock(pieceIndex: number, begin: number, block: Uint8Array): string {
    if (this.current === null || this.current.index !== pieceIndex) {
      return 'ignore';
    }
    this.current.requested.delete(begin);
    this.current.requestedBy.delete(begin);
    if (!this.current.blocks.has(begin)) {
      this.current.blocks.set(begin, block);
      this.current.received += block.length;
      this.task.receivedBytes += block.length;
      this.task.recalcProgress();
    }
    return this.current.received >= this.current.expectedLength ? 'verify' : 'collecting';
  }

  // 校验当前 piece：SHA-1(拼接块) == pieces[20*index..20*index+20]
  // 通过 → 写 part 文件 + 置位图 + 返回 true；失败 → 丢弃重收（FR-0909）
  verifyAndStore(piecesRaw: Uint8Array): boolean {
    if (this.current === null || this.file === null) {
      return false;
    }
    const c = this.current;
    // 拼接
    const data = new Uint8Array(c.expectedLength);
    let offset = 0;
    let begin = 0;
    while (begin < c.expectedLength) {
      const b = c.blocks.get(begin);
      if (b === undefined) {
        return false;
      }
      data.set(b, offset);
      offset += b.length;
      begin += BLOCK_SIZE;
    }
    const expectHex = bytesToHex(piecesRaw.subarray(c.index * 20, c.index * 20 + 20));
    const actualHex = NativeBridge.sha1Hex(data);
    if (actualHex !== expectHex) {
      // 校验失败：重置该 piece（FR-0909）
      this.current = null;
      return false;
    }
    // 写盘（part 文件偏移 = pieceIndex * pieceLength）
    FileUtil.writeAt(this.file, c.index * this.pieceLength, data.buffer as ArrayBuffer);
    setBit(this.bitfield, c.index);
    this.doneCount++;
    // 更新任务位图（持久化字段 FR-0913）
    if (this.task.protocolExt.type === 'bt') {
      this.task.protocolExt.bitfieldHex = this.bitfieldHex();
    }
    if (this.task.chunks.length > c.index) {
      this.task.chunks[c.index].status = ChunkStatus.DONE;
      this.task.chunks[c.index].downloaded = c.expectedLength;
      this.task.chunks[c.index].kind = ChunkKind.PIECE;
    }
    this.current = null;
    return true;
  }

  discardCurrent(): void {
    if (this.current !== null) {
      this.task.receivedBytes -= this.current.received;
      this.current = null;
    }
  }

  // chunk 明细重建（详情页展示 piece 进度 FR-0403）
  syncChunks(): void {
    if (this.task.chunks.length !== this.pieceCount) {
      this.task.chunks = [];
      for (let i = 0; i < this.pieceCount; i++) {
        const c = new ChunkInfo(i, ChunkKind.PIECE, i * this.pieceLength,
          Math.min((i + 1) * this.pieceLength, this.totalSize) - 1);
        if (hasBit(this.bitfield, i)) {
          c.status = ChunkStatus.DONE;
          c.downloaded = this.pieceLengthOf(i);
        }
        this.task.chunks.push(c);
      }
    }
  }
}
