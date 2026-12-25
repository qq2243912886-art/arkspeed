// ArkSpeed 协议层 - eD2k 下载器（多服务器取源 → 并发拨号/排队 → 多源块调度 → 逐 piece MD4 校验 → 续传）
// 提速要点（见 docs/speed-optimization.md）：
//  - 流式零拷贝帧解码（Ed2kConnection/FrameDecoder），不再按包合并整块缓冲
//  - OP_QUEUERANK 保留排队会话等待 OP_ACCEPTUPLOADREQ，多源同时排队/同时下载
//  - 184320B 块级调度 + 每源 6 块在途窗口（每包 3 段流水线）+ endgame 重复请求
//  - 多服务器并行取源并取并集 / 周期刷新；解析 OP_FOUNDSOURCES_OBFU；对冲式并发拨号
//  - 逐 piece 校验（HASHSETANSWER 哈希集）、慢源淘汰、启动时校验已有 part 文件续传
import { fileIo as fs, ReadOptions } from '@kit.CoreFileKit';
import { ChunkInfo } from '../model/ChunkInfo';
import { BaseDownloader } from './IDownloader';
import { ChunkKind, ChunkStatus, TaskStatus, AppErrCode, LogEvent, LogLevel } from '../model/TaskEnums';
import { AppError } from '../model/AppError';
import { FileUtil } from '../core/FileUtil';
import { FormatUtil } from '../core/FormatUtil';
import { makeEd2kExt } from '../model/ProtocolExt';
import { Ed2kParseResult, parseEd2k } from '../parser/Ed2kParser';
import { TaskLog } from '../model/TaskLog';
import { NativeBridge } from '../native/NativeBridge';
import { Ed2kConnection } from './Ed2kConnection';
import {
  DecodedFrame, Ed2kSource, Ed2kPartHeader,
  buildLoginFrame, buildGetSourcesFrame, buildClientHelloFrame, buildSetReqFileIdFrame,
  buildStartUploadReqFrame, buildHashSetRequestFrame, buildRequestPartsFrame,
  buildEndOfDownloadFrame, parseIdChange, parseFoundSources, parseFoundSourcesObfu,
  parseFileStatus, parseHashSetAnswer, parseSendingPartHeader,
  OP_IDCHANGE, OP_REJECT, OP_FOUNDSOURCES, OP_FOUNDSOURCES_OBFU,
  OP_HELLO, OP_HELLOANSWER, OP_FILESTATUS, OP_FILEREQANSNOFIL, OP_HASHSETANSWER,
  OP_ACCEPTUPLOADREQ, OP_QUEUERANK, OP_OUTOFPARTREQS, OP_CANCELTRANSFER,
  OP_SENDINGPART, OP_SENDINGPART_I64,
  ed2kPieceSize,
} from './Ed2kFrame';

const ED2K_CLIENT_PORT = 4662;
const ED2K_SERVER_CONNECT_TIMEOUT_MS = 3500;
const ED2K_SERVER_REPLY_TIMEOUT_MS = 6000;
const ED2K_SOURCES_WINDOW_MS = 2200;

const ED2K_PEER_CONNECT_TIMEOUT_MS = 4000;
const ED2K_HANDSHAKE_TIMEOUT_MS = 6000;
const ED2K_QUEUE_WAIT_TIMEOUT_MS = 15 * 60 * 1000;
const ED2K_PEER_IDLE_TIMEOUT_MS = 45000;
const ED2K_DIAL_CONCURRENCY = 6;
const ED2K_MAX_ACTIVE_PEERS = 8;
const ED2K_MAX_QUEUED_PEERS = 24;
const ED2K_MAX_PEERS = ED2K_MAX_ACTIVE_PEERS + ED2K_MAX_QUEUED_PEERS;
const ED2K_MAX_SOURCES = 600;

const ED2K_BLOCK_SIZE = 184320;          // eMule 块大小（192 KiB 记法，实际 180 KiB）
const ED2K_BLOCKS_PER_PIECE = 53;        // ceil(9728000 / 184320)
const ED2K_PEER_WINDOW_BLOCKS = 6;       // 每源在途块窗口（2 个 REQUESTPARTS 包，每包 3 段）
const ED2K_ENDGAME_BLOCKS = 8;           // 剩余块 ≤ 该值时向多个源重复请求

const ED2K_SLOW_PEER_BPS = 8192;         // 慢源阈值 8 KB/s
const ED2K_SLOW_GRACE_MS = 12000;        // 活跃超过该时长才评估慢源
const ED2K_SOURCE_REFRESH_MS = 45000;
const ED2K_SOURCE_REFRESH_EMPTY_MS = 12000;
const ED2K_SOURCE_RETRY_MS = 180000;
const ED2K_IDLE_FAIL_MS = 60000;
const ED2K_TICK_MS = 150;
const ED2K_UI_FLUSH_MS = 150;

const ED2K_EMPTY_BLOCK_HASH = '31d6cfe0d16ae931b73c59d7e0c089c0';

const ED2K_PEER_DIALING = 0;
const ED2K_PEER_HANDSHAKE = 1;
const ED2K_PEER_QUEUED = 2;
const ED2K_PEER_ACTIVE = 3;

const BLOCK_PENDING = 0;
const BLOCK_INFLIGHT = 1;
const BLOCK_DONE = 2;

const SOURCE_NEW = 0;
const SOURCE_DIALING = 1;
const SOURCE_FAILED = 2;

interface Ed2kServerEndpoint {
  host: string;
  port: number;
}

// 公共 eD2k 服务器（2026-12-25 整理：Telemacore/ed2k-server-list 活跃扫描 + 本机 TCP 登录探测）
// 全部为海外服务器；除标注“后备”者外均为当日从本机实测 OP_LOGINREQUEST → OP_IDCHANGE 成功的节点。
const DEFAULT_SERVERS: Ed2kServerEndpoint[] = [
  { host: '176.125.242.230', port: 5555 },  // emule-qt.org - eNode (MD) ~27.9k users
  { host: '176.116.0.51', port: 6555 },     // emule-qt.org - BiG BanG eNode (NL) ~10.4k
  { host: '176.116.0.62', port: 7555 },     // Razorback 4 (NL) ~4.0k
  { host: '85.17.116.222', port: 6082 },    // ed2k-rust (NL) ~13.3k
  { host: '77.42.68.79', port: 4232 },      // Nordic-Server (FI) ~3.4k
  { host: '91.208.162.182', port: 4232 },   // MO-Server (MD) ~3.3k
  { host: '54.37.74.32', port: 4661 },      // anarchia networks 1 (DE) ~3.3k
  { host: '212.95.35.240', port: 4232 },    // eMule Cosmic (DE) ~1.9k
  { host: '57.131.35.107', port: 4232 },    // MO-ad-free (IT) ~1.8k
  { host: '82.192.72.186', port: 4661 },    // Drunken Donkey Unlimited (NL) ~1.5k
  { host: '57.128.161.24', port: 6666 },    // Cyberchrist (GB) ~1.5k
  { host: '143.246.192.192', port: 4232 },  // eMule Nordic (SE)
  { host: '37.15.63.130', port: 4232 },     // Mazinga Server (ES)
  { host: '85.137.248.210', port: 56612 },  // MO-Tardis (NL)
  { host: '185.213.22.235', port: 4661 },   // anarchia networks 2 (BE)
  { host: '91.208.162.87', port: 4232 },    // 旧列表保留，实测可登录
  { host: '146.19.248.158', port: 4325 },   // 备用（实测可登录）
  { host: '176.123.5.89', port: 4725 },     // 后备：eMule Sunrise (MD) ~51.8k users（本机探测超时）
  { host: '213.252.245.239', port: 43333 }, // 后备：Astra-3 (LT) ~2.9k users（本机探测超时）
];

