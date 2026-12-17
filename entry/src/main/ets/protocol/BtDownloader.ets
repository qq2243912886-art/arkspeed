// ArkSpeed 协议层 - BitTorrent/磁力编排（设计文档 §5.6，FR-0901~0913）
// 元数据获取（.torrent 下载解析 / 磁力 info_hash 直连）→ tracker announce（HTTP GET）
// → compact peers 解析（NAPI）→ peer 会话池（受并发闸门）→ piece 校验（NAPI SHA-1）
// 范围：BEP-3 最小路径；无 DHT / UDP tracker / uTP / MSE（Out of Scope）
import { http } from '@ohos.net.http';
import { DownloadTask } from '../model/DownloadTask';
import { PeerInfo } from '../model/PeerInfo';
import { BaseDownloader } from './IDownloader';
import { TaskStatus, AppErrCode } from '../model/TaskEnums';
import { AppError } from '../model/AppError';
import { FileUtil } from '../core/FileUtil';
import { FormatUtil } from '../core/FormatUtil';
import { LogEvent, LogLevel } from '../model/TaskEnums';
import { TrackerState } from '../model/ProtocolExt';
import { NativeBridge, TorrentMeta, PeerEndpoint } from '../native/NativeBridge';
import { PieceManager } from './PieceManager';
import { BtPeerSession, PeerSessionCallbacks } from './BtPeerSession';
import { parseMagnet } from '../parser/MagnetParser';
import { TaskLog } from '../model/TaskLog';

const MAX_PEER_SESSIONS = 4;       // 并发 peer 会话数（闸门）
const META_TIMEOUT_MS = 60000;     // 元数据超时（FR-0906）
const DEFAULT_TRACKERS = [         // 磁力无 tr 时的公共 tracker 兜底（FR-0902 补充）
  'http://tracker.openbittorrent.com:80/announce',
  'udp://tracker.opentrackr.org:1337/announce', // UDP 在本版本跳过，仅记录
];
const PEER_ID_PORT = 6881;

export class BtDownloader extends BaseDownloader {
  private meta: TorrentMeta | null = null;
  private piecesRaw: Uint8Array = new Uint8Array(0);
  private manager: PieceManager | null = null;
  private sessions: BtPeerSession[] = [];
  private allPeers: PeerInfo[] = [];

  async start(): Promise<void> {
    this.pauseRequested = false;

    // 1. 元数据获取（FR-0901/0906，§5.6.1 两条路径）
    await this.obtainMetadata();
    if (this.pauseRequested || this.destroyed || this.meta === null) {
      return;
    }
    const meta = this.meta;
    this.piecesRaw = meta.pieces;
    this.task.name = meta.name;
    this.task.totalBytes = meta.size;
    this.task.recalcProgress();

    // 2. piece 管理器
    this.manager = new PieceManager(this.task, meta.pieceCount, meta.pieceLength, meta.size);
    this.manager.syncChunks();
    this.manager.openFile();
    if (this.task.protocolExt.type === 'bt') {
      this.task.protocolExt.pieceLength = meta.pieceLength;
      this.task.protocolExt.pieceCount = meta.pieceCount;
    }

    // 3. tracker announce 轮询（FR-0902~0904）
    const trackers = this.getTrackers(meta);
    if (trackers.length === 0) {
      this.manager.closeFile();
      throw new AppError(AppErrCode.E_PARSE, '磁力链接缺少可用 tracker（本版本不支持 DHT）',
        'no trackers');
    }
    await this.log(LogLevel.INFO, LogEvent.ANNOUNCE,
      `开始 announce（${trackers.length} 个 tracker）`);
    const endpoints = await this.announceAll(trackers, meta);
    if (this.pauseRequested || this.destroyed) {
      this.manager.closeFile();
      return;
    }
    if (endpoints.length === 0) {
      this.manager.closeFile();
      throw new AppError(AppErrCode.E_TIMEOUT, '无法获取种子元数据', 'no peers from all trackers');
    }
    await this.log(LogLevel.INFO, LogEvent.ANNOUNCE, `获得 ${endpoints.length} 个候选 peer`);

    // 4. peer 会话池（FR-0905~0908）
    this.allPeers = endpoints.slice(0, 32).map((ep: PeerEndpoint): PeerInfo => {
      return new PeerInfo(ep.ip, ep.port);
    });
    this.emit('peers');
    await this.runPeerSessions(meta);
    if (this.pauseRequested || this.destroyed) {
      this.manager.closeFile();
      return;
    }

    // 5. 完成判定（FR-0910）
    this.manager.closeFile();
    if (this.manager.hasAll()) {
      await this.assemble(meta);
      this.setStatus(TaskStatus.COMPLETED);
    } else {
      // peer 会话全部结束但 piece 未满 → 失败（可重试续传）
      throw new AppError(AppErrCode.E_NET, '网络错误，请稍后重试',
        `peers exhausted at ${this.manager.donePieces()}/${meta.pieceCount}`);
    }
  }

