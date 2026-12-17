// ArkSpeed 首页 - 任务列表（设计文档 §8.2，FR-0301~0312）
// Tabs（任务/设置）+ FilterBar + TaskCard 列表 + 多选批量操作 + FAB 新建
import router from '@ohos.router';
import { promptAction } from '@kit.ArkUI';
import { AppContext } from '../core/AppContext';
import { DownloadTask } from '../model/DownloadTask';
import { TaskStatus } from '../model/TaskEnums';
import { TaskCard } from '../components/TaskCard';
import { FilterBar, FilterValue } from '../components/FilterBar';
import { ConfirmDialog } from '../components/ConfirmDialog';
import { SettingsPage } from './SettingsPage';
import { TaskEvent, TaskEventPayload } from '../core/EventBus';

@Entry
@Component
struct Index {
  @State taskList: DownloadTask[] = [];
  @State filter: FilterValue = 'all';
  @State selectMode: boolean = false;
  @State selectedIds: string[] = [];
  @State deleteTargetId: string = '';
  @State deleteTargetName: string = '';
  @State showDeleteDialog: boolean = false;
  @State deleteWithFile: boolean = false;
  private tickTimerId: number = -1;
  private unsubs: Array<() => void> = [];
  private appCtx: AppContext = AppContext.getInstance();

  aboutToAppear(): void {
    this.taskList = this.appCtx.engine.allTasks().slice();
    // 事件驱动立即刷新（NFR-06）
    const events = [TaskEvent.TASK_CREATED, TaskEvent.TASK_STATUS_CHANGED, TaskEvent.TASK_PROGRESS,
      TaskEvent.TASK_COMPLETED];
    for (const ev of events) {
      this.unsubs.push(this.appCtx.bus.on(ev, (p: TaskEventPayload) => {
        this.tick();
      }));
    }
    // 1s 周期刷新（FR-0303 速度/剩余时间）
    this.tickTimerId = setInterval(() => {
      this.tick();
    }, 1000);
    // 分享链接转发（FR-0209）
    if (AppContext.pendingSharedUrl.length > 0) {
      const url = AppContext.pendingSharedUrl;
      AppContext.pendingSharedUrl = '';
      const routeOpts: router.RouterOptions = { url: 'pages/NewTaskPage' };
      const routeParams: Record<string, Object> = { 'sharedUrl': url };
      routeOpts.params = routeParams;
      router.pushUrl(routeOpts);
    }
  }

  aboutToDisappear(): void {
    for (const u of this.unsubs) {
      u();
    }
    this.unsubs = [];
    if (this.tickTimerId >= 0) {
      clearInterval(this.tickTimerId);
      this.tickTimerId = -1;
    }
  }

  private tick(): void {
    this.taskList = this.appCtx.engine.allTasks().slice();
  }

  private filtered(): DownloadTask[] {
    if (this.filter === 'all') {
      return this.taskList;
    }
    return this.taskList.filter((t: DownloadTask) => t.status === this.filter);
  }

  private pauseTask(id: string): void {
    this.appCtx.engine.pause(id);
    this.tick(); // 乐观更新（NFR-06 200ms 反馈）
  }

  private resumeTask(id: string): void {
    this.appCtx.engine.resume(id);
    this.tick();
  }

  private retryTask(id: string): void {
    this.appCtx.engine.retry(id);
    this.tick();
  }

  private requestDelete(id: string): void {
    this.deleteTargetId = id;
    const target = this.taskList.find((t: DownloadTask) => t.id === id);
    this.deleteTargetName = target !== undefined ? target.name : '';
    this.deleteWithFile = false;
    this.showDeleteDialog = true;
  }

  private doDelete(): void {
    if (this.deleteTargetId.length > 0) {
      this.appCtx.engine.remove(this.deleteTargetId, this.deleteWithFile);
      this.deleteTargetId = '';
      this.tick();
    }
  }

  private toggleSelect(id: string): void {
    const idx = this.selectedIds.indexOf(id);
    if (idx >= 0) {
      this.selectedIds.splice(idx, 1);
    } else {
      this.selectedIds.push(id);
    }
  }

  private batchPause(): void {
    for (const id of this.selectedIds) {
      this.pauseTask(id);
    }
    this.selectedIds = [];
    this.selectMode = false;
    this.tick();
  }

  private batchResume(): void {
    for (const id of this.selectedIds) {
      this.resumeTask(id);
    }
    this.selectedIds = [];
    this.selectMode = false;
    this.tick();
  }

  private batchDelete(): void {
    const ids = this.selectedIds.slice();
    this.selectedIds = [];
    this.selectMode = false;
    const doBatch = (): void => {
      for (const id of ids) {
        this.appCtx.engine.remove(id, false);
      }
      this.tick();
    };
    const dialogButtons: Array<promptAction.Button> = [
      { text: '取消', color: '#8A94A6' },
      { text: '删除', color: '#E5484D' },
    ];
    promptAction.showDialog({
      title: '批量删除',
      message: `确定删除选中的 ${ids.length} 个任务吗？（不删除文件）`,
      buttons: dialogButtons,
    }).then((res: promptAction.ShowDialogSuccessResponse) => {
      if (res.index === 1) {
        doBatch();
      }
    }).catch(() => {
      // 忽略
    });
  }

  build() {
    Column() {
      // 顶部标题 + 新建按钮
      Row() {
        Text('ArkSpeed')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
          .fontColor('#E6EAF2')
        Blank()
        if (this.selectMode) {
          Button('全选')
            .onClick(() => {
              this.selectedIds = this.taskList.map((t: DownloadTask) => t.id);
            })
          Button('批量暂停')
            .margin({ left: 6 })
            .onClick(() => {
              this.batchPause();
            })
          Button('批量继续')
            .margin({ left: 6 })
            .onClick(() => {
              this.batchResume();
            })
          Button('批量删除')
            .backgroundColor('#3A2430')
            .fontColor('#E5484D')
            .margin({ left: 6 })
            .onClick(() => {
              this.batchDelete();
            })
          Button('取消')
            .margin({ left: 6 })
            .onClick(() => {
              this.selectMode = false;
              this.selectedIds = [];
            })
        } else {
          Button('+ 新建')
            .backgroundColor('#0D9FFB')
            .fontColor('#FFFFFF')
            .onClick(() => {
              router.pushUrl({ url: 'pages/NewTaskPage' });
            })
        }
      }
      .width('100%')
      .padding(16)

      // Tabs：任务 / 设置（FR-1201 内嵌）
      Tabs({ barPosition: BarPosition.End }) {
        TabContent() {
          Column() {
            FilterBar({
              onFilterChange: (v: FilterValue) => {
                this.filter = v;
              }
            })
            List() {
              ListItem() {
                ForEach(this.filtered(), (t: DownloadTask) => {
                  Column() {
                    Row() {
                      if (this.selectMode) {
                        Checkbox({ name: t.id })
                          .select(this.selectedIds.includes(t.id))
                          .onChange((v: boolean) => {
                            this.toggleSelect(t.id);
                          })
                          .margin({ right: 8 })
                      }
                      TaskCard({
                        task: t,
                        onSelect: (id: string) => {
                          if (this.selectMode) {
                            this.toggleSelect(id);
                          } else {
                            const detailOpts: router.RouterOptions = { url: 'pages/TaskDetailPage' };
                            const detailParams: Record<string, Object> = { 'taskId': id };
                            detailOpts.params = detailParams;
                            router.pushUrl(detailOpts);
                          }
                        },
                        onPause: (id: string) => {
                          this.pauseTask(id);
                        },
                        onResume: (id: string) => {
                          this.resumeTask(id);
                        },
                        onRetry: (id: string) => {
                          this.retryTask(id);
                        },
                        onDelete: (id: string) => {
                          this.requestDelete(id);
                        }
                      })
                    }
                    .width('100%')
                  }
                  .gesture(LongPressGesture()
                    .onAction(() => {
                      this.selectMode = true;
                      this.toggleSelect(t.id);
                    }))
                    .margin({ bottom: 10 })
                }, (t: DownloadTask) => `${t.id}_${t.status}_${t.progress}_${t.speedBps}`)
              }
            }
            .layoutWeight(1)
            .width('100%')
            .scrollBar(BarState.Auto)

            // FAB 新建任务（FR-0201）
            Button('+')
              .width(52)
              .height(52)
              .fontSize(28)
              .fontColor('#FFFFFF')
              .backgroundColor('#0D9FFB')
              .borderRadius(26)
              .position({ x: '78%', y: this.selectMode ? '82%' : '85%' })
              .shadow({ radius: 8, color: '#800D9FFB', offsetX: 0, offsetY: 2 })
              .onClick(() => {
                router.pushUrl({ url: 'pages/NewTaskPage' });
              })
          }
          .width('100%')
          .height('100%')
          .padding({ left: 16, right: 16, bottom: 10 })
        }
        .tabBar(this.tabBar('任务'))

        TabContent() {
          SettingsPage()
        }
        .tabBar(this.tabBar('设置'))
      }
      .layoutWeight(1)
      .barMode(BarMode.Fixed)

      ConfirmDialog({
        visible: $showDeleteDialog,
        title: '删除任务',
        message: `确定删除「${this.deleteTargetName}」吗？`,
        showFileOption: true,
        withFile: $deleteWithFile,
        onConfirm: () => {
          this.doDelete();
        }
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0A0E14')
  }

  @Builder
  tabBar(label: string) {
    Text(label)
      .fontSize(13)
      .fontColor('#8A94A6')
      .padding(8)
  }
}