function randomHex16(): string {
  let out = '';
  for (let i = 0; i < 16; i++) {
    out += Math.floor(Math.random() * 256).toString(16).padStart(2, '0');
  }
  return out;
}

class Ed2kBlock {
  index: number = 0;
  piece: number = 0;
  start: number = 0;
  end: number = 0;
  state: number = BLOCK_PENDING;
  owners: number[] = [];
  received: number = 0;

  constructor(index: number, piece: number, start: number, end: number) {
    this.index = index;
    this.piece = piece;
    this.start = start;
    this.end = end;
  }

  size(): number {
    return this.end - this.start;
  }
}

class Ed2kPeerSession {
  id: number = 0;
  ip: string = '';
  port: number = 0;
  sourceIndex: number = -1;
  conn: Ed2kConnection;
  state: number = ED2K_PEER_DIALING;
  inFlight: number[] = [];
  bytesTotal: number = 0;
  windowBytes: number = 0;
  windowStart: number = 0;
  speedBps: number = 0;
  activeSince: number = 0;
  lastDataAt: number = 0;
  queueSince: number = 0;
  lastRank: number = -1;
  complete: boolean = false;
  dead: boolean = false;
  dropped: boolean = false;
  cleanupDone: boolean = false;

  constructor(id: number, ip: string, port: number, sourceIndex: number, conn: Ed2kConnection) {
    this.id = id;
    this.ip = ip;
    this.port = port;
    this.sourceIndex = sourceIndex;
    this.conn = conn;
    this.queueSince = Date.now();
  }
}

export class Ed2kDownloader extends BaseDownloader {
  private partFile: fs.File | null = null;
  private partPath: string = '';
  private fileHash: string = '';
  private fileSize: number = 0;
  private pieceCount: number = 0;
  private blocks: Ed2kBlock[] = [];
  private blocksLeft: number = 0;
  private pieceDoneBlocks: number[] = [];
  private pieceVerified: boolean[] = [];
  private verifiedBytes: number = 0;
  private receivedApprox: number = 0;
  private pieceHashes: string[] | null = null;
  private resumeDone: boolean = false;

  private clientHash: string = '';
  private clientId: number = 0;
  private serverHost: string = '';
  private serverPort: number = 0;

  private sources: Ed2kSource[] = [];
  private sourceIndex: Map<string, number> = new Map();
  private sourceState: number[] = [];
  private sourceDialedAt: number[] = [];

  private peers: Ed2kPeerSession[] = [];
  private nextPeerId: number = 1;
  private dialing: number = 0;
  private discovering: boolean = false;
  private lastDiscoverAt: number = 0;

  private tickTimer: number = -1;
  private lastUiFlush: number = 0;
  private progressDirty: boolean = false;
  private chunksDirty: boolean = false;
  private idleSince: number = 0;
  private finished: boolean = false;
  private fatalError: AppError | null = null;
  private finishWaiter: (() => void) | null = null;

  // —— 入口 ——
  async start(): Promise<void> {
    this.pauseRequested = false;
    this.finished = false;
    this.fatalError = null;
    this.clientHash = randomHex16();

    const parsed = this.parseTaskLink();
    this.fileHash = parsed.hash;
    this.fileSize = parsed.size;
    const fileName = parsed.name.length > 0 ? parsed.name : this.task.name;
    this.task.name = fileName;
    this.task.totalBytes = this.fileSize;
    this.task.receivedBytes = 0;
    this.task.recalcProgress();

    const ext = this.task.protocolExt.type === 'ed2k' ? this.task.protocolExt : null;
    if (ext !== null) {
      this.task.protocolExt = makeEd2kExt(ext.serverAddr, ext.serverPort, this.fileHash, this.fileSize);
    } else {
      this.task.protocolExt = makeEd2kExt('', 4661, this.fileHash, this.fileSize);
    }
    this.log(LogLevel.INFO, LogEvent.CONNECT, `eD2k 任务启动：${fileName}（${this.fileSize} 字节）`);

    this.buildPieces();
    this.openPartFile();

    // 单 piece 且非整块倍数文件：整文件哈希即 piece 哈希，可立即校验续传；
    // 整块倍数（含恰好 9728000 字节）需先向对端取哈希集（终哈希含追加的空块哈希）
    if (!this.needsHashSet()) {
      const single: string[] = [];
      if (this.fileSize > 0) {
        single.push(this.fileHash);
      }
      this.pieceHashes = single;
      this.tryResumeScan();
    }
    if (this.blocksLeft === 0) {
      await this.finalize();
      const fe = this.takeFatalError();
      if (fe !== null) {
        throw new AppError(fe.code, fe.messageZh, fe.cause);
      }
      return;
    }

    this.startTick();
    await this.discoverSources();
    if (this.pauseRequested || this.destroyed) {
      return;
    }
    const fe2 = this.takeFatalError();
    if (fe2 !== null) {
      throw new AppError(fe2.code, fe2.messageZh, fe2.cause);
    }
    if (this.finished) {
      return;
    }
    if (this.sources.length === 0) {
      this.stopTick();
      throw new AppError(AppErrCode.E_TIMEOUT, '未找到可用的 eD2k 下载源', 'no sources');
    }
    this.scheduleDial();
    await this.waitFinished();
    const fe3 = this.takeFatalError();
    if (fe3 !== null) {
      throw new AppError(fe3.code, fe3.messageZh, fe3.cause);
    }
  }

  private waitFinished(): Promise<void> {
    if (this.finished || this.pauseRequested || this.destroyed || this.fatalError !== null) {
      return Promise.resolve();
    }
    return new Promise<void>((resolve: (v: void) => void) => {
      this.finishWaiter = resolve;
    });
  }

  private takeFatalError(): AppError | null {
    const e = this.fatalError;
    this.fatalError = null;
    return e;
  }

  private signalEnd(): void {
    if (this.finishWaiter !== null) {
      const w = this.finishWaiter;
      this.finishWaiter = null;
      w();
    }
  }

  private parseTaskLink(): Ed2kParseResult {
    try {
      const p = parseEd2k(this.task.url);
      return { name: p.name, size: p.size, hash: p.hash };
    } catch (e) {
      const parts = this.task.url.split('|');
      const name = parts.length > 2 ? parts[2] : this.task.name;
      const size = parts.length > 3 ? parseInt(parts[3], 10) : 0;
      const hash = parts.length > 4 ? parts[4].toLowerCase() : '';
      if (hash.length !== 32 || isNaN(size) || size < 0) {
        throw new AppError(AppErrCode.E_PARSE, 'ed2k 链接格式错误');
      }
      const res: Ed2kParseResult = { name: name, size: size, hash: hash };
      return res;
    }
  }