  // —— 元数据获取（§5.6.1）——
  private async obtainMetadata(): Promise<void> {
    if (this.task.url.startsWith('magnet:')) {
      const magnet = parseMagnet(this.task.url);
      if (magnet === null || magnet.infoHashHex.length !== 40) {
        throw new AppError(AppErrCode.E_PARSE, '无法识别的链接，请检查格式', 'bad magnet');
      }
      this.meta = this.emptyMetaFromMagnet(magnet.infoHashHex);
      if (this.task.protocolExt.type === 'bt') {
        this.task.protocolExt.metadataFromMagnet = true;
      }
      if (magnet.displayName.length > 0) {
        this.task.name = magnet.displayName;
      }
      return;
    }
    // .torrent 文件下载（FR-0901）
    const data = await this.fetchBinary(this.task.url);
    try {
      this.meta = NativeBridge.parseTorrentFile(new Uint8Array(data));
      await this.log(LogLevel.INFO, LogEvent.VERIFY,
        `种子解析成功：${FormatUtil.sanitize(this.meta.name)}`);
    } catch (e) {
      throw new AppError(AppErrCode.E_PARSE, '种子文件无效', `${JSON.stringify(e)}`);
    }
  }

  private emptyMetaFromMagnet(infoHashHex: string): TorrentMeta {
    // 磁力路径：无 piece 哈希表 → V1 记录 info_hash，pieces 为空
    // 此时无法校验/下载 piece → 实际下载需 .torrent；本版本以「元数据获取超时」语义失败
    return {
      infoHashHex: infoHashHex,
      name: this.task.name.length > 0 ? this.task.name : `bt_${infoHashHex.substring(0, 8)}`,
      size: -1,
      pieceLength: 0,
      pieceCount: 0,
      pieces: new Uint8Array(0),
      files: [],
      trackers: [],
      isPrivate: false,
    };
  }

  private getTrackers(meta: TorrentMeta): string[] {
    const trackers: string[] = [];
    // 任务扩展中的 tracker（announce-list）
    if (this.task.protocolExt.type === 'bt') {
      for (const t of this.task.protocolExt.trackers) {
        if (t.url.startsWith('http://') || t.url.startsWith('https://')) {
          trackers.push(t.url);
        }
      }
    }
    // 磁力 tr 参数
    if (this.task.url.startsWith('magnet:')) {
      const magnet = parseMagnet(this.task.url);
      if (magnet !== null) {
        for (const tr of magnet.trackers) {
          if ((tr.startsWith('http://') || tr.startsWith('https://')) && !trackers.includes(tr)) {
            trackers.push(tr);
          }
        }
      }
      // 兜底公共 tracker（仅 HTTP）
      for (const t of DEFAULT_TRACKERS) {
        if (!trackers.includes(t) && t.startsWith('http')) {
          trackers.push(t);
        }
      }
    }
    // .torrent 的 trackers
    for (const t of meta.trackers) {
      if ((t.startsWith('http://') || t.startsWith('https://')) && !trackers.includes(t)) {
        trackers.push(t);
      }
    }
    return trackers;
  }

