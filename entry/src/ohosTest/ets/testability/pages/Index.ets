// 测试宿主页面（空页，测试由 AbilityDelegator 驱动）
@Entry
@Component
struct TestIndex {
  build() {
    Column() {
      Text('ArkSpeed 设备测试宿主')
        .fontSize(16)
        .fontColor('#333333')
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
  }
}