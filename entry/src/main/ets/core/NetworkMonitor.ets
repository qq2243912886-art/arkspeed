// ArkSpeed 核心 - 网络监测（设计文档 §6.5，FR-0312）
// 网络不可用 → running 任务转 failed(netFail)；恢复 → netFail 任务批量回置 pending
import { connection } from '@kit.NetworkKit';
import { EventBus, TaskEvent, TaskEventPayload } from './EventBus';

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
    this.netConnection.on(connection.NetEventType.CONNECTION_LOST, () => {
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
    this.netConnection.on(connection.NetEventType.CONNECTION_AVAILABLE, () => {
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
    this.netConnection.register();
  }

  private emitNetEvent(payload: TaskEventPayload): void {
    // 经全局总线广播（AppContext 装配后 bus 可用）
    if (AppContextRef.bus !== null) {
      AppContextRef.bus.emit(TaskEvent.NETWORK_CHANGED, payload);
    }
  }

  stop(): void {
    if (this.netConnection !== null) {
      this.netConnection.unregister();
      this.netConnection = null;
    }
  }
}

// 循环依赖规避：全局引用由 AppContext 注入
import { AppContextRef } from './AppContextRef';