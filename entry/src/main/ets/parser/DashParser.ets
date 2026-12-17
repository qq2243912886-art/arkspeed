// ArkSpeed 协议解析 - DASH MPD 轻量解析（设计文档 §5.8，FR-0801/0802/0804 检测部分）
import { resolveUrl } from './HlsParser';
// 仅支持 SegmentTemplate/SegmentList 寻址；SegmentBase → E_UNSUPPORTED（TC/FR-0802）
// DRM（ContentProtection 存在）→ E_UNSUPPORTED（FR-0804）
export interface DashRepresentation {
  id: string;
  bandwidth: number;
  mimeType: string;      // video/mp4 / audio/mp4 等
  initialization: string; // initialization 模板或 URL
  mediaTemplate: string;  // media 模板（$RepresentationID$/$Number$ 等）
  segmentCount: number;   // 分片总数（按 SegmentTimeline 或 duration 计算）
  segmentDuration: number;
}

export interface DashParseResult {
  representations: DashRepresentation[];
  hasSegmentBase: boolean;   // SegmentBase 寻址 → 不支持
  hasDrm: boolean;           // ContentProtection → 不支持
  isDynamic: boolean;        // 直播 → 不支持
}

export function parseMpd(content: string): DashParseResult {
  const result: DashParseResult = {
    representations: [],
    hasSegmentBase: content.includes('<SegmentBase'),
    hasDrm: content.includes('ContentProtection') || content.includes('cenc:'),
    isDynamic: /<MPD[^>]*type\s*=\s*"dynamic"/i.test(content) ||
      /<MPD[^>]*type\s*=\s*'dynamic'/i.test(content),
  };

  // 提取每个 <Representation ...>...</Representation> 块
  const repRegex = /<Representation\b([^>]*)>([\s\S]*?)<\/Representation>/gi;
  const tplRegex = /<SegmentTemplate\b([^>]*)(?:\/>|>([\s\S]*?)<\/SegmentTemplate>)/i;
  let repMatch = repRegex.exec(content);
  while (repMatch !== null) {
    const attrs = repMatch[1];
    const body = repMatch[2];
    const id = getAttr(attrs, 'id');
    const bandwidth = parseInt(getAttr(attrs, 'bandwidth') || '0', 10);
    const mimeType = getAttr(attrs, 'mimeType') || '';

    const tplMatch = tplRegex.exec(body);
    let initialization = '';
    let mediaTemplate = '';
    let segmentCount = 0;
    let segmentDuration = 0;
    if (tplMatch !== null) {
      const tplAttrs = tplMatch[1] + (tplMatch[2] !== undefined ? ' ' + tplMatch[2] : '');
      initialization = getAttr(tplAttrs, 'initialization') || '';
      mediaTemplate = getAttr(tplAttrs, 'media') || '';
      const dur = getAttr(tplAttrs, 'duration');
      const timescale = parseInt(getAttr(tplAttrs, 'timescale') || '1', 10) || 1;
      if (dur !== null && dur !== '') {
        segmentDuration = parseFloat(dur) / timescale;
      }
      // SegmentTimeline 计数
      const tlRegex = /<SegmentTimeline[^>]*>([\s\S]*?)<\/SegmentTimeline>/i;
      const tlMatch = tlRegex.exec(body);
      if (tlMatch !== null) {
        const sRegex = /<S\b[^>]*>/gi;
        let count = 0;
        let sMatch = sRegex.exec(tlMatch[1]);
        while (sMatch !== null) {
          count++;
          sMatch = sRegex.exec(tlMatch[1]);
        }
        segmentCount = count;
      } else if (segmentDuration > 0) {
        // 用 mediaPresentationDuration / segmentDuration 估算
        const totalDur = getMpdDuration(content);
        if (totalDur > 0) {
          segmentCount = Math.max(1, Math.ceil(totalDur / segmentDuration));
        }
      }
    }

    if (id !== '') {
      const rep: DashRepresentation = {
        id: id,
        bandwidth: bandwidth,
        mimeType: mimeType,
        initialization: initialization,
        mediaTemplate: mediaTemplate,
        segmentCount: segmentCount,
        segmentDuration: segmentDuration,
      };
      result.representations.push(rep);
    }
    repMatch = repRegex.exec(content);
  }
  return result;
}

// 选最高带宽的非音频表示（FR-0801）
export function selectBestRepresentation(reps: DashRepresentation[]): DashRepresentation | null {
  let best: DashRepresentation | null = null;
  for (const r of reps) {
    if (r.mimeType.startsWith('audio') && r.mimeType.length > 0) {
      continue;
    }
    if (best === null || r.bandwidth > best.bandwidth) {
      best = r;
    }
  }
  if (best === null && reps.length > 0) {
    best = reps[0];
  }
  return best;
}

// 展开 media 模板为分片 URL（$RepresentationID$/$Number$/$Time$ 简化处理）
export function expandSegmentUrl(tpl: string, baseUrl: string, rep: DashRepresentation,
  number: number): string {
  let expanded = tpl
    .replace('$RepresentationID$', rep.id)
    .replace('$Number$', String(number))
    .replace('$Bandwidth$', String(rep.bandwidth))
    .replace('$Time$', String(Math.round(number * rep.segmentDuration)))
    .replace(/\$\$/g, '$');
  // $Number%0Nd$ 定宽展开（如 $Number%03d$ → 001）
  const paddedMatch = /\$Number%0(\d+)d\$/.exec(tpl);
  if (paddedMatch !== null) {
    const width = parseInt(paddedMatch[1], 10);
    expanded = expanded.replace(paddedMatch[0], String(number).padStart(width, '0'));
  }
  return resolveUrl(baseUrl, expanded);
}

function getAttr(attrs: string, name: string): string {
  const m = new RegExp(`${name}\\s*=\\s*"([^"]*)"|${name}\\s*=\\s*'([^']*)'`).exec(attrs);
  if (m === null) {
    return '';
  }
  return m[1] !== undefined ? m[1] : (m[2] !== undefined ? m[2] : '');
}

function getMpdDuration(content: string): number {
  const m = /mediaPresentationDuration\s*=\s*"PT(?:(\d+(?:\.\d+)?)H)?(?:(\d+(?:\.\d+)?)M)?([\d.]+(?:S))?"/.exec(content);
  if (m === null) {
    return 0;
  }
  const h = m[1] !== undefined ? parseFloat(m[1]) : 0;
  const min = m[2] !== undefined ? parseFloat(m[2]) : 0;
  const s = m[3] !== undefined ? parseFloat(m[3]) : 0;
  return h * 3600 + min * 60 + s;
}