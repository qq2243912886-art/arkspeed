// ArkSpeed 协议解析 - ed2k 链接解析（设计文档 §5.8，FR-0106）
// 格式：ed2k://|file|<name>|<size>|<32位hex>|/
export interface Ed2kParseResult {
  name: string;
  size: number;
  hash: string;   // 32 位小写 hex
}

export class Ed2kLinkError extends Error {
  constructor() {
    super('ed2k 链接格式错误');
    this.name = 'Ed2kLinkError';
  }
}

export function parseEd2k(link: string): Ed2kParseResult {
  const parts = link.split('|');
  // ed2k:// | file | name | size | hash | /
  if (parts.length < 6 || (parts[0] !== 'ed2k://' && parts[0] !== 'ed2k:') || parts[1] !== 'file') {
    throw new Ed2kLinkError();
  }
  const name = parts[2];
  const sizeStr = parts[3];
  const hash = parts[4];
  const tail = parts[5];

  if (name.length === 0 || name.includes('|')) {
    throw new Ed2kLinkError();
  }
  if (!/^\d+$/.test(sizeStr)) {
    throw new Ed2kLinkError(); // 大小段非数字（TC-E02）
  }
  const size = parseInt(sizeStr, 10);
  if (isNaN(size) || size < 0) {
    throw new Ed2kLinkError();
  }
  if (!/^[0-9a-fA-F]{32}$/.test(hash)) {
    throw new Ed2kLinkError(); // 哈希段非 32 位 hex（TC-E03）
  }
  if (tail !== '/') {
    throw new Ed2kLinkError(); // 缺少末尾 |/（TC-E04）
  }
  const result: Ed2kParseResult = {
    name: name,
    size: size,
    hash: hash.toLowerCase(),
  };
  return result;
}