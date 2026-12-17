// FormatUtil 单测（设计文档 §10.2.5，TC-F01~F07）
import { describe, it, expect } from '@ohos/hypium';
import { FormatUtil } from '../../main/ets/core/FormatUtil';

export default function formatUtilTest(): void {
  describe('formatUtilTest', () => {
    // TC-F01：KB/s 整数显示
    it('TC-F01_speed_kb', 0, () => {
      expect(FormatUtil.formatSpeed(512 * 1024)).assertEqual('512 KB/s');
    });
    // TC-F02：MB/s 保留 1 位小数
    it('TC-F02_speed_mb', 0, () => {
      expect(FormatUtil.formatSpeed(2048 * 1024)).assertEqual('2.0 MB/s');
    });
    // TC-F03：字节格式化
    it('TC-F03_bytes', 0, () => {
      expect(FormatUtil.formatBytes(1536)).assertEqual('1.5 KB');
    });
    // TC-F04：剩余时间格式
    it('TC-F04_remain', 0, () => {
      expect(FormatUtil.formatRemain(3661)).assertEqual('1小时1分1秒');
    });
    // TC-F05：URL 脱敏
    it('TC-F05_sanitize', 0, () => {
      expect(FormatUtil.sanitize('ftp://user:pass@host/f')).assertEqual('ftp://***@host/f');
    });
    // TC-F06：同名后缀规划
    it('TC-F06_dedupe', 0, () => {
      const exists = new Set<string>(['/d/a.zip', '/d/a(1).zip']);
      FormatUtil.dedupeName('a.zip', '/d', (p: string): Promise<boolean> => {
        return Promise.resolve(exists.has(p));
      }).then((name: string) => {
        expect(name).assertEqual('a(2).zip');
      });
    });
    // TC-F07：非法文件名判定
    it('TC-F07_invalid_name', 0, () => {
      expect(FormatUtil.isInvalidFileName('a/b.zip')).assertTrue();
      expect(FormatUtil.isInvalidFileName('a\\b.zip')).assertTrue();
      expect(FormatUtil.isInvalidFileName('ok.zip')).assertFalse();
    });
  });
}