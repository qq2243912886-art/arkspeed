// ArkSpeed 核心 - 后台长时任务管理（设计文档 §6.6，NFR-11）
// 申请时机：应用退至后台且存在 running 任务；失败 → 全部 running 任务 pause
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';

export class BackgroundKeeper {
  private acquired: boolean = false;

  // 申请 DATA_TRANSFER 长时任务
  async acquire(): Promise<boolean> {
    if (this.acquired) {
      return true;
    }
    try {
      const mode = backgroundTaskManager.BackgroundMode.DATA_TRANSFER;
      const request = backgroundTaskManager.ContinuousTaskRequest.createFromBuilder(mode);
      await backgroundTaskManager.startContinuousTask(request);
      this.acquired = true;
      return true;
    } catch (e) {
      console.warn(`[BackgroundKeeper] acquire failed: ${JSON.stringify(e)}`);
      this.acquired = false;
      return false;
    }
  }

  release(): void {
    if (!this.acquired) {
      return;
    }
    try {
      backgroundTaskManager.stopContinuousTask();
    } catch (e) {
      console.warn(`[BackgroundKeeper] release failed: ${JSON.stringify(e)}`);
    }
    this.acquired = false;
  }

  isAcquired(): boolean {
    return this.acquired;
  }
}