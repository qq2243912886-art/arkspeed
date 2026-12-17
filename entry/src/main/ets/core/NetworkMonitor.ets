// ArkSpeed 核心 - 网络监测（设计文档 §6.5，FR-0312）
// 网络不可用 → running 任务转 failed(netFail)；恢复 → netFail 任务批量回置 pending
// 官方 API：import { connection } from '@kit.NetworkKit'；事件名为字符串 'netAvailable'/'netLost'
import { connection } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { EventBus, TaskEvent, TaskEventPayload } from './EventBus';
import { AppContextRef } from './AppContextRef';

export class NetworkMonitor {
  private netConnection: connection.NetConnection | null = null;
  private available: boolean = true;
  private onNetFail: (() => void) | null = null;
  private onNetRestore: (() => void) | null = null;

  setCallbacks(onNetFail: () => void, onNetRestore: () => void): void {
    this.onNetFail = onNetFail;
    this.onNetRestore = onNetRestore;
  }

  isAvailable(): boolean {
    return this.available;
  }

  start(): void {
    this.netConnection = connection.createNetConnection();
    this.netConnection.on('netLost', (netHandle: connection.NetHandle) => {
      const wasAvailable = this.available;
      this.available = false;
      if (wasAvailable) {
        console.info('[NetworkMonitor] network lost');
        const payload: TaskEventPayload = { taskId: '', detail: 'lost' };
        this.emitNetEvent(payload);
        if (this.onNetFail !== null) {
          this.onNetFail();
        }
      }
    });
    this.netConnection.on('netAvailable', (netHandle: connection.NetHandle) => {
      const wasUnavailable = !this.available;
      this.available = true;
      if (wasUnavailable) {
        console.info('[NetworkMonitor] network restored');
        const payload: TaskEventPayload = { taskId: '', detail: 'restored' };
        this.emitNetEvent(payload);
        if (this.onNetRestore !== null) {
          this.onNetRestore();
        }
      }
    });
    // register 需在 on 之后调用（官方文档顺序）
    this.netConnection.register((error: BusinessError) => {
      if (error) {
        console.error(`[NetworkMonitor] register failed: ${error.code} ${error.message}`);
      }
    });
  }

  private emitNetEvent(payload: TaskEventPayload): void {
    // 经全局总线广播（AppContext 装配后 bus 可用）
    if (AppContextRef.bus !== null) {
      AppContextRef.bus.emit(TaskEvent.NETWORK_CHANGED, payload);
    }
  }

  stop(): void {
    if (this.netConnection !== null) {
      this.netConnection.unregister((error: BusinessError) => {
        if (error) {
          console.error(`[NetworkMonitor] unregister failed: ${error.code} ${error.message}`);
        }
      });
      this.netConnection = null;
    }
  }
}
