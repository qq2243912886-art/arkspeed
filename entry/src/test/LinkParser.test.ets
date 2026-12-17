// LinkParser 单测（设计文档 §10.2.1，TC-L01~L10）
import { describe, it, expect } from '@ohos/hypium';
import { parseLink } from '../../main/ets/parser/LinkParser';
import { AppError } from '../../main/ets/model/AppError';
import { TaskType } from '../../main/ets/model/TaskEnums';

export default function linkParserTest(): void {
  describe('linkParserTest', () => {
    // TC-L01：http 识别
    it('TC-L01_http', 0, () => {
      const r = parseLink('http://example.com/file.zip');
      expect(r.type).assertEqual(TaskType.HTTP);
    });
    // TC-L02：ftp 带端口
    it('TC-L02_ftp_port', 0, () => {
      const r = parseLink('ftp://host:2121/dir/a.zip');
      expect(r.type).assertEqual(TaskType.FTP);
      expect(r.fileExt).assertEqual('.zip');
    });
    // TC-L03：ftp 默认端口（解析层仅识别类型；端口归一在 C++ parseUrl）
    it('TC-L03_ftp_default', 0, () => {
      const r = parseLink('ftp://host/a.zip');
      expect(r.type).assertEqual(TaskType.FTP);
    });
    // TC-L04：ftps
    it('TC-L04_ftps', 0, () => {
      const r = parseLink('ftps://host/a.zip');
      expect(r.type).assertEqual(TaskType.FTPS);
    });
    // TC-L05：m3u8 后缀 → HLS
    it('TC-L05_hls_ext', 0, () => {
      const r = parseLink('https://host/live/index.m3u8');
      expect(r.type).assertEqual(TaskType.HLS);
    });
    // TC-L06：mpd 后缀 → DASH
    it('TC-L06_dash_ext', 0, () => {
      const r = parseLink('https://host/v/manifest.mpd');
      expect(r.type).assertEqual(TaskType.DASH);
    });
    // TC-L07：ed2k 正常解析
    it('TC-L07_ed2k', 0, () => {
      const r = parseLink('ed2k://|file|a.bin|1024|D5A34F2A5BB1C7D3A1B4E2F6C8A9B0C1|/');
      expect(r.type).assertEqual(TaskType.ED2K);
      expect(r.fileName).assertEqual('a.bin');
      expect(r.fileSize).assertEqual(1024);
    });
    // TC-L08：ed2k 大小非法 → 错误文案
    it('TC-L08_ed2k_bad_size', 0, () => {
      try {
        parseLink('ed2k://|file|a.bin|abc|D5A34F2A5BB1C7D3A1B4E2F6C8A9B0C1|/');
        expect(true).assertFalse(); // 不应到达
      } catch (e) {
        expect(e instanceof AppError).assertTrue();
        expect((e as AppError).messageZh).assertEqual('ed2k 链接格式错误');
      }
    });
    // TC-L09：未知链接 → 错误文案
    it('TC-L09_unknown', 0, () => {
      try {
        parseLink('hello world');
        expect(true).assertFalse();
      } catch (e) {
        expect((e as AppError).messageZh).assertEqual('无法识别的链接，请检查格式');
      }
    });
    // TC-L10：磁力分发
    it('TC-L10_magnet', 0, () => {
      const r = parseLink('magnet:?xt=urn:btih:0000000000000000000000000000000000000000&dn=name');
      expect(r.type).assertEqual(TaskType.BT);
      expect(r.magnet !== undefined).assertTrue();
      expect(r.fileName).assertEqual('name');
    });
  });
}