  // —— 分块结构与文件 ——
  private buildPieces(): void {
    const pieceSize = ed2kPieceSize();
    this.pieceCount = this.fileSize > 0 ? Math.ceil(this.fileSize / pieceSize) : 0;
    this.blocks = [];
    this.pieceDoneBlocks = new Array<number>(this.pieceCount).fill(0);
    this.pieceVerified = new Array<boolean>(this.pieceCount).fill(false);
    this.task.chunks = [];
    let gi = 0;
    for (let p = 0; p < this.pieceCount; p++) {
      const pStart = p * pieceSize;
      const pEnd = Math.min(pStart + pieceSize, this.fileSize);
      for (let kb = 0; kb < ED2K_BLOCKS_PER_PIECE; kb++) {
        const bs = pStart + kb * ED2K_BLOCK_SIZE;
        if (bs >= pEnd) {
          break;
        }
        const be = Math.min(bs + ED2K_BLOCK_SIZE, pEnd);
        this.blocks.push(new Ed2kBlock(gi, p, bs, be));
        gi++;
      }
      this.task.chunks.push(new ChunkInfo(p, ChunkKind.PIECE, pStart, pEnd - 1));
    }
    this.blocksLeft = this.blocks.length;
    this.verifiedBytes = 0;
    this.receivedApprox = 0;
    this.pieceHashes = null;
    this.resumeDone = false;
    this.chunksDirty = true;
  }

  private pieceBlockCount(piece: number): number {
    const pieceSize = ed2kPieceSize();
    const pStart = piece * pieceSize;
    const len = Math.min(pieceSize, this.fileSize - pStart);
    return len > 0 ? Math.ceil(len / ED2K_BLOCK_SIZE) : 0;
  }

  private needsHashSet(): boolean {
    if (this.pieceCount > 1) {
      return true;
    }
    // 单 piece 但大小恰为块整数倍：终哈希 = MD4(pieceHash + 空块哈希)，piece 哈希 ≠ 链接哈希
    return this.fileSize > 0 && this.fileSize % ed2kPieceSize() === 0;
  }

  private pieceHashAt(piece: number): string {
    if (this.pieceHashes !== null && piece < this.pieceHashes.length) {
      return this.pieceHashes[piece];
    }
    return '';
  }

  private openPartFile(): void {
    this.partPath = FileUtil.partPath(this.task.savePath, this.task.id, 0);
    try {
      FileUtil.ensureDir(this.task.savePath);
      this.partFile = FileUtil.openWrite(this.partPath, false);
    } catch (e) {
      throw new AppError(AppErrCode.E_FILE, '文件读写失败', `open part failed: ${JSON.stringify(e)}`);
    }
  }

  private closePartFile(): void {
    if (this.partFile !== null) {
      FileUtil.close(this.partFile);
      this.partFile = null;
    }
  }

  // 从 part 文件读取 [offset, offset+len) 到 ArrayBuffer；返回实际读取字节数
  private readFileInto(ab: ArrayBuffer, offset: number, len: number): number {
    const file = this.partFile;
    if (file === null) {
      return 0;
    }
    const opts: ReadOptions = { offset: offset, length: len };
    return fs.readSync(file.fd, ab, opts);
  }

  // 写入一段数据（data 的 [off, off+take)）到文件位置 pos
  private writeDataAt(pos: number, data: ArrayBuffer, off: number, take: number): void {
    const file = this.partFile;
    if (file === null) {
      throw new AppError(AppErrCode.E_FILE, '文件读写失败', 'part file not open');
    }
    let buf: ArrayBuffer = data;
    if (off !== 0 || take !== data.byteLength) {
      buf = data.slice(off, off + take);
    }
    try {
      FileUtil.writeAt(file, pos, buf);
    } catch (e) {
      throw new AppError(AppErrCode.E_FILE, '文件读写失败', `writeAt(${pos}): ${JSON.stringify(e)}`);
    }
  }

  // —— 续传：对已有 part 文件逐 piece 校验 ——
  private tryResumeScan(): void {
    if (this.resumeDone) {
      return;
    }
    if (this.needsHashSet() && this.pieceHashes === null) {
      return;
    }
    this.resumeDone = true;
    const partSize = FileUtil.fileSize(this.partPath);
    if (partSize <= 0 || this.pieceCount === 0) {
      return;
    }
    this.log(LogLevel.INFO, LogEvent.VERIFY, `检测到临时文件（${partSize} 字节），逐 piece 校验续传进度`);
    const pieceSize = ed2kPieceSize();
    let validPieces = 0;
    for (let p = 0; p < this.pieceCount; p++) {
      const start = p * pieceSize;
      const len = Math.min(pieceSize, this.fileSize - start);
      if (start + len > partSize) {
        continue;
      }
      const expected = this.pieceHashAt(p);
      if (expected.length === 0) {
        continue;
      }
      try {
        const ab = new ArrayBuffer(len);
        const n = this.readFileInto(ab, start, len);
        if (n < len) {
          continue;
        }
        const actual = NativeBridge.calcEd2kHashBlock(new Uint8Array(ab));
        if (actual === expected) {
          this.markPieceVerified(p);
          validPieces++;
        }
      } catch (e) {
        // 读取/校验异常：该 piece 重新下载
      }
    }
    if (validPieces > 0) {
      this.log(LogLevel.INFO, LogEvent.VERIFY,
        `续传校验：${validPieces}/${this.pieceCount} 个 piece 有效，可跳过 ${this.verifiedBytes} 字节`);
    }
    this.chunksDirty = true;
    this.progressDirty = true;
  }

  private markPieceVerified(piece: number): void {
    if (this.pieceVerified[piece]) {
      return;
    }
    const pieceSize = ed2kPieceSize();
    const pStart = piece * pieceSize;
    const len = Math.min(pieceSize, this.fileSize - pStart);
    this.pieceVerified[piece] = true;
    const base = piece * ED2K_BLOCKS_PER_PIECE;
    const cnt = this.pieceBlockCount(piece);
    for (let i = 0; i < cnt; i++) {
      const bi = base + i;
      if (bi >= this.blocks.length) {
        break;
      }
      const b = this.blocks[bi];
      if (b.state !== BLOCK_DONE) {
        b.state = BLOCK_DONE;
        b.received = b.size();
        b.owners = [];
        this.blocksLeft--;
      }
    }
    this.pieceDoneBlocks[piece] = cnt;
    this.verifiedBytes += len;
    if (this.receivedApprox < this.verifiedBytes) {
      this.receivedApprox = this.verifiedBytes;
    }
    const ch = this.task.chunks[piece];
    if (ch !== undefined) {
      ch.downloaded = len;
      ch.status = ChunkStatus.DONE;
    }
    this.progressDirty = true;
  }

