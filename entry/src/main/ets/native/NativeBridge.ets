// ArkSpeed 原生桥接层 - NAPI 唯一 import 点（设计文档 §3.7）
// 职责：结果解包、错误码桥接、参数前置校验；无状态纯转发，不做业务
import arktspeed from 'libarktspeed.so';
import { AppError } from '../model/AppError';
import { AppErrCode } from '../model/TaskEnums';

// —— 从 Index.d.ts 同步的契约类型（与 cpp/types/libarktspeed/Index.d.ts 保持一致）——
export interface UrlParseResult {
  scheme: string;
  host: string;
  port: number;
  path: string;
  rawPath: string;
  query: string;
  user: string;
  password: string;
}

export interface TorrentFileEntry {
  path: string[];
  length: number;
}

export interface TorrentMeta {
  infoHashHex: string;
  name: string;
  size: number;
  pieceLength: number;
  pieceCount: number;
  pieces: Uint8Array;
  files: TorrentFileEntry[];
  trackers: string[];
  isPrivate: boolean;
}

export interface PeerEndpoint {
  ip: string;
  port: number;
}

export interface PeerHandshake {
  infoHashHex: string;
  peerId: string;
  extensions: Uint8Array;
}

// peer wire 消息（ ArkTS 侧以 interface 承载，字段与 Index.d.ts PeerWireMessage 对齐）
export interface NativePeerWireMessage {
  kind: string;
  pieceIndex: number;
  begin: number;
  length: number;
  bitfield: Uint8Array;
  block: Uint8Array;
}

export interface PeerParseResult {
  messages: NativePeerWireMessage[];
  consumedBytes: number;
  needMore: boolean;
}

// bencode 值（ArkTS 侧：string | number | 数组 | 字典）
export type BencodeValue = string | number | BencodeValue[] | { [key: string]: BencodeValue };

// NativeErrCode → AppErrCode 映射（设计 §3.6）
function mapNativeError(code: number, message: string): AppError {
  if (code === 2001 || code === 2002) {
    return new AppError(AppErrCode.E_PARSE, `数据解析失败（${message}）`, message);
  }
  if (code === 2004 || code === 2005) {
    return new AppError(AppErrCode.E_PROTO, `协议数据不符合预期（${message}）`, message);
  }
  return new AppError(AppErrCode.E_INTERNAL, '内部错误', message);
}

function unwrap<T>(r: Record<string, Object>, what: string): T {
  if (r['ok'] !== true) {
    const code = r['code'] as number;
    const message = r['message'] as string;
    throw mapNativeError(code, message);
  }
  return r['value'] as T;
}

export class NativeBridge {
  // 启动自检（FR-1306）
  static version(): string {
    return arktspeed.nativeVersion();
  }

  static parseUrl(url: string): UrlParseResult {
    return unwrap<UrlParseResult>(arktspeed.parseUrl(url) as Record<string, Object>, 'parseUrl');
  }

  static sha1Hex(data: Uint8Array): string {
    return unwrap<string>(arktspeed.sha1Hex(data) as Record<string, Object>, 'sha1Hex');
  }

  static md4Hex(data: Uint8Array): string {
    return unwrap<string>(arktspeed.md4Hex(data) as Record<string, Object>, 'md4Hex');
  }

  static calcEd2kHashBlock(block: Uint8Array): string {
    return unwrap<string>(arktspeed.calcEd2kHashBlock(block) as Record<string, Object>,
      'calcEd2kHashBlock');
  }

  static calcEd2kHashFinal(blockHashes: string[]): string {
    return unwrap<string>(arktspeed.calcEd2kHashFinal(blockHashes) as Record<string, Object>,
      'calcEd2kHashFinal');
  }

  static parseBencode(data: Uint8Array): Record<string, Object> {
    return unwrap<Record<string, Object>>(arktspeed.parseBencode(data) as Record<string, Object>,
      'parseBencode');
  }

  static encodeBencode(value: Record<string, Object>): Uint8Array {
    return arktspeed.encodeBencode(value as Object as Record<string, Object>);
  }

  static parseTorrentFile(data: Uint8Array): TorrentMeta {
    return unwrap<TorrentMeta>(arktspeed.parseTorrentFile(data) as Record<string, Object>,
      'parseTorrentFile');
  }

  static parseTrackerResponse(peersField: Uint8Array): PeerEndpoint[] {
    return unwrap<PeerEndpoint[]>(arktspeed.parseTrackerResponse(peersField) as Record<string, Object>,
      'parseTrackerResponse');
  }

  static buildHandshake(infoHashHex: string, peerId: string): Uint8Array {
    if (infoHashHex.length !== 40) {
      throw new AppError(AppErrCode.E_PROTO, 'info_hash 必须为 40 位十六进制', 'bad infoHashHex length');
    }
    return arktspeed.buildHandshake(infoHashHex, peerId);
  }

  static parsePeerHandshake(data: Uint8Array): PeerHandshake {
    return unwrap<PeerHandshake>(arktspeed.parsePeerHandshake(data) as Record<string, Object>,
      'parsePeerHandshake');
  }

  static buildPeerMessage(msg: NativePeerWireMessage): Uint8Array {
    return arktspeed.buildPeerMessage(msg as Object as Record<string, Object>);
  }

  static parsePeerMessage(data: Uint8Array): PeerParseResult {
    return unwrap<PeerParseResult>(arktspeed.parsePeerMessage(data) as Record<string, Object>,
      'parsePeerMessage');
  }
}
