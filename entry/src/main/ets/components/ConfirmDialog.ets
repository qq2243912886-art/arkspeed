// ArkSpeed 组件 - 通用二次确认对话框（设计文档 §8.2，FR-0307/0308）
// 删除任务：仅删除任务 / 删除任务并删除文件
@Component
export struct ConfirmDialog {
  @Link visible: boolean;
  @Prop title: string = '';
  @Prop message: string = '';
  @Prop showFileOption: boolean = false;
  @Link withFile: boolean;
  confirmText: string = '确认';
  onConfirm: () => void = () => {};
  onCancel: () => void = () => {};

  build() {
    if (this.visible) {
      Column() {
        Column() {
          Text(this.title)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#E6EAF2')
          Text(this.message)
            .fontSize(13)
            .fontColor('#8A94A6')
            .margin({ top: 10 })

          if (this.showFileOption) {
            Row() {
              Checkbox({ name: 'with_file' })
                .select(this.withFile)
                .onChange((v: boolean) => {
                  this.withFile = v;
                })
              Text('同时删除已下载文件')
                .fontSize(13)
                .fontColor('#B8C0D0')
            }
            .width('100%')
            .margin({ top: 10 })
          }

          Row({ space: 12 }) {
            Button('取消')
              .layoutWeight(1)
              .backgroundColor('#1C2536')
              .fontColor('#E6EAF2')
              .onClick(() => {
                this.visible = false;
                this.onCancel();
              })
            Button(this.confirmText)
              .layoutWeight(1)
              .backgroundColor('#E5484D')
              .fontColor('#FFFFFF')
              .onClick(() => {
                this.visible = false;
                this.onConfirm();
              })
          }
          .margin({ top: 20 })
          .width('100%')
        }
        .width('80%')
        .padding(20)
        .borderRadius(16)
        .backgroundColor('#141A24')
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#66000000')
      .justifyContent(FlexAlign.Center)
      .position({ x: 0, y: 0 })
      .zIndex(999)
    }
  }
}