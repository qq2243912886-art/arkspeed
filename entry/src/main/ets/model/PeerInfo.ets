// ArkSpeed 数据模型 - BT peer 对象（设计文档 §4.4.2，FR-0403）
import { PeerState } from './TaskEnums';

export class PeerInfo {
  ip: string;              // 点分 IPv4 或冒号分组 IPv6 文本
  port: number;
  peerId: string;          // 握手后获得，未握手为空串
  state: PeerState;
  downloadSpeed: number;   // 该 peer 实时速度（B/s）
  peerProgress: number;    // 对端拥有进度百分比 0~100（bitfield 统计）
  isSeeder: boolean;       // bitfield 全量即视为种子

  constructor(ip: string, port: number) {
    this.ip = ip;
    this.port = port;
    this.peerId = '';
    this.state = PeerState.CONNECTING;
    this.downloadSpeed = 0;
    this.peerProgress = 0;
    this.isSeeder = false;
  }
}