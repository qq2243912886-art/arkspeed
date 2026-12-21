// ArkSpeed 协议层 - FTP/FTPS 最小客户端（设计文档 §5.3，FR-0601~0608）
// 控制通道：USER/PASS/TYPE I/SIZE/REST/PASV/RETR/QUIT；数据通道：PASV 建立后流式写盘
// FTPS：隐式 TLS（990 端口直连）；显式 AUTH TLS 不在本版本范围（R-03）
import socket from '@ohos.net.socket';
import { fileIo as fs } from '@kit.CoreFileKit';
import { DownloadTask } from '../model/DownloadTask';
import { ChunkInfo } from '../model/ChunkInfo';
import { BaseDownloader } from './IDownloader';
import { ChunkKind, ChunkStatus, TaskStatus, AppErrCode, LogEvent, LogLevel } from '../model/TaskEnums';
import { AppError } from '../model/AppError';
import { FileUtil } from '../core/FileUtil';
import { FormatUtil } from '../core/FormatUtil';
import { makeFtpExt } from '../model/ProtocolExt';
import { NativeBridge, UrlParseResult } from '../native/NativeBridge';
import { TaskLog } from '../model/TaskLog';

const FTP_TIMEOUT_MS = 15000;
const DATA_TIMEOUT_MS = 60000;

// PASV 响应解析结果
export interface PasvEndpoint {
  ip: string;
  port: number;
}

function toError(e: Object): Error {
  if (e instanceof Error) {
    return e;
  }
  return new Error(JSON.stringify(e));
}

function ab2str(buf: ArrayBuffer): string {
  const u8 = new Uint8Array(buf);
  let out = '';
  for (let i = 0; i < u8.length; i++) {
    out += String.fromCharCode(u8[i]);
  }
  return out;
}

// PASV 响应解析：227 Entering Passive Mode (h1,h2,h3,h4,p1,p2)
function parsePASV(reply: string): PasvEndpoint | null {
  const m = /\((\d+),(\d+),(\d+),(\d+),(\d+),(\d+)\)/.exec(reply);
  if (m === null) {
    return null;
  }
  const ip = `${parseInt(m[1], 10)}.${parseInt(m[2], 10)}.${parseInt(m[3], 10)}.${parseInt(m[4], 10)}`;
  const port = parseInt(m[5], 10) * 256 + parseInt(m[6], 10);
  const ep: PasvEndpoint = { ip: ip, port: port };
  return ep;
}

export class FtpDownloader extends BaseDownloader {
  private ctrl: socket.TCPSocket | null = null;
  private dataSocket: socket.TCPSocket | null = null;
  private ctrlTls: socket.TLSSocket | null = null;
  private dataTls: socket.TLSSocket | null = null;
  private useTls: boolean = false;
  private ctrlBuf: string = '';
  private multiReplyCode: string = '';
  private replyQueue: string[] = [];
  private replyWaiters: Array<(reply: string) => void> = [];
  private dataFile: fs.File | null = null;
  private dataEnded: boolean = false;
  private dataError: string = '';
  private dataWritten: number = 0;

