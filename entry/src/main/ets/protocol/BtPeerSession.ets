// ArkSpeed 协议层 - 单 peer 会话（设计文档 §5.6.4，FR-0905~0908/0912）
// 连接 → 握手（NAPI 编解码）→ bitfield → interested → unchoke → request → piece 块回传
import socket from '@ohos.net.socket';
import { PeerInfo } from '../model/PeerInfo';
import { PeerState } from '../model/TaskEnums';
import { NativeBridge, NativePeerWireMessage } from '../native/NativeBridge';
import { BlockRequest } from './PieceManager';

const RECV_BUF_LIMIT = 256 * 1024; // 单 peer 接收缓冲上限（NFR-04）
const PEER_IDLE_TIMEOUT_MS = 120 * 1000; // 连接后长时间无任何数据（含 keepalive）→ 关闭

export interface PeerSessionCallbacks {
  onBitfield: (peer: PeerInfo, bitfield: Uint8Array) => void;
  onHave: (peer: PeerInfo, pieceIndex: number) => void;
  onBlock: (peer: PeerInfo, pieceIndex: number, begin: number, block: Uint8Array) => void;
  onClosed: (peer: PeerInfo, reason: string) => void;
  requestNextBlock: (peer: PeerInfo) => BlockRequest | null;
  localBitfield: () => Uint8Array;
  onMetadataReady: (peer: PeerInfo) => void;
  onMetadataPiece: (peer: PeerInfo, piece: number, data: Uint8Array, totalSize: number) => void;
}

function asciiBytes(s: string): Uint8Array {
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) {
    out[i] = s.charCodeAt(i) & 0xFF;
  }
  return out;
}

// 跳过 bencode 字节串（返回下一个值起始位置）
function skipBencodeString(buf: Uint8Array, pos: number): number {
  let p = pos;
  while (p < buf.length && buf[p] >= 0x30 && buf[p] <= 0x39) {
    p++;
  }
  if (p >= buf.length || buf[p] !== 0x3A) {
    return -1;
  }
  let len = 0;
  for (let i = pos; i < p; i++) {
    len = len * 10 + (buf[i] - 0x30);
  }
  const end = p + 1 + len;
  return end <= buf.length ? end : -1;
}

function skipBencodeValue(buf: Uint8Array, pos: number): number {
  if (pos >= buf.length) {
    return -1;
  }
  const c = buf[pos];
  if (c === 0x69) { // i...e
    let p = pos + 1;
    while (p < buf.length && buf[p] !== 0x65) {
      p++;
    }
    return p < buf.length ? p + 1 : -1;
  }
  if (c === 0x6C || c === 0x64) { // l...e / d...e
    let p = pos + 1;
    while (p < buf.length && buf[p] !== 0x65) {
      if (c === 0x64) {
        p = skipBencodeString(buf, p);
        if (p < 0) {
          return -1;
        }
      }
      p = skipBencodeValue(buf, p);
      if (p < 0) {
        return -1;
      }
    }
    return p < buf.length ? p + 1 : -1;
  }
  if (c >= 0x30 && c <= 0x39) {
    return skipBencodeString(buf, pos);
  }
  return -1;
}

// 构造 extended 消息：4 字节长度 + msgId(20) + extId + payload
function buildExtendedMessage(extId: number, payload: Uint8Array): Uint8Array {
  const bodyLen = 2 + payload.length;
  const out = new Uint8Array(4 + bodyLen);
  out[0] = (bodyLen >>> 24) & 0xFF;
  out[1] = (bodyLen >>> 16) & 0xFF;
  out[2] = (bodyLen >>> 8) & 0xFF;
  out[3] = bodyLen & 0xFF;
  out[4] = 20;
  out[5] = extId & 0xFF;
  out.set(payload, 6);
  return out;
}

export class BtPeerSession {
  private peer: PeerInfo;
  private sock: socket.TCPSocket;
  private infoHashHex: string;
  private peerId: string;
  private cbs: PeerSessionCallbacks;
  private recvBuf: Uint8Array = new Uint8Array(0);
  private peerChoking: boolean = true;
  private running: boolean = true;
  private handshakeDone: boolean = false;
  private inflight: number = 0;
  private closedResolve: (() => void) | null = null;
  private idleTimer: number = -1;
  private readonly MAX_PEER_INFLIGHT = 8;
  private extensionSupported: boolean = false;
  private peerUtMetadataId: number = -1;

  constructor(peer: PeerInfo, infoHashHex: string, peerId: string, cbs: PeerSessionCallbacks) {
    this.peer = peer;
    this.infoHashHex = infoHashHex;
    this.peerId = peerId;
    this.cbs = cbs;
    this.sock = socket.constructTCPSocketInstance();
  }