  // —— 来源发现（多服务器并行 + 并集 + 周期刷新）——
  private candidateServers(): Ed2kServerEndpoint[] {
    const out: Ed2kServerEndpoint[] = [];
    if (this.task.protocolExt.type === 'ed2k' && this.task.protocolExt.serverAddr.length > 0 &&
      this.task.protocolExt.serverAddr !== '127.0.0.1') {
      const custom: Ed2kServerEndpoint = {
        host: this.task.protocolExt.serverAddr,
        port: this.task.protocolExt.serverPort > 0 ? this.task.protocolExt.serverPort : 4661,
      };
      out.push(custom);
    }
    for (const s of DEFAULT_SERVERS) {
      let dup = false;
      for (const e of out) {
        if (e.host === s.host && e.port === s.port) {
          dup = true;
          break;
        }
      }
      if (!dup) {
        out.push(s);
      }
    }
    return out;
  }

  private mergeSources(list: Ed2kSource[]): number {
    let added = 0;
    for (const src of list) {
      if (this.sources.length >= ED2K_MAX_SOURCES) {
        break;
      }
      const key = `${src.ip}:${src.port}`;
      if (this.sourceIndex.has(key)) {
        continue;
      }
      this.sources.push(src);
      this.sourceIndex.set(key, this.sources.length - 1);
      this.sourceState.push(SOURCE_NEW);
      this.sourceDialedAt.push(0);
      added++;
    }
    return added;
  }

  private async discoverSources(): Promise<void> {
    if (this.discovering) {
      return;
    }
    this.discovering = true;
    this.lastDiscoverAt = Date.now();
    const servers = this.candidateServers();
    const tasks: Promise<Ed2kSource[]>[] = [];
    for (const srv of servers) {
      const p = this.queryServer(srv.host, srv.port).then((list: Ed2kSource[]) => {
        this.mergeSources(list);
        this.scheduleDial();
        return list;
      });
      tasks.push(p);
    }
    const results: Ed2kSource[][] = await Promise.all(tasks);
    let found = 0;
    for (const r of results) {
      found += r.length;
    }
    this.discovering = false;
    this.log(LogLevel.INFO, LogEvent.ANNOUNCE,
      `eD2k 来源发现完成：${servers.length} 台服务器返回 ${found} 条，去重后 ${this.sources.length} 个来源`);
  }

  private refreshSources(): void {
    if (this.discovering || this.finished || this.pauseRequested || this.destroyed) {
      return;
    }
    this.discovering = true;
    this.lastDiscoverAt = Date.now();
    const servers = this.candidateServers();
    const tasks: Promise<Ed2kSource[]>[] = [];
    for (const srv of servers) {
      tasks.push(this.queryServer(srv.host, srv.port));
    }
    const all: Promise<Ed2kSource[][]> = Promise.all(tasks);
    all.then((results: Ed2kSource[][]) => {
      let added = 0;
      for (const r of results) {
        added += this.mergeSources(r);
      }
      this.discovering = false;
      if (added > 0) {
        this.log(LogLevel.INFO, LogEvent.ANNOUNCE, `来源刷新新增 ${added} 个，累计 ${this.sources.length} 个`);
        this.scheduleDial();
      }
    }).catch((e: Object) => {
      this.discovering = false;
    });
  }

  private async queryServer(host: string, port: number): Promise<Ed2kSource[]> {
    const conn = new Ed2kConnection();
    const out: Ed2kSource[] = [];
    try {
      await conn.connect(host, port, ED2K_SERVER_CONNECT_TIMEOUT_MS, 'eD2k 服务器连接失败');
      await conn.send(buildLoginFrame(randomHex16(), 0, ED2K_CLIENT_PORT));
      const deadline = Date.now() + ED2K_SERVER_REPLY_TIMEOUT_MS;
      let loggedIn = false;
      let tcpFlags = 0;
      while (Date.now() < deadline) {
        const f = await conn.next(Math.max(1, deadline - Date.now()));
        if (f === null) {
          break;
        }
        if (f.opcode === OP_IDCHANGE) {
          const info = parseIdChange(f.payload);
          tcpFlags = info.tcpFlags;
          if (info.clientId !== 0) {
            this.clientId = info.clientId;
          }
          loggedIn = true;
          break;
        }
        if (f.opcode === OP_REJECT) {
          break;
        }
      }
      if (!loggedIn) {
        return out;
      }
      const useObfu = (tcpFlags & 0x0400) !== 0;
      await conn.send(buildGetSourcesFrame(this.fileHash, this.fileSize, useObfu));
      const windowEnd = Date.now() + ED2K_SOURCES_WINDOW_MS;
      while (Date.now() < windowEnd) {
        const f = await conn.next(Math.max(1, windowEnd - Date.now()));
        if (f === null) {
          break;
        }
        if (f.opcode === OP_FOUNDSOURCES) {
          const r = parseFoundSources(f.payload);
          for (const s of r.sources) {
            out.push(s);
          }
        } else if (f.opcode === OP_FOUNDSOURCES_OBFU) {
          const r2 = parseFoundSourcesObfu(f.payload);
          for (const s2 of r2.sources) {
            out.push(s2);
          }
        }
      }
    } catch (e) {
      // 单台服务器失败忽略
    } finally {
      await conn.close();
    }
    return out;
  }

  // —— 拨号调度 ——
  private scheduleDial(): void {
    if (this.finished || this.pauseRequested || this.destroyed) {
      return;
    }
    if (this.peers.length >= ED2K_MAX_PEERS) {
      return;
    }
    let guard = 0;
    while (this.dialing < ED2K_DIAL_CONCURRENCY && this.peers.length < ED2K_MAX_PEERS && guard < 8) {
      guard++;
      const idx = this.pickCandidateSource();
      if (idx < 0) {
        break;
      }
      this.sourceState[idx] = SOURCE_DIALING;
      this.sourceDialedAt[idx] = Date.now();
      this.startDial(this.sources[idx], idx);
    }
  }

  private pickCandidateSource(): number {
    const now = Date.now();
    for (let i = 0; i < this.sources.length; i++) {
      if (this.sourceState[i] === SOURCE_NEW) {
        return i;
      }
      if (this.sourceState[i] === SOURCE_FAILED && now - this.sourceDialedAt[i] >= ED2K_SOURCE_RETRY_MS) {
        return i;
      }
    }
    return -1;
  }

  private countAvailableSources(): number {
    const now = Date.now();
    let n = 0;
    for (let i = 0; i < this.sources.length; i++) {
      if (this.sourceState[i] === SOURCE_NEW) {
        n++;
      } else if (this.sourceState[i] === SOURCE_FAILED && now - this.sourceDialedAt[i] >= ED2K_SOURCE_RETRY_MS) {
        n++;
      }
    }
    return n;
  }

  private startDial(src: Ed2kSource, sourceIdx: number): void {
    this.dialing++;
    const id = this.nextPeerId;
    this.nextPeerId++;
    const conn = new Ed2kConnection();
    const peer = new Ed2kPeerSession(id, src.ip, src.port, sourceIdx, conn);
    this.peers.push(peer);
    this.runPeer(peer).then(() => {
      this.endPeerBookkeeping(peer, false, null);
    }).catch((e: Object) => {
      this.endPeerBookkeeping(peer, true, e);
    });
  }

  private removePeerFromList(peer: Ed2kPeerSession): void {
    const idx = this.peers.indexOf(peer);
    if (idx >= 0) {
      this.peers.splice(idx, 1);
    }
  }

