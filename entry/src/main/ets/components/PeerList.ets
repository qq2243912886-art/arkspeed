// ArkSpeed 组件 - BT peer 列表（设计文档 §8.4，FR-0403）
// peer 总数 / IP:端口 / 状态 / 速度 / 对端进度 / 种子标记
import { PeerInfo } from '../model/PeerInfo';
import { PeerState } from '../model/TaskEnums';
import { FormatUtil } from '../core/FormatUtil';

@Component
export struct PeerList {
  peers: PeerInfo[] = [];

  private stateText(p: PeerInfo): string {
    switch (p.state) {
      case PeerState.CONNECTING: return '连接中';
      case PeerState.HANDSHAKING: return '握手中';
      case PeerState.CHOKED: return '被阻塞';
      case PeerState.UNCHOKED: return '已解除';
      case PeerState.DOWNLOADING: return '传输中';
      case PeerState.UPLOADING: return '上传中';
      case PeerState.CLOSED: return '已断开';
      case PeerState.BAD: return '异常';
      default: return '';
    }
  }

  private stateColor(p: PeerInfo): string {
    switch (p.state) {
      case PeerState.DOWNLOADING: return '#37C978';
      case PeerState.UNCHOKED: return '#0D9FFB';
      case PeerState.BAD: return '#E5484D';
      default: return '#8A94A6';
    }
  }

  private activeCount(): number {
    return this.peers.filter((p: PeerInfo): boolean => p.state === PeerState.DOWNLOADING ||
      p.state === PeerState.UNCHOKED).length;
  }

  build() {
    Column() {
      Row() {
        Text(`peer 总数：${this.peers.length}`)
          .fontSize(13)
          .fontColor('#E6EAF2')
        Blank()
        Text(`活跃：${this.activeCount()}`)
          .fontSize(13)
          .fontColor('#0D9FFB')
      }
      .width('100%')

      List() {
        ForEach(this.peers, (p: PeerInfo) => {
          ListItem() {
            Row() {
              Column() {
                Text(`${p.ip}:${p.port}`)
                  .fontSize(12)
                  .fontColor('#B8C0D0')
                if (p.peerId.length > 0) {
                  Text(p.peerId)
                    .fontSize(10)
                    .fontColor('#5A6478')
                    .margin({ top: 2 })
                }
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)

              if (p.isSeeder) {
                Text('种子')
                  .fontSize(10)
                  .fontColor('#37C978')
                  .border({ width: 1, color: '#37C978', radius: 4 })
                  .padding({ left: 4, right: 4, top: 1, bottom: 1 })
                  .margin({ right: 6 })
              }
              Text(`进度 ${p.peerProgress}%`)
                .fontSize(11)
                .fontColor('#8A94A6')
                .margin({ right: 6 })
              Text(`${FormatUtil.formatSpeed(p.downloadSpeed)}`)
                .fontSize(11)
                .fontColor('#0D9FFB')
                .margin({ right: 6 })
              Text(this.stateText(p))
                .fontSize(11)
                .fontColor(this.stateColor(p))
            }
            .width('100%')
            .padding({ top: 5, bottom: 5 })
          }
        }, (p: PeerInfo) => `${p.ip}:${p.port}_${p.state}_${p.peerProgress}`)
      }
      .width('100%')
      .height(200)
      .scrollBar(BarState.Auto)
      .backgroundColor('#0D1219')
      .borderRadius(8)
      .padding(8)
      .margin({ top: 6 })
    }
    .width('100%')
  }
}
