// ArkSpeed 协议层 - eD2k 消息帧拼装/解析（设计文档 §5.7，BEP 兼容 eD2k TCP 协议）
// 帧格式：[magic 0xE3][4B LE 长度(=1+payload)][1B opcode][payload]
const ED2K_MAGIC = 0xE3;
const ED2K_MAX_FRAME = 12 * 1024 * 1024; // SENDINGPART 最大 9728000 字节 + 头
const ED2K_PIECE_SIZE = 9728000;

// 客户端 ↔ 服务器
export const OP_LOGINREQUEST = 0x01;
export const OP_REJECT = 0x05;
export const OP_GETSERVERLIST = 0x14;
export const OP_GETSOURCES = 0x19;
export const OP_GETSOURCES_OBFU = 0x23;
export const OP_SERVERLIST = 0x32;
export const OP_SERVERSTATUS = 0x34;
export const OP_CALLBACKREQUESTED = 0x35;
export const OP_SERVERMESSAGE = 0x38;
export const OP_IDCHANGE = 0x40;
export const OP_SERVERIDENT = 0x41;
export const OP_FOUNDSOURCES = 0x42;
export const OP_FOUNDSOURCES_OBFU = 0x44;

// 客户端 ↔ 客户端
export const OP_HELLO = 0x01;
export const OP_SENDINGPART = 0x46;
export const OP_REQUESTPARTS = 0x47;
export const OP_FILEREQANSNOFIL = 0x48;
export const OP_END_OF_DOWNLOAD = 0x49;
export const OP_HELLOANSWER = 0x4C;
export const OP_SETREQFILEID = 0x4F;
export const OP_FILESTATUS = 0x50;
export const OP_HASHSETREQUEST = 0x51;
export const OP_HASHSETANSWER = 0x52;
export const OP_STARTUPLOADREQ = 0x54;
export const OP_ACCEPTUPLOADREQ = 0x55;
export const OP_CANCELTRANSFER = 0x56;
export const OP_OUTOFPARTREQS = 0x57;
export const OP_REQUESTFILENAME = 0x58;
export const OP_REQFILENAMEANSWER = 0x59;
export const OP_QUEUERANK = 0x5C;
export const OP_SENDINGPART_I64 = 0xA2;
export const OP_REQUESTPARTS_I64 = 0xA3;

export interface Ed2kFrame {
  opcode: number;
  payload: Uint8Array;
}

// 解码后的帧视图（供 Ed2kConnection 流式读取）
// - 控制帧：payload 为完整载荷，data 为 null
// - SENDINGPART(_I64)：payload 为文件哈希+偏移头（24/32B），data 为独立 ArrayBuffer 的数据区（单次拷贝，可直接写盘）
export interface DecodedFrame {
  opcode: number;
  payload: Uint8Array;
  data: ArrayBuffer | null;
}

export interface Ed2kPartHeader {
  fileHash: string;
  begin: number;
  end: number;
}

export interface FrameParseResult {
  frames: Ed2kFrame[];
  consumed: number;
  needMore: boolean;
}

export interface Ed2kSource {
  ip: string;
  port: number;
}

export interface Ed2kFoundSources {
  fileHash: string;
  sources: Ed2kSource[];
}

export interface Ed2kIdChange {
  clientId: number;
  tcpFlags: number;
  auxPort: number;
}

export interface Ed2kFileStatus {
  fileHash: string;
  bits: number;
  status: Uint8Array;
}

export interface Ed2kHashSet {
  fileHash: string;
  hashes: string[];
}

export interface Ed2kSendingPart {
  fileHash: string;
  begin: number;
  end: number;
  data: Uint8Array;
}

export function hexToBytes(hex: string): Uint8Array {
  const out = new Uint8Array(Math.floor(hex.length / 2));
  for (let i = 0; i + 1 < hex.length; i += 2) {
    out[i / 2] = parseInt(hex.substring(i, i + 2), 16);
  }
  return out;
}