  private endPeerBookkeeping(peer: Ed2kPeerSession, failed: boolean, err: Object | null): void {
    if (peer.cleanupDone) {
      return;
    }
    peer.cleanupDone = true;
    peer.dead = true;
    const stopped = this.finished || this.pauseRequested || this.destroyed || this.fatalError !== null;
    if (failed && !peer.dropped && !stopped && err !== null) {
      this.log(LogLevel.WARN, LogEvent.DISCONNECT,
        `下载源 ${peer.ip}:${peer.port} 断开：${this.errorTextOf(err)}`);
    }
    if (peer.conn.isOpen()) {
      peer.conn.close().catch((e: Object) => {
        // 忽略
      });
    }
    this.removePeerFromList(peer);
    this.releasePeerBlocks(peer);
    if (peer.sourceIndex >= 0 && peer.sourceIndex < this.sourceState.length) {
      if (!this.finished) {
        this.sourceState[peer.sourceIndex] = SOURCE_FAILED;
        this.sourceDialedAt[peer.sourceIndex] = Date.now();
      }
    }
    if (!stopped) {
      this.scheduleDial();
    }
  }

  private errorTextOf(e: Object): string {
    if (e instanceof AppError) {
      const ae: AppError = e as AppError;
      return ae.messageZh;
    }
    if (e instanceof Error) {
      const er: Error = e as Error;
      return er.message;
    }
    return JSON.stringify(e);
  }

  private throwIfStopped(): void {
    if (this.destroyed || this.pauseRequested || this.finished) {
      throw new AppError(AppErrCode.E_CANCELLED, '已停止', 'stopped');
    }
  }

  // —— 单个下载源的完整生命周期 ——
  private async runPeer(peer: Ed2kPeerSession): Promise<void> {
    const conn = peer.conn;
    try {
      await conn.connect(peer.ip, peer.port, ED2K_PEER_CONNECT_TIMEOUT_MS, 'eD2k 下载源连接失败');
    } catch (e) {
      this.dialing = Math.max(0, this.dialing - 1);
      if (e instanceof AppError) {
        const ae: AppError = e as AppError;
        throw new AppError(ae.code, ae.messageZh, ae.cause);
      }
      throw new AppError(AppErrCode.E_NET, 'eD2k 下载源连接失败', JSON.stringify(e));
    }
    this.dialing = Math.max(0, this.dialing - 1);
    this.scheduleDial();
    this.throwIfStopped();
    peer.state = ED2K_PEER_HANDSHAKE;

    // 1. HELLO
    const hello = buildClientHelloFrame(this.clientHash, this.clientId, ED2K_CLIENT_PORT,
      this.serverHost.length > 0 ? this.serverHost : peer.ip,
      this.serverPort > 0 ? this.serverPort : 4661);
    await conn.send(hello);
    const ack = await conn.waitOpcode([OP_HELLOANSWER, OP_HELLO], ED2K_HANDSHAKE_TIMEOUT_MS);
    if (ack === null) {
      throw new AppError(AppErrCode.E_TIMEOUT, '下载源握手超时', 'HELLO timeout');
    }

    // 2. 文件状态
    await conn.send(buildSetReqFileIdFrame(this.fileHash));
    let st = await conn.waitOpcode([OP_FILESTATUS, OP_FILEREQANSNOFIL], ED2K_HANDSHAKE_TIMEOUT_MS);
    if (st === null) {
      throw new AppError(AppErrCode.E_TIMEOUT, '下载源文件状态查询超时', 'FILESTATUS timeout');
    }
    if (st.opcode === OP_FILEREQANSNOFIL) {
      throw new AppError(AppErrCode.E_FILE, '下载源不提供该文件', 'OP_FILEREQANSNOFIL');
    }
    const fsInfo = parseFileStatus(st.payload);
    if (fsInfo.fileHash !== this.fileHash) {
      throw new AppError(AppErrCode.E_PROTO, '下载源返回的文件哈希不匹配', fsInfo.fileHash);
    }
    peer.complete = this.isStatusComplete(fsInfo.status, this.pieceCount);

    // 3. 分块哈希集（多 piece 文件仅首次需要）
    if (this.needsHashSet() && this.pieceHashes === null) {
      await conn.send(buildHashSetRequestFrame(this.fileHash));
      st = await conn.waitOpcode([OP_HASHSETANSWER, OP_FILEREQANSNOFIL], ED2K_HANDSHAKE_TIMEOUT_MS);
      if (st === null) {
        throw new AppError(AppErrCode.E_TIMEOUT, '分块哈希集获取超时', 'HASHSET timeout');
      }
      if (st.opcode === OP_FILEREQANSNOFIL) {
        throw new AppError(AppErrCode.E_FILE, '下载源不提供该文件', 'NOFILE(hashset)');
      }
      const hs = parseHashSetAnswer(st.payload);
      if (!this.applyHashSet(hs.fileHash, hs.hashes)) {
        throw new AppError(AppErrCode.E_PROTO, '分块哈希集校验失败', 'hashset mismatch');
      }
    }
    if (!this.resumeDone) {
      this.tryResumeScan();
    }
    if (this.blocksLeft === 0) {
      await this.finalize();
      return;
    }

    // 4. 上传请求 → 排队（保留会话）→ 等待被接受
    await conn.send(buildStartUploadReqFrame(this.fileHash));
    const queueDeadline = Date.now() + ED2K_QUEUE_WAIT_TIMEOUT_MS;
    let accepted = false;
    while (!accepted) {
      this.throwIfStopped();
      const remain = queueDeadline - Date.now();
      if (remain <= 0) {
        throw new AppError(AppErrCode.E_TIMEOUT, '下载源排队超时', 'queue timeout');
      }
      const f = await conn.next(Math.min(remain, 1500));
      if (f === null) {
        if (!conn.isOpen()) {
          throw new AppError(AppErrCode.E_NET, '下载源连接已断开', conn.reason());
        }
        continue;
      }
      if (f.opcode === OP_ACCEPTUPLOADREQ) {
        accepted = true;
        break;
      }
      if (f.opcode === OP_QUEUERANK) {
        if (peer.state !== ED2K_PEER_QUEUED) {
          peer.state = ED2K_PEER_QUEUED;
          peer.queueSince = Date.now();
          this.log(LogLevel.INFO, LogEvent.CONNECT, `下载源 ${peer.ip}:${peer.port} 进入排队，保留等待上传槽`);
        }
        peer.lastRank = f.payload.length >= 2 ? (f.payload[0] | (f.payload[1] << 8)) : -1;
        peer.queueSince = Date.now();
        continue;
      }
      if (f.opcode === OP_FILEREQANSNOFIL) {
        throw new AppError(AppErrCode.E_FILE, '下载源不提供该文件', 'NOFILE(upload)');
      }
      if (f.opcode === OP_OUTOFPARTREQS || f.opcode === OP_CANCELTRANSFER) {
        throw new AppError(AppErrCode.E_NET, '下载源拒绝上传请求', 'upload refused');
      }
      // OP_SERVERMESSAGE / 其它帧忽略
    }

    // 5. 活跃下载：流水线窗口 + 帧处理循环
    peer.state = ED2K_PEER_ACTIVE;
    peer.activeSince = Date.now();
    peer.windowStart = Date.now();
    peer.windowBytes = 0;
    peer.lastDataAt = Date.now();
    this.log(LogLevel.INFO, LogEvent.CONNECT,
      `下载源就绪 ${peer.ip}:${peer.port}（active=${this.countActivePeers()} queued=${this.countQueuedPeers()}）`);

    while (true) {
      this.throwIfStopped();
      if (this.blocksLeft === 0) {
        return;
      }
      await this.refillPeer(peer);
      const f = await conn.next(200);
      if (f === null) {
        if (!conn.isOpen()) {
          throw new AppError(AppErrCode.E_NET, '下载源连接已断开', conn.reason());
        }
        continue;
      }
      this.handleActiveFrame(peer, f);
    }
  }

