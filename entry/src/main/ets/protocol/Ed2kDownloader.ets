// ArkSpeed 协议层 - eD2k 实验性骨架（设计文档 §5.7，FR-1001~1007）
// 范围声明（FR-1005）：本版本实现 ①链接解析（Ed2kParser）②eD2k 哈希计算（NAPI MD4）
// ③服务器连接 + 登录 + 来源请求的协议编解码框架；完整文件传输（peer 下载）为后续阶段。
// 任务行为：骨架执行到 OP_GETSOURCES 发送后即终止，任务标记 failed 并给出实验性文案。
import socket from '@ohos.net.socket';
import { DownloadTask } from '../model/DownloadTask';
import { BaseDownloader } from './IDownloader';
import { TaskStatus, AppErrCode, LogEvent, LogLevel } from '../model/TaskEnums';
import { AppError } from '../model/AppError';
import { FormatUtil } from '../core/FormatUtil';
import { makeEd2kExt } from '../model/ProtocolExt';
import { buildLoginFrame, buildGetSourcesFrame, parseFrames, Ed2kFrame,
  OP_SERVERSTATUS, OP_LOGINREQUEST } from './Ed2kFrame';
import { TaskLog } from '../model/TaskLog';

const ED2K_TIMEOUT_MS = 10000; // eD2k 超时（FR-1004）

export class Ed2kDownloader extends BaseDownloader {
  private sock: socket.TCPSocket | null = null;
  private recvBuf: Uint8Array = new Uint8Array(0);

  async start(): Promise<void> {
    this.pauseRequested = false;
    const ed2kExt = this.task.protocolExt.type === 'ed2k' ? this.task.protocolExt : null;
    const serverAddr = ed2kExt !== null && ed2kExt.serverAddr.length > 0
      ? ed2kExt.serverAddr : this.guessServerHost();
    const serverPort = ed2kExt !== null ? ed2kExt.serverPort : 4232;

    this.task.protocolExt = makeEd2kExt(serverAddr, serverPort, this.extractLinkHash(),
      this.task.totalBytes > 0 ? this.task.totalBytes : 0);
    this.task.totalBytes = ed2kExt !== null ? ed2kExt.fileSize : this.task.totalBytes;
    this.task.recalcProgress();

    await this.log(LogLevel.WARN, LogEvent.CONNECT, '实验性功能：eD2k 骨架流程启动');

    // 1. 服务器连接（FR-1004：10s 超时）
    await this.log(LogLevel.INFO, LogEvent.CONNECT, `连接 eD2k 服务器 ${serverAddr}:${serverPort}`);
    const sock = socket.constructTCPSocketInstance();
    this.sock = sock;
    sock.on('message', (value: socket.SocketMessageInfo) => {
      this.onData(new Uint8Array(value.message));
    });
    const localAddr: socket.NetAddress = { address: '0.0.0.0', port: 0, family: 1 };
    await sock.bind(localAddr);
    const remoteAddr: socket.NetAddress = {
      address: serverAddr, port: serverPort, family: 1,
    };
    const connectOpts: socket.TCPConnectOptions = {
      address: remoteAddr, timeout: ED2K_TIMEOUT_MS,
    };
    await this.withTimeout(sock.connect(connectOpts), ED2K_TIMEOUT_MS,
      'eD2k 服务器连接失败（实验性功能）');

    // 2. 登录帧（协议编解码框架 FR-1003）
    const userHash = this.genUserHash();
    const loginFrame = buildLoginFrame(userHash, 0x7FFFFFFF, 4661);
    await this.sendFrame(loginFrame);
    await this.log(LogLevel.INFO, LogEvent.CONNECT, '已发送 OP_LOGINREQUEST（登录帧）');

    // 3. 等待服务器响应（状态帧）
    await this.withTimeout(this.waitForReply(), ED2K_TIMEOUT_MS,
      'eD2k 服务器连接失败（实验性功能）');

    // 4. 来源请求帧
    const gsFrame = buildGetSourcesFrame(this.extractLinkHash(),
      this.task.totalBytes > 0 ? this.task.totalBytes : 0);
    await this.sendFrame(gsFrame);
    await this.log(LogLevel.INFO, LogEvent.CONNECT, '已发送 OP_GETSOURCES（来源请求帧）');

    // 5. 骨架终点（FR-1005）：完整传输后续版本提供
    await this.closeSock();
    this.task.chunks = [];
    throw new AppError(AppErrCode.E_PROTO,
      '完整 ed2k 文件传输将在后续版本提供（当前为实验性骨架）', 'skeleton terminal state');
  }

  // 从链接推断默认服务器（V1 占位：无内置服务器列表，需用户在扩展配置中提供）
  private guessServerHost(): string {
    return '127.0.0.1';
  }

  private extractLinkHash(): string {
    const parts = this.task.url.split('|');
    return parts.length >= 5 ? parts[4] : '';
  }

  private genUserHash(): string {
    // 16 字节随机 user hash（hex 32 位）
    let out = '';
    for (let i = 0; i < 16; i++) {
      out += Math.floor(Math.random() * 256).toString(16).padStart(2, '0');
    }
    return out;
  }

  private onData(data: Uint8Array): void {
    const merged = new Uint8Array(this.recvBuf.length + data.length);
    merged.set(this.recvBuf, 0);
    merged.set(data, this.recvBuf.length);
    this.recvBuf = merged;
  }

  private waitForReply(): Promise<void> {
    return new Promise<void>((resolve: (v: void) => void) => {
      const check = (): void => {
        const parsed = parseFrames(this.recvBuf);
        let found = false;
        for (const f of parsed.frames) {
          if (f.opcode === OP_SERVERSTATUS || f.opcode === OP_LOGINREQUEST) {
            found = true;
            break;
          }
        }
        if (found) {
          this.recvBuf = this.recvBuf.slice(parsed.consumed);
          resolve();
          return;
        }
        setTimeout(() => {
          check();
        }, 200);
      };
      check();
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

  private sendFrame(frame: Uint8Array): Promise<void> {
    return new Promise<void>((resolve: (v: void) => void, reject: (e: Object) => void) => {
      if (this.sock === null) {
        reject(new AppError(AppErrCode.E_PROTO, '协议错误', 'socket closed'));
        return;
      }
      const ab = frame.buffer.slice(frame.byteOffset, frame.byteOffset + frame.byteLength) as ArrayBuffer;
      const sendOpts: socket.TCPSendOptions = { data: ab };
      this.sock.send(sendOpts).then(() => {
        resolve();
      }).catch((err: Object) => {
        reject(new AppError(AppErrCode.E_NET, '网络错误，请稍后重试', `${JSON.stringify(err)}`));
      });
    });
  }

  private async closeSock(): Promise<void> {
    if (this.sock !== null) {
      try {
        await this.sock.close();
      } catch (err) {
        // 忽略
      }
      this.sock = null;
    }
  }

  async pause(): Promise<void> {
    this.pauseRequested = true;
    await this.closeSock();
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
    await this.closeSock();
  }

  private async log(level: LogLevel, event: LogEvent, message: string): Promise<void> {
    this.task.logs.push(new TaskLog(level, event, FormatUtil.sanitize(message)));
    this.emit('log', `${level}:${event}:${message}`);
  }
}
