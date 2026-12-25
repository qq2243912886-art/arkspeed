// eD2k 帧解码与解析单测（FrameDecoder / SENDINGPART 头 / OBFU 来源 / 构造帧）
import { describe, it, expect } from '@ohos/hypium';
import {
  FrameDecoder, wrapFrame, parseSendingPartHeader, parseFoundSourcesObfu,
  buildGetSourcesFrame, buildRequestPartsFrame,
  OP_IDCHANGE, OP_SENDINGPART, OP_SENDINGPART_I64, OP_GETSOURCES, OP_GETSOURCES_OBFU,
  OP_REQUESTPARTS, OP_REQUESTPARTS_I64, writeU32Le, writeU64Le,
} from '../../main/ets/protocol/Ed2kFrame';

const HASH_HEX = '0123456789abcdef0123456789abcdef';

function makeSendingPart(opcode: number, begin: number, end: number, dataLen: number): Uint8Array {
  const is64 = opcode === OP_SENDINGPART_I64;
  const headerLen = is64 ? 32 : 24;
  const payloadLen = headerLen + dataLen;
  const lenField = 1 + payloadLen; // 含 opcode
  const frame = new Uint8Array(6 + payloadLen);
  frame[0] = 0xE3;
  writeU32Le(frame, 1, lenField);
  frame[5] = opcode;
  for (let i = 0; i < 16; i++) {
    frame[6 + i] = parseInt(HASH_HEX.substring(i * 2, i * 2 + 2), 16);
  }
  if (is64) {
    writeU64Le(frame, 22, begin);
    writeU64Le(frame, 30, end);
  } else {
    writeU32Le(frame, 22, begin);
    writeU32Le(frame, 26, end);
  }
  for (let i = 0; i < dataLen; i++) {
    frame[6 + headerLen + i] = (i * 7 + 3) & 0xFF;
  }
  return frame;
}

