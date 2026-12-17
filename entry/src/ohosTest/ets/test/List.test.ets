// 设备侧测试入口（AbilityDelegator 聚合）
import { nativeBridgeSmokeTest } from './NativeBridge.test';
import { taskStoreTest } from './TaskStore.test';

export default function testsuite(abilityDelegator: Object): void {
  nativeBridgeSmokeTest();
  taskStoreTest();
}