export function bytesToHex(buf: Uint8Array): string {
  let out = '';
  for (let i = 0; i < buf.length; i++) {
    out += buf[i].toString(16).padStart(2, '0');
  }
  return out;
}

// 封装完整帧：magic + length(4B LE，含 opcode) + opcode + payload
export function wrapFrame(opcode: number, payload: Uint8Array): Uint8Array {
  const frame = new Uint8Array(6 + payload.length);
  frame[0] = ED2K_MAGIC;
  writeU32Le(frame, 1, 1 + payload.length);
  frame[5] = opcode;
  frame.set(payload, 6);
  return frame;
}

// 解析缓冲中的帧序列；返回帧列表与消费字节数；数据不足返回 needMore
export function parseFrames(buf: Uint8Array): FrameParseResult {
  const frames: Ed2kFrame[] = [];
  let pos = 0;
  while (true) {
    if (buf.length - pos < 6) {
      const partial: FrameParseResult = { frames: frames, consumed: pos, needMore: pos < buf.length };
      return partial;
    }
    if (buf[pos] !== ED2K_MAGIC) {
      const desync: FrameParseResult = { frames: frames, consumed: pos, needMore: false };
      return desync;
    }
    const len = readU32Le(buf, pos + 1);
    if (len < 1 || len > ED2K_MAX_FRAME) {
      const bad: FrameParseResult = { frames: frames, consumed: pos, needMore: false };
      return bad;
    }
    if (buf.length - pos - 5 < len) {
      const incomplete: FrameParseResult = { frames: frames, consumed: pos, needMore: true };
      return incomplete;
    }
    const opcode = buf[pos + 5];
    const payload = buf.slice(pos + 6, pos + 5 + len);
    const frame: Ed2kFrame = { opcode: opcode, payload: payload };
    frames.push(frame);
    pos += 5 + len;
  }
}

// 构造登录帧（OP_LOGINREQUEST）
// payload：userHash(16B) + clientId(4B LE) + clientPort(2B LE) + tagCount(4B LE=0)
export function buildLoginFrame(userHashHex: string, clientId: number, clientPort: number): Uint8Array {
  const payload = new Uint8Array(16 + 4 + 2 + 4);
  payload.set(hexToBytes(userHashHex).subarray(0, 16), 0);
  writeU32Le(payload, 16, clientId);
  writeU16Le(payload, 20, clientPort);
  writeU32Le(payload, 22, 0); // tag_set count
  return wrapFrame(OP_LOGINREQUEST, payload);
}

// 构造来源请求帧（OP_GETSOURCES / OP_GETSOURCES_OBFU）：hash(16B) + size(4B)；超大文件使用 0 + 8B 大小
export function buildGetSourcesFrame(fileHashHex: string, fileSize: number,
  obfu: boolean = false): Uint8Array {
  const large = fileSize > 0xFFFFFFFF;
  const payload = new Uint8Array(large ? 28 : 20);
  payload.set(hexToBytes(fileHashHex).subarray(0, 16), 0);
  if (large) {
    writeU32Le(payload, 16, 0);
    writeU64Le(payload, 20, fileSize);
  } else {
    writeU32Le(payload, 16, fileSize);
  }
  return wrapFrame(obfu ? OP_GETSOURCES_OBFU : OP_GETSOURCES, payload);
}

// 构造客户端 HELLO 帧（BEP eD2k client protocol）
export function buildClientHelloFrame(clientHashHex: string, clientId: number, clientPort: number,
  serverIp: string, serverPort: number): Uint8Array {
  // hashLen(1) + clientHash(16) + clientId(4) + port(2) + tagCount(4) + serverIp(4) + serverPort(2)
  const payload = new Uint8Array(1 + 16 + 4 + 2 + 4 + 4 + 2);
  let pos = 0;
  payload[pos++] = 16;
  payload.set(hexToBytes(clientHashHex).subarray(0, 16), pos);
  pos += 16;
  writeU32Le(payload, pos, clientId);
  pos += 4;
  writeU16Le(payload, pos, clientPort);
  pos += 2;
  writeU32Le(payload, pos, 0); // tag_set count
  pos += 4;
  payload.set(ipToBytes(serverIp), pos);
  pos += 4;
  writeU16Le(payload, pos, serverPort);
  return wrapFrame(OP_HELLO, payload);
}

