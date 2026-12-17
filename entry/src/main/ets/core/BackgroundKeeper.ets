// ArkSpeed 核心 - 后台长时任务管理（设计文档 §6.6，NFR-11）
// 官方 API（@ohos.resourceschedule.backgroundtaskmanager）：
// startBackgroundRunning(context, bgMode[], wantAgent) / stopBackgroundRunning(context)
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { wantAgent, WantAgent } from '@kit.AbilityKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

export class BackgroundKeeper {
  private acquired: boolean = false;
  private context: common.Context | null = null;

  // 申请 DATA_TRANSFER 长时任务（context 由 EntryAbility 注入）
  async acquire(context: common.Context): Promise<boolean> {
    if (this.acquired) {
      return true;
    }
    this.context = context;
    try {
      const wantAgentInfo: wantAgent.WantAgentInfo = {
        wants: [
          {
            bundleName: 'com.arkspeed.downloader',
            abilityName: 'EntryAbility',
          },
        ],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      };
      const wantAgentObj: WantAgent = await wantAgent.getWantAgent(wantAgentInfo);
      const modes: string[] = ['dataTransfer']; // DATA_TRANSFER 配置项
      await backgroundTaskManager.startBackgroundRunning(context, modes, wantAgentObj);
      this.acquired = true;
      return true;
    } catch (err) {
      const be = err as BusinessError;
      console.warn(`[BackgroundKeeper] acquire failed: ${be.code} ${be.message}`);
      this.acquired = false;
      return false;
    }
  }

  release(): void {
    if (!this.acquired || this.context === null) {
      return;
    }
    try {
      backgroundTaskManager.stopBackgroundRunning(this.context);
    } catch (err) {
      const be = err as BusinessError;
      console.warn(`[BackgroundKeeper] release failed: ${be.code} ${be.message}`);
    }
    this.acquired = false;
  }

  isAcquired(): boolean {
    return this.acquired;
  }
}
