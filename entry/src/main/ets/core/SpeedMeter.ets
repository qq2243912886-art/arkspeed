// ArkSpeed 核心 - 速度滑动窗口（设计文档 §6.3，NFR-10 / FR-0303）
// 每 1s 采样一次字节差值；最近 3 样本指数平滑（α=0.5）
export class SpeedMeter {
  private lastBytes: number = -1;
  private smoothBps: number = 0;
  private samples: number = 0;
  private totalActiveBytesStart: number = 0;

  sample(receivedBytes: number): void {
    if (this.lastBytes < 0) {
      this.lastBytes = receivedBytes;
      return;
    }
    const delta = receivedBytes - this.lastBytes;
    this.lastBytes = receivedBytes;
    const clamped = delta < 0 ? 0 : delta; // 状态重置场景保护
    // 指数平滑 α=0.5
    this.smoothBps = this.smoothBps * 0.5 + clamped * 0.5;
    this.samples++;
  }

  reset(receivedBytes: number): void {
    this.lastBytes = receivedBytes;
    this.smoothBps = 0;
    this.samples = 0;
  }

  currentBps(): number {
    return Math.max(0, Math.round(this.smoothBps));
  }
}