export function buildSetReqFileIdFrame(fileHashHex: string): Uint8Array {
  return wrapFrame(OP_SETREQFILEID, hexToBytes(fileHashHex).subarray(0, 16));
}

export function buildStartUploadReqFrame(fileHashHex: string): Uint8Array {
  return wrapFrame(OP_STARTUPLOADREQ, hexToBytes(fileHashHex).subarray(0, 16));
}

export function buildHashSetRequestFrame(fileHashHex: string): Uint8Array {
  return wrapFrame(OP_HASHSETREQUEST, hexToBytes(fileHashHex).subarray(0, 16));
}

// 构造分区请求帧（32 位或 64 位偏移，begin 含、end 不含）
export function buildRequestPartsFrame(fileHashHex: string, starts: number[], ends: number[],
  use64: boolean = false): Uint8Array {
  const offsetSize = use64 ? 8 : 4;
  const payload = new Uint8Array(16 + offsetSize * 6);
  payload.set(hexToBytes(fileHashHex).subarray(0, 16), 0);
  let pos = 16;
  for (let i = 0; i < 3; i++) {
    const s = i < starts.length ? starts[i] : 0;
    if (use64) {
      writeU64Le(payload, pos, s);
    } else {
      writeU32Le(payload, pos, s);
    }
    pos += offsetSize;
  }
  for (let i = 0; i < 3; i++) {
    const e = i < ends.length ? ends[i] : 0;
    if (use64) {
      writeU64Le(payload, pos, e);
    } else {
      writeU32Le(payload, pos, e);
    }
    pos += offsetSize;
  }
  return wrapFrame(use64 ? OP_REQUESTPARTS_I64 : OP_REQUESTPARTS, payload);
}

export function buildEndOfDownloadFrame(fileHashHex: string): Uint8Array {
  return wrapFrame(OP_END_OF_DOWNLOAD, hexToBytes(fileHashHex).subarray(0, 16));
}

export function buildCancelTransferFrame(): Uint8Array {
  return wrapFrame(OP_CANCELTRANSFER, new Uint8Array(0));
}

export function parseIdChange(payload: Uint8Array): Ed2kIdChange {
  const clientId = payload.length >= 4 ? readU32Le(payload, 0) : 0;
  const tcpFlags = payload.length >= 8 ? readU32Le(payload, 4) : 0;
  const auxPort = payload.length >= 12 ? readU32Le(payload, 8) : 0;
  const res: Ed2kIdChange = { clientId: clientId, tcpFlags: tcpFlags, auxPort: auxPort };
  return res;
}

export function parseServerStatus(payload: Uint8Array): string {
  if (payload.length < 8) {
    return '';
  }
  return `用户 ${readU32Le(payload, 0)} / 文件 ${readU32Le(payload, 4)}`;
}

export function parseServerMessage(payload: Uint8Array): string {
  if (payload.length < 2) {
    return '';
  }
  const len = Math.min(readU16Le(payload, 0), payload.length - 2);
  let out = '';
  for (let i = 0; i < len; i++) {
    const c = payload[2 + i];
    out += c >= 0x20 || c === 0x0A || c === 0x0D ? String.fromCharCode(c) : ' ';
  }
  return out.trim();
}

