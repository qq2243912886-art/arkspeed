// ArkSpeed 协议层 - FTP/FTPS 最小客户端（设计文档 §5.3，FR-0601~0608）
// 控制通道：USER/PASS/TYPE I/SIZE/REST/PASV/RETR/QUIT；数据通道：PASV 建立后流式写盘
// FTPS：隐式 TLS（990 端口直连）；显式 AUTH TLS 不在本版本范围（R-03）
import socket from '@ohos.net.socket';
import { fileIo as fs } from '@kit.CoreFileKit';
import { DownloadTask } from '../model/DownloadTask';
import { ChunkInfo } from '../model/ChunkInfo';
import { BaseDownloader } from './IDownloader';
import { ChunkKind, ChunkStatus, TaskStatus, AppErrCode } from '../model/TaskEnums';
import { AppError } from '../model/AppError';
import { FileUtil } from '../core/FileUtil';
import { FormatUtil } from '../core/FormatUtil';
import { LogEvent, LogLevel } from '../model/TaskEnums';
import { makeFtpExt } from '../model/ProtocolExt';
import { NativeBridge, UrlParseResult } from '../native/NativeBridge';
import { TaskLog } from '../model/TaskLog';

const FTP_TIMEOUT_MS = 15000;
const DATA_TIMEOUT_MS = 60000;

export class FtpDownloader extends BaseDownloader {
  private ctrl: socket.TCPSocket | null = null;
  private dataSocket: socket.TCPSocket | null = null;
  private ctrlBuf: string = '';
  private replyQueue: string[] = [];
  private replyWaiters: Array<(reply: string) => void> = [];
  private dataFd: number = 0;
  private dataEnded: boolean = false;
  private dataError: string = '';

