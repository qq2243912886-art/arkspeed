// ArkSpeed 核心 - 设置读写与校验（设计文档 §8.5 / §7.1，FR-1201~1206）
// OP-01 裁定：每任务并发连接数出厂默认 4（常量集中一处可改）
import { preferences } from '@ohos.data.preferences';
import { context } from '@kit.AbilityKit';
import { TaskEvent, EventBus } from './EventBus';

export interface SpeedSettings {
  perTaskConcurrency: number;   // 1–16，默认 4
  maxConcurrentTasks: number;   // 1–10，默认 3
  defaultSavePath: string;      // 空串 = 沙箱 Download
  speedLimitKb: number;         // 0 = 不限速（UI 留桩，暂未生效）
}

const SETTINGS_KEY = 'settings';
const STORE_NAME = 'arkspeed_store';

export class SettingsStore {
  static readonly DEFAULT_PER_TASK_CONCURRENCY = 4;
  static readonly DEFAULT_MAX_CONCURRENT_TASKS = 3;

  private prefs: preferences.Preferences | null = null;
  private settings: SpeedSettings = {
    perTaskConcurrency: SettingsStore.DEFAULT_PER_TASK_CONCURRENCY,
    maxConcurrentTasks: SettingsStore.DEFAULT_MAX_CONCURRENT_TASKS,
    defaultSavePath: '',
    speedLimitKb: 0,
  };

  async init(appContext: context.Context): Promise<void> {
    this.prefs = await preferences.getPreferences(appContext, STORE_NAME);
    const raw = await this.prefs.get(SETTINGS_KEY, '');
    if (typeof raw === 'string' && raw.length > 0) {
      try {
        const parsed = JSON.parse(raw) as SpeedSettings;
        if (parsed !== null && parsed !== undefined) {
          this.settings = parsed;
        }
      } catch (e) {
        // 损坏设置回默认
      }
    }
    // 越界值修正
    this.settings.perTaskConcurrency = this.clamp(this.settings.perTaskConcurrency, 1, 16,
      SettingsStore.DEFAULT_PER_TASK_CONCURRENCY);
    this.settings.maxConcurrentTasks = this.clamp(this.settings.maxConcurrentTasks, 1, 10,
      SettingsStore.DEFAULT_MAX_CONCURRENT_TASKS);
  }

  get(): SpeedSettings {
    return this.settings;
  }

  // 修改并即时落盘（FR-1206）；越界返回 false 不保存（FR-1202/1203）
  async update(next: SpeedSettings): Promise<boolean> {
    if (next.perTaskConcurrency < 1 || next.perTaskConcurrency > 16) {
      return false;
    }
    if (next.maxConcurrentTasks < 1 || next.maxConcurrentTasks > 10) {
      return false;
    }
    if (next.speedLimitKb < 0) {
      return false;
    }
    this.settings = next;
    await this.flush();
    return true;
  }

  async flush(): Promise<void> {
    if (this.prefs !== null) {
      await this.prefs.put(SETTINGS_KEY, JSON.stringify(this.settings));
      await this.prefs.flush();
    }
  }

  private clamp(v: number, min: number, max: number, dft: number): number {
    if (isNaN(v) || v < min || v > max) {
      return dft;
    }
    return v;
  }
}