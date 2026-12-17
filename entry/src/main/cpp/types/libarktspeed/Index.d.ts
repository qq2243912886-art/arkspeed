// ArkSpeed NAPI 接口类型声明（设计文档 §3.2 / §3.3，14 个接口）
// ArkTS 侧唯一 import 点为 ets/native/NativeBridge.ets

export type NativeResult<T> =
  | { ok: true; value: T }
  | { ok: false; code: NativeErrCode; message: string };

export enum NativeErrCode {
  OK = 0,
  E_INVALID_ARG = 1001,     // 参数非法（类型/长度/取值范围）
  E_FORMAT = 2001,          // 格式非法（bencode 非法结构 / 链接语法错）
  E_TRUNCATED = 2002,       // 数据截断（bencode 提前结束 / URL 不完整）
  E_NEED_MORE = 2003,       // 需更多数据（peer wire 流式解析，非错误）
  E_LENGTH_LIMIT = 2004,    // 超长（消息前缀 > 128 KiB / 输入超上限）
  E_NOT_FOUND = 2005,       // 必需字段缺失（info 字典 / peers 字段）
  E_INTERNAL = 9001,        // 内部错误
}

export interface UrlParseResult {
  scheme: string;            // 归一小写：http/https/ftp/ftps/unknown
  host: string;
  port: number;              // 已应用默认端口：ftp→21、ftps→990、http→80、https→443
  path: string;
  rawPath: string;
  query: string;
  user: string;
  password: string;
}

export type BencodeValue = string | number | BencodeValue[] | { [key: string]: BencodeValue };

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

export type PeerWireMessage =
  | { kind: 'keepalive' }
  | { kind: 'choke' }
  | { kind: 'unchoke' }
  | { kind: 'interested' }
  | { kind: 'not_interested' }
  | { kind: 'have'; pieceIndex: number }
  | { kind: 'bitfield'; bitfield: Uint8Array }
  | { kind: 'request'; pieceIndex: number; begin: number; length: number }
  | { kind: 'piece'; pieceIndex: number; begin: number; block: Uint8Array }
  | { kind: 'cancel'; pieceIndex: number; begin: number; length: number };

export interface PeerParseResult {
  messages: PeerWireMessage[];
  consumedBytes: number;
  needMore: boolean;
}

export const nativeVersion: () => string;
export const parseUrl: (url: string) => NativeResult<UrlParseResult>;
export const sha1Hex: (data: Uint8Array | ArrayBuffer) => NativeResult<string>;
export const md4Hex: (data: Uint8Array | ArrayBuffer) => NativeResult<string>;
export const calcEd2kHashBlock: (block: Uint8Array | ArrayBuffer) => NativeResult<string>;
export const calcEd2kHashFinal: (blockHashes: string[]) => NativeResult<string>;
export const parseBencode: (data: Uint8Array | ArrayBuffer) => NativeResult<BencodeValue>;
export const encodeBencode: (value: BencodeValue) => Uint8Array;
export const parseTorrentFile: (data: Uint8Array | ArrayBuffer) => NativeResult<TorrentMeta>;
export const parseTrackerResponse: (peersField: Uint8Array | ArrayBuffer) => NativeResult<PeerEndpoint[]>;
export const buildHandshake: (infoHashHex: string, peerId: string) => Uint8Array;
export const parsePeerHandshake: (data: Uint8Array | ArrayBuffer) => NativeResult<PeerHandshake>;
export const buildPeerMessage: (msg: PeerWireMessage) => Uint8Array;
export const parsePeerMessage: (data: Uint8Array | ArrayBuffer) => NativeResult<PeerParseResult>;