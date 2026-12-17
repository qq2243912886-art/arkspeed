// ArkSpeed 入口 Ability（设计文档 §2.1 EntryAbility）
// onCreate：AppContext 初始化 + 任务恢复（FR-1104）；分享接收转发（FR-0209）
// onBackground/onDestroy：强制 flush（§7.2 第 3 条）
import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { DownloadTask } from '../model/DownloadTask';
import { TaskStatus } from '../model/TaskEnums';
import { AppContext } from '../core/AppContext';

const DOMAIN = 0x0000;
const TAG = 'ArkSpeed';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'onCreate');
    const appCtx = AppContext.getInstance();
    // 分享接收：提取 sharedUrl（FR-0209）
    let sharedUrl = '';
    if (want !== null && want !== undefined) {
      if (typeof want.uri === 'string' && (want.uri as string).length > 0) {
        sharedUrl = want.uri as string;
      } else if (want.parameters !== undefined && want.parameters !== null) {
        const params = want.parameters as Record<string, Object>;
        const text = params['ohos.want.action.text'] ?? params['ability.picker.text'];
        if (typeof text === 'string') {
          sharedUrl = text;
        }
      }
    }
    appCtx.initialize(this.context).then(() => {
      hilog.info(DOMAIN, TAG, 'app context initialized, tasks restored');
      if (sharedUrl.length > 0) {
        // 延迟到首页加载后路由到新建任务页
        AppContext.pendingSharedUrl = sharedUrl;
      }
    }).catch((e: Object) => {
      hilog.error(DOMAIN, TAG, `init failed: ${JSON.stringify(e)}`);
    });
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err: BusinessError) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, 'loadContent done');
    });
  }

  onBackground(): void {
    // 后台保活申请（NFR-11）+ 强制 flush（§7.2）
    const appCtx = AppContext.getInstance();
    const hasRunning = appCtx.engine.allTasks().some((t: DownloadTask): boolean =>
      t.status === TaskStatus.RUNNING);
    if (hasRunning) {
      appCtx.keeper.acquire(this.context).then((ok: boolean) => {
        if (!ok) {
          // 申请失败 → 全部 running 任务 pause（§6.6 降级路径）
          appCtx.engine.applyConcurrencyChange();
        }
      });
    }
    appCtx.flushOnExit();
  }

  onForeground(): void {
    const appCtx = AppContext.getInstance();
    appCtx.keeper.release();
  }

  onDestroy(): void {
    const appCtx = AppContext.getInstance();
    appCtx.flushOnExit();
    appCtx.shutdown();
    hilog.info(DOMAIN, TAG, 'onDestroy');
  }
}