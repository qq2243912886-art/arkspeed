// ArkSpeed 核心 - 全局单例容器（设计文档 §2.1 core/AppContext.ets）
// 装配 engine/store/settings/monitor/keeper 与生命周期
import { context } from '@kit.AbilityKit';
import { EventBus } from './EventBus';
import { TaskEngine } from './TaskEngine';
import { TaskStore } from './TaskStore';
import { SettingsStore } from './SettingsStore';
import { NetworkMonitor } from './NetworkMonitor';
import { BackgroundKeeper } from './BackgroundKeeper';
import { AppContextRef } from './AppContextRef';
import { DownloadTask } from '../model/DownloadTask';

export class AppContext {
  private static instance: AppContext | null = null;

  // 分享接收暂存（EntryAbility.onCreate → Index 路由 NewTaskPage，FR-0209）
  static pendingSharedUrl: string = '';

  bus: EventBus = new EventBus();
  engine: TaskEngine = new TaskEngine();
  store: TaskStore = new TaskStore();
  settings: SettingsStore = new SettingsStore();
  monitor: NetworkMonitor = new NetworkMonitor();
  keeper: BackgroundKeeper = new BackgroundKeeper();
  appContext: context.Context | null = null;
  restored: boolean = false;

  static getInstance(): AppContext {
    if (AppContext.instance === null) {
      AppContext.instance = new AppContext();
    }
    return AppContext.instance;
  }

  // EntryAbility.onCreate 调用：初始化持久层 → 恢复任务 → 绑定引擎 → 启动监测/定时器
  async initialize(appContext: context.Context): Promise<void> {
    if (this.restored) {
      return;
    }
    this.appContext = appContext;
    AppContextRef.bus = this.bus;

    await this.settings.init(appContext);
    await this.store.init(appContext);

    // 网络监测回调（§6.5）
    this.monitor.setCallbacks(() => {
      this.engine.markAllNetFail();
    }, () => {
      this.engine.restoreNetFailTasks();
    });

    this.engine.bind(this.bus, this.store, this.settings);
    const tasks: DownloadTask[] = await this.store.loadAll(); // FR-1104 恢复
    this.engine.loadTasks(tasks);
    this.store.startProgressTimer((): DownloadTask[] => this.engine.allTasks());
    this.engine.startSpeedTimer();
    this.monitor.start();
    this.restored = true;
  }

  // EntryAbility.onDestroy / onBackground：强制 flush（§7.2）
  async flushOnExit(): Promise<void> {
    await this.settings.flush();
    await this.store.flushAll();
  }

  shutdown(): void {
    this.engine.stopSpeedTimer();
    this.store.stopProgressTimer();
    this.monitor.stop();
    this.keeper.release();
  }
}
