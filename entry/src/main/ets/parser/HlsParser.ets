// ArkSpeed 协议解析 - HLS m3u8 两级清单解析（设计文档 §5.8，FR-0701~0704 检测部分）
// TC-H01：主清单变体选择；TC-H02：相对路径转绝对；TC-H03：BYTERANGE；TC-H04/H05：加密/直播检测
export interface HlsVariant {
  url: string;         // 绝对 URL
  bandwidth: number;
}

export interface HlsSegment {
  url: string;         // 绝对 URL
  durationSec: number;
  startByte: number;   // BYTERANGE 起点，无则 -1
  endByte: number;     // BYTERANGE 终点（闭），无则 -1
}

export interface HlsMediaPlaylist {
  segments: HlsSegment[];
  encrypted: boolean;  // 存在 #EXT-X-KEY:METHOD=AES-128
  live: boolean;       // 无 #EXT-X-ENDLIST
  targetDuration: number;
}

// 相对 URL 转绝对（基于清单 URL）
export function resolveUrl(base: string, relative: string): string {
  if ((/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//).test(relative)) {
    return relative;
  }
  const baseMatch = /^([a-zA-Z][a-zA-Z0-9+.-]*):\/\/([^/?#]+)([^?#]*)/.exec(base);
  if (baseMatch === null) {
    return relative;
  }
  const scheme = baseMatch[1];
  const origin = baseMatch[2];
  if (relative.startsWith('//')) {
    return `${scheme}:${relative}`;
  }
  let relPath = relative;
  let suffix = '';
  const qIdx = relative.indexOf('?');
  const hIdx = relative.indexOf('#');
  let cut = -1;
  if (qIdx >= 0 && hIdx >= 0) {
    cut = Math.min(qIdx, hIdx);
  } else if (qIdx >= 0) {
    cut = qIdx;
  } else if (hIdx >= 0) {
    cut = hIdx;
  }
  if (cut >= 0) {
    relPath = relative.substring(0, cut);
    suffix = relative.substring(cut);
  }
  let mergedPath = relPath;
  if (!relPath.startsWith('/')) {
    const basePath = baseMatch[3].length > 0 ? baseMatch[3] : '/';
    const slash = basePath.lastIndexOf('/');
    const baseDir = slash >= 0 ? basePath.substring(0, slash + 1) : '/';
    mergedPath = baseDir + relPath;
  }
  const segments = mergedPath.split('/');
  const out: string[] = [];
  for (const seg of segments) {
    if (seg === '..') {
      if (out.length > 0) {
        out.pop();
      }
    } else if (seg !== '.' && seg.length > 0) {
      out.push(seg);
    }
  }
  return `${scheme}://${origin}/${out.join('/')}${suffix}`;
}

// 主清单：解析 #EXT-X-STREAM-INF 变体列表（FR-0701）
export function parseMasterPlaylist(content: string, playlistUrl: string): HlsVariant[] {
  const lines = content.split('\n');
  const variants: HlsVariant[] = [];
  let pendingBandwidth = 0;
  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (line.startsWith('#EXT-X-STREAM-INF:')) {
      const bwMatch = /BANDWIDTH=(\d+)/.exec(line);
      pendingBandwidth = bwMatch !== null ? parseInt(bwMatch[1], 10) : 0;
    } else if (line.length > 0 && !line.startsWith('#')) {
      if (pendingBandwidth >= 0 && variants.length >= 0) {
        const variant: HlsVariant = {
          url: resolveUrl(playlistUrl, line),
          bandwidth: pendingBandwidth,
        };
        variants.push(variant);
        pendingBandwidth = 0;
      }
    }
  }
  return variants;
}

// 主清单选择：带宽最高的变体（TC-H01：选 2000k 变体）
export function selectBestVariant(variants: HlsVariant[]): HlsVariant | null {
  if (variants.length === 0) {
    return null;
  }
  let best = variants[0];
  for (const v of variants) {
    if (v.bandwidth > best.bandwidth) {
      best = v;
    }
  }
  return best;
}

// 媒体清单：分片列表 + 加密/直播检测（FR-0702~0704）
export function parseMediaPlaylist(content: string, playlistUrl: string): HlsMediaPlaylist {
  const lines = content.split('\n');
  const segments: HlsSegment[] = [];
  let encrypted = false;
  let live = true;
  let targetDuration = 10;
  let pendingDuration = 0;
  let pendingByterange = false;
  let pendingRangeStart = -1;
  let pendingRangeLen = -1;

  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (line.startsWith('#EXT-X-TARGETDURATION:')) {
      targetDuration = parseInt(line.substring('#EXT-X-TARGETDURATION:'.length), 10) || 10;
    } else if (line.startsWith('#EXT-X-KEY:')) {
      if (line.includes('METHOD=AES-128') || line.includes('METHOD=SAMPLE-AES')) {
        encrypted = true;
      }
    } else if (line.startsWith('#EXT-X-ENDLIST')) {
      live = false;
    } else if (line.startsWith('#EXT-X-BYTERANGE:')) {
      // 格式：length[@start]
      const m = /^#EXT-X-BYTERANGE:(\d+)(?:@(\d+))?$/.exec(line);
      if (m !== null) {
        pendingByterange = true;
        pendingRangeLen = parseInt(m[1], 10);
        pendingRangeStart = m[2] !== undefined ? parseInt(m[2], 10) : -1;
      }
    } else if (line.startsWith('#EXTINF:')) {
      const durStr = line.substring('#EXTINF:'.length).split(',')[0];
      pendingDuration = parseFloat(durStr) || 0;
    } else if (line.length > 0 && !line.startsWith('#')) {
      // 分片 URI 行
      const segUrl = resolveUrl(playlistUrl, line);
      let startByte = -1;
      let endByte = -1;
      if (pendingByterange && pendingRangeLen > 0) {
        startByte = pendingRangeStart >= 0 ? pendingRangeStart : -1;
        endByte = startByte >= 0 ? startByte + pendingRangeLen - 1 : -1;
      }
      const seg: HlsSegment = {
        url: segUrl,
        durationSec: pendingDuration,
        startByte: startByte,
        endByte: endByte,
      };
      segments.push(seg);
      pendingDuration = 0;
      pendingByterange = false;
      pendingRangeStart = -1;
      pendingRangeLen = -1;
    }
  }
  const result: HlsMediaPlaylist = {
    segments: segments,
    encrypted: encrypted,
    live: live,
    targetDuration: targetDuration,
  };
  return result;
}

// 清单类型判定：是否含 #EXT-X-STREAM-INF（主清单）
export function isMasterPlaylist(content: string): boolean {
  return content.includes('#EXT-X-STREAM-INF');
}