  private isStatusComplete(statusBytes: Uint8Array, bitCount: number): boolean {
    if (bitCount <= 0) {
      return false;
    }
    for (let i = 0; i < bitCount; i++) {
      const byteIdx = i >> 3;
      const bit = 1 << (i & 7);
      if (byteIdx >= statusBytes.length || (statusBytes[byteIdx] & bit) === 0) {
        return false;
      }
    }
    return true;
  }

  private applyHashSet(fileHash: string, hashes: string[]): boolean {
    if (fileHash !== this.fileHash || this.pieceCount <= 0) {
      return false;
    }
    if (hashes.length < this.pieceCount) {
      return false;
    }
    const pieceHashes: string[] = [];
    for (let i = 0; i < this.pieceCount; i++) {
      pieceHashes.push(hashes[i]);
    }
    const pieceSize = ed2kPieceSize();
    const exactMultiple = this.fileSize > 0 && this.fileSize % pieceSize === 0;
    let ok = false;
    try {
      // 常规：最终哈希 = MD4(串联各 piece 哈希)，C++ 侧按「非整除」语义推导
      if (NativeBridge.calcEd2kHashFinal(pieceHashes) === this.fileHash) {
        ok = true;
      }
      if (!ok && exactMultiple) {
        const withEmpty: string[] = pieceHashes.slice(0);
        withEmpty.push(ED2K_EMPTY_BLOCK_HASH);
        if (NativeBridge.calcEd2kHashFinal(withEmpty) === this.fileHash) {
          ok = true;
        } else if (hashes.length > this.pieceCount) {
          const included: string[] = [];
          for (let i = 0; i <= this.pieceCount; i++) {
            included.push(hashes[i]);
          }
          if (NativeBridge.calcEd2kHashFinal(included) === this.fileHash) {
            ok = true;
          }
        }
      }
    } catch (e) {
      ok = false;
    }
    if (ok) {
      this.pieceHashes = pieceHashes;
    }
    return ok;
  }

  // —— 块调度 ——
  private countActivePeers(): number {
    let n = 0;
    for (const p of this.peers) {
      if (p.state === ED2K_PEER_ACTIVE && !p.dead) {
        n++;
      }
    }
    return n;
  }

  private countQueuedPeers(): number {
    let n = 0;
    for (const p of this.peers) {
      if (p.state === ED2K_PEER_QUEUED && !p.dead) {
        n++;
      }
    }
    return n;
  }

  private findPeer(id: number): Ed2kPeerSession | null {
    for (const p of this.peers) {
      if (p.id === id) {
        return p;
      }
    }
    return null;
  }

  private pickBlock(peer: Ed2kPeerSession): number {
    let best = -1;
    let bestScore = -1;
    for (let i = 0; i < this.blocks.length; i++) {
      const b = this.blocks[i];
      if (b.state !== BLOCK_PENDING) {
        continue;
      }
      // 完成度高的 piece 优先（尽快凑齐校验）；同 piece 内按块序
      const score = this.pieceDoneBlocks[b.piece] * 100000 - b.index;
      if (score > bestScore) {
        bestScore = score;
        best = i;
      }
    }
    if (best >= 0) {
      return best;
    }
    // Endgame：剩余少量块时，把在途块重复分给第二个源，谁先到算谁
    if (this.blocksLeft <= ED2K_ENDGAME_BLOCKS) {
      for (let i = 0; i < this.blocks.length; i++) {
        const b = this.blocks[i];
        if (b.state === BLOCK_INFLIGHT && b.owners.length < 2 && b.owners.indexOf(peer.id) < 0) {
          return i;
        }
      }
    }
    return -1;
  }

  private async refillPeer(peer: Ed2kPeerSession): Promise<void> {
    const picked: number[] = [];
    let guard = 0;
    while (peer.inFlight.length < ED2K_PEER_WINDOW_BLOCKS && guard < 8) {
      guard++;
      const idx = this.pickBlock(peer);
      if (idx < 0) {
        break;
      }
      const b = this.blocks[idx];
      if (b.state === BLOCK_PENDING) {
        b.state = BLOCK_INFLIGHT;
        b.owners = [peer.id];
      } else if (b.owners.indexOf(peer.id) < 0) {
        b.owners.push(peer.id);
      }
      peer.inFlight.push(idx);
      picked.push(idx);
    }
    for (let i = 0; i < picked.length; i += 3) {
      const starts: number[] = [];
      const ends: number[] = [];
      for (let j = 0; j < 3 && i + j < picked.length; j++) {
        const b2 = this.blocks[picked[i + j]];
        starts.push(b2.start);
        ends.push(b2.end);
      }
      const frame = buildRequestPartsFrame(this.fileHash, starts, ends, this.fileSize > 0xFFFFFFFF);
      await peer.conn.send(frame);
    }
  }

  private releasePeerBlocks(peer: Ed2kPeerSession): void {
    for (const gi of peer.inFlight) {
      if (gi < 0 || gi >= this.blocks.length) {
        continue;
      }
      const b = this.blocks[gi];
      const pos = b.owners.indexOf(peer.id);
      if (pos >= 0) {
        b.owners.splice(pos, 1);
      }
      if (b.state === BLOCK_INFLIGHT && b.owners.length === 0) {
        b.state = BLOCK_PENDING;
      }
    }
    peer.inFlight = [];
  }

  private handleActiveFrame(peer: Ed2kPeerSession, f: DecodedFrame): void {
    if (f.opcode === OP_SENDINGPART || f.opcode === OP_SENDINGPART_I64) {
      this.handleSendingPart(peer, f);
      return;
    }
    if (f.opcode === OP_OUTOFPARTREQS || f.opcode === OP_CANCELTRANSFER || f.opcode === OP_FILEREQANSNOFIL) {
      throw new AppError(AppErrCode.E_NET, '下载源中断传输', `opcode=${f.opcode}`);
    }
    // 其它帧忽略
  }