  async run(): Promise<void> {
    try {
      this.peer.state = PeerState.CONNECTING;
      const localAddr: socket.NetAddress = { address: '0.0.0.0', port: 0, family: 1 };
      await this.sock.bind(localAddr);
      this.sock.on('message', (value: socket.SocketMessageInfo) => {
        this.onData(new Uint8Array(value.message));
      });
      const remoteAddr: socket.NetAddress = {
        address: this.peer.ip, port: this.peer.port, family: 1,
      };
      const connectOpts: socket.TCPConnectOptions = { address: remoteAddr, timeout: 10000 };
      await this.sock.connect(connectOpts);
      this.resetIdleTimer();

      // 握手（FR-0905）
      this.peer.state = PeerState.HANDSHAKING;
      const hs = NativeBridge.buildHandshake(this.infoHashHex, this.peerId);
      await this.send(hs);
      // 对端握手会在 onData 中解析校验

      // 等待会话结束/失败
      await this.waitClosed();
    } catch (err) {
      this.peer.state = PeerState.BAD;
      this.cbs.onClosed(this.peer, `${JSON.stringify(err)}`);
    }
  }

  private waitClosed(): Promise<void> {
    return new Promise<void>((resolve: (v: void) => void) => {
      this.closedResolve = resolve;
    });
  }

  private resetIdleTimer(): void {
    if (this.idleTimer >= 0) {
      clearTimeout(this.idleTimer);
    }
    this.idleTimer = setTimeout(() => {
      this.idleTimer = -1;
      this.close('idle timeout');
    }, PEER_IDLE_TIMEOUT_MS);
  }

  private async onData(data: Uint8Array): Promise<void> {
    if (!this.running) {
      return;
    }
    this.resetIdleTimer();
    // 拼接接收缓冲（上限保护 NFR-04）
    if (this.recvBuf.length + data.length > RECV_BUF_LIMIT) {
      this.close('recv buffer overflow');
      return;
    }
    const merged = new Uint8Array(this.recvBuf.length + data.length);
    merged.set(this.recvBuf, 0);
    merged.set(data, this.recvBuf.length);
    this.recvBuf = merged;

    if (!this.handshakeDone) {
      if (this.recvBuf.length < 68) {
        return; // 等待完整握手
      }
      try {
        const hs = NativeBridge.parsePeerHandshake(this.recvBuf.slice(0, 68));
        this.peer.peerId = hs.peerId;
        if (hs.infoHashHex !== this.infoHashHex) {
          this.close('info_hash mismatch');
          return;
        }
        this.handshakeDone = true;
        this.recvBuf = this.recvBuf.slice(68);
        this.peer.state = PeerState.CHOKED;
        this.extensionSupported = hs.extensions.length >= 6 && (hs.extensions[5] & 0x10) !== 0;
        if (this.extensionSupported) {
          // BEP-10 扩展握手：声明 ut_metadata，本地扩展 id = 1
          const extHandshake = asciiBytes('d1:md11:ut_metadatai1eee');
          await this.sendExtended(0, extHandshake);
        }
        // 发送本地位图（若有）+ interested（FR-0908）
        const local = this.cbs.localBitfield();
        if (local.length > 0) {
          const bfMsg: NativePeerWireMessage = {
            kind: 'bitfield', pieceIndex: 0, begin: 0, length: 0,
            bitfield: local, block: new Uint8Array(0),
          };
          await this.send(NativeBridge.buildPeerMessage(bfMsg));
        }
        const interested: NativePeerWireMessage = {
          kind: 'interested', pieceIndex: 0, begin: 0, length: 0,
          bitfield: new Uint8Array(0), block: new Uint8Array(0),
        };
        await this.send(NativeBridge.buildPeerMessage(interested));
      } catch (err) {
        this.close(`handshake parse: ${JSON.stringify(err)}`);
        return;
      }
    }

    // 消息流解析（FR-1304 NAPI parsePeerMessage）
    while (this.recvBuf.length >= 4 && this.running) {
      try {
        const result = NativeBridge.parsePeerMessage(this.recvBuf);
        if (result.needMore && result.messages.length === 0) {
          return; // 等待更多数据
        }
        this.recvBuf = this.recvBuf.slice(result.consumedBytes);
        for (const msg of result.messages) {
          await this.dispatch(msg);
        }
      } catch (err) {
        this.close(`message parse: ${JSON.stringify(err)}`);
        return;
      }
    }
  }

