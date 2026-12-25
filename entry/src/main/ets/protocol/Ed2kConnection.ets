// ArkSpeed 协议层 - eD2k TCP 连接封装
// 职责：socket 生命周期、流式帧解码（FrameDecoder）、帧队列与超时等待。
// 用法：connect() → send() / next()/waitOpcode() → close()。
import socket from '@ohos.net.socket';
import { DecodedFrame, FrameDecoder } from './Ed2kFrame';
import { AppError } from '../model/AppError';
import { AppErrCode } from '../model/TaskEnums';

export class Ed2kConnection {
  private sock: socket.TCPSocket | null = null;
  private decoder: FrameDecoder = new FrameDecoder();
  private queue: DecodedFrame[] = [];
  private waiter: ((f: DecodedFrame | null) => void) | null = null;
  private closed: boolean = true;
  private closeReason: string = '';

  isOpen(): boolean {
    return !this.closed;
  }

  reason(): string {
    return this.closeReason;
  }

  async connect(host: string, port: number, timeoutMs: number, failZh: string): Promise<void> {
    await this.close();
    this.decoder = new FrameDecoder();
    this.queue = [];
    this.closed = false;
    this.closeReason = '';
    const sock = socket.constructTCPSocketInstance();
    this.sock = sock;
    sock.on('message', (value: socket.SocketMessageInfo) => {
      this.onData(new Uint8Array(value.message));
    });
    sock.on('close', () => {
      this.markClosed('peer closed');
    });
    sock.on('error', () => {
      this.markClosed('socket error');
    });
    try {
      const localAddr: socket.NetAddress = { address: '0.0.0.0', port: 0, family: 1 };
      await sock.bind(localAddr);
      const remoteAddr: socket.NetAddress = { address: host, port: port, family: 1 };
      const opts: socket.TCPConnectOptions = { address: remoteAddr, timeout: timeoutMs };
      await this.withTimeout(sock.connect(opts), timeoutMs, failZh);
    } catch (e) {
      await this.close();
      if (e instanceof AppError) {
        const ae: AppError = e as AppError;
        throw new AppError(ae.code, ae.messageZh, ae.cause);
      }
      throw new AppError(AppErrCode.E_NET, failZh, JSON.stringify(e));
    }
  }

  private onData(data: Uint8Array): void {
    if (this.closed || data.length === 0) {
      return;
    }
    this.decoder.push(data);
    while (true) {
      const frame = this.decoder.next();
      if (frame === null) {
        break;
      }
      this.deliver(frame);
    }
  }

  private deliver(frame: DecodedFrame): void {
    if (this.waiter !== null) {
      const w = this.waiter;
      this.waiter = null;
      w(frame);
      return;
    }
    this.queue.push(frame);
  }

  private markClosed(reason: string): void {
    if (this.closed) {
      return;
    }
    this.closed = true;
    this.closeReason = reason;
    this.wake(null);
  }

  private wake(frame: DecodedFrame | null): void {
    if (this.waiter !== null) {
      const w = this.waiter;
      this.waiter = null;
      w(frame);
    }
  }

  // 取下一帧；超时/连接关闭返回 null
  next(timeoutMs: number): Promise<DecodedFrame | null> {
    if (this.queue.length > 0) {
      const f = this.queue.shift();
      return Promise.resolve(f !== undefined ? f : null);
    }
    if (this.closed) {
      return Promise.resolve(null);
    }
    return new Promise<DecodedFrame | null>((resolve: (v: DecodedFrame | null) => void) => {
      let done = false;
      let deliverFn: ((f: DecodedFrame | null) => void) | null = null;
      const timer = setTimeout(() => {
        if (!done) {
          done = true;
          if (this.waiter === deliverFn) {
            this.waiter = null;
          }
          resolve(null);
        }
      }, timeoutMs);
      deliverFn = (f: DecodedFrame | null): void => {
        if (done) {
          return;
        }
        done = true;
        clearTimeout(timer);
        resolve(f);
      };
      this.waiter = deliverFn;
    });
  }

  // 等待指定 opcode 之一；超时/关闭返回 null（其它帧被丢弃）
  async waitOpcode(opcodes: number[], timeoutMs: number): Promise<DecodedFrame | null> {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      const f = await this.next(Math.max(1, deadline - Date.now()));
      if (f === null) {
        return null;
      }
      for (const op of opcodes) {
        if (f.opcode === op) {
          return f;
        }
      }
    }
    return null;
  }

  send(frame: Uint8Array): Promise<void> {
    return new Promise<void>((resolve: (v: void) => void, reject: (e: Object) => void) => {
      const sock = this.sock;
      if (this.closed || sock === null) {
        reject(new AppError(AppErrCode.E_NET, '连接已关闭', 'socket closed'));
        return;
      }
      const ab = frame.buffer.slice(frame.byteOffset, frame.byteOffset + frame.byteLength) as ArrayBuffer;
      const opts: socket.TCPSendOptions = { data: ab };
      sock.send(opts).then(() => {
        resolve();
      }).catch((err: Object) => {
        reject(new AppError(AppErrCode.E_NET, '网络错误，请稍后重试', `send: ${JSON.stringify(err)}`));
      });
    });
  }

  private withTimeout(p: Promise<void>, ms: number, errZh: string): Promise<void> {
    return new Promise<void>((resolve: (v: void) => void, reject: (e: Object) => void) => {
      let done = false;
      const timer = setTimeout(() => {
        if (!done) {
          done = true;
          reject(new AppError(AppErrCode.E_TIMEOUT, errZh, `timeout ${ms}ms`));
        }
      }, ms);
      p.then(() => {
        if (!done) {
          done = true;
          clearTimeout(timer);
          resolve();
        }
      }).catch((err: Object) => {
        if (!done) {
          done = true;
          clearTimeout(timer);
          reject(err);
        }
      });
    });
  }

  async close(): Promise<void> {
    this.queue = [];
    this.closeReason = 'closed';
    if (!this.closed) {
      this.closed = true;
      this.wake(null);
    } else {
      this.wake(null);
    }
    const sock = this.sock;
    this.sock = null;
    if (sock !== null) {
      try {
        await sock.close();
      } catch (e) {
        // 忽略关闭异常
      }
    }
  }
}