// OP_FOUNDSOURCES：hash(16B) + count(1B) + [ip(4B 网络序) + port(2B LE)] * count
export function parseFoundSources(payload: Uint8Array): Ed2kFoundSources {
  const sources: Ed2kSource[] = [];
  if (payload.length < 17) {
    const empty: Ed2kFoundSources = { fileHash: '', sources: sources };
    return empty;
  }
  const fileHash = bytesToHex(payload.slice(0, 16));
  const count = payload[16];
  let pos = 17;
  for (let i = 0; i < count && pos + 6 <= payload.length; i++) {
    const ip = `${payload[pos]}.${payload[pos + 1]}.${payload[pos + 2]}.${payload[pos + 3]}`;
    const port = readU16Le(payload, pos + 4);
    pos += 6;
    if (port > 0 && ip !== '0.0.0.0') {
      const s: Ed2kSource = { ip: ip, port: port };
      sources.push(s);
    }
  }
  const res: Ed2kFoundSources = { fileHash: fileHash, sources: sources };
  return res;
}

// OP_FOUNDSOURCES_OBFU (0x44)：hash(16B) + count(1B) + [ip(4B) + port(2B LE) + settings(1B) (+ userHash 16B 若 settings&0x80)] * count
export function parseFoundSourcesObfu(payload: Uint8Array): Ed2kFoundSources {
  const sources: Ed2kSource[] = [];
  if (payload.length < 17) {
    const empty: Ed2kFoundSources = { fileHash: '', sources: sources };
    return empty;
  }
  const fileHash = bytesToHex(payload.slice(0, 16));
  const count = payload[16];
  let pos = 17;
  for (let i = 0; i < count && pos + 7 <= payload.length; i++) {
    const ip = `${payload[pos]}.${payload[pos + 1]}.${payload[pos + 2]}.${payload[pos + 3]}`;
    const port = readU16Le(payload, pos + 4);
    const settings = payload[pos + 6];
    pos += 7;
    if ((settings & 0x80) !== 0) {
      pos += 16; // 附带 userHash
    }
    if (port > 0 && ip !== '0.0.0.0' && ip !== '255.255.255.255') {
      const s: Ed2kSource = { ip: ip, port: port };
      sources.push(s);
    }
  }
  const res: Ed2kFoundSources = { fileHash: fileHash, sources: sources };
  return res;
}

// 解析 SENDINGPART(_I64) 的头部（24B/32B），不含数据区
export function parseSendingPartHeader(opcode: number, header: Uint8Array): Ed2kPartHeader | null {
  const is64 = opcode === OP_SENDINGPART_I64;
  const need = is64 ? 32 : 24;
  if (header.length < need) {
    return null;
  }
  const fileHash = bytesToHex(header.slice(0, 16));
  let begin = 0;
  let end = 0;
  if (is64) {
    begin = readU64Le(header, 16);
    end = readU64Le(header, 24);
  } else {
    begin = readU32Le(header, 16);
    end = readU32Le(header, 20);
  }
  const res: Ed2kPartHeader = { fileHash: fileHash, begin: begin, end: end };
  return res;
}

export function parseFileStatus(payload: Uint8Array): Ed2kFileStatus {
  const fileHash = payload.length >= 16 ? bytesToHex(payload.slice(0, 16)) : '';
  const bits = payload.length >= 18 ? readU16Le(payload, 16) : 0;
  const byteLen = bits > 0 ? Math.ceil(bits / 8) : 0;
  const status = payload.length >= 18 + byteLen ? payload.slice(18, 18 + byteLen) : new Uint8Array(0);
  const res: Ed2kFileStatus = { fileHash: fileHash, bits: bits, status: status };
  return res;
}

export function parseHashSetAnswer(payload: Uint8Array): Ed2kHashSet {
  const hashes: string[] = [];
  if (payload.length < 18) {
    const empty: Ed2kHashSet = { fileHash: '', hashes: hashes };
    return empty;
  }
  const fileHash = bytesToHex(payload.slice(0, 16));
  const count = readU16Le(payload, 16);
  let pos = 18;
  for (let i = 0; i < count && pos + 16 <= payload.length; i++) {
    hashes.push(bytesToHex(payload.slice(pos, pos + 16)));
    pos += 16;
  }
  const res: Ed2kHashSet = { fileHash: fileHash, hashes: hashes };
  return res;
}