export default function ed2kFrameTest(): void {
  describe('ed2kFrameTest', () => {
    // 逐字节投喂也能正确解出完整帧
    it('TC-EF01_split_bytes', 0, () => {
      const payload = new Uint8Array(12);
      writeU32Le(payload, 0, 1234);
      const frame = wrapFrame(OP_IDCHANGE, payload);
      const dec = new FrameDecoder();
      let got = 0;
      for (let i = 0; i < frame.length; i++) {
        dec.push(frame.subarray(i, i + 1));
        const f = dec.next();
        if (f !== null) {
          got++;
          expect(f.opcode).assertEqual(OP_IDCHANGE);
          expect(f.payload.length).assertEqual(12);
          expect(f.data === null).assertTrue();
        }
      }
      expect(got).assertEqual(1);
      expect(dec.buffered()).assertEqual(0);
    });

    // 前导垃圾字节 + 两帧粘连：自动重同步并依次解出
    it('TC-EF02_resync_and_multi', 0, () => {
      const f1 = wrapFrame(OP_IDCHANGE, new Uint8Array(4));
      const f2 = wrapFrame(0x38, new Uint8Array(6));
      const buf = new Uint8Array(3 + f1.length + f2.length);
      buf[0] = 1;
      buf[1] = 2;
      buf[2] = 3;
      buf.set(f1, 3);
      buf.set(f2, 3 + f1.length);
      const dec = new FrameDecoder();
      dec.push(buf);
      const a = dec.next();
      const b = dec.next();
      const c = dec.next();
      expect(a !== null && a.opcode === OP_IDCHANGE).assertTrue();
      expect(b !== null && b.opcode === 0x38).assertTrue();
      expect(c === null).assertTrue();
    });

    // SENDINGPART（32 位）：数据区独立 ArrayBuffer，长度与内容正确
    it('TC-EF03_sendingpart_32', 0, () => {
      const dataLen = 4096;
      const raw = makeSendingPart(OP_SENDINGPART, 184320, 188416, dataLen);
      const dec = new FrameDecoder();
      dec.push(raw);
      const f = dec.next();
      expect(f !== null).assertTrue();
      if (f !== null) {
        expect(f.opcode).assertEqual(OP_SENDINGPART);
        expect(f.payload.length).assertEqual(24);
        expect(f.data !== null).assertTrue();
        const ab = f.data;
        if (ab !== null) {
          expect(ab.byteLength).assertEqual(dataLen);
          const view = new Uint8Array(ab);
          expect(view[0]).assertEqual(3);
          expect(view[1]).assertEqual(10);
        }
        const hdr = parseSendingPartHeader(f.opcode, f.payload);
        expect(hdr !== null).assertTrue();
        if (hdr !== null) {
          expect(hdr.fileHash).assertEqual(HASH_HEX);
          expect(hdr.begin).assertEqual(184320);
          expect(hdr.end).assertEqual(188416);
        }
      }
    });

    // SENDINGPART_I64：64 位偏移解析（>4GB）
    it('TC-EF04_sendingpart_64', 0, () => {
      const begin = 5000000123;
      const end = begin + 512;
      const raw = makeSendingPart(OP_SENDINGPART_I64, begin, end, 512);
      const dec = new FrameDecoder();
      dec.push(raw);
      const f = dec.next();
      expect(f !== null).assertTrue();
      if (f !== null) {
        expect(f.opcode).assertEqual(OP_SENDINGPART_I64);
        expect(f.payload.length).assertEqual(32);
        const hdr = parseSendingPartHeader(f.opcode, f.payload);
        if (hdr !== null) {
          expect(hdr.begin).assertEqual(begin);
          expect(hdr.end).assertEqual(end);
        } else {
          expect(true).assertFalse();
        }
      }
    });

    // OP_FOUNDSOURCES_OBFU：含 settings 与可选 userHash（0x80）
    it('TC-EF05_found_sources_obfu', 0, () => {
      const payload = new Uint8Array(17 + 7 + 7 + 16);
      for (let i = 0; i < 16; i++) {
        payload[i] = i;
      }
      payload[16] = 2;
      let p = 17;
      payload[p] = 1; payload[p + 1] = 2; payload[p + 2] = 3; payload[p + 3] = 4;
      payload[p + 4] = 0x36; payload[p + 5] = 0x12; // 4662 LE
      payload[p + 6] = 0x00;
      p += 7;
      payload[p] = 5; payload[p + 1] = 6; payload[p + 2] = 7; payload[p + 3] = 8;
      payload[p + 4] = 0x35; payload[p + 5] = 0x12; // 4661 LE
      payload[p + 6] = 0x80;
      const r = parseFoundSourcesObfu(payload);
      expect(r.fileHash).assertEqual('000102030405060708090a0b0c0d0e0f');
      expect(r.sources.length).assertEqual(2);
      expect(r.sources[0].ip).assertEqual('1.2.3.4');
      expect(r.sources[0].port).assertEqual(4662);
      expect(r.sources[1].ip).assertEqual('5.6.7.8');
      expect(r.sources[1].port).assertEqual(4661);
    });

    // 构造帧：obfu 标志切换 opcode；REQUESTPARTS 偏移布局
    it('TC-EF06_build_frames', 0, () => {
      const plain = buildGetSourcesFrame(HASH_HEX, 2048, false);
      const obfu = buildGetSourcesFrame(HASH_HEX, 2048, true);
      expect(plain[5]).assertEqual(OP_GETSOURCES);
      expect(obfu[5]).assertEqual(OP_GETSOURCES_OBFU);
      const req = buildRequestPartsFrame(HASH_HEX, [100, 200, 300], [184420, 184520, 184620], false);
      expect(req[5]).assertEqual(OP_REQUESTPARTS);
      const dec = new FrameDecoder();
      dec.push(req);
      const f = dec.next();
      if (f !== null) {
        expect(f.payload.length).assertEqual(16 + 24);
        const dv = new DataView(f.payload.buffer, f.payload.byteOffset, f.payload.byteLength);
        expect(dv.getUint32(16, true)).assertEqual(100);
        expect(dv.getUint32(28, true)).assertEqual(184420);
      } else {
        expect(true).assertFalse();
      }
      const req64 = buildRequestPartsFrame(HASH_HEX, [5000000000], [5000001000], true);
      expect(req64[5]).assertEqual(OP_REQUESTPARTS_I64);
    });
  });
}
