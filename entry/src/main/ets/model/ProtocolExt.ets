// ArkSpeed 数据模型 - 协议扩展判别联合（设计文档 §4.5）
export interface TrackerState {
  url: string;
  ok: boolean;
  interval: number;        // announce interval（秒）
  lastAnnounceAt: number;  // 毫秒时间戳
}

export type ProtocolExt =
  | { type: 'http' | 'https'; acceptRanges: boolean; contentLength: number; redirects: number; netFail?: boolean }
  | { type: 'ftp' | 'ftps'; host: string; port: number; restSupported: boolean; sizeKnown: boolean; netFail?: boolean }
  | { type: 'hls'; manifestUrl: string; variantBandwidth: number; doneSegments: number; totalSegments: number;
      cursorIndex: number; encrypted: boolean; live: boolean; netFail?: boolean }
  | { type: 'dash'; mpdUrl: string; representationId: string; bandwidth: number; doneSegments: number;
      totalSegments: number; cursorIndex: number; audioOnlyHint: boolean; netFail?: boolean }
  | { type: 'bt'; infoHashHex: string; peerId: string; pieceLength: number; pieceCount: number;
      bitfieldHex: string; trackers: TrackerState[]; verifying?: boolean;
      metadataFromMagnet: boolean; netFail?: boolean }
  | { type: 'ed2k'; serverAddr: string; serverPort: number; linkHash: string; fileSize: number;
      skeletonDone: boolean; experimental: true };

// 各协议默认扩展对象工厂
export function makeHttpExt(contentLength: number, acceptRanges: boolean): ProtocolExt {
  return { type: 'http', acceptRanges: acceptRanges, contentLength: contentLength, redirects: 0 };
}

export function makeFtpExt(host: string, port: number): ProtocolExt {
  return { type: 'ftp', host: host, port: port, restSupported: false, sizeKnown: false };
}

export function makeHlsExt(manifestUrl: string): ProtocolExt {
  return { type: 'hls', manifestUrl: manifestUrl, variantBandwidth: 0, doneSegments: 0,
    totalSegments: 0, cursorIndex: -1, encrypted: false, live: false };
}

export function makeDashExt(mpdUrl: string): ProtocolExt {
  return { type: 'dash', mpdUrl: mpdUrl, representationId: '', bandwidth: 0, doneSegments: 0,
    totalSegments: 0, cursorIndex: -1, audioOnlyHint: false };
}

export function makeBtExt(infoHashHex: string, trackers: string[]): ProtocolExt {
  const trackerStates: TrackerState[] = trackers.map((url: string) => {
    return { url: url, ok: false, interval: 1800, lastAnnounceAt: 0 };
  });
  return { type: 'bt', infoHashHex: infoHashHex, peerId: genPeerId(), pieceLength: 0,
    pieceCount: 0, bitfieldHex: '', trackers: trackerStates, metadataFromMagnet: false };
}

export function makeEd2kExt(serverAddr: string, serverPort: number, linkHash: string,
  fileSize: number): ProtocolExt {
  return { type: 'ed2k', serverAddr: serverAddr, serverPort: serverPort,
    linkHash: linkHash, fileSize: fileSize, skeletonDone: false, experimental: true };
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