  private handleSendingPart(peer: Ed2kPeerSession, f: DecodedFrame): void {
    const data = f.data;
    if (data === null) {
      return;
    }
    const hdr: Ed2kPartHeader | null = parseSendingPartHeader(f.opcode, f.payload);
    if (hdr === null) {
      throw new AppError(AppErrCode.E_PROTO, '协议错误', 'bad SENDINGPART header');
    }
    if (hdr.fileHash !== this.fileHash) {
      throw new AppError(AppErrCode.E_PROTO, '协议错误', 'SENDINGPART hash mismatch');
    }
    const len = data.byteLength;
    if (len <= 0) {
      return;
    }
    if (hdr.begin < 0 || hdr.begin + len > this.fileSize) {
      throw new AppError(AppErrCode.E_PROTO, '协议错误',
        `SENDINGPART range ${hdr.begin}+${len} out of file ${this.fileSize}`);
    }
    peer.lastDataAt = Date.now();
    peer.bytesTotal += len;
    peer.windowBytes += len;

    const pieceSize = ed2kPieceSize();
    const absEnd = hdr.begin + len;
    let pos = hdr.begin;
    let off = 0;
    while (pos < absEnd) {
      const piece = Math.floor(pos / pieceSize);
      const pieceStart = piece * pieceSize;
      const kb = Math.floor((pos - pieceStart) / ED2K_BLOCK_SIZE);
      const gi = piece * ED2K_BLOCKS_PER_PIECE + kb;
      if (gi < 0 || gi >= this.blocks.length) {
        throw new AppError(AppErrCode.E_PROTO, '协议错误', `block index out of range pos=${pos}`);
      }
      const block = this.blocks[gi];
      const segEnd = Math.min(block.end, absEnd);
      const take = segEnd - pos;
      if (take <= 0) {
        throw new AppError(AppErrCode.E_PROTO, '协议错误', `block segment invalid pos=${pos}`);
      }
      this.writeDataAt(pos, data, off, take);
      if (block.state !== BLOCK_DONE) {
        const before = block.received;
        block.received = Math.min(block.size(), before + take);
        if (block.owners.indexOf(peer.id) >= 0) {
          this.receivedApprox += block.received - before;
          if (this.receivedApprox > this.fileSize) {
            this.receivedApprox = this.fileSize;
          }
        }
        if (block.received >= block.size()) {
          this.completeBlock(gi, peer);
        }
      }
      pos = segEnd;
      off += take;
    }
    this.progressDirty = true;
  }

  private completeBlock(gi: number, peer: Ed2kPeerSession | null): void {
    const b = this.blocks[gi];
    if (b.state === BLOCK_DONE) {
      return;
    }
    b.state = BLOCK_DONE;
    this.blocksLeft--;
    for (const oid of b.owners) {
      const op = this.findPeer(oid);
      if (op !== null) {
        const pos = op.inFlight.indexOf(gi);
        if (pos >= 0) {
          op.inFlight.splice(pos, 1);
        }
      }
    }
    b.owners = [];
    if (peer !== null) {
      const pos2 = peer.inFlight.indexOf(gi);
      if (pos2 >= 0) {
        peer.inFlight.splice(pos2, 1);
      }
    }
    this.pieceDoneBlocks[b.piece]++;
    this.chunksDirty = true;
    this.progressDirty = true;
    if (this.pieceDoneBlocks[b.piece] >= this.pieceBlockCount(b.piece)) {
      this.verifyPiece(b.piece);
    }
  }

  private verifyPiece(piece: number): void {
    if (this.pieceVerified[piece]) {
      return;
    }
    const expected = this.pieceHashAt(piece);
    if (expected.length === 0) {
      return;
    }
    const pieceSize = ed2kPieceSize();
    const start = piece * pieceSize;
    const len = Math.min(pieceSize, this.fileSize - start);
    let actual = '';
    try {
      const ab = new ArrayBuffer(len);
      const n = this.readFileInto(ab, start, len);
      if (n < len) {
        this.log(LogLevel.WARN, LogEvent.VERIFY, `piece ${piece + 1}/${this.pieceCount} 读取不完整，重置重下`);
        this.resetPiece(piece);
        return;
      }
      actual = NativeBridge.calcEd2kHashBlock(new Uint8Array(ab));
    } catch (e) {
      this.log(LogLevel.WARN, LogEvent.VERIFY, `piece ${piece + 1}/${this.pieceCount} 校验读取失败，重置重下`);
      this.resetPiece(piece);
      return;
    }
    if (actual === expected) {
      this.pieceVerified[piece] = true;
      this.verifiedBytes += len;
      if (this.receivedApprox < this.verifiedBytes) {
        this.receivedApprox = this.verifiedBytes;
      }
      const ch = this.task.chunks[piece];
      if (ch !== undefined) {
        ch.downloaded = len;
        ch.status = ChunkStatus.DONE;
      }
      this.chunksDirty = true;
      this.progressDirty = true;
      if (this.blocksLeft === 0) {
        this.finalize().then(() => {
          // 完成或失败均已由 finalize/failWith 处理
        }).catch((e: Object) => {
          const err = e instanceof AppError ? e as AppError : new AppError(AppErrCode.E_FILE, 'eD2k 收尾失败', JSON.stringify(e));
          this.failWith(err);
        });
      }
    } else {
      this.log(LogLevel.WARN, LogEvent.VERIFY,
        `piece ${piece + 1}/${this.pieceCount} 哈希不匹配，重置重下`);
      this.resetPiece(piece);
    }
  }

  private resetPiece(piece: number): void {
    const pieceSize = ed2kPieceSize();
    const start = piece * pieceSize;
    const len = Math.min(pieceSize, this.fileSize - start);
    const base = piece * ED2K_BLOCKS_PER_PIECE;
    const cnt = this.pieceBlockCount(piece);
    for (let i = 0; i < cnt; i++) {
      const bi = base + i;
      if (bi >= this.blocks.length) {
        break;
      }
      const b = this.blocks[bi];
      if (b.state === BLOCK_DONE) {
        this.blocksLeft++;
      }
      for (const oid of b.owners) {
        const op = this.findPeer(oid);
        if (op !== null) {
          const pos = op.inFlight.indexOf(bi);
          if (pos >= 0) {
            op.inFlight.splice(pos, 1);
          }
        }
      }
      b.state = BLOCK_PENDING;
      b.owners = [];
      b.received = 0;
    }
    this.pieceDoneBlocks[piece] = 0;
    if (this.pieceVerified[piece]) {
      this.pieceVerified[piece] = false;
      this.verifiedBytes = Math.max(0, this.verifiedBytes - len);
    }
    this.receivedApprox = Math.max(this.verifiedBytes, this.receivedApprox - len);
    const ch = this.task.chunks[piece];
    if (ch !== undefined) {
      ch.downloaded = 0;
      ch.status = ChunkStatus.RUNNING;
    }
    this.chunksDirty = true;
    this.progressDirty = true;
  }

  // —— 主循环 tick：UI 刷新、慢源淘汰、来源刷新、空闲失败 ——
  private startTick(): void {
    if (this.tickTimer >= 0) {
      return;
    }
    this.tickTimer = setInterval(() => {
      this.onTick();
    }, ED2K_TICK_MS);
  }

  private stopTick(): void {
    if (this.tickTimer >= 0) {
      clearInterval(this.tickTimer);
      this.tickTimer = -1;
    }
  }

