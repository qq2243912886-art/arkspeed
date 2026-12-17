// ArkSpeed 协议层 - 单 peer 会话（设计文档 §5.6.4，FR-0905~0908/0912）
// 连接 → 握手（NAPI 编解码）→ bitfield → interested → unchoke → request → piece 块回传
import socket from '@ohos.net.socket';
import { PeerInfo } from '../model/PeerInfo';
import { PeerState } from '../model/TaskEnums';
import { NativeBridge, NativePeerWireMessage } from '../native/NativeBridge';

const PIECE_BLOCK = 16384;
const RECV_BUF_LIMIT = 256 * 1024; // 单 peer 接收缓冲上限（NFR-04）

export interface PeerSessionCallbacks {
  onBitfield: (peer: PeerInfo, bitfield: Uint8Array) => void;
  onHave: (peer: PeerInfo, pieceIndex: number) => void;
  onBlock: (peer: PeerInfo, pieceIndex: number, begin: number, block: Uint8Array) => void;
  onClosed: (peer: PeerInfo, reason: string) => void;
  requestNextBlock: (peer: PeerInfo) => { pieceIndex: number; begin: number; length: number } | null;
  localBitfield: () => Uint8Array;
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
      await this.sock.bind({ address: '0.0.0.0', port: 0, family: 1 });
      this.sock.on('message', (value: socket.SocketMessageInfo) => {
        this.onData(new Uint8Array(value.message));
      });
      await this.sock.connect({ address: { address: this.peer.ip, port: this.peer.port, family: 1 },
        timeout: 10000 });

      // 握手（FR-0905）
      this.peer.state = PeerState.HANDSHAKING;
      const hs = NativeBridge.buildHandshake(this.infoHashHex, this.peerId);
      await this.send(hs);
      // 对端握手会在 onData 中解析校验

      // 等待握手完成的异步循环由 onData 驱动；本方法在会话结束/失败时返回
      await this.waitClosed();
    } catch (e) {
      this.peer.state = PeerState.BAD;
      this.cbs.onClosed(this.peer, `${JSON.stringify(e)}`);
    }
  }

  private closedResolve: (() => void) | null = null;

  private waitClosed(): Promise<void> {
    return new Promise<void>((resolve: (v: void) => void) => {
      this.closedResolve = resolve;
    });
  }

  private async onData(data: Uint8Array): Promise<void> {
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
        // 发送本地位图（若有）+ interested（FR-0908）
        const local = this.cbs.localBitfield();
        if (local.length > 0) {
          const bfMsg = NativeBridge.buildPeerMessage({ kind: 'bitfield', bitfield: local } as Record<string, Object>);
          await this.send(bfMsg);
        }
        const interested = NativeBridge.buildPeerMessage({ kind: 'interested' } as Record<string, Object>);
        await this.send(interested);
      } catch (e) {
        this.close(`handshake parse: ${JSON.stringify(e)}`);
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
      } catch (e) {
        this.close(`message parse: ${JSON.stringify(e)}`);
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
        break;
      case 'unchoke':
        this.peerChoking = false;
        this.peer.state = PeerState.UNCHOKED;
        await this.pumpRequests();
        break;
      case 'have':
        if (msg.pieceIndex !== undefined) {
          this.cbs.onHave(this.peer, msg.pieceIndex);
        }
        break;
      case 'bitfield':
        if (msg.bitfield !== undefined) {
          this.peer.state = PeerState.CHOKED;
          this.cbs.onBitfield(this.peer, msg.bitfield);
        }
        break;
      case 'piece':
        if (msg.pieceIndex !== undefined && msg.begin !== undefined && msg.block !== undefined) {
          this.cbs.onBlock(this.peer, msg.pieceIndex, msg.begin, msg.block);
          await this.pumpRequests();
        }
        break;
      default:
        // extended/unknown：忽略
        break;
    }
  }

  // 在途块请求补充（单 peer 并发 ≤ MAX_PEER_INFLIGHT）
  private inflight: number = 0;
  private readonly MAX_PEER_INFLIGHT = 8;

  private async pumpRequests(): Promise<void> {
    while (!this.peerChoking && this.inflight < this.MAX_PEER_INFLIGHT && this.running) {
      const req = this.cbs.requestNextBlock(this.peer);
      if (req === null) {
        break;
      }
      const msg = NativeBridge.buildPeerMessage({
        kind: 'request', pieceIndex: req.pieceIndex, begin: req.begin, length: req.length
      } as Record<string, Object>);
      await this.send(msg);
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
      this.sock.send({ data: ab }).then(() => {
        resolve();
      }).catch((e: Object) => {
        reject(e);
      });
    });
  }

  close(reason: string): void {
    if (!this.running) {
      return;
    }
    this.running = false;
    this.peer.state = PeerState.CLOSED;
    try {
      this.sock.close();
    } catch (e) {
      // 忽略
    }
    this.cbs.onClosed(this.peer, reason);
    if (this.closedResolve !== null) {
      this.closedResolve();
      this.closedResolve = null;
    }
  }
}