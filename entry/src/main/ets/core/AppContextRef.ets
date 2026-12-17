// ArkSpeed 核心 - 全局引用桥（避免 NetworkMonitor ↔ AppContext 循环依赖）
import { EventBus } from './EventBus';

export class AppContextRef {
  static bus: EventBus | null = null;
}