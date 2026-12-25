// ArkSpeed 协议层 - BitTorrent/磁力编排（设计文档 §5.6，FR-0901~0913）
// 元数据获取（.torrent 下载解析 / 磁力 info_hash 直连）→ tracker announce（HTTP GET）
// → compact peers 解析（NAPI）→ peer 会话池（受并发闸门）→ piece 校验（NAPI SHA-1）
// 范围：BEP-3 最小路径；无 DHT / UDP tracker / uTP / MSE（Out of Scope）
import http from '@ohos.net.http';
import { DownloadTask } from '../model/DownloadTask';
import { PeerInfo } from '../model/PeerInfo';
import { BaseDownloader } from './IDownloader';
import { TaskStatus, AppErrCode, LogEvent, LogLevel } from '../model/TaskEnums';
import { AppError } from '../model/AppError';
import { FileUtil } from '../core/FileUtil';
import { FormatUtil } from '../core/FormatUtil';
import { TrackerState } from '../model/ProtocolExt';
import { NativeBridge, TorrentMeta, PeerEndpoint } from '../native/NativeBridge';
import { PieceManager, BlockRequest } from './PieceManager';
import { BtPeerSession, PeerSessionCallbacks } from './BtPeerSession';
import { parseMagnet } from '../parser/MagnetParser';
import { TaskLog } from '../model/TaskLog';

const MAX_PEER_SESSIONS = 12;      // 并发 peer 会话数（每会话 8 个在途块请求）
const META_TIMEOUT_MS = 60000;     // 元数据超时（FR-0906）
const DEFAULT_TRACKERS = [         // 磁力无 tr 时的公共 tracker 兜底（FR-0902 补充）
  'https://tracker.opentrackr.org:443/announce',
];
const ANNOUNCE_PORT = 6881;

function toError(e: Object): Error {
  if (e instanceof Error) {
    return e;
  }
  return new Error(JSON.stringify(e));
}

// info_hash hex → 原始字节 percent-encoding（tracker 规范要求）
function encodeURIComponentRaw(hex: string): string {
  let out = '';
  for (let i = 0; i < hex.length; i += 2) {
    out += `%${hex.substring(i, i + 2).toUpperCase()}`;
  }
  return out;
}

function asciiToBytes(s: string): Uint8Array {
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) {
    out[i] = s.charCodeAt(i) & 0xFF;
  }
  return out;
}

export class BtDownloader extends BaseDownloader {
  private meta: TorrentMeta | null = null;
  private piecesRaw: Uint8Array = new Uint8Array(0);
  private manager: PieceManager | null = null;
  private sessions: BtPeerSession[] = [];
  private allPeers: PeerInfo[] = [];

