// ArkSpeed 协议层 - eD2k 消息帧拼装/解析（设计文档 §5.7，实验性）
// eD2k TCP 帧：[magic 0xE3][4B LE 长度][1B opcode][payload]
// 仅实现骨架所需的最小消息集；完整协议传输为后续阶段（FR-1005）
const ED2K_MAGIC = 0xE3;

// opcode 常量（节选骨架路径所需）
export const OP_LOGINREQUEST = 0x01;      // 客户端 → 服务器 登录
export const OP_SERVERSTATUS = 0x34;      // 服务器 → 客户端 状态
export const OP_FILEREQUEST = 0x16;       // 客户端 → 服务器 文件查询
export const OP_GETSOURCES = 0x14;        // 客户端 → 服务器 来源请求

export interface Ed2kFrame {
  opcode: number;
  payload: Uint8Array;
}

export interface FrameParseResult {
  frames: Ed2kFrame[];
  consumed: number;
  needMore: boolean;
}

// 构造登录帧（OP_LOGINREQUEST）
// payload：userHash(16B) + clientId(4B LE) + clientPort(2B LE) + tagCount(1B=0)
export function buildLoginFrame(userHashHex: string, clientId: number, clientPort: number): Uint8Array {
  const payload = new Uint8Array(16 + 4 + 2 + 1);
  payload.set(hexToBytes(userHashHex).subarray(0, 16), 0);
  writeU32Le(payload, 16, clientId);
  writeU16Le(payload, 20, clientPort);
  payload[22] = 0; // tagCount
  return wrapFrame(OP_LOGINREQUEST, payload);
}

// 构造来源请求帧（OP_GETSOURCES）：fileHash(16B) + fileSize(4B LE)
export function buildGetSourcesFrame(fileHashHex: string, fileSize: number): Uint8Array {
  const payload = new Uint8Array(16 + 4);
  payload.set(hexToBytes(fileHashHex).subarray(0, 16), 0);
  writeU32Le(payload, 16, fileSize);
  return wrapFrame(OP_GETSOURCES, payload);
}

// 封装完整帧：magic + length(4B LE) + opcode + payload
export function wrapFrame(opcode: number, payload: Uint8Array): Uint8Array {
  const total = 1 + payload.length;
  const frame = new Uint8Array(5 + payload.length);
  frame[0] = ED2K_MAGIC;
  writeU32Le(frame, 1, total);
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
      return desync; // 流失步
    }
    const len = readU32Le(buf, pos + 1);
    if (len < 1 || len > 512 * 1024) {
      const bad: FrameParseResult = { frames: frames, consumed: pos, needMore: false };
      return bad; // 非法长度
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

function hexToBytes(hex: string): Uint8Array {
  const out = new Uint8Array(Math.ceil(hex.length / 2));
  for (let i = 0; i + 1 < hex.length; i += 2) {
    out[i / 2] = parseInt(hex.substring(i, i + 2), 16);
  }
  return out;
}

function writeU32Le(buf: Uint8Array, offset: number, v: number): void {
  buf[offset] = v & 0xFF;
  buf[offset + 1] = (v >> 8) & 0xFF;
  buf[offset + 2] = (v >> 16) & 0xFF;
  buf[offset + 3] = (v >> 24) & 0xFF;
}

function writeU16Le(buf: Uint8Array, offset: number, v: number): void {
  buf[offset] = v & 0xFF;
  buf[offset + 1] = (v >> 8) & 0xFF;
}

function readU32Le(buf: Uint8Array, offset: number): number {
  return (buf[offset] | (buf[offset + 1] << 8) | (buf[offset + 2] << 16) | (buf[offset + 3] << 24)) >>> 0;
}
