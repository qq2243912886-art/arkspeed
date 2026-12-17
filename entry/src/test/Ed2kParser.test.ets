// Ed2kParser 单测（设计文档 §10.2.4，TC-E01~E05）
import { describe, it, expect } from '@ohos/hypium';
import { parseEd2k, Ed2kLinkError } from '../../main/ets/parser/Ed2kParser';

export default function ed2kParserTest(): void {
  describe('ed2kParserTest', () => {
    // TC-E01：正常解析三字段
    it('TC-E01_ok', 0, () => {
      const r = parseEd2k('ed2k://|file|name.bin|2048|D5A34F2A5BB1C7D3A1B4E2F6C8A9B0C1|/');
      expect(r.name).assertEqual('name.bin');
      expect(r.size).assertEqual(2048);
      expect(r.hash).assertEqual('d5a34f2a5bb1c7d3a1b4e2f6c8a9b0c1');
    });
    // TC-E02：大小段非数字
    it('TC-E02_bad_size', 0, () => {
      try {
        parseEd2k('ed2k://|file|name.bin|abc|D5A34F2A5BB1C7D3A1B4E2F6C8A9B0C1|/');
        expect(true).assertFalse();
      } catch (e) {
        expect(e instanceof Ed2kLinkError).assertTrue();
      }
    });
    // TC-E03：哈希段 31 位
    it('TC-E03_short_hash', 0, () => {
      try {
        parseEd2k('ed2k://|file|name.bin|2048|D5A34F2A5BB1C7D3A1B4E2F6C8A9B0C|/');
        expect(true).assertFalse();
      } catch (e) {
        expect(e instanceof Ed2kLinkError).assertTrue();
      }
    });
    // TC-E04：缺少末尾 |/
    it('TC-E04_no_tail', 0, () => {
      try {
        parseEd2k('ed2k://|file|name.bin|2048|D5A34F2A5BB1C7D3A1B4E2F6C8A9B0C1');
        expect(true).assertFalse();
      } catch (e) {
        expect(e instanceof Ed2kLinkError).assertTrue();
      }
    });
    // TC-E05：名称含竖线
    it('TC-E05_pipe_in_name', 0, () => {
      try {
        parseEd2k('ed2k://|file|na|me.bin|2048|D5A34F2A5BB1C7D3A1B4E2F6C8A9B0C1|/');
        expect(true).assertFalse();
      } catch (e) {
        expect(e instanceof Ed2kLinkError).assertTrue();
      }
    });
  });
}