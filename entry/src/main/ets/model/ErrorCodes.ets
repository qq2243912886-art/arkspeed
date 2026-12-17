// ArkSpeed 数据模型 - 错误码 ↔ 中文文案映射表（设计文档 §9.2）
import { AppErrCode } from './TaskEnums';

class ErrorMessages {
  private map: Map<number, string> = new Map<number, string>();

  constructor() {
    this.map.set(AppErrCode.E_PARSE, '无法识别的链接，请检查格式');
    this.map.set(AppErrCode.E_NET, '网络错误，请稍后重试');
    this.map.set(AppErrCode.E_NET_UNAVAILABLE, '网络不可用');
    this.map.set(AppErrCode.E_HTTP_STATUS, '服务器错误');
    this.map.set(AppErrCode.E_REDIRECT, '重定向次数超限');
    this.map.set(AppErrCode.E_SSL, 'HTTPS 证书校验失败');
    this.map.set(AppErrCode.E_FILE, '文件读写失败');
    this.map.set(AppErrCode.E_SIZE_CHECK, '文件大小校验失败');
    this.map.set(AppErrCode.E_PROTO, '协议错误');
    this.map.set(AppErrCode.E_UNSUPPORTED, '该内容暂不支持');
    this.map.set(AppErrCode.E_TIMEOUT, '请求超时');
    this.map.set(AppErrCode.E_CANCELLED, '已取消');
    this.map.set(AppErrCode.E_INTERNAL, '内部错误');
  }

  get(code: AppErrCode): string {
    const msg = this.map.get(code);
    return msg !== undefined ? msg : '内部错误';
  }
}

export const ERROR_MESSAGES = new ErrorMessages();