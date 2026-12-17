// 测试宿主 Ability（AbilityDelegator 标准模板）
import { AbilityConstant, Want } from '@kit.AbilityKit';
import { UIAbility, window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import TestRunner from '../test/List.test';

const DOMAIN = 0x0000;
const TAG = 'ArkSpeedTest';

export default class TestAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'TestAbility onCreate');
    TestRunner(this.context);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('testability/pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed');
      }
    });
  }
}