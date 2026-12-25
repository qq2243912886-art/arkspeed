// ArkSpeed 核心 - eD2k 本地文件哈希计算（9728000 字节分块 MD4 + 终哈希）
import { fileIo as fs } from '@kit.CoreFileKit';
import { NativeBridge } from '../native/NativeBridge';

const ED2K_BLOCK_SIZE = 9728000;
const ED2K_EMPTY_BLOCK_HASH = '31d6cfe0d16ae931b73c59d7e0c089c0';

export function calcFileEd2kHash(path: string): string {
  const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
  const blockHashes: string[] = [];
  let totalSize = 0;
  try {
    const chunkBuf = new ArrayBuffer(512 * 1024);
    const chunkView = new Uint8Array(chunkBuf);
    const blockBuf = new Uint8Array(ED2K_BLOCK_SIZE);
    let filled = 0;
    while (true) {
      const n = fs.readSync(file.fd, chunkBuf);
      if (n <= 0) {
        break;
      }
      totalSize += n;
      let off = 0;
      while (off < n) {
        const take = Math.min(n - off, ED2K_BLOCK_SIZE - filled);
        blockBuf.set(chunkView.subarray(off, off + take), filled);
        filled += take;
        off += take;
        if (filled === ED2K_BLOCK_SIZE) {
          blockHashes.push(NativeBridge.calcEd2kHashBlock(blockBuf));
          filled = 0;
        }
      }
    }
    if (filled > 0) {
      blockHashes.push(NativeBridge.calcEd2kHashBlock(blockBuf.subarray(0, filled)));
    }
  } finally {
    try {
      fs.closeSync(file);
    } catch (e) {
      // 忽略关闭异常
    }
  }
  if (totalSize > 0 && totalSize % ED2K_BLOCK_SIZE === 0) {
    // aMule 整除特例：追加空块哈希
    blockHashes.push(ED2K_EMPTY_BLOCK_HASH);
  }
  return NativeBridge.calcEd2kHashFinal(blockHashes);
}