  async start(): Promise<void> {
    this.pauseRequested = false;

    let endpoints: PeerEndpoint[] = [];
    let meta: TorrentMeta | null = null;
    const isMagnet = this.task.url.startsWith('magnet:');

    if (isMagnet) {
      const magnet = parseMagnet(this.task.url);
      if (magnet === null || magnet.infoHashHex.length !== 40) {
        throw new AppError(AppErrCode.E_PARSE, '无法识别的链接，请检查格式', 'bad magnet');
      }
      const placeholder = this.emptyMetaFromMagnet(magnet.infoHashHex);
      this.meta = placeholder;
      if (this.task.protocolExt.type === 'bt') {
        this.task.protocolExt.metadataFromMagnet = true;
      }
      if (magnet.displayName.length > 0) {
        this.task.name = magnet.displayName;
      }
      const trackers = this.getTrackers(placeholder);
      if (trackers.length === 0) {
        throw new AppError(AppErrCode.E_PARSE, '磁力链接缺少可用 tracker（本版本不支持 DHT）',
          'no trackers');
      }
      await this.log(LogLevel.INFO, LogEvent.ANNOUNCE,
        `开始 announce（${trackers.length} 个 tracker）`);
      endpoints = await this.announceAll(trackers, placeholder);
      if (this.pauseRequested || this.destroyed) {
        return;
      }
      if (endpoints.length === 0) {
        throw new AppError(AppErrCode.E_TIMEOUT, '无法获取种子元数据', 'no peers from all trackers');
      }
      await this.log(LogLevel.INFO, LogEvent.ANNOUNCE, `获得 ${endpoints.length} 个候选 peer`);
      await this.log(LogLevel.INFO, LogEvent.CONNECT, '开始通过 peer 获取种子元数据（ut_metadata）');
      meta = await this.fetchMetadataFromPeers(endpoints, magnet.infoHashHex);
      if (this.pauseRequested || this.destroyed) {
        return;
      }
      this.meta = meta;
    } else {
      await this.obtainMetadata();
      if (this.pauseRequested || this.destroyed || this.meta === null) {
        return;
      }
      meta = this.meta;
    }

    const resolvedMeta: TorrentMeta = meta;
    this.piecesRaw = resolvedMeta.pieces;
    this.task.name = resolvedMeta.name;
    this.task.totalBytes = resolvedMeta.size;
    this.task.recalcProgress();

    // 2. piece 管理器
    this.manager = new PieceManager(this.task, resolvedMeta.pieceCount,
      resolvedMeta.pieceLength, resolvedMeta.size);
    this.manager.syncChunks();
    this.manager.openFile();
    if (this.task.protocolExt.type === 'bt') {
      this.task.protocolExt.pieceLength = resolvedMeta.pieceLength;
      this.task.protocolExt.pieceCount = resolvedMeta.pieceCount;
    }

    // 3. tracker announce（磁力路径已在获取元数据前完成）
    if (!isMagnet) {
      const trackers = this.getTrackers(resolvedMeta);
      if (trackers.length === 0) {
        this.manager.closeFile();
        throw new AppError(AppErrCode.E_PARSE, '磁力链接缺少可用 tracker（本版本不支持 DHT）',
          'no trackers');
      }
      await this.log(LogLevel.INFO, LogEvent.ANNOUNCE,
        `开始 announce（${trackers.length} 个 tracker）`);
      endpoints = await this.announceAll(trackers, resolvedMeta);
      if (this.pauseRequested || this.destroyed) {
        this.manager.closeFile();
        return;
      }
      if (endpoints.length === 0) {
        this.manager.closeFile();
        throw new AppError(AppErrCode.E_TIMEOUT, '无法获取种子元数据', 'no peers from all trackers');
      }
      await this.log(LogLevel.INFO, LogEvent.ANNOUNCE, `获得 ${endpoints.length} 个候选 peer`);
    }

    // 4. peer 会话池（FR-0905~0908）
    this.allPeers = [];
    const maxPeers = Math.min(32, endpoints.length);
    for (let i = 0; i < maxPeers; i++) {
      this.allPeers.push(new PeerInfo(endpoints[i].ip, endpoints[i].port));
    }
    this.task.peers = this.allPeers;
    this.emit('peers');
    await this.runPeerSessions(resolvedMeta);
    if (this.pauseRequested || this.destroyed) {
      this.manager.closeFile();
      return;
    }

    // 5. 完成判定（FR-0910）
    this.manager.closeFile();
    if (this.manager.hasAll()) {
      await this.assemble();
      this.setStatus(TaskStatus.COMPLETED);
    } else {
      // peer 会话全部结束但 piece 未满 → 失败（可重试续传）
      throw new AppError(AppErrCode.E_NET, '网络错误，请稍后重试',
        `peers exhausted at ${this.manager.donePieces()}/${resolvedMeta.pieceCount}`);
    }
  }

