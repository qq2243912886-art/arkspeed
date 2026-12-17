// ArkSpeed 协议解析 - 磁力链接解析（设计文档 §5.8，FR-0105）
// btih hex/Base32 归一、dn 解码、tr 去重保序
export interface MagnetParseResult {
  infoHashHex: string;   // 40 位小写 hex
  displayName: string;   // dn URL 解码后；无 dn 为空串
  trackers: string[];    // tr 去重保序
  isBtmh: boolean;       // 仅 urn:btmh（BT v2，不支持）
}

const BASE32_ALPHABET = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

function base32ToHex(s: string): string {
  let bits = 0;
  let value = 0;
  let hex = '';
  for (let i = 0; i < s.length; i++) {
    const idx = BASE32_ALPHABET.indexOf(s.charAt(i));
    if (idx < 0) {
      return '';
    }
    value = (value << 5) | idx;
    bits += 5;
    // 连续输出所有完整 nibble（160 bits → 40 hex）
    while (bits >= 4) {
      const shift = bits - 4;
      hex += ((value >> shift) & 0xF).toString(16);
      value = value & ((1 << shift) - 1);
      bits -= 4;
    }
  }
  return bits === 0 ? hex : '';
}

function urlDecode(s: string): string {
  try {
    return decodeURIComponent(s.replace(/\+/g, '%20'));
  } catch (e) {
    return s;
  }
}

export function parseMagnet(link: string): MagnetParseResult | null {
  if (!link.startsWith('magnet:?')) {
    return null;
  }
  const query = link.substring('magnet:?'.length);
  const params = query.split('&');
  let infoHashHex = '';
  let isBtmh = false;
  let displayName = '';
  const trackers: string[] = [];

  for (const p of params) {
    const eq = p.indexOf('=');
    const key = eq >= 0 ? p.substring(0, eq) : p;
    const val = eq >= 0 ? p.substring(eq + 1) : '';
    if (key === 'xt') {
      const decoded = urlDecode(val);
      if (decoded.startsWith('urn:btih:')) {
        const xt = decoded.substring('urn:btih:'.length);
        if (xt.length === 40) {
          // hex 形式
          if (/^[0-9a-fA-F]{40}$/.test(xt)) {
            infoHashHex = xt.toLowerCase();
          }
        } else if (xt.length === 32) {
          // Base32 归一（FR-0105）
          if (/^[A-Za-z2-7]{32}$/.test(xt)) {
            infoHashHex = base32ToHex(xt.toUpperCase());
          }
        }
      } else if (decoded.startsWith('urn:btmh:')) {
        isBtmh = true;
      }
    } else if (key === 'dn') {
      displayName = urlDecode(val);
    } else if (key === 'tr') {
      const tr = urlDecode(val);
      if (tr.length > 0 && !trackers.includes(tr)) {
        trackers.push(tr); // 去重保序
      }
    }
  }

  const result: MagnetParseResult = {
    infoHashHex: infoHashHex,
    displayName: displayName,
    trackers: trackers,
    isBtmh: isBtmh,
  };
  return result;
}