  // —— tracker announce（FR-0902~0904，失败隔离）——
  private async announceAll(trackers: string[], meta: TorrentMeta): Promise<PeerEndpoint[]> {
    const infoHashHex = meta.infoHashHex;
    const left = meta.size > 0 ? meta.size : 0;
    const infoHashEncoded = encodeURIComponentRaw(infoHashHex);
    const results: PeerEndpoint[] = [];
    const states: TrackerState[] = [];

    const jobs = trackers.map((tracker: string): Promise<void> => {
      const sep = tracker.includes('?') ? '&' : '?';
      const url = `${tracker}${sep}info_hash=${infoHashEncoded}` +
        `&peer_id=${encodeURIComponent(this.getPeerId())}&port=${PEER_ID_PORT}` +
        `&uploaded=0&downloaded=0&left=${left}&event=started&compact=1&numwant=50`;
      return new Promise<void>((resolve: (v: void) => void) => {
        const req = http.createHttp();
        req.request(url, {
          method: http.RequestMethod.GET,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          connectTimeout: 15000,
          readTimeout: 15000,
          usingCache: false,
        }).then((resp) => {
          try {
            req.destroy();
          } catch (e) {
            // 忽略
          }
          if (resp.responseCode >= 200 && resp.responseCode < 300) {
            try {
              const peers = NativeBridge.parseTrackerResponse(new Uint8Array(resp.result as ArrayBuffer));
              results.push(...peers);
              states.push({ url: tracker, ok: true, interval: 1800, lastAnnounceAt: Date.now() });
              this.log(LogLevel.INFO, LogEvent.ANNOUNCE,
                `${tracker} 返回 ${peers.length} 个 peer`);
            } catch (e) {
              states.push({ url: tracker, ok: false, interval: 1800, lastAnnounceAt: Date.now() });
              this.log(LogLevel.WARN, LogEvent.ANNOUNCE, `${tracker} 响应解析失败`);
            }
          } else {
            states.push({ url: tracker, ok: false, interval: 1800, lastAnnounceAt: Date.now() });
            this.log(LogLevel.WARN, LogEvent.ANNOUNCE, `${tracker} HTTP ${resp.responseCode}`);
          }
          resolve();
        }).catch((e: Object) => {
          try {
            req.destroy();
          } catch (e2) {
            // 忽略
          }
          states.push({ url: tracker, ok: false, interval: 1800, lastAnnounceAt: Date.now() });
          this.log(LogLevel.WARN, LogEvent.ANNOUNCE, `${tracker} 请求失败（隔离，不影响其它 tracker）`);
          resolve();
        });
      });
    });
    await Promise.all(jobs);
    if (this.task.protocolExt.type === 'bt') {
      this.task.protocolExt.trackers = states;
    }
    this.emit('peers');
    return results;
  }

  private getPeerId(): string {
    return this.task.protocolExt.type === 'bt' ? this.task.protocolExt.peerId : '-AS0001-arkspeed0000';
  }

  // —— peer 会话池 ——
  private async runPeerSessions(meta: TorrentMeta): Promise<void> {
    if (this.manager === null) {
      return;
    }
    const cbs: PeerSessionCallbacks = {
      onBitfield: (peer: PeerInfo, bitfield: Uint8Array) => {
        // 统计对端进度（FR-0403）
        let count = 0;
        for (let i = 0; i < this.piecesRaw.length / 20; i++) {
          if ((bitfield[i >> 3] & (0x80 >> (i & 7))) !== 0) {
            count++;
          }
        }
        const total = this.piecesRaw.length / 20;
        peer.peerProgress = total > 0 ? Math.floor(count * 100 / total) : 0;
        peer.isSeeder = count >= total;
        this.emit('peers');
      },
      onHave: (peer: PeerInfo, pieceIndex: number) => {
        // have 事件仅记录
        this.emit('peers');
      },
      onBlock: (peer: PeerInfo, pieceIndex: number, begin: number, block: Uint8Array) => {
        if (this.manager === null) {
          return;
        }
        const st = this.manager.addBlock(pieceIndex, begin, block);
        if (st === 'verify') {
          const ok = this.manager.verifyAndStore(this.piecesRaw);
          if (ok) {
            this.emit('chunks');
            this.emit('progress');
          } else {
            this.manager.discardCurrent();
            this.log(LogLevel.WARN, LogEvent.VERIFY, `piece ${pieceIndex} 校验失败，重新下载`);
          }
        }
        peer.downloadSpeed = block.length; // 简化实时速度（最近块大小）
        this.emit('peers');
      },
      onClosed: (peer: PeerInfo, reason: string) => {
        this.log(LogLevel.WARN, LogEvent.DISCONNECT,
          `peer ${peer.ip}:${peer.port} 断开：${reason}`);
      },
      requestNextBlock: (peer: PeerInfo) => {
        if (this.manager === null) {
          return null;
        }
        return this.manager.nextBlockRequest();
      },
      localBitfield: (): Uint8Array => {
        // 本版本不发位图（空 bitfield 合法，仅发 interested）
        return new Uint8Array(0);
      },
    };

    // 滑动窗口并发 peer 会话
    let cursor = 0;
    const runNextSession = async (): Promise<void> => {
      while (cursor < this.allPeers.length && this.manager !== null &&
        !this.manager.hasAll() && !this.pauseRequested && !this.destroyed) {
        const peer = this.allPeers[cursor++];
        const session = new BtPeerSession(peer, meta.infoHashHex, this.getPeerId(), cbs);
        this.sessions.push(session);
        await session.run();
        session.close('session end');
      }
    };
    const runners: Promise<void>[] = [];
    for (let i = 0; i < MAX_PEER_SESSIONS; i++) {
      runners.push(runNextSession().catch(() => {
        // 会话失败继续下一个 peer（失败隔离）
      }));
    }
    await Promise.all(runners);
  }

