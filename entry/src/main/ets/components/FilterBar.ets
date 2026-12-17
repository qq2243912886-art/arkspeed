// ArkSpeed 组件 - 状态筛选栏（设计文档 §8.2，FR-0310）
// 单选 Chips：全部 / 下载中 / 已完成 / 失败 / 暂停；仅改显示不改数据
import { TaskStatus } from '../model/TaskEnums';

export type FilterValue = TaskStatus | 'all';

@Component
export struct FilterBar {
  @State current: FilterValue = 'all';
  onFilterChange: (v: FilterValue) => void = (v: FilterValue) => {};

  private chips: FilterValue[] = ['all', TaskStatus.RUNNING, TaskStatus.COMPLETED,
    TaskStatus.FAILED, TaskStatus.PAUSED];

  private label(v: FilterValue): string {
    switch (v) {
      case 'all': return '全部';
      case TaskStatus.RUNNING: return '下载中';
      case TaskStatus.COMPLETED: return '已完成';
      case TaskStatus.FAILED: return '失败';
      case TaskStatus.PAUSED: return '已暂停';
      default: return '';
    }
  }

  build() {
    Row({ space: 8 }) {
      ForEach(this.chips, (v: FilterValue) => {
        Text(this.label(v))
          .fontSize(13)
          .fontColor(this.current === v ? '#0A0E14' : '#E6EAF2')
          .backgroundColor(this.current === v ? '#0D9FFB' : '#1C2536')
          .padding({ left: 12, right: 12, top: 5, bottom: 5 })
          .borderRadius(16)
          .onClick(() => {
            this.current = v;
            this.onFilterChange(v);
          })
      }, (v: FilterValue) => `${v}`)
    }
    .width('100%')
    .padding({ top: 4, bottom: 8 })
  }
}