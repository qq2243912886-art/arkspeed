// ArkSpeed 组件 - 分段/分片/piece 进度列表（设计文档 §8.4，FR-0402）
// HTTP 分段：字节区间 + 百分比；无活跃连接 → 「暂无活跃连接」
// 规范：List 的直接子组件必须是 ListItem（ForEach 包在 ListItem 内）
import { ChunkInfo } from '../model/ChunkInfo';
import { ChunkStatus } from '../model/TaskEnums';
import { FormatUtil } from '../core/FormatUtil';

@Component
export struct ChunkList {
  chunks: ChunkInfo[] = [];

  private statusText(c: ChunkInfo): string {
    switch (c.status) {
      case ChunkStatus.PENDING: return '等待';
      case ChunkStatus.RUNNING: return '传输中';
      case ChunkStatus.DONE: return '完成';
      case ChunkStatus.FAILED: return '失败';
      default: return '';
    }
  }

  private statusColor(c: ChunkInfo): string {
    switch (c.status) {
      case ChunkStatus.RUNNING: return '#0D9FFB';
      case ChunkStatus.DONE: return '#37C978';
      case ChunkStatus.FAILED: return '#E5484D';
      default: return '#8A94A6';
    }
  }

  private percent(c: ChunkInfo): number {
    const total = c.endByte - c.startByte + 1;
    if (total <= 0) {
      return c.status === ChunkStatus.DONE ? 100 : 0;
    }
    return Math.min(100, Math.floor(c.downloaded * 100 / total));
  }

  private activeCount(): number {
    return this.chunks.filter((c: ChunkInfo): boolean => c.status === ChunkStatus.RUNNING).length;
  }

  build() {
    Column() {
      if (this.activeCount() === 0) {
        Text('暂无活跃连接')
          .fontSize(12)
          .fontColor('#8A94A6')
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding(10)
      }
      List() {
        ForEach(this.chunks, (c: ChunkInfo) => {
          ListItem() {
            Row() {
              Text(`#${c.index}`)
                .fontSize(12)
                .fontColor('#B8C0D0')
                .width(44)
              Column() {
                Row() {
                  Text(`${FormatUtil.formatBytes(c.startByte < 0 ? 0 : c.startByte)} - ${FormatUtil.formatBytes(c.endByte < 0 ? 0 : c.endByte)}`)
                    .fontSize(11)
                    .fontColor('#8A94A6')
                    .layoutWeight(1)
                  Text(`${this.percent(c)}%`)
                    .fontSize(11)
                    .fontColor('#B8C0D0')
                }
                .width('100%')
                Progress({ value: this.percent(c), total: 100, type: ProgressType.Linear })
                  .color(this.statusColor(c))
                  .width('100%')
                  .margin({ top: 3 })
              }
              .layoutWeight(1)
              .margin({ left: 6 })

              Text(this.statusText(c))
                .fontSize(11)
                .fontColor(this.statusColor(c))
                .width(44)
                .textAlign(TextAlign.End)
            }
            .width('100%')
            .padding({ top: 4, bottom: 4 })
          }
        }, (c: ChunkInfo) => `${c.index}_${c.status}_${c.downloaded}`)
      }
      .width('100%')
      .height(200)
      .scrollBar(BarState.Auto)
      .backgroundColor('#0D1219')
      .borderRadius(8)
      .padding(8)
    }
    .width('100%')
  }
}
