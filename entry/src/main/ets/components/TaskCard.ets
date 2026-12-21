// ArkSpeed 组件 - 任务卡片（设计文档 §8.2，FR-0301/0311）
// 状态徽章 + 进度条 + 速度/剩余时间 + 状态对应操作按钮（仅显示合法操作）
import { DownloadTask } from '../model/DownloadTask';
import { TaskStatus, TaskType } from '../model/TaskEnums';
import { FormatUtil } from '../core/FormatUtil';


@Component
export struct TaskCard {
  task: DownloadTask = new DownloadTask('', '', TaskType.HTTP, '', '');
  onSelect: (taskId: string) => void = (t: string) => {};
  onPause: (taskId: string) => void = (t: string) => {};
  onResume: (taskId: string) => void = (t: string) => {};
  onRetry: (taskId: string) => void = (t: string) => {};
  onDelete: (taskId: string) => void = (t: string) => {};

  private statusLabel(): string {
    if (this.task.status === TaskStatus.RUNNING && this.isVerifying()) {
      return '校验中';
    }
    switch (this.task.status) {
      case TaskStatus.PENDING: return '等待中';
      case TaskStatus.RUNNING: return '下载中';
      case TaskStatus.PAUSED: return '已暂停';
      case TaskStatus.COMPLETED: return '已完成';
      case TaskStatus.FAILED: return '失败';
      default: return '';
    }
  }

  private isVerifying(): boolean {
    return this.task.protocolExt.type === 'bt' && this.task.protocolExt.verifying === true;
  }

  private typeBadge(): string {
    switch (this.task.type) {
      case TaskType.HTTP:
      case TaskType.HTTPS: return 'HTTP';
      case TaskType.FTP: return 'FTP';
      case TaskType.FTPS: return 'FTPS';
      case TaskType.HLS: return 'HLS';
      case TaskType.DASH: return 'DASH';
      case TaskType.BT: return 'BT';
      case TaskType.ED2K: return 'eD2K';
      default: return '';
    }
  }

  private statusColor(): string {
    if (this.task.status === TaskStatus.RUNNING && this.isVerifying()) {
      return '#F5A623';
    }
    switch (this.task.status) {
      case TaskStatus.PENDING: return '#8A94A6';
      case TaskStatus.RUNNING: return '#0D9FFB';
      case TaskStatus.PAUSED: return '#F5A623';
      case TaskStatus.COMPLETED: return '#37C978';
      case TaskStatus.FAILED: return '#E5484D';
      default: return '#8A94A6';
    }
  }

  private remainText(): string {
    if (this.task.status !== TaskStatus.RUNNING || this.task.totalBytes < 0 || this.task.speedBps <= 0) {
      return '';
    }
    const sec = FormatUtil.remainSeconds(this.task.receivedBytes, this.task.totalBytes, this.task.speedBps);
    const t = FormatUtil.formatRemain(sec);
    return `剩余 ${t}`;
  }

  build() {
    Column() {
      Row() {
        // 类型徽章
        Text(this.typeBadge())
          .fontSize(10)
          .fontColor('#E6EAF2')
          .backgroundColor(this.task.type === TaskType.ED2K ? '#F5A623' : '#26334D')
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(4)
        if (this.task.type === TaskType.ED2K) {
          Text('实验性')
            .fontSize(10)
            .fontColor('#F5A623')
            .border({ width: 1, color: '#F5A623', radius: 4 })
            .padding({ left: 4, right: 4, top: 1, bottom: 1 })
            .margin({ left: 4 })
        }
        Text(this.task.name)
          .fontSize(16)
          .fontColor('#E6EAF2')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: 8 })
        // 状态徽章（FR-0302）
        Text(this.statusLabel())
          .fontSize(12)
          .fontColor(this.statusColor())
      }
      .width('100%')

      // 进度条 + 已下载/总大小
      if (this.task.totalBytes >= 0) {
        Progress({ value: Math.max(0, this.task.progress), total: 100, type: ProgressType.Linear })
          .color(this.statusColor())
          .width('100%')
          .margin({ top: 8 })
      } else {
        LoadingProgress()
          .width(18)
          .height(18)
          .color('#0D9FFB')
          .margin({ top: 8 })
          .visibility(this.task.status === TaskStatus.RUNNING ? Visibility.Visible : Visibility.None)
      }

      Row() {
        Text(this.task.totalBytes >= 0
          ? `${FormatUtil.formatBytes(this.task.receivedBytes)} / ${FormatUtil.formatBytes(this.task.totalBytes)}`
          : `${FormatUtil.formatBytes(this.task.receivedBytes)}（未知大小）`)
          .fontSize(12)
          .fontColor('#8A94A6')
        Blank()
        if (this.task.status === TaskStatus.RUNNING) {
          Text(`${FormatUtil.formatSpeed(this.task.speedBps)}`)
            .fontSize(12)
            .fontColor('#0D9FFB')
            .margin({ right: 8 })
          Text(this.remainText())
            .fontSize(12)
            .fontColor('#8A94A6')
        }
        if (this.task.status === TaskStatus.FAILED && this.task.errorMsg.length > 0) {
          Text(this.task.errorMsg)
            .fontSize(12)
            .fontColor('#E5484D')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%')
      .margin({ top: 6 })

      // 操作按钮组（FR-0311 状态映射，仅显示合法操作）
      Row() {
        Blank()
        if (this.task.status === TaskStatus.RUNNING) {
          Button('暂停')
            .onClick(() => {
              this.onPause(this.task.id);
            })
        }
        if (this.task.status === TaskStatus.PAUSED) {
          Button('继续')
            .onClick(() => {
              this.onResume(this.task.id);
            })
        }
        if (this.task.status === TaskStatus.FAILED) {
          Button('重试')
            .onClick(() => {
              this.onRetry(this.task.id);
            })
        }
        Button('删除')
          .backgroundColor('#3A2430')
          .fontColor('#E5484D')
          .onClick(() => {
            this.onDelete(this.task.id);
          })
      }
      .width('100%')
      .margin({ top: 8 })
    }
    .width('100%')
    .padding(12)
    .borderRadius(12)
    .backgroundColor('#141A24')
    .onClick(() => {
      this.onSelect(this.task.id);
    })
  }
}