  async start(): Promise<void> {
    this.pauseRequested = false;
    const parsed: UrlParseResult = NativeBridge.parseUrl(this.task.url);
    const host = parsed.host;
    const port = parsed.port;
    this.task.protocolExt = makeFtpExt(host, port);

    this.useTls = this.task.url.toLowerCase().startsWith('ftps://') || parsed.scheme === 'ftps';
    await this.log(LogLevel.INFO, LogEvent.CONNECT,
      `连接 ${this.useTls ? 'FTPS' : 'FTP'} 服务器 ${host}:${port}`);
    // 1. 控制通道（FTPS：990 端口隐式 TLS）
    const localAddr: socket.NetAddress = { address: '0.0.0.0', port: 0, family: 1 };
    const remoteAddr: socket.NetAddress = { address: host, port: port, family: 1 };
    if (this.useTls) {
      const tlsSock = socket.constructTLSSocketInstance();
      this.ctrlTls = tlsSock;
      await tlsSock.bind(localAddr);
      tlsSock.on('message', (value: socket.SocketMessageInfo) => {
        this.onCtrlData(value.message);
      });
      const secureOptions: socket.TLSSecureOptions = {
        protocols: [socket.Protocol.TLSv12, socket.Protocol.TLSv13],
        useRemoteCipherPrefer: true,
      };
      const tlsOpts: socket.TLSConnectOptions = {
        address: remoteAddr,
        secureOptions: secureOptions,
        timeout: FTP_TIMEOUT_MS,
      };
      await tlsSock.connect(tlsOpts);
    } else {
      const ctrlSock = socket.constructTCPSocketInstance();
      this.ctrl = ctrlSock;
      await ctrlSock.bind(localAddr);
      ctrlSock.on('message', (value: socket.SocketMessageInfo) => {
        this.onCtrlData(value.message);
      });
      const connectOpts: socket.TCPConnectOptions = {
        address: remoteAddr,
        timeout: FTP_TIMEOUT_MS,
      };
      await ctrlSock.connect(connectOpts);
    }

    // 2. 登录序列（FR-0601；FR-0605 530 → 中文文案）
    const greeting = await this.expectReply();
    if (!greeting.startsWith('220')) {
      await this.log(LogLevel.WARN, LogEvent.CONNECT, `FTP 握手响应异常：${greeting}`);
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
    await this.log(LogLevel.INFO, LogEvent.CONNECT, 'FTP 登录成功');

    // 3. TYPE I 二进制
    await this.sendCmd('TYPE I');
    await this.expectReply();

    if (this.useTls) {
      await this.sendCmd('PBSZ 0');
      await this.expectReply();
      await this.sendCmd('PROT P');
      const protReply = await this.expectReply();
      await this.log(LogLevel.INFO, LogEvent.CONNECT, `FTPS PROT 协商：${protReply}`);
      if (!protReply.startsWith('200')) {
        throw new AppError(AppErrCode.E_PROTO, 'FTPS 数据通道加密协商失败', protReply);
      }
    }

    // 4. SIZE 获取大小（FR-0602 sizeKnown）
    let size = -1;
    await this.sendCmd(`SIZE ${parsed.path}`);
    const sizeReply = await this.expectReply();
    if (sizeReply.startsWith('213')) {
      size = parseInt(sizeReply.substring(4).trim(), 10);
      this.task.protocolExt = {
        type: 'ftp',
        host: host,
        port: port,
        restSupported: false,
        sizeKnown: true,
        netFail: false,
      };
    }

    // 5. REST 断点续传支持检测（FR-0604）
    const partPath = FileUtil.partPath(this.task.savePath, this.task.id, 0);
    let resumeOffset = FileUtil.fileSize(partPath);
    await this.sendCmd(`REST ${resumeOffset}`);
    const restReply = await this.expectReply();
    let restSupported = false;
    if (restReply.startsWith('350')) {
      restSupported = true;
    } else {
      resumeOffset = 0; // 服务器不支持 REST → 从头下载
    }
    this.task.protocolExt = {
      type: 'ftp',
      host: host,
      port: port,
      restSupported: restSupported,
      sizeKnown: size >= 0,
      netFail: false,
    };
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
    this.dataFile = FileUtil.openWrite(partPath, resumeOffset === 0);
    this.dataWritten = resumeOffset;
    this.dataEnded = false;
    this.dataError = '';
    const dataAddr: socket.NetAddress = { address: ep.ip, port: ep.port, family: 1 };
    if (this.useTls) {
      const dataTlsSock = socket.constructTLSSocketInstance();
      this.dataTls = dataTlsSock;
      await dataTlsSock.bind(localAddr);
      dataTlsSock.on('message', (value: socket.SocketMessageInfo) => {
        this.onData(value.message);
      });
      const dataSecure: socket.TLSSecureOptions = {
        protocols: [socket.Protocol.TLSv12, socket.Protocol.TLSv13],
        useRemoteCipherPrefer: true,
      };
      const dataTlsOpts: socket.TLSConnectOptions = {
        address: dataAddr,
        secureOptions: dataSecure,
        timeout: FTP_TIMEOUT_MS,
      };
      await dataTlsSock.connect(dataTlsOpts);
    } else {
      const dataSock = socket.constructTCPSocketInstance();
      this.dataSocket = dataSock;
      dataSock.on('message', (value: socket.SocketMessageInfo) => {
        this.onData(value.message);
      });
      const dataOpts: socket.TCPConnectOptions = { address: dataAddr, timeout: FTP_TIMEOUT_MS };
      await dataSock.connect(dataOpts);
    }

    if (restSupported && resumeOffset > 0) {
      await this.sendCmd(`REST ${resumeOffset}`);
      await this.expectReply();
    }
    await this.sendCmd(`RETR ${parsed.path}`);
    const retrReply = await this.expectReply();
    if (!retrReply.startsWith('1')) {
      // 550 → 文件不存在或无权限（FR-0605）
      const isNotFound = retrReply.startsWith('550');
      this.cleanupData();
      throw new AppError(AppErrCode.E_PROTO,
        isNotFound ? '文件不存在或无权限' : '协议错误', retrReply);
    }

    this.task.chunks = [new ChunkInfo(0, ChunkKind.RANGE, 0, size > 0 ? size - 1 : -1)];
    this.task.chunks[0].downloaded = resumeOffset;
    this.task.receivedBytes = resumeOffset;
    this.emit('chunks');

    // 8. 等待传输完成（226/250）
    const finalReply = await this.expectReplyWithTimeout(DATA_TIMEOUT_MS);
    this.cleanupData();
    if (this.dataError.length > 0) {
      throw new AppError(AppErrCode.E_NET, '网络错误，请稍后重试', this.dataError);
    }
    if (!finalReply.startsWith('226') && !finalReply.startsWith('250')) {
      await this.log(LogLevel.WARN, LogEvent.VERIFY, `FTP 传输结束响应异常：${finalReply}`);
      if (finalReply.startsWith('425')) {
        throw new AppError(AppErrCode.E_UNSUPPORTED,
          'FTPS 服务器要求 TLS 会话复用，当前版本暂不支持', finalReply);
      }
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
      if (this.multiReplyCode.length > 0) {
        // 多行响应：等待 "ddd " 终止行；续行可能带 "ddd-" 前缀，也可能是无前缀的缩进文本
        if (/^\d{3} /.test(line)) {
          this.multiReplyCode = '';
          this.pushReply(line);
        }
      } else if (/^\d{3}-/.test(line)) {
        this.multiReplyCode = line.substring(0, 3);
      } else {
        this.pushReply(line);
      }
    }
  }

  private pushReply(line: string): void {
    const waiter = this.replyWaiters.shift();
    if (waiter !== undefined) {
      waiter(line);
      return;
    }
    this.replyQueue.push(line);
  }

  private onData(message: ArrayBuffer): void {
    if (message.byteLength === 0 || this.dataFile === null) {
      return;
    }
    try {
      FileUtil.writeAt(this.dataFile, this.dataWritten, message);
      this.dataWritten += message.byteLength;
      this.task.receivedBytes = this.dataWritten;
      if (this.task.chunks.length > 0) {
        this.task.chunks[0].downloaded = this.dataWritten;
      }
      this.task.recalcProgress();
      this.emit('progress');
    } catch (err) {
      this.dataError = `write failed: ${JSON.stringify(err)}`;
    }
  }

  private sendCmd(cmd: string): Promise<void> {
    return new Promise<void>((resolve: (v: void) => void, reject: (e: Object) => void) => {
      const payload = `${cmd}\r\n`;
      const onFail = (err: Object): void => {
        reject(new AppError(AppErrCode.E_NET, '网络错误，请稍后重试', `send: ${JSON.stringify(err)}`));
      };
      if (this.useTls) {
        if (this.ctrlTls === null) {
          reject(new AppError(AppErrCode.E_PROTO, '协议错误', 'control channel closed'));
          return;
        }
        this.ctrlTls.send(payload).then(() => {
          resolve();
        }).catch((err: Object) => {
          onFail(err);
        });
        return;
      }
      if (this.ctrl === null) {
        reject(new AppError(AppErrCode.E_PROTO, '协议错误', 'control channel closed'));
        return;
      }
      const sendOpts: socket.TCPSendOptions = { data: payload };
      this.ctrl.send(sendOpts).then(() => {
        resolve();
      }).catch((err: Object) => {
        onFail(err);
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

  private cleanupData(): void {
    if (this.dataFile !== null) {
      FileUtil.close(this.dataFile);
      this.dataFile = null;
    }
    if (this.dataSocket !== null) {
      this.dataSocket.close().catch((err: Object) => {
        // 忽略
      });
      this.dataSocket = null;
    }
    if (this.dataTls !== null) {
      this.dataTls.close().catch((err: Object) => {
        // 忽略
      });
      this.dataTls = null;
    }
  }

  private async quit(): Promise<void> {
    try {
      await this.sendCmd('QUIT');
      await this.log(LogLevel.INFO, LogEvent.QUIT, 'FTP 会话结束（QUIT）');
      if (this.ctrl !== null) {
        await this.ctrl.close();
      }
      if (this.ctrlTls !== null) {
        await this.ctrlTls.close();
      }
    } catch (err) {
      // 忽略
    }
    this.ctrl = null;
    this.ctrlTls = null;
  }

  async pause(): Promise<void> {
    this.pauseRequested = true;
    // ABOR + QUIT（FR-0304 / FR-0607）
    try {
      await this.sendCmd('ABOR');
    } catch (err) {
      // 忽略
    }
    await this.quit();
    this.cleanupData();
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
    this.cleanupData();
  }

  private async log(level: LogLevel, event: LogEvent, message: string): Promise<void> {
    this.task.logs.push(new TaskLog(level, event, FormatUtil.sanitize(message)));
    this.emit('log', `${level}:${event}:${message}`);
  }
}