  private async dispatch(msg: NativePeerWireMessage): Promise<void> {
    switch (msg.kind) {
      case 'keepalive':
        break;
      case 'choke':
        this.peerChoking = true;
        this.peer.state = PeerState.CHOKED;
        this.inflight = 0; // 被 choke 后原在途请求不会再回；计数清零，块由 PieceManager 超时/断开释放
        break;
      case 'unchoke':
        this.peerChoking = false;
        this.peer.state = PeerState.UNCHOKED;
        await this.pumpRequests();
        break;
      case 'have':
        this.cbs.onHave(this.peer, msg.pieceIndex);
        break;
      case 'bitfield':
        this.peer.state = PeerState.CHOKED;
        this.cbs.onBitfield(this.peer, msg.bitfield);
        break;
      case 'piece':
        this.blockReceived();
        this.cbs.onBlock(this.peer, msg.pieceIndex, msg.begin, msg.block);
        await this.pumpRequests();
        break;
      case 'extended':
        this.dispatchExtended(msg.block);
        break;
      default:
        // extended/unknown：忽略
        break;
    }
  }

  // BEP-10 / BEP-9 扩展消息处理（ut_metadata）
  private dispatchExtended(payloadWithId: Uint8Array): void {
    if (payloadWithId.length < 1) {
      return;
    }
    const extId = payloadWithId[0];
    const payload = payloadWithId.slice(1);
    if (extId === 0) {
      try {
        const dict = NativeBridge.parseBencode(payload);
        const mObj = dict['m'];
        if (mObj !== undefined && mObj !== null && typeof mObj === 'object') {
          const m = mObj as Record<string, Object>;
          const ut = m['ut_metadata'];
          if (typeof ut === 'number' && (ut as number) > 0) {
            this.peerUtMetadataId = ut as number;
            this.cbs.onMetadataReady(this.peer);
          }
        }
      } catch (err) {
        // 忽略非法扩展握手
      }
      return;
    }
    if (extId === 1) {
      const headerLen = skipBencodeValue(payload, 0);
      if (headerLen <= 0 || headerLen > payload.length) {
        return;
      }
      try {
        const dict = NativeBridge.parseBencode(payload.slice(0, headerLen));
        const msgTypeObj = dict['msg_type'];
        if (typeof msgTypeObj !== 'number' || (msgTypeObj as number) !== 1) {
          return;
        }
        const pieceObj = dict['piece'];
        const totalObj = dict['total_size'];
        const piece = typeof pieceObj === 'number' ? (pieceObj as number) : 0;
        const total = typeof totalObj === 'number' ? (totalObj as number) : 0;
        const data = payload.slice(headerLen);
        this.cbs.onMetadataPiece(this.peer, piece, data, total);
      } catch (err) {
        // 忽略非法元数据分片
      }
    }
  }

  // 请求 ut_metadata 分片（BEP-9）
  requestMetadataPiece(piece: number): void {
    if (this.peerUtMetadataId < 0) {
      return;
    }
    const request = asciiBytes(`d8:msg_typei0e5:piecei${piece}ee`);
    this.sendExtended(this.peerUtMetadataId, request).catch(() => {
      // 忽略发送失败，由超时/关闭兜底
    });
  }

  private sendExtended(extId: number, payload: Uint8Array): Promise<void> {
    return this.send(buildExtendedMessage(extId, payload));
  }

  // 在途块请求补充（单 peer 并发 ≤ MAX_PEER_INFLIGHT）
  private async pumpRequests(): Promise<void> {
    while (!this.peerChoking && this.inflight < this.MAX_PEER_INFLIGHT && this.running) {
      const req = this.cbs.requestNextBlock(this.peer);
      if (req === null) {
        break;
      }
      const msg: NativePeerWireMessage = {
        kind: 'request', pieceIndex: req.pieceIndex, begin: req.begin, length: req.length,
        bitfield: new Uint8Array(0), block: new Uint8Array(0),
      };
      await this.send(NativeBridge.buildPeerMessage(msg));
      this.inflight++;
      if (this.peer.state === PeerState.UNCHOKED) {
        this.peer.state = PeerState.DOWNLOADING;
      }
    }
  }

  blockReceived(): void {
    this.inflight = Math.max(0, this.inflight - 1);
  }

  private send(data: Uint8Array): Promise<void> {
    return new Promise<void>((resolve: (v: void) => void, reject: (e: Object) => void) => {
      const ab = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength) as ArrayBuffer;
      const sendOpts: socket.TCPSendOptions = { data: ab };
      this.sock.send(sendOpts).then(() => {
        resolve();
      }).catch((err: Object) => {
        reject(err);
      });
    });
  }

  close(reason: string): void {
    if (!this.running) {
      return;
    }
    this.running = false;
    if (this.idleTimer >= 0) {
      clearTimeout(this.idleTimer);
      this.idleTimer = -1;
    }
    this.peer.state = PeerState.CLOSED;
    try {
      this.sock.close();
    } catch (err) {
      // 忽略
    }
    this.cbs.onClosed(this.peer, reason);
    if (this.closedResolve !== null) {
      this.closedResolve();
      this.closedResolve = null;
    }
  }
}