  private onTick(): void {
    if (this.finished || this.pauseRequested || this.destroyed) {
      return;
    }
    const now = Date.now();
    this.supervisePeers(now);
    if ((this.progressDirty || this.chunksDirty) && now - this.lastUiFlush >= ED2K_UI_FLUSH_MS) {
      this.flushUi(now);
    }
    this.scheduleDial();
    const refreshInterval = this.peers.length === 0 ? ED2K_SOURCE_REFRESH_EMPTY_MS : ED2K_SOURCE_REFRESH_MS;
    if (!this.discovering && now - this.lastDiscoverAt >= refreshInterval && this.blocksLeft > 0) {
      this.refreshSources();
    }
    if (this.peers.length === 0 && this.dialing === 0 && this.blocksLeft > 0) {
      if (this.idleSince === 0) {
        this.idleSince = now;
      } else if (now - this.idleSince > ED2K_IDLE_FAIL_MS) {
        this.failWith(new AppError(AppErrCode.E_TIMEOUT, 'eD2k 下载失败：没有可用的下载源', 'no peers'));
      }
    } else {
      this.idleSince = 0;
    }
  }

  private supervisePeers(now: number): void {
    const list = this.peers.slice();
    for (const p of list) {
      if (p.dead) {
        continue;
      }
      if (p.state === ED2K_PEER_ACTIVE) {
        const dt = now - p.windowStart;
        if (dt >= 3000) {
          p.speedBps = Math.floor(p.windowBytes * 1000 / dt);
          p.windowBytes = 0;
          p.windowStart = now;
        }
        if (p.inFlight.length > 0 && now - p.lastDataAt > ED2K_PEER_IDLE_TIMEOUT_MS) {
          this.dropPeer(p, '传输空闲超时');
        } else if (now - p.activeSince > ED2K_SLOW_GRACE_MS && p.speedBps > 0 &&
          p.speedBps < ED2K_SLOW_PEER_BPS && now - p.lastDataAt <= 4000 && this.hasAlternative()) {
          this.dropPeer(p, `速率过低（${p.speedBps} B/s）`);
        }
      }
    }
  }

  private hasAlternative(): boolean {
    if (this.countActivePeers() > 1) {
      return true;
    }
    if (this.countQueuedPeers() > 0) {
      return true;
    }
    if (this.dialing > 0) {
      return true;
    }
    return this.countAvailableSources() > 0;
  }

  private dropPeer(peer: Ed2kPeerSession, why: string): void {
    if (peer.dead) {
      return;
    }
    peer.dead = true;
    peer.dropped = true;
    this.log(LogLevel.WARN, LogEvent.DISCONNECT, `放弃下载源 ${peer.ip}:${peer.port}：${why}`);
    peer.conn.close().catch((e: Object) => {
      // 忽略
    });
    this.releasePeerBlocks(peer);
    if (!this.finished && !this.pauseRequested && !this.destroyed) {
      this.scheduleDial();
    }
  }

  private flushUi(now: number): void {
    this.lastUiFlush = now;
    if (this.progressDirty) {
      this.progressDirty = false;
      const target = Math.min(this.fileSize, this.receivedApprox);
      if (this.task.receivedBytes !== target) {
        this.task.receivedBytes = target;
        this.task.recalcProgress();
        this.emit('progress');
      }
    }
    if (this.chunksDirty) {
      this.chunksDirty = false;
      for (let p = 0; p < this.pieceCount; p++) {
        const ch = this.task.chunks[p];
        if (ch === undefined) {
          continue;
        }
        const total = ch.endByte - ch.startByte + 1;
        if (this.pieceVerified[p]) {
          ch.downloaded = total;
          ch.status = ChunkStatus.DONE;
        } else {
          const done = this.pieceDoneBlocks[p];
          const cnt = Math.max(1, this.pieceBlockCount(p));
          ch.downloaded = Math.min(total, Math.floor(total * done / cnt));
          ch.status = done > 0 ? ChunkStatus.RUNNING : ChunkStatus.PENDING;
        }
      }
      this.emit('chunks');
    }
  }

  // —— 收尾 ——
  private async finalize(): Promise<void> {
    if (this.finished || this.pauseRequested || this.destroyed) {
      return;
    }
    if (this.blocksLeft > 0) {
      return;
    }
    this.finished = true;
    this.stopTick();
    await this.closeAllPeers(true);
    this.closePartFile();
    this.progressDirty = false;
    this.chunksDirty = false;
    try {
      // 完整性依据：单 piece 的 MD4 与链接哈希比对通过；多 piece 的各 piece MD4 与哈希集比对通过，
      // 且哈希集已用 calcEd2kHashFinal 验证等于链接哈希（见 applyHashSet）。故无需再全量重读哈希。
      try {
        fs.truncateSync(this.partPath, this.fileSize);
      } catch (e) {
        // 截断失败不阻断合并
      }
      const finalFile = FileUtil.finalPath(this.task.savePath, this.task.name);
      const merged = FileUtil.mergeParts(this.task.savePath, this.task.id, 1, finalFile);
      FileUtil.cleanParts(this.task.savePath, this.task.id, 1);
      this.task.receivedBytes = merged;
      this.task.recalcProgress();
      for (let i = 0; i < this.task.chunks.length; i++) {
        const c = this.task.chunks[i];
        c.downloaded = c.endByte - c.startByte + 1;
        c.status = ChunkStatus.DONE;
      }
      this.emit('chunks');
      this.emit('progress');
      this.log(LogLevel.INFO, LogEvent.VERIFY, `eD2k 下载完成并通过哈希校验：${this.fileHash}`);
      this.setStatus(TaskStatus.COMPLETED);
    } catch (e) {
      this.finished = false;
      const err = e instanceof AppError ? e as AppError : new AppError(AppErrCode.E_FILE, 'eD2k 收尾失败', JSON.stringify(e));
      this.failWith(err);
      return;
    }
    this.signalEnd();
  }

  private async closeAllPeers(sendBye: boolean): Promise<void> {
    const list = this.peers.slice();
    for (const p of list) {
      if (sendBye && p.state === ED2K_PEER_ACTIVE && p.conn.isOpen()) {
        try {
          await p.conn.send(buildEndOfDownloadFrame(this.fileHash));
        } catch (e) {
          // 忽略结束帧发送失败
        }
      }
      p.dead = true;
      await p.conn.close();
    }
  }

  private abortPeers(): void {
    const list = this.peers.slice();
    for (const p of list) {
      p.dead = true;
      p.conn.close().catch((e: Object) => {
        // 忽略
      });
    }
  }

  private failWith(err: AppError): void {
    if (this.finished || this.pauseRequested || this.destroyed) {
      return;
    }
    this.fatalError = err;
    this.stopTick();
    this.abortPeers();
    this.closePartFile();
    this.signalEnd();
  }

  // —— 生命周期接口 ——
  async pause(): Promise<void> {
    this.pauseRequested = true;
    this.stopTick();
    this.abortPeers();
    this.closePartFile();
    this.setStatus(TaskStatus.PAUSED);
    this.signalEnd();
  }

  async resume(): Promise<void> {
    this.setStatus(TaskStatus.PENDING);
  }

  async retry(): Promise<void> {
    this.task.errorMsg = '';
    this.setStatus(TaskStatus.PENDING);
  }

  async destroy(): Promise<void> {
    this.destroyed = true;
    this.stopTick();
    this.abortPeers();
    this.closePartFile();
    this.signalEnd();
  }

  private log(level: LogLevel, event: LogEvent, message: string): void {
    this.task.logs.push(new TaskLog(level, event, FormatUtil.sanitize(message)));
    this.emit('log', `${level}:${event}:${message}`);
  }
}
