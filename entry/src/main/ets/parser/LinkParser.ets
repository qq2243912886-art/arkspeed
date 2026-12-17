// ArkSpeed 协议解析 - 链接总入口（设计文档 §5.8，FR-0101~0110）
// 识别 http/https/ftp/ftps/m3u8/magnet/ed2k 并分发；统一错误文案
import { TaskType } from '../model/TaskEnums';
import { AppError } from '../model/AppError';
import { AppErrCode } from '../model/TaskEnums';
import { parseMagnet, MagnetParseResult } from './MagnetParser';
import { parseEd2k, Ed2kParseResult, Ed2kLinkError } from './Ed2kParser';

export interface ParsedLink {
  type: TaskType;          // 识别出的协议类型
  url: string;             // 规范化链接
  fileName: string;        // 从链接可静态提取的文件名（HTTP 场景可能为空串待 probe）
  fileSize: number;        // 静态可知大小（ed2k 链接/磁力无大小 → -1）
  magnet?: MagnetParseResult;
  ed2k?: Ed2kParseResult;
  fileExt: string;         // 小写扩展名（含点），无则为空
}

function getPathExt(url: string): string {
  const pathOnly = url.split('?')[0].split('#')[0];
  const lastSeg = pathOnly.substring(pathOnly.lastIndexOf('/') + 1);
  const dot = lastSeg.lastIndexOf('.');
  if (dot <= 0) {
    return '';
  }
  return lastSeg.substring(dot).toLowerCase();
}

function fileNameFromUrl(url: string): string {
  const pathOnly = url.split('?')[0].split('#')[0];
  let lastSeg = pathOnly.substring(pathOnly.lastIndexOf('/') + 1);
  if (lastSeg.length === 0) {
    return '';
  }
  try {
    lastSeg = decodeURIComponent(lastSeg);
  } catch (e) {
    // 保留原样
  }
  return lastSeg;
}

// 判定 URL 协议类型（FR-0101~0104）
export function parseLink(input: string): ParsedLink {
  const trimmed = input.trim();

  // 磁力链接（FR-0105）
  if (trimmed.startsWith('magnet:?')) {
    const magnet = parseMagnet(trimmed);
    if (magnet === null || magnet.isBtmh) {
      throw new AppError(AppErrCode.E_PARSE, '暂不支持 BitTorrent v2 磁力链接');
    }
    if (magnet.infoHashHex.length !== 40) {
      throw new AppError(AppErrCode.E_PARSE, '无法识别的链接，请检查格式');
    }
    const parsed: ParsedLink = {
      type: TaskType.BT,
      url: trimmed,
      fileName: magnet.displayName,
      fileSize: -1,
      magnet: magnet,
      fileExt: '',
    };
    return parsed;
  }

  // ed2k 链接（FR-0106）
  if (trimmed.startsWith('ed2k://|')) {
    try {
      const ed2k = parseEd2k(trimmed);
      const parsed: ParsedLink = {
        type: TaskType.ED2K,
        url: trimmed,
        fileName: ed2k.name,
        fileSize: ed2k.size,
        ed2k: ed2k,
        fileExt: '',
      };
      return parsed;
    } catch (e) {
      if (e instanceof Ed2kLinkError) {
        throw new AppError(AppErrCode.E_PARSE, 'ed2k 链接格式错误');
      }
      throw new AppError(AppErrCode.E_PARSE, 'ed2k 链接格式错误');
    }
  }

  // scheme 判定
  const schemeMatch = /^([a-zA-Z][a-zA-Z0-9+.-]*):\/\//.exec(trimmed);
  if (schemeMatch === null) {
    throw new AppError(AppErrCode.E_PARSE, '无法识别的链接，请检查格式');
  }
  const scheme = schemeMatch[1].toLowerCase();

  if (scheme === 'ftp' || scheme === 'ftps') {
    const parsed: ParsedLink = {
      type: scheme === 'ftp' ? TaskType.FTP : TaskType.FTPS,
      url: trimmed,
      fileName: fileNameFromUrl(trimmed),
      fileSize: -1,
      fileExt: getPathExt(trimmed),
    };
    return parsed;
  }

  if (scheme !== 'http' && scheme !== 'https') {
    throw new AppError(AppErrCode.E_PARSE, '无法识别的链接，请检查格式');
  }

  // HLS（FR-0103）：.m3u8 后缀规则
  const ext = getPathExt(trimmed);
  if (ext === '.m3u8') {
    const parsed: ParsedLink = {
      type: TaskType.HLS,
      url: trimmed,
      fileName: fileNameFromUrl(trimmed),
      fileSize: -1,
      fileExt: ext,
    };
    return parsed;
  }

  // DASH（FR-0104）：.mpd 后缀规则
  if (ext === '.mpd') {
    const parsed: ParsedLink = {
      type: TaskType.DASH,
      url: trimmed,
      fileName: fileNameFromUrl(trimmed),
      fileSize: -1,
      fileExt: ext,
    };
    return parsed;
  }

  const parsed: ParsedLink = {
    type: scheme === 'http' ? TaskType.HTTP : TaskType.HTTPS,
    url: trimmed,
    fileName: fileNameFromUrl(trimmed),
    fileSize: -1,
    fileExt: ext,
  };
  return parsed;
}

// m3u8 内容规则判定（FR-0103 / TC-H06）：无 .m3u8 后缀时下载内容前 256 字节判定
export function looksLikeM3u8Content(text: string): boolean {
  return text.trimStart().startsWith('#EXTM3U');
}

// mpd 内容规则判定（FR-0104）
export function looksLikeMpdContent(text: string): boolean {
  return text.includes('<MPD') || text.includes('<mpd');
}