// NAPI 接口设备侧冒烟测试（设计文档 §10.4，FR-1306）
// 14 个接口全部调用一遍，无崩溃且结果语义正确
import { describe, it, expect, beforeAll } from '@ohos/hypium';
import { NativeBridge } from '../../../main/ets/native/NativeBridge';

export default function nativeBridgeSmokeTest(): void {
  describe('nativeBridgeSmokeTest', () => {
    beforeAll(async () => {
      // 等待 so 加载
      await new Promise<void>((resolve: (v: void) => void) => {
        setTimeout(() => {
          resolve();
        }, 100);
      });
    });

    it('FR-1306_nativeVersion', 0, () => {
      const v = NativeBridge.version();
      expect(v.startsWith('arktspeed-core')).assertTrue();
    });

    it('FR-010x_parseUrl', 0, () => {
      const r = NativeBridge.parseUrl('ftp://user:pass@h.com:2121/d/f.zip');
      expect(r.host).assertEqual('h.com');
      expect(r.port).assertEqual(2121);
      expect(r.user).assertEqual('user');
    });

    it('FR-1302_sha1Hex', 0, () => {
      const data = strBytes('abc');
      const hex = NativeBridge.sha1Hex(data);
      expect(hex).assertEqual('a9993e364706816aba3e25717850c26c9cd0d89d');
    });

    it('FR-1303_md4Hex', 0, () => {
      const data = strBytes('abc');
      const hex = NativeBridge.md4Hex(data);
      expect(hex).assertEqual('a448017aaf21d8525fc10ae01aa6ff4d');
    });

    it('FR-1303_ed2kHash', 0, () => {
      const block = strBytes('abc');
      const blockHash = NativeBridge.calcEd2kHashBlock(block);
      expect(blockHash).assertEqual('a448017aaf21d8525fc10ae01aa6ff4d');
      const finalHash = NativeBridge.calcEd2kHashFinal([blockHash]);
      expect(finalHash).assertEqual('a448017aaf21d8525fc10ae01aa6ff4d');
    });

    it('FR-1301_bencode_roundtrip', 0, () => {
      const src = strBytes('d3:fooi42ee');
      const parsed = NativeBridge.parseBencode(src);
      const foo = parsed['foo'] as number;
      expect(foo).assertEqual(42);
      const encoded = NativeBridge.encodeBencode(parsed);
      expect(encoded.length).assertEqual(11);
    });

    it('FR-1305_compact_peers', 0, () => {
      const raw = new Uint8Array([0x7F, 0x00, 0x00, 0x01, 0x1F, 0x90]);
      const peers = NativeBridge.parseTrackerResponse(raw);
      expect(peers.length).assertEqual(1);
      expect(peers[0].ip).assertEqual('127.0.0.1');
      expect(peers[0].port).assertEqual(8080);
    });

    it('FR-0905_handshake', 0, () => {
      const hs = NativeBridge.buildHandshake('0'.repeat(40), '-AS0001-0123456789ab');
      expect(hs.length).assertEqual(68);
      const parsed = NativeBridge.parsePeerHandshake(hs);
      expect(parsed.infoHashHex).assertEqual('0'.repeat(40));
      expect(parsed.peerId).assertEqual('-AS0001-0123456789ab');
    });

    it('FR-1304_peer_message', 0, () => {
      const req = NativeBridge.buildPeerMessage({
        kind: 'request', pieceIndex: 1, begin: 16384, length: 16384
      } as Record<string, Object>);
      expect(req.length).assertEqual(17);
      expect(req[4]).assertEqual(6); // request id
      const result = NativeBridge.parsePeerMessage(req);
      expect(result.messages.length).assertEqual(1);
      expect(result.messages[0].kind).assertEqual('request');
      expect(result.consumedBytes).assertEqual(17);
      expect(result.needMore).assertFalse();
    });
  });
}
// ASCII 字符串 → Uint8Array（ArkTS 无 Node Buffer）
function strBytes(s: string): Uint8Array {
  const out = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) {
    out[i] = s.charCodeAt(i) & 0xFF;
  }
  return out;
}