export function parseSendingPart(opcode: number, payload: Uint8Array): Ed2kSendingPart | null {
  const is64 = opcode === OP_SENDINGPART_I64;
  const headerLen = is64 ? 32 : 24;
  if (payload.length < headerLen) {
    return null;
  }
  const fileHash = bytesToHex(payload.slice(0, 16));
  let begin = 0;
  let end = 0;
  if (is64) {
    begin = readU64Le(payload, 16);
    end = readU64Le(payload, 24);
  } else {
    begin = readU32Le(payload, 16);
    end = readU32Le(payload, 20);
  }
  const res: Ed2kSendingPart = {
    fileHash: fileHash,
    begin: begin,
    end: end,
    data: payload.slice(headerLen),
  };
  return res;
}

export function ipToBytes(ip: string): Uint8Array {
  const parts = ip.split('.');
  const out = new Uint8Array(4);
  for (let i = 0; i < 4 && i < parts.length; i++) {
    const n = parseInt(parts[i], 10);
    out[i] = isNaN(n) ? 0 : n & 0xFF;
  }
  return out;
}

export function ed2kPieceSize(): number {
  return ED2K_PIECE_SIZE;
}

export function writeU32Le(buf: Uint8Array, offset: number, v: number): void {
  buf[offset] = v & 0xFF;
  buf[offset + 1] = (v >>> 8) & 0xFF;
  buf[offset + 2] = (v >>> 16) & 0xFF;
  buf[offset + 3] = (v >>> 24) & 0xFF;
}

export function writeU16Le(buf: Uint8Array, offset: number, v: number): void {
  buf[offset] = v & 0xFF;
  buf[offset + 1] = (v >>> 8) & 0xFF;
}

export function writeU64Le(buf: Uint8Array, offset: number, v: number): void {
  const hi = Math.floor(v / 4294967296);
  const lo = v - hi * 4294967296;
  writeU32Le(buf, offset, lo);
  writeU32Le(buf, offset + 4, hi);
}

export function readU32Le(buf: Uint8Array, offset: number): number {
  return (buf[offset] | (buf[offset + 1] << 8) | (buf[offset + 2] << 16) | (buf[offset + 3] << 24)) >>> 0;
}

export function readU16Le(buf: Uint8Array, offset: number): number {
  return (buf[offset] | (buf[offset + 1] << 8)) >>> 0;
}

export function readU64Le(buf: Uint8Array, offset: number): number {
  const lo = readU32Le(buf, offset);
  const hi = readU32Le(buf, offset + 4);
  return hi * 4294967296 + lo;
}

// 流式帧解码器：接收任意切分的 TCP 数据块，按需产出完整帧。
// 特性：不合并历史缓冲（避免 O(n²) 拷贝）；SENDINGPART 数据区一次性拷入独立 ArrayBuffer 供直接写盘。
export class FrameDecoder {
  private chunks: Uint8Array[] = [];
  private headOffset: number = 0;   // chunks[0] 中已消费的字节数
  private totalLength: number = 0;  // 尚存字节总数

  push(data: Uint8Array): void {
    if (data.length === 0) {
      return;
    }
    this.chunks.push(data);
    this.totalLength += data.length;
  }

  buffered(): number {
    return this.totalLength;
  }

  private drop(n: number): void {
    let remain = n;
    while (remain > 0 && this.chunks.length > 0) {
      const head = this.chunks[0];
      const avail = head.length - this.headOffset;
      if (remain >= avail) {
        remain -= avail;
        this.chunks.shift();
        this.headOffset = 0;
        this.totalLength -= avail;
      } else {
        this.headOffset += remain;
        this.totalLength -= remain;
        remain = 0;
      }
    }
  }