  // —— 磁力元数据交换（BEP-9 ut_metadata）——
  private fetchMetadataFromPeers(endpoints: PeerEndpoint[], infoHashHex: string): Promise<TorrentMeta> {
    return new Promise<TorrentMeta>((resolve: (v: TorrentMeta) => void, reject: (e: Object) => void) => {
      const sessions: BtPeerSession[] = [];
      const sessionMap: Map<string, BtPeerSession> = new Map();
      const pieces: Map<number, Uint8Array> = new Map();
      let totalSize = -1;
      let settled = false;
      let timerId = -1;

      const peerKey = (p: PeerInfo): string => `${p.ip}:${p.port}`;

      const finish = (built: TorrentMeta | null, err: Object | null): void => {
        if (settled) {
          return;
        }
        settled = true;
        if (timerId >= 0) {
          clearTimeout(timerId);
          timerId = -1;
        }
        for (const s of sessions) {
          try {
            s.close('metadata done');
          } catch (e) {
            // 忽略
          }
        }
        if (built !== null) {
          resolve(built);
        } else {
          reject(err !== null ? err : new AppError(AppErrCode.E_TIMEOUT, '无法获取种子元数据', 'metadata failed'));
        }
      };

      const requestAll = (session: BtPeerSession | undefined, total: number): void => {
        if (session === undefined || total <= 0) {
          return;
        }
        const expected = Math.ceil(total / 16384);
        for (let i = 1; i < expected; i++) {
          session.requestMetadataPiece(i);
        }
      };

      const tryBuild = (): void => {
        if (settled || totalSize <= 0) {
          return;
        }
        const expected = Math.ceil(totalSize / 16384);
        if (pieces.size < expected) {
          return;
        }
        const all = new Uint8Array(totalSize);
        for (let i = 0; i < expected; i++) {
          const part = pieces.get(i);
          if (part === undefined) {
            return;
          }
          const off = i * 16384;
          const copyLen = Math.min(part.length, totalSize - off);
          if (copyLen <= 0) {
            return;
          }
          all.set(part.subarray(0, copyLen), off);
        }
        if (NativeBridge.sha1Hex(all) !== infoHashHex) {
          pieces.clear();
          this.log(LogLevel.WARN, LogEvent.VERIFY, '种子元数据校验失败，重新请求').catch(() => {
            // 忽略日志异常
          });
          for (const s of sessionMap.values()) {
            s.requestMetadataPiece(0);
          }
          return;
        }
        try {
          const prefix = asciiToBytes('d4:info');
          const wrapped = new Uint8Array(prefix.length + all.length + 1);
          wrapped.set(prefix, 0);
          wrapped.set(all, prefix.length);
          wrapped[prefix.length + all.length] = 0x65; // 'e'
          const parsed = NativeBridge.parseTorrentFile(wrapped);
          if (parsed.pieceCount <= 0 || parsed.pieceLength <= 0) {
            finish(null, new AppError(AppErrCode.E_PARSE, '种子文件无效', 'empty piece table'));
            return;
          }
          finish(parsed, null);
        } catch (e) {
          finish(null, new AppError(AppErrCode.E_PARSE, '种子文件无效', JSON.stringify(e)));
        }
      };

      const cbs: PeerSessionCallbacks = {
        onBitfield: (peer: PeerInfo, bitfield: Uint8Array): void => {
          // 元数据阶段忽略
        },
        onHave: (peer: PeerInfo, pieceIndex: number): void => {
          // 元数据阶段忽略
        },
        onBlock: (peer: PeerInfo, pieceIndex: number, begin: number, block: Uint8Array): void => {
          // 元数据阶段忽略
        },
        onClosed: (peer: PeerInfo, reason: string): void => {
          sessionMap.delete(peerKey(peer));
          this.log(LogLevel.WARN, LogEvent.DISCONNECT,
            `元数据阶段 peer ${peer.ip}:${peer.port} 断开：${reason}`).catch(() => {
            // 忽略日志异常
          });
          if (sessionMap.size === 0 && !settled) {
            finish(null, new AppError(AppErrCode.E_TIMEOUT, '无法获取种子元数据',
              `all peers closed: ${reason}`));
          }
        },
        requestNextBlock: (peer: PeerInfo): BlockRequest | null => null,
        localBitfield: (): Uint8Array => new Uint8Array(0),
        onMetadataReady: (peer: PeerInfo): void => {
          const s = sessionMap.get(peerKey(peer));
          this.log(LogLevel.INFO, LogEvent.CONNECT,
            `peer ${peer.ip}:${peer.port} 支持 ut_metadata`).catch(() => {
            // 忽略日志异常
          });
          if (s !== undefined) {
            s.requestMetadataPiece(0);
          }
        },
        onMetadataPiece: (peer: PeerInfo, piece: number, data: Uint8Array, total: number): void => {
          if (settled) {
            return;
          }
          if (total > 0) {
            totalSize = total;
          }
          if (!pieces.has(piece)) {
            pieces.set(piece, data);
          }
          if (piece === 0 && total > 0) {
            requestAll(sessionMap.get(peerKey(peer)), total);
          }
          tryBuild();
        },
      };

      timerId = setTimeout(() => {
        finish(null, new AppError(AppErrCode.E_TIMEOUT, '无法获取种子元数据',
          `metadata timeout (pieces=${pieces.size}, total=${totalSize})`));
      }, 45000);

      const max = Math.min(24, endpoints.length);
      for (let i = 0; i < max; i++) {
        const ep = endpoints[i];
        const peer = new PeerInfo(ep.ip, ep.port);
        const session = new BtPeerSession(peer, infoHashHex, this.getPeerId(), cbs);
        sessions.push(session);
        sessionMap.set(peerKey(peer), session);
        session.run().catch(() => {
          // 单个 peer 失败由 onClosed 处理
        });
      }
    });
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
    } catch (err) {
      throw new AppError(AppErrCode.E_PARSE, '种子文件无效', `${JSON.stringify(err)}`);
    }
  }

  private emptyMetaFromMagnet(infoHashHex: string): TorrentMeta {
    // 磁力路径：无 piece 哈希表 → V1 记录 info_hash，pieces 为空
    // 此时无法校验/下载 piece → 实际下载需 .torrent；本版本以「元数据获取超时」语义失败
    const meta: TorrentMeta = {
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
    return meta;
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
        if (!trackers.includes(t)) {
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

    for (const tracker of trackers) {
      const sep = tracker.includes('?') ? '&' : '?';
      const url = `${tracker}${sep}info_hash=${infoHashEncoded}` +
        `&peer_id=${encodeURIComponent(this.getPeerId())}&port=${ANNOUNCE_PORT}` +
        `&uploaded=0&downloaded=0&left=${left}&event=started&compact=1&numwant=50`;
      try {
        const req = http.createHttp();
        const options: http.HttpRequestOptions = {
          method: http.RequestMethod.GET,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          connectTimeout: 15000,
          readTimeout: 15000,
          usingCache: false,
        };
        const resp: http.HttpResponse = await req.request(url, options);
        try {
          req.destroy();
        } catch (err) {
          // 忽略
        }
        if (resp.responseCode >= 200 && resp.responseCode < 300) {
          const peers = NativeBridge.parseTrackerResponse(new Uint8Array(resp.result as ArrayBuffer));
          for (const p of peers) {
            results.push(p);
          }
          const st: TrackerState = { url: tracker, ok: true, interval: 1800, lastAnnounceAt: Date.now() };
          states.push(st);
          await this.log(LogLevel.INFO, LogEvent.ANNOUNCE, `${tracker} 返回 ${peers.length} 个 peer`);
        } else {
          const st: TrackerState = { url: tracker, ok: false, interval: 1800, lastAnnounceAt: Date.now() };
          states.push(st);
          await this.log(LogLevel.WARN, LogEvent.ANNOUNCE, `${tracker} HTTP ${resp.responseCode}`);
        }
      } catch (err) {
        // tracker 失败隔离（FR-0904）：单个失败不影响其它 tracker
        const st: TrackerState = { url: tracker, ok: false, interval: 1800, lastAnnounceAt: Date.now() };
        states.push(st);
        await this.log(LogLevel.WARN, LogEvent.ANNOUNCE, `${tracker} 请求失败（隔离处理）`);
      }
    }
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
    const self = this;
    const cbs: PeerSessionCallbacks = {
      onBitfield: (peer: PeerInfo, bitfield: Uint8Array) => {
        // 统计对端进度（FR-0403）
        const total = Math.floor(self.piecesRaw.length / 20);
        let count = 0;
        for (let i = 0; i < total; i++) {
          if ((bitfield[i >> 3] & (0x80 >> (i & 7))) !== 0) {
            count++;
          }
        }
        peer.peerProgress = total > 0 ? Math.floor(count * 100 / total) : 0;
        peer.isSeeder = count >= total;
        self.emit('peers');
      },
      onHave: (peer: PeerInfo, pieceIndex: number) => {
        // have 事件仅记录
        self.emit('peers');
      },
      onBlock: (peer: PeerInfo, pieceIndex: number, begin: number, block: Uint8Array) => {
        if (self.manager === null) {
          return;
        }
        const st = self.manager.addBlock(pieceIndex, begin, block);
        if (st === 'verify') {
          const ok = self.manager.verifyAndStore(self.piecesRaw);
          if (ok) {
            self.emit('chunks');
            self.emit('progress');
            if (self.manager.hasAll()) {
              // 全部 piece 完成：主动关闭所有会话，结束 runPeerSessions 的等待
              const doneList = self.sessions.slice();
              for (const s of doneList) {
                try {
                  s.close('all pieces done');
                } catch (e) {
                  // 忽略关闭异常
                }
              }
            }
          } else {
            self.manager.discardCurrent();
            self.log(LogLevel.WARN, LogEvent.VERIFY, `piece ${pieceIndex} 校验失败，重新下载`);
          }
        }
        peer.downloadSpeed = block.length; // 简化实时速度（最近块大小）
        self.emit('peers');
      },
      onClosed: (peer: PeerInfo, reason: string) => {
        self.log(LogLevel.WARN, LogEvent.DISCONNECT,
          `peer ${peer.ip}:${peer.port} 断开：${reason}`);
        if (self.manager !== null) {
          // 释放该 peer 名下尚未回传的块请求，供其它 peer 接手
          self.manager.releaseRequester(`${peer.ip}:${peer.port}`);
        }
      },
      requestNextBlock: (peer: PeerInfo): BlockRequest | null => {
        if (self.manager === null) {
          return null;
        }
        return self.manager.nextBlockRequest(`${peer.ip}:${peer.port}`);
      },
      localBitfield: (): Uint8Array => {
        // 本版本不发位图（空 bitfield 合法，仅发 interested）
        return new Uint8Array(0);
      },
      onMetadataReady: (peer: PeerInfo): void => {
        // 下载阶段不需要元数据
      },
      onMetadataPiece: (peer: PeerInfo, piece: number, data: Uint8Array, totalSize: number): void => {
        // 下载阶段不需要元数据
      },
    };

    // 滑动窗口并发 peer 会话
    let cursor = 0;
    const runNextSession = async (): Promise<void> => {
      while (cursor < this.allPeers.length && this.manager !== null &&
        !this.manager.hasAll() && !this.pauseRequested && !this.destroyed) {
        const peer = this.allPeers[cursor];
        cursor++;
        const session = new BtPeerSession(peer, meta.infoHashHex, this.getPeerId(), cbs);
        this.sessions.push(session);
        await session.run();
        session.close('session end');
      }
    };
    const runners: Promise<void>[] = [];
    for (let i = 0; i < MAX_PEER_SESSIONS; i++) {
      runners.push(runNextSession().catch((err: Object) => {
        // 会话失败继续下一个 peer（失败隔离）
      }));
    }
    await Promise.all(runners);
  }

  // —— 完成组装（FR-0910）——
  private async assemble(): Promise<void> {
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
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: META_TIMEOUT_MS,
        readTimeout: META_TIMEOUT_MS,
        usingCache: false,
      };
      req.request(url, options).then((resp: http.HttpResponse) => {
        try {
          req.destroy();
        } catch (err) {
          // 忽略
        }
        if (resp.responseCode < 200 || resp.responseCode >= 300) {
          reject(new AppError(AppErrCode.E_HTTP_STATUS,
            `服务器错误（HTTP ${resp.responseCode}）`, 'torrent fetch'));
          return;
        }
        resolve(resp.result as ArrayBuffer);
      }).catch((err: Object) => {
        try {
          req.destroy();
        } catch (err2) {
          // 忽略
        }
        reject(new AppError(AppErrCode.E_NET, '无法获取种子元数据', `${JSON.stringify(err)}`));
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
