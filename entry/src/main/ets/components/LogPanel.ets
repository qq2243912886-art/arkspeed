// ArkSpeed 组件 - 运行日志面板（设计文档 §8.4，FR-0405）
// 最近 200 条展示；≤2s 节流由上层事件控制；复制全部日志
import { TaskLog } from '../model/TaskLog';
import { LogLevel } from '../model/TaskEnums';
import { FormatUtil } from '../core/FormatUtil';
import { promptAction } from '@kit.ArkUI';
import pasteboard from '@ohos.pasteboard';

@Component
export struct LogPanel {
  logs: TaskLog[] = [];

  private levelColor(level: LogLevel): string {
    switch (level) {
      case LogLevel.INFO: return '#8A94A6';
      case LogLevel.WARN: return '#F5A623';
      case LogLevel.ERROR: return '#E5484D';
      default: return '#8A94A6';
    }
  }

  private timeText(ts: number): string {
    const d = new Date(ts);
    const hh = String(d.getHours()).padStart(2, '0');
    const mm = String(d.getMinutes()).padStart(2, '0');
    const ss = String(d.getSeconds()).padStart(2, '0');
    return `${hh}:${mm}:${ss}`;
  }

  build() {
    Column() {
      Row() {
        Text('运行日志')
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor('#E6EAF2')
        Blank()
        Text('复制全部日志')
          .fontSize(12)
          .fontColor('#0D9FFB')
          .onClick(() => {
            const text = this.logs.map((l: TaskLog) => {
              return `[${this.timeText(l.timestamp)}] [${l.level}] ${l.message}`;
            }).join('\n');
            this.copyToClipboard(text);
            promptAction.showToast({ message: '日志已复制' });
          })
      }
      .width('100%')

      List() {
        ForEach(this.logs, (l: TaskLog) => {
          Row() {
            Text(this.timeText(l.timestamp))
              .fontSize(11)
              .fontColor('#5A6478')
            Text(`[${l.level}]`)
              .fontSize(11)
              .fontColor(this.levelColor(l.level))
              .margin({ left: 6 })
            Text(l.message)
              .fontSize(11)
              .fontColor('#B8C0D0')
              .layoutWeight(1)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
          .padding({ top: 3, bottom: 3 })
        }, (l: TaskLog) => `${l.timestamp}_${l.message}`)
      }
      .width('100%')
      .height(180)
      .scrollBar(BarState.Auto)
      .backgroundColor('#0D1219')
      .borderRadius(8)
      .padding(8)
      .margin({ top: 6 })
    }
    .width('100%')
  }

  private copyToClipboard(text: string): void {
    // 剪贴板写入（FR-0405 复制全部日志）
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setPasteData(data);
    } catch (e) {
      // 静默
    }
  }
}