  private peekByte(index: number): number {
    if (index < 0 || index >= this.totalLength) {
      return -1;
    }
    let rem = index;
    for (let i = 0; i < this.chunks.length; i++) {
      const c = this.chunks[i];
      const start = i === 0 ? this.headOffset : 0;
      const avail = c.length - start;
      if (rem < avail) {
        return c[start + rem];
      }
      rem -= avail;
    }
    return -1;
  }

  private peekU32Le(index: number): number {
    if (index + 4 > this.totalLength) {
      return -1;
    }
    return (this.peekByte(index) | (this.peekByte(index + 1) << 8) |
      (this.peekByte(index + 2) << 16) | (this.peekByte(index + 3) << 24)) >>> 0;
  }

  // 从逻辑位置 start 复制 length 字节到新 Uint8Array
  private copyOut(start: number, length: number): Uint8Array {
    const out = new Uint8Array(length);
    this.fillOut(start, out, 0, length);
    return out;
  }

  // 从逻辑位置 start 复制 length 字节到新 ArrayBuffer
  private copyOutArrayBuffer(start: number, length: number): ArrayBuffer {
    const ab = new ArrayBuffer(length);
    const view = new Uint8Array(ab);
    this.fillOut(start, view, 0, length);
    return ab;
  }

  private fillOut(start: number, dst: Uint8Array, dstStart: number, length: number): void {
    let skip = start;
    let written = 0;
    for (let i = 0; i < this.chunks.length && written < length; i++) {
      const c = this.chunks[i];
      const off0 = i === 0 ? this.headOffset : 0;
      const avail = c.length - off0;
      if (skip >= avail) {
        skip -= avail;
        continue;
      }
      const from = off0 + skip;
      skip = 0;
      const take = Math.min(avail - (from - off0), length - written);
      dst.set(c.subarray(from, from + take), dstStart + written);
      written += take;
    }
  }

  // 取下一完整帧；数据不足返回 null（保留已收数据等待更多）
  next(): DecodedFrame | null {
    while (this.totalLength > 0) {
      if (this.peekByte(0) !== ED2K_MAGIC) {
        // 流失步：找下一个 magic 字节重新同步
        let found = -1;
        for (let i = 1; i < this.totalLength; i++) {
          if (this.peekByte(i) === ED2K_MAGIC) {
            found = i;
            break;
          }
        }
        if (found < 0) {
          this.drop(this.totalLength);
          return null;
        }
        this.drop(found);
        continue;
      }
      if (this.totalLength < 5) {
        return null;
      }
      const lenField = this.peekU32Le(1);
      if (lenField < 1 || lenField > ED2K_MAX_FRAME) {
        this.drop(1);
        continue;
      }
      const total = 5 + lenField;
      if (this.totalLength < total) {
        return null;
      }
      // 帧布局：[magic 1B][len 4B(含 opcode)][opcode 1B][payload (len-1) B]
      const opcode = this.peekByte(5);
      const payloadLen = lenField - 1;
      if (opcode === OP_SENDINGPART || opcode === OP_SENDINGPART_I64) {
        const headerLen = opcode === OP_SENDINGPART_I64 ? 32 : 24;
        if (payloadLen < headerLen) {
          this.drop(total);
          continue;
        }
        const header = this.copyOut(6, headerLen);
        const dataLen = payloadLen - headerLen;
        const data = this.copyOutArrayBuffer(6 + headerLen, dataLen);
        this.drop(total);
        const big: DecodedFrame = { opcode: opcode, payload: header, data: data };
        return big;
      }
      const payload = this.copyOut(6, payloadLen);
      this.drop(total);
      const frame: DecodedFrame = { opcode: opcode, payload: payload, data: null };
      return frame;
    }
    return null;
  }
}