  // —— 完成组装（FR-0910）——
  private async assemble(meta: TorrentMeta): Promise<void> {
    await this.log(LogLevel.INFO, LogEvent.VERIFY, '全部 piece 校验通过，开始组装文件');
    const finalFile = FileUtil.finalPath(this.task.savePath, this.task.name);
    const merged = FileUtil.mergeParts(this.task.savePath, this.task.id, 1, finalFile);
    FileUtil.cleanParts(this.task.savePath, this.task.id, 1);
    this.task.receivedBytes = merged;
    await this.log(LogLevel.INFO, LogEvent.VERIFY, `组装完成：${FormatUtil.sanitize(finalFile)}`);
  }

  private fetchBinary(url: string): Promise<ArrayBuffer> {
    return new Promise<ArrayBuffer>((resolve: (v: ArrayBuffer) => void, reject: (e: Object) => void) => {
      const req = http.createHttp();
      req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: META_TIMEOUT_MS,
        readTimeout: META_TIMEOUT_MS,
        usingCache: false,
      }).then((resp) => {
        try {
          req.destroy();
        } catch (e) {
          // 忽略
        }
        if (resp.responseCode < 200 || resp.responseCode >= 300) {
          reject(new AppError(AppErrCode.E_HTTP_STATUS,
            `服务器错误（HTTP ${resp.responseCode}）`, 'torrent fetch'));
          return;
        }
        resolve(resp.result as ArrayBuffer);
      }).catch((e: Object) => {
        try {
          req.destroy();
        } catch (e2) {
          // 忽略
        }
        reject(new AppError(AppErrCode.E_NET, '无法获取种子元数据', `${JSON.stringify(e)}`));
      });
    });
  }

  async pause(): Promise<void> {
    this.pauseRequested = true;
    for (const s of this.sessions) {
      s.close('paused');
    }
    this.sessions = [];
    if (this.manager !== null) {
      this.manager.closeFile();
    }
    this.setStatus(TaskStatus.PAUSED);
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
    for (const s of this.sessions) {
      s.close('destroyed');
    }
    this.sessions = [];
    if (this.manager !== null) {
      this.manager.closeFile();
    }
  }

  private async log(level: LogLevel, event: LogEvent, message: string): Promise<void> {
    this.task.logs.push(new TaskLog(level, event, FormatUtil.sanitize(message)));
    this.emit('log', `${level}:${event}:${message}`);
  }
}

// info_hash hex → 原始字节 percent-encoding（tracker 规范要求）
function encodeURIComponentRaw(hex: string): string {
  let out = '';
  for (let i = 0; i < hex.length; i += 2) {
    out += `%${hex.substring(i, i + 2).toUpperCase()}`;
  }
  return out;
}