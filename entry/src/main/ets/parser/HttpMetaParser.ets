// ArkSpeed 协议解析 - HTTP 元数据探测（设计文档 §5.8，FR-0107/0108）
// 文件名优先级：Content-Disposition（含 RFC 5987 filename*）→ URL 最后一段 → 「未命名文件」
// 15 秒超时（FR-0108）
import { http } from '@ohos.net.http';

export interface HttpProbeResult {
  ok: boolean;
  statusCode: number;
  contentLength: number;    // 未知 -1
  acceptRanges: boolean;
  fileName: string;         // 已解析文件名（可能为空串）
  finalUrl: string;         // 重定向后 URL
  isHtml: boolean;          // HTML 页面（非文件）提示
}

const PROBE_TIMEOUT_MS = 15000;

// Content-Disposition 文件名提取（RFC 5987 filename* 优先）
export function fileNameFromContentDisposition(header: string): string {
  if (header.length === 0) {
    return '';
  }
  // filename*=UTF-8''name
  const starMatch = /filename\*\s*=\s*([^;]+)/i.exec(header);
  if (starMatch !== null) {
    const v = starMatch[1].trim();
    const quoteIdx = v.indexOf("''");
    const encoded = quoteIdx >= 0 ? v.substring(quoteIdx + 2) : v;
    try {
      return decodeURIComponent(encoded.replace(/^"|"$/g, ''));
    } catch (e) {
      return encoded.replace(/^"|"$/g, '');
    }
  }
  // filename="name"
  const plainMatch = /filename\s*=\s*"?([^";]+)"?/i.exec(header);
  if (plainMatch !== null) {
    return plainMatch[1].trim();
  }
  return '';
}

// 探测：HEAD（优先）→ 失败/405 时降级 GET Range: bytes=0-0（设计 R-01 三级降级）
export async function probeHttpMeta(url: string): Promise<HttpProbeResult> {
  const result: HttpProbeResult = {
    ok: false,
    statusCode: 0,
    contentLength: -1,
    acceptRanges: false,
    fileName: '',
    finalUrl: url,
    isHtml: false,
  };

  // 1. HEAD 探测
  try {
    const headReq = http.createHttp();
    try {
      const resp = await headReq.request(url, {
        method: http.RequestMethod.HEAD,
        header: {},
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: PROBE_TIMEOUT_MS,
        readTimeout: PROBE_TIMEOUT_MS,
        usingCache: false,
      });
      fillFromResponse(result, resp, url);
      if (result.statusCode >= 200 && result.statusCode < 300) {
        result.ok = true;
        return result;
      }
    } finally {
      headReq.destroy();
    }
  } catch (e) {
    // HEAD 失败，降级
  }

  // 2. GET Range: bytes=0-0 探测（206 → 支持 Range；Content-Range 提取总长）
  try {
    const req = http.createHttp();
    try {
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        header: {
          'Range': 'bytes=0-0',
        },
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: PROBE_TIMEOUT_MS,
        readTimeout: PROBE_TIMEOUT_MS,
        usingCache: false,
      });
      fillFromResponse(result, resp, url);
      if (resp.responseCode === 206) {
        result.acceptRanges = true;
        const contentRange = resp.header['Content-Range'] as string ?? '';
        const m = /bytes\s+\d+-\d+\/(\d+)/.exec(String(contentRange));
        if (m !== null) {
          result.contentLength = parseInt(m[1], 10);
        }
        result.ok = true;
      } else if (resp.responseCode >= 200 && resp.responseCode < 300) {
        result.ok = true;
      }
      return result;
    } finally {
      req.destroy();
    }
  } catch (e) {
    result.ok = false;
    return result;
  }
}

function fillFromResponse(result: HttpProbeResult, resp: http.HttpResponse, originUrl: string): void {
  result.statusCode = resp.responseCode;
  const h = resp.header as Record<string, string>;
  if (h === undefined || h === null) {
    return;
  }
  const cd = h['Content-Disposition'] ?? h['content-disposition'] ?? '';
  if (cd.length > 0) {
    result.fileName = fileNameFromContentDisposition(cd);
  }
  const cl = h['Content-Length'] ?? h['content-length'];
  if (cl !== undefined && cl !== null && String(cl).length > 0) {
    const parsed = parseInt(String(cl), 10);
    if (!isNaN(parsed)) {
      result.contentLength = parsed;
    }
  }
  const ar = h['Accept-Ranges'] ?? h['accept-ranges'] ?? '';
  if (String(ar) === 'bytes') {
    result.acceptRanges = true;
  }
  const ct = String(h['Content-Type'] ?? h['content-type'] ?? '');
  result.isHtml = ct.includes('text/html');
}