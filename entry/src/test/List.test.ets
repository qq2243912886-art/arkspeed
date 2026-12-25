// ArkSpeed 本地单测入口（聚合各测试套件，不依赖设备）
import { linkParserTest } from './LinkParser.test';
import { magnetParserTest } from './MagnetParser.test';
import { hlsParserTest } from './HlsParser.test';
import { ed2kParserTest } from './Ed2kParser.test';
import { ed2kFrameTest } from './Ed2kFrame.test';
import { formatUtilTest } from './FormatUtil.test';

export default function testsuite(testList: string[]): void {
  linkParserTest();
  magnetParserTest();
  hlsParserTest();
  ed2kParserTest();
  ed2kFrameTest();
  formatUtilTest();
}