// ArkSpeed 组件 - 分片 x/y 进度条（设计文档 §8.4，FR-0404/0708）
// HLS/DASH 专用：总片段、完成数、当前写入游标
@Component
export struct SegProgress {
  totalSegments: number = 0;
  doneSegments: number = 0;
  cursorIndex: number = -1;

  build() {
    Column() {
      Row() {
        Text('分片进度')
          .fontSize(13)
          .fontColor('#E6EAF2')
        Blank()
        Text(`${this.doneSegments}/${this.totalSegments}`)
          .fontSize(13)
          .fontColor('#0D9FFB')
      }
      .width('100%')

      Progress({ value: this.totalSegments > 0 ? this.doneSegments : 0,
        total: this.totalSegments > 0 ? this.totalSegments : 1, type: ProgressType.Linear })
        .color('#0D9FFB')
        .width('100%')
        .margin({ top: 6 })

      Row() {
        Text(this.cursorIndex >= 0 ? `当前分片序号：${this.cursorIndex}` : '暂无活跃分片')
          .fontSize(11)
          .fontColor('#8A94A6')
      }
      .width('100%')
      .margin({ top: 4 })
    }
    .width('100%')
  }
}