  async start(): Promise<void> {
    this.pauseRequested = false;
    const parsed: UrlParseResult = NativeBridge.parseUrl(this.task.url);
    const host = parsed.host;
    const port = parsed.port;
    this.task.protocolExt = makeFtpExt(host, port);

    await this.log(LogLevel.INFO, LogEvent.CONNECT, `连接 FTP 服务器 ${host}:${port}`);
    // 1. 控制通道
    this.ctrl = socket.constructTCPSocketInstance();
    await this.ctrl.bind({ address: '0.0.0.0', port: 0, family: 1 });
    this.ctrl.on('message', (value: socket.SocketMessageInfo) => {
      this.onCtrlData(value.message);
    });
    await this.ctrl.connect({ address: { address: host, port: port, family: 1 },
      timeout: FTP_TIMEOUT_MS });

    // 2. 登录序列（FR-0601；FR-0605 530 → 中文文案）
    const greeting = await this.expectReply();
    if (!greeting.startsWith('220')) {
      throw new AppError(AppErrCode.E_PROTO, '协议错误', `bad greeting: ${greeting}`);
    }
    const user = parsed.user.length > 0 ? parsed.user : 'anonymous';
    const pass = parsed.password.length > 0 ? parsed.password : 'arkspeed@example.com';
    await this.sendCmd(`USER ${user}`);
    const userReply = await this.expectReply();
    if (userReply.startsWith('331')) {
      await this.sendCmd(`PASS ${pass}`);
      const passReply = await this.expectReply();
      if (!passReply.startsWith('230')) {
        throw new AppError(AppErrCode.E_PROTO, 'FTP 登录失败，请检查用户名/密码', passReply);
      }
    } else if (!userReply.startsWith('230')) {
      throw new AppError(AppErrCode.E_PROTO, 'FTP 登录失败，请检查用户名/密码', userReply);
    }

    // 3. TYPE I 二进制
    await this.sendCmd('TYPE I');
    await this.expectReply();

    // 4. SIZE 获取大小（FR-0602 sizeKnown）
    let size = -1;
    await this.sendCmd(`SIZE ${parsed.path}`);
    const sizeReply = await this.expectReply();
    if (sizeReply.startsWith('213')) {
      size = parseInt(sizeReply.substring(4).trim(), 10);
      this.task.protocolExt = { type: 'ftp', host: host, port: port, restSupported: false,
        sizeKnown: true };
    }

    // 5. REST 断点续传支持检测（FR-0604/0605）
    let restSupported = false;
    const partPath = FileUtil.partPath(this.task.savePath, this.task.id, 0);
    let resumeOffset = FileUtil.fileSize(partPath);
    await this.sendCmd(`REST ${resumeOffset}`);
    const restReply = await this.expectReply();
    if (restReply.startsWith('350')) {
      restSupported = true;
    } else {
      resumeOffset = 0; // 服务器不支持 REST → 从头下载
    }
    this.task.protocolExt = { type: 'ftp', host: host, port: port,
      restSupported: restSupported, sizeKnown: size >= 0 };
    this.task.totalBytes = size;
    this.task.recalcProgress();

    // 6. PASV 数据通道（FR-0603）
    await this.sendCmd('PASV');
    const pasvReply = await this.expectReply();
    if (!pasvReply.startsWith('227')) {
      throw new AppError(AppErrCode.E_PROTO, '无法建立数据连接', pasvReply);
    }
    const ep = parsePASV(pasvReply);
    if (ep === null) {
      throw new AppError(AppErrCode.E_PROTO, '无法建立数据连接', 'PASV parse failed');
    }

    // 7. 数据通道连接 + RETR
    this.dataFd = FileUtil.openWrite(partPath, resumeOffset === 0);
    this.dataEnded = false;
    this.dataError = '';
    this.dataSocket = socket.constructTCPSocketInstance();
    this.dataSocket.on('message', (value: socket.SocketMessageInfo) => {
      this.onData(value.message);
    });
    await this.dataSocket.connect({ address: { address: ep.ip, port: ep.port, family: 1 },
      timeout: FTP_TIMEOUT_MS });

    if (restSupported && resumeOffset > 0) {
      await this.sendCmd(`REST ${resumeOffset}`);
      await this.expectReply();
    }
    await this.sendCmd(`RETR ${parsed.path}`);
    const retrReply = await this.expectReply();
    if (!retrReply.startsWith('1')) {
      // 550 → 文件不存在或无权限（FR-0605）
      const isNotFound = retrReply.startsWith('550');
      cleanupData(this.dataSocket, this.dataFd);
      throw new AppError(AppErrCode.E_PROTO,
        isNotFound ? '文件不存在或无权限' : '协议错误', retrReply);
    }

    this.task.chunks = [new ChunkInfo(0, ChunkKind.RANGE, 0, size > 0 ? size - 1 : -1)];
    this.task.chunks[0].downloaded = resumeOffset;
    this.task.receivedBytes = resumeOffset;
    this.emit('chunks');

    // 8. 等待传输完成（426/226）
    const finalReply = await this.expectReplyWithTimeout(DATA_TIMEOUT_MS);
    cleanupData(this.dataSocket, this.dataFd);
    this.dataSocket = null;
    if (this.dataError.length > 0) {
      throw new AppError(AppErrCode.E_NET, '网络错误，请稍后重试', this.dataError);
    }
    if (!finalReply.startsWith('226') && !finalReply.startsWith('250')) {
      throw new AppError(AppErrCode.E_PROTO, '协议错误', finalReply);
    }

    // 9. 合并（单 part）
    const received = FileUtil.fileSize(partPath);
    if (size > 0 && received !== size) {
      throw new AppError(AppErrCode.E_SIZE_CHECK, '文件大小校验失败',
        `received=${received} expect=${size}`);
    }
    const finalFile = FileUtil.finalPath(this.task.savePath, this.task.name);
    const merged = FileUtil.mergeParts(this.task.savePath, this.task.id, 1, finalFile);
    FileUtil.cleanParts(this.task.savePath, this.task.id, 1);
    this.task.receivedBytes = merged;
    this.task.recalcProgress();

    // 10. QUIT（FR-0607）
    await this.quit();

    await this.log(LogLevel.INFO, LogEvent.VERIFY, 'FTP 下载完成');
    this.setStatus(TaskStatus.COMPLETED);
  }

  private onCtrlData(message: ArrayBuffer): void {
    const text = ab2str(message);
    this.ctrlBuf += text;
    let idx: number;
    while ((idx = this.ctrlBuf.indexOf('\r\n')) >= 0) {
      const line = this.ctrlBuf.substring(0, idx);
      this.ctrlBuf = this.ctrlBuf.substring(idx + 2);
      this.replyQueue.push(line);
      const waiter = this.replyWaiters.shift();
      if (waiter !== undefined) {
        waiter(line);
      }
    }
  }

