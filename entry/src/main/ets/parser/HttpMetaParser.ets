// ArkSpeed 协议解析 - HTTP 元数据探测（设计文档 §5.8，FR-0107/0108）
// 文件名优先级：Content-Disposition（含 RFC 5987 filename*）→ URL 最后一段 → 「未命名文件」
// 15 秒超时（FR-0108）
import http from '@ohos.net.http';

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
    } catch (err) {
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

function headerString(header: Object, key: string): string {
  const h = header as Record<string, Object>;
  const v = h[key] ?? h[key.toLowerCase()] ?? '';
  return String(v);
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
  const headOptions: http.HttpRequestOptions = {
    method: http.RequestMethod.HEAD,
    expectDataType: http.HttpDataType.STRING,
    connectTimeout: PROBE_TIMEOUT_MS,
    readTimeout: PROBE_TIMEOUT_MS,
    usingCache: false,
  };
  try {
    const headReq = http.createHttp();
    try {
      const resp: http.HttpResponse = await headReq.request(url, headOptions);
      result.statusCode = resp.responseCode;
      const cd = headerString(resp.header, 'Content-Disposition');
      if (cd.length > 0) {
        result.fileName = fileNameFromContentDisposition(cd);
      }
      const cl = headerString(resp.header, 'Content-Length');
      if (cl.length > 0) {
        const n = parseInt(cl, 10);
        if (!isNaN(n) && n > 0) {
          result.contentLength = n;
        }
      }
      if (headerString(resp.header, 'Accept-Ranges') === 'bytes') {
        result.acceptRanges = true;
      }
      const ct = headerString(resp.header, 'Content-Type');
      result.isHtml = ct.includes('text/html');
      if (result.statusCode >= 200 && result.statusCode < 300) {
        result.ok = true;
        return result;
      }
    } finally {
      headReq.destroy();
    }
  } catch (err) {
    // HEAD 失败，降级
  }

  // 2. GET Range: bytes=0-0 探测（206 → 支持 Range；Content-Range 提取总长）
  const rangeOptions: http.HttpRequestOptions = {
    method: http.RequestMethod.GET,
    header: { 'Range': 'bytes=0-0' } as Record<string, string>,
    expectDataType: http.HttpDataType.ARRAY_BUFFER,
    connectTimeout: PROBE_TIMEOUT_MS,
    readTimeout: PROBE_TIMEOUT_MS,
    usingCache: false,
  };
  try {
    const req = http.createHttp();
    try {
      const resp: http.HttpResponse = await req.request(url, rangeOptions);
      result.statusCode = resp.responseCode;
      if (resp.responseCode === 206) {
        result.acceptRanges = true;
        const cr = headerString(resp.header, 'Content-Range');
        const m = /bytes\s+\d+-\d+\/(\d+)/.exec(cr);
        if (m !== null) {
          result.contentLength = parseInt(m[1], 10);
        }
        result.ok = true;
      } else if (resp.responseCode >= 200 && resp.responseCode < 300) {
        const cl = headerString(resp.header, 'Content-Length');
        if (cl.length > 0) {
          const n = parseInt(cl, 10);
          if (!isNaN(n) && n > 0) {
            result.contentLength = n;
          }
        }
        result.ok = true;
      }
      return result;
    } finally {
      req.destroy();
    }
  } catch (err) {
    result.ok = false;
    return result;
  }
}
