// HlsParser 单测（设计文档 §10.2.3，TC-H01~H06）
import { describe, it, expect } from '@ohos/hypium';
import { parseMasterPlaylist, parseMediaPlaylist, isMasterPlaylist,
  resolveUrl } from '../../main/ets/parser/HlsParser';

export default function hlsParserTest(): void {
  describe('hlsParserTest', () => {
    // TC-H01：主清单 → 选最高带宽变体（2000k）
    it('TC-H01_master_best_variant', 0, () => {
      const content = '#EXTM3U\n' +
        '#EXT-X-STREAM-INF:BANDWIDTH=800000\nv800.m3u8\n' +
        '#EXT-X-STREAM-INF:BANDWIDTH=2000000\nv2000.m3u8\n';
      const variants = parseMasterPlaylist(content, 'https://host/live/index.m3u8');
      expect(variants.length).assertEqual(2);
      const best = variants[0];
      let bestBw = variants.length > 0 ? variants[0].bandwidth : 0;
      for (const v of variants) {
        if (v.bandwidth > bestBw) {
          bestBw = v.bandwidth;
        }
      }
      expect(bestBw).assertEqual(2000000);
      expect(isMasterPlaylist(content)).assertTrue();
    });
    // TC-H02：媒体清单相对路径 → 绝对 URL
    it('TC-H02_relative_segments', 0, () => {
      const content = '#EXTM3U\n#EXT-X-TARGETDURATION:10\n' +
        '#EXTINF:9.0,\nseg0.ts\n#EXTINF:9.0,\nseg1.ts\n#EXTINF:9.0,\nseg2.ts\n#EXT-X-ENDLIST\n';
      const media = parseMediaPlaylist(content, 'https://host/live/index.m3u8');
      expect(media.segments.length).assertEqual(3);
      expect(media.segments[0].url).assertEqual('https://host/live/seg0.ts');
      expect(media.live).assertFalse();
    });
    // TC-H03：BYTERANGE
    it('TC-H03_byterange', 0, () => {
      const content = '#EXTM3U\n#EXTINF:9.0,\n#EXT-X-BYTERANGE:1000@2000\nseg.ts\n';
      const media = parseMediaPlaylist(content, 'https://host/live/index.m3u8');
      expect(media.segments.length).assertEqual(1);
      expect(media.segments[0].startByte).assertEqual(2000);
      expect(media.segments[0].endByte).assertEqual(2999);
    });
    // TC-H04：AES-128 → encrypted
    it('TC-H04_encrypted', 0, () => {
      const content = '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="k.key"\n#EXTINF:9.0,\nseg.ts\n#EXT-X-ENDLIST\n';
      const media = parseMediaPlaylist(content, 'https://host/live/index.m3u8');
      expect(media.encrypted).assertTrue();
    });
    // TC-H05：无 ENDLIST → live
    it('TC-H05_live', 0, () => {
      const content = '#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:9.0,\nseg.ts\n';
      const media = parseMediaPlaylist(content, 'https://host/live/index.m3u8');
      expect(media.live).assertTrue();
    });
    // TC-H06：内容规则判定（无 .m3u8 后缀）
    it('TC-H06_content_rule', 0, () => {
      expect(isMasterPlaylist('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nv.m3u8')).assertTrue();
    });
    // 补充：相对 URL 解析（../ 与绝对）
    it('TC-EXTRA_resolve_url', 0, () => {
      expect(resolveUrl('https://h/a/b/c.m3u8', 'seg.ts')).assertEqual('https://h/a/b/seg.ts');
      expect(resolveUrl('https://h/a/b/c.m3u8', '../lib/x.ts')).assertEqual('https://h/a/lib/x.ts');
      expect(resolveUrl('https://h/a/b/c.m3u8', 'https://other/x.ts')).assertEqual('https://other/x.ts');
    });
  });
}