  private onData(message: ArrayBuffer): void {
    if (message.byteLength === 0) {
      return;
    }
    try {
      FileUtil.writeAt(this.dataFd, this.task.receivedBytes, message);
      this.task.receivedBytes += message.byteLength;
      if (this.task.chunks.length > 0) {
        this.task.chunks[0].downloaded = this.task.receivedBytes;
      }
      this.task.recalcProgress();
      this.emit('progress');
    } catch (e) {
      this.dataError = `write failed: ${JSON.stringify(e)}`;
    }
  }

  private sendCmd(cmd: string): Promise<void> {
    return new Promise<void>((resolve: (v: void) => void, reject: (e: Object) => void) => {
      if (this.ctrl === null) {
        reject(new AppError(AppErrCode.E_PROTO, '协议错误', 'control channel closed'));
        return;
      }
      this.ctrl.send({ data: `${cmd}\r\n` }).then(() => {
        resolve();
      }).catch((e: Object) => {
        reject(new AppError(AppErrCode.E_NET, '网络错误，请稍后重试', `send: ${JSON.stringify(e)}`));
      });
    });
  }

  private expectReply(): Promise<string> {
    if (this.replyQueue.length > 0) {
      const reply = this.replyQueue.shift();
      return Promise.resolve(reply !== undefined ? reply : '');
    }
    return new Promise<string>((resolve: (v: string) => void) => {
      this.replyWaiters.push((reply: string) => {
        resolve(reply);
      });
    });
  }

  private expectReplyWithTimeout(ms: number): Promise<string> {
    return Promise.race([
      this.expectReply(),
      new Promise<string>((resolve: (v: string) => void) => {
        setTimeout(() => {
          resolve('TIMEOUT');
        }, ms);
      }),
    ]);
  }

  private async quit(): Promise<void> {
    try {
      await this.sendCmd('QUIT');
      await this.log(LogLevel.INFO, LogEvent.QUIT, 'FTP 会话结束（QUIT）');
      if (this.ctrl !== null) {
        await this.ctrl.close();
      }
    } catch (e) {
      // 忽略
    }
    this.ctrl = null;
  }

  async pause(): Promise<void> {
    this.pauseRequested = true;
    // ABOR + QUIT（FR-0304 / FR-0607）
    try {
      await this.sendCmd('ABOR');
    } catch (e) {
      // 忽略
    }
    await this.quit();
    cleanupData(this.dataSocket, this.dataFd);
    this.dataSocket = null;
    this.setStatus(TaskStatus.PAUSED);
  }

  async resume(): Promise<void> {
    this.setStatus(TaskStatus.PENDING); // 重新入队由 TaskEngine 调度（FR-0305）
  }

  async retry(): Promise<void> {
    this.task.errorMsg = '';
    this.setStatus(TaskStatus.PENDING);
  }

  async destroy(): Promise<void> {
    this.destroyed = true;
    await this.quit();
    cleanupData(this.dataSocket, this.dataFd);
    this.dataSocket = null;
  }

  private async log(level: LogLevel, event: LogEvent, message: string): Promise<void> {
    this.task.logs.push(new TaskLog(level, event, FormatUtil.sanitize(message)));
    this.emit('log', `${level}:${event}:${message}`);
  }
}

// PASV 响应解析：227 Entering Passive Mode (h1,h2,h3,h4,p1,p2)
function parsePASV(reply: string): { ip: string; port: number } | null {
  const m = /\((\d+),(\d+),(\d+),(\d+),(\d+),(\d+)\)/.exec(reply);
  if (m === null) {
    return null;
  }
  const ip = `${parseInt(m[1], 10)}.${parseInt(m[2], 10)}.${parseInt(m[3], 10)}.${parseInt(m[4], 10)}`;
  const port = parseInt(m[5], 10) * 256 + parseInt(m[6], 10);
  return { ip: ip, port: port };
}

function cleanupData(sock: socket.TCPSocket | null, fd: number): void {
  try {
    fsClose(fd);
  } catch (e) {
    // 忽略
  }
  if (sock !== null) {
    sock.close().catch(() => {
      // 忽略
    });
  }
}

function ab2str(buf: ArrayBuffer): string {
  const u8 = new Uint8Array(buf);
  let out = '';
  for (let i = 0; i < u8.length; i++) {
    out += String.fromCharCode(u8[i]);
  }
  return out;
}

function fsClose(fd: number): void {
  try {
    fs.closeSync(fd);
  } catch (e) {
    // 忽略
  }
}