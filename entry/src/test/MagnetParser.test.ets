// MagnetParser 单测（设计文档 §10.2.2，TC-M01~M06）
import { describe, it, expect } from '@ohos/hypium';
import { parseMagnet } from '../../main/ets/parser/MagnetParser';

export default function magnetParserTest(): void {
  describe('magnetParserTest', () => {
    // TC-M01：hex btih + dn + tr 去重保序
    it('TC-M01_hex_dn_tr', 0, () => {
      const r = parseMagnet('magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=name&tr=http://a&tr=http://b&tr=http://a');
      expect(r !== null).assertTrue();
      if (r !== null) {
        expect(r.infoHashHex).assertEqual('0123456789abcdef0123456789abcdef01234567');
        expect(r.displayName).assertEqual('name');
        expect(r.trackers.length).assertEqual(2);
        expect(r.trackers[0]).assertEqual('http://a');
        expect(r.trackers[1]).assertEqual('http://b');
      }
    });
    // TC-M02：Base32 归一（32×A → 40 个 0）
    it('TC-M02_base32_zeros', 0, () => {
      const r = parseMagnet('magnet:?xt=urn:btih:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
      expect(r !== null).assertTrue();
      if (r !== null) {
        expect(r.infoHashHex).assertEqual('0000000000000000000000000000000000000000');
      }
    });
    // TC-M03：Base32 31×A+B → …01
    it('TC-M03_base32_last_b', 0, () => {
      const r = parseMagnet('magnet:?xt=urn:btih:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB');
      expect(r !== null).assertTrue();
      if (r !== null) {
        expect(r.infoHashHex).assertEqual('0000000000000000000000000000000000000001');
      }
    });
    // TC-M04：dn URL 解码
    it('TC-M04_dn_encoded', 0, () => {
      const r = parseMagnet('magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=my%20name');
      expect(r !== null).assertTrue();
      if (r !== null) {
        expect(r.displayName).assertEqual('my name');
      }
    });
    // TC-M05：btmh → 不支持标记
    it('TC-M05_btmh', 0, () => {
      const r = parseMagnet('magnet:?xt=urn:btmh:1220abcdef');
      expect(r !== null).assertTrue();
      if (r !== null) {
        expect(r.isBtmh).assertTrue();
      }
    });
    // TC-M06：无 tr → trackers 空
    it('TC-M06_no_tracker', 0, () => {
      const r = parseMagnet('magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567');
      expect(r !== null).assertTrue();
      if (r !== null) {
        expect(r.trackers.length).assertEqual(0);
      }
    });
  });
}