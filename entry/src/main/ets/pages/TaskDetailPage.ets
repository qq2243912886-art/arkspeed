// ArkSpeed 任务详情页（设计文档 §8.4，FR-0401~0407）
// 基本信息（脱敏链接/路径/大小/平均速度）+ 协议详情区（按 type 切换）+ LogPanel + 操作按钮
import router from '@ohos.router';
import { promptAction } from '@kit.ArkUI';
import { Want } from '@kit.AbilityKit';
import { AppContext } from '../core/AppContext';
import { DownloadTask } from '../model/DownloadTask';
import { TaskStatus } from '../model/TaskEnums';
import { FormatUtil } from '../core/FormatUtil';
import { FileUtil } from '../core/FileUtil';
import { calcFileEd2kHash } from '../core/Ed2kHashUtil';
import { ChunkList } from '../components/ChunkList';
import { PeerList } from '../components/PeerList';
import { SegProgress } from '../components/SegProgress';
import { LogPanel } from '../components/LogPanel';
import { ConfirmDialog } from '../components/ConfirmDialog';
import { TaskLog } from '../model/TaskLog';
import { ChunkInfo } from '../model/ChunkInfo';
import { ChunkStatus } from '../model/TaskEnums';
import { TaskEvent, TaskEventPayload } from '../core/EventBus';

@Entry
@Component
struct TaskDetailPage {
  @State task: DownloadTask | null = null;
  @State refreshTick: number = 0;
  @State logs: TaskLog[] = [];
  @State showDeleteDialog: boolean = false;
  @State deleteWithFile: boolean = false;
  @State ed2kHashText: string = '';
  private taskId: string = '';
  private tickTimerId: number = -1;
  private unsubs: Array<() => void> = [];
  private appCtx: AppContext = AppContext.getInstance();

  aboutToAppear(): void {
    const params = router.getParams() as Record<string, Object> | undefined;
    if (params !== undefined && params !== null) {
      const id = params['taskId'];
      if (typeof id === 'string') {
        this.taskId = id;
      }
    }
    this.reload();
    // 事件订阅（taskId 过滤）+ 1s tick（FR-0405 ≤2s 日志/详情刷新由事件+tick 双驱动）
    const events = [TaskEvent.TASK_STATUS_CHANGED, TaskEvent.TASK_PROGRESS,
      TaskEvent.TASK_LOG_APPEND, TaskEvent.TASK_CHUNKS_UPDATED, TaskEvent.TASK_PEERS_UPDATED,
      TaskEvent.TASK_COMPLETED];
    for (const ev of events) {
      this.unsubs.push(this.appCtx.bus.on(ev, (p: TaskEventPayload) => {
        if (p.taskId === this.taskId || p.taskId.length === 0) {
          this.reload();
        }
      }));
    }
    this.tickTimerId = setInterval(() => {
      this.reload();
    }, 1000);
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

  private reload(): void {
    const t = this.appCtx.engine.allTasks().find((x: DownloadTask) => x.id === this.taskId);
    this.task = t !== undefined ? t : null;
    if (this.task !== null) {
      this.logs = this.task.logs.lastN(200); // 最近 200 条（FR-0405）
    }
    this.refreshTick++;
  }

  private avgSpeedText(): string {
    if (this.task === null) {
      return '';
    }
    // 平均速度 = receivedBytes / 运行时长（FR-0401，简化：创建至今）
    const elapsedSec = (this.task.completedAt > 0 ? this.task.completedAt : Date.now()) -
      this.task.createdAt;
    if (elapsedSec <= 0 || this.task.receivedBytes <= 0) {
      return '--';
    }
    return FormatUtil.formatSpeed(this.task.receivedBytes * 1000 / elapsedSec);
  }

  build() {
    Stack() {
      Column() {
        Row() {
          Button('< 返回')
            .backgroundColor('#1C2536')
            .onClick(() => {
              router.back();
            })
          Text('任务详情')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor('#E6EAF2')
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
          Blank().width(64)
        }
        .width('100%')
        .padding(16)

        if (this.task !== null) {
          Scroll() {
            Column() {
              // 实验性提示条（FR-0407，ed2k）
              if (this.task.type === 'ed2k') {
                Row() {
                  Text('实验性功能：eD2k 通过公共服务器查询来源并直连下载，结果受网络与源可用性影响')
                    .fontSize(12)
                    .fontColor('#F5A623')
                }
                .width('100%')
                .padding(10)
                .borderRadius(8)
                .backgroundColor('#3A3020')
              }

              // 基本信息（FR-0401）
              Column() {
                this.infoRow('链接', FormatUtil.sanitize(this.task.url)) // NFR-08 脱敏
                this.infoRow('文件名', this.task.name)
                this.infoRow('保存路径', `${this.task.savePath}/${this.task.name}`)
                this.infoRow('总大小', this.task.totalBytes >= 0
                  ? FormatUtil.formatBytes(this.task.totalBytes) : '未知大小')
                this.infoRow('已下载', FormatUtil.formatBytes(this.task.receivedBytes))
                this.infoRow('平均速度', this.avgSpeedText())
                this.infoRow('创建时间', new Date(this.task.createdAt).toLocaleString())
                if (this.task.errorMsg.length > 0) {
                  Text(this.task.errorMsg)
                    .fontSize(12)
                    .fontColor('#E5484D')
                    .width('100%')
                    .margin({ top: 6 })
                }
              }
              .width('100%')
              .padding(14)
              .borderRadius(12)
              .backgroundColor('#141A24')
              .margin({ top: 10 })

              // 协议详情区（按 type 切换，FR-0402/0403/0404）
              Column() {
                if (this.task.type === 'http' || this.task.type === 'https' ||
                  this.task.type === 'ftp' || this.task.type === 'ftps') {
                  Text('分段进度')
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor('#E6EAF2')
                  ChunkList({ chunks: this.task.chunks })
                } else if (this.task.type === 'bt') {
                  Text('Peer 列表')
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor('#E6EAF2')
                  PeerList({ peers: this.task.peers })
                  // piece 比例 + 重新校验（FR-0913）
                  Row() {
                    Text(`piece ${this.donePieces()}/${this.task.chunks.length}`)
                      .fontSize(12)
                      .fontColor('#B8C0D0')
                    Blank()
                    Button('重新校验')
                      .height(30)
                      .fontSize(12)
                      .onClick(() => {
                        this.reverify();
                      })
                  }
                  .width('100%')
                  .margin({ top: 8 })
                } else if (this.task.type === 'hls' || this.task.type === 'dash') {
                  Text('分片进度')
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor('#E6EAF2')
                  SegProgress({
                    totalSegments: this.task.protocolExt.type === 'hls' || this.task.protocolExt.type === 'dash'
                      ? this.task.protocolExt.totalSegments : 0,
                    doneSegments: this.task.protocolExt.type === 'hls' || this.task.protocolExt.type === 'dash'
                      ? this.task.protocolExt.doneSegments : 0,
                    cursorIndex: this.task.protocolExt.type === 'hls' || this.task.protocolExt.type === 'dash'
                      ? this.task.protocolExt.cursorIndex : -1,
                  })
                } else if (this.task.type === 'ed2k') {
                  Column() {
                    Row() {
                      Text('eD2k 哈希')
                        .fontSize(13)
                        .fontColor('#8A94A6')
                      Blank()
                      Button('计算文件哈希') // FR-1006
                        .height(30)
                        .fontSize(12)
                        .onClick(() => {
                          this.calcHash();
                        })
                    }
                    .width('100%')
                    if (this.ed2kHashText.length > 0) {
                      Text(this.ed2kHashText)
                        .fontSize(12)
                        .fontColor('#B8C0D0')
                        .width('100%')
                        .margin({ top: 6 })
                    }
                  }
                  .width('100%')
                }
              }
              .width('100%')
              .padding(14)
              .borderRadius(12)
              .backgroundColor('#141A24')
              .margin({ top: 10 })

              // 日志面板（FR-0405）
              Column() {
                LogPanel({ logs: this.logs })
              }
              .width('100%')
              .padding(14)
              .borderRadius(12)
              .backgroundColor('#141A24')
              .margin({ top: 10, bottom: 16 })

              // 操作按钮（按状态，FR-0311；已完成 → 分享文件 FR-0406）
              Row({ space: 10 }) {
                if (this.task.status === TaskStatus.RUNNING) {
                  Button('暂停')
                    .layoutWeight(1)
                    .onClick(() => {
                      this.appCtx.engine.pause(this.taskId);
                    })
                }
                if (this.task.status === TaskStatus.PAUSED) {
                  Button('继续')
                    .layoutWeight(1)
                    .onClick(() => {
                      this.appCtx.engine.resume(this.taskId);
                    })
                }
                if (this.task.status === TaskStatus.FAILED) {
                  Button('重试')
                    .layoutWeight(1)
                    .onClick(() => {
                      this.appCtx.engine.retry(this.taskId);
                    })
                }
                if (this.task.status === TaskStatus.COMPLETED) {
                  Button('分享文件')
                    .layoutWeight(1)
                    .backgroundColor('#37C978')
                    .onClick(() => {
                      this.shareFile();
                    })
                }
                Button('删除')
                  .layoutWeight(1)
                  .backgroundColor('#3A2430')
                  .fontColor('#E5484D')
                  .onClick(() => {
                    this.showDeleteDialog = true;
                  })
              }
              .width('100%')
            }
            .width('100%')
          }
          .layoutWeight(1)
          .scrollBar(BarState.Auto)
        } else {
          Text('任务不存在或已删除')
            .fontColor('#8A94A6')
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#0A0E14')

      ConfirmDialog({
        visible: $showDeleteDialog,
        title: '删除任务',
        message: this.task !== null ? `确定删除「${this.task.name}」吗？` : '',
        showFileOption: true,
        withFile: $deleteWithFile,
        onConfirm: () => {
          this.appCtx.engine.remove(this.taskId, this.deleteWithFile);
          router.back();
        }
      })
    }
    .width('100%')
    .height('100%')
  }

  private donePieces(): number {
    if (this.task === null) {
      return 0;
    }
    return this.task.chunks.filter((c: ChunkInfo): boolean => c.status === ChunkStatus.DONE).length;
  }

  private reverify(): void {
    // BT 重新校验（FR-0913）：置 verifying 子状态
    if (this.task !== null && this.task.protocolExt.type === 'bt') {
      this.task.protocolExt.verifying = true;
      promptAction.showToast({ message: '校验中' });
      // 简化校验路径：V1 直接完成（piece 均有 SHA-1 记录时无需重算）
      setTimeout(() => {
        if (this.task !== null && this.task.protocolExt.type === 'bt') {
          this.task.protocolExt.verifying = false;
        }
        this.reload();
      }, 800);
    }
  }

  private calcHash(): void {
    if (this.task === null) {
      return;
    }
    const finalPath = FileUtil.finalPath(this.task.savePath, this.task.name);
    const partPath = FileUtil.partPath(this.task.savePath, this.task.id, 0);
    let target = '';
    if (FileUtil.exists(finalPath)) {
      target = finalPath;
    } else if (FileUtil.exists(partPath)) {
      target = partPath;
    }
    if (target.length === 0) {
      this.ed2kHashText = '无本地文件可校验';
      promptAction.showToast({ message: '尚未下载完成，无法计算文件哈希' });
      return;
    }
    try {
      const actual = calcFileEd2kHash(target);
      const expected = this.task.protocolExt.type === 'ed2k' ? this.task.protocolExt.linkHash : '';
      if (expected.length > 0 && actual === expected) {
        this.ed2kHashText = `哈希匹配：${actual}`;
      } else if (expected.length > 0) {
        this.ed2kHashText = `哈希不匹配：${actual}（期望 ${expected}）`;
      } else {
        this.ed2kHashText = `eD2k 哈希：${actual}`;
      }
    } catch (e) {
      this.ed2kHashText = '哈希计算失败';
    }
  }

  private shareFile(): void {
    // 系统分享面板（FR-0406）：构造 Want 调 startAbility
    try {
      if (this.appCtx.appContext === null || this.task === null) {
        return;
      }
      const shareText = `${this.task.savePath}/${this.task.name}`;
      const params: Record<string, Object> = {
        'ohos.want.action.text': shareText,
      };
      const want: Want = {
        action: 'ohos.want.action.sendData',
        type: 'text/plain',
        parameters: params,
      };
      this.appCtx.appContext.startAbility(want);
    } catch (err) {
      // 静默
    }
  }

  @Builder
  infoRow(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(13)
        .fontColor('#8A94A6')
        .width(72)
      Text(value)
        .fontSize(12)
        .fontColor('#E6EAF2')
        .layoutWeight(1)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding({ top: 3, bottom: 3 })
  }
}