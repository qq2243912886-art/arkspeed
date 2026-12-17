// ArkSpeed 数据模型 - 协议扩展对象（设计文档 §4.5）
// ArkTS 严格模式：判别联合以 interface 承载，禁止对象字面量作类型声明
export interface TrackerState {
  url: string;
  ok: boolean;
  interval: number;        // announce interval（秒）
  lastAnnounceAt: number;  // 毫秒时间戳
}

export interface HttpExt {
  type: 'http' | 'https';
  acceptRanges: boolean;
  contentLength: number;
  redirects: number;
  netFail: boolean;
}

export interface FtpExt {
  type: 'ftp' | 'ftps';
  host: string;
  port: number;
  restSupported: boolean;
  sizeKnown: boolean;
  netFail: boolean;
}

export interface HlsExt {
  type: 'hls';
  manifestUrl: string;
  variantBandwidth: number;
  doneSegments: number;
  totalSegments: number;
  cursorIndex: number;
  encrypted: boolean;
  live: boolean;
  netFail: boolean;
}

export interface DashExt {
  type: 'dash';
  mpdUrl: string;
  representationId: string;
  bandwidth: number;
  doneSegments: number;
  totalSegments: number;
  cursorIndex: number;
  audioOnlyHint: boolean;
  netFail: boolean;
}

export interface BtExt {
  type: 'bt';
  infoHashHex: string;
  peerId: string;
  pieceLength: number;
  pieceCount: number;
  bitfieldHex: string;      // 本地 piece 位图（hex，持久化，FR-0913）
  trackers: TrackerState[];
  verifying: boolean;       // 「校验中」子状态
  metadataFromMagnet: boolean;
  netFail: boolean;
}

export interface Ed2kExt {
  type: 'ed2k';
  serverAddr: string;
  serverPort: number;
  linkHash: string;
  fileSize: number;
  skeletonDone: boolean;
  experimental: boolean;    // 恒为 true（FR-1001）
}

export type ProtocolExt = HttpExt | FtpExt | HlsExt | DashExt | BtExt | Ed2kExt;

// 各协议默认扩展对象工厂
export function makeHttpExt(contentLength: number, acceptRanges: boolean): HttpExt {
  const ext: HttpExt = {
    type: 'http',
    acceptRanges: acceptRanges,
    contentLength: contentLength,
    redirects: 0,
    netFail: false,
  };
  return ext;
}

export function makeFtpExt(host: string, port: number): FtpExt {
  const ext: FtpExt = {
    type: 'ftp',
    host: host,
    port: port,
    restSupported: false,
    sizeKnown: false,
    netFail: false,
  };
  return ext;
}

export function makeHlsExt(manifestUrl: string): HlsExt {
  const ext: HlsExt = {
    type: 'hls',
    manifestUrl: manifestUrl,
    variantBandwidth: 0,
    doneSegments: 0,
    totalSegments: 0,
    cursorIndex: -1,
    encrypted: false,
    live: false,
    netFail: false,
  };
  return ext;
}

export function makeDashExt(mpdUrl: string): DashExt {
  const ext: DashExt = {
    type: 'dash',
    mpdUrl: mpdUrl,
    representationId: '',
    bandwidth: 0,
    doneSegments: 0,
    totalSegments: 0,
    cursorIndex: -1,
    audioOnlyHint: false,
    netFail: false,
  };
  return ext;
}

export function makeBtExt(infoHashHex: string, trackers: string[]): BtExt {
  const trackerStates: TrackerState[] = [];
  for (const url of trackers) {
    const st: TrackerState = { url: url, ok: false, interval: 1800, lastAnnounceAt: 0 };
    trackerStates.push(st);
  }
  const ext: BtExt = {
    type: 'bt',
    infoHashHex: infoHashHex,
    peerId: genPeerId(),
    pieceLength: 0,
    pieceCount: 0,
    bitfieldHex: '',
    trackers: trackerStates,
    verifying: false,
    metadataFromMagnet: false,
    netFail: false,
  };
  return ext;
}

export function makeEd2kExt(serverAddr: string, serverPort: number, linkHash: string,
  fileSize: number): Ed2kExt {
  const ext: Ed2kExt = {
    type: 'ed2k',
    serverAddr: serverAddr,
    serverPort: serverPort,
    linkHash: linkHash,
    fileSize: fileSize,
    skeletonDone: false,
    experimental: true,
  };
  return ext;
}

// peer_id 前缀 -AS0001-（AzLike 风格，需求规约 peer_id 前缀 -AS0001-）
function genPeerId(): string {
  const chars = '0123456789abcdefghijklmnopqrstuvwxyz';
  let suffix = '';
  for (let i = 0; i < 12; i++) {
    suffix += chars.charAt(Math.floor(Math.random() * chars.length));
  }
  return `-AS0001-${suffix}`;
}
