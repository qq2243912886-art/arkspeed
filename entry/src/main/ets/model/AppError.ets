// ArkSpeed 数据模型 - 应用错误对象（设计文档 §9.1）
import { AppErrCode } from './TaskEnums';

export class AppError extends Error {
  code: AppErrCode;
  messageZh: string;   // 用户可读中文文案
  cause: string;       // 仅入任务日志，不展示给用户

  constructor(code: AppErrCode, messageZh: string, cause: string = '') {
    super(messageZh);
    this.name = 'AppError';
    this.code = code;
    this.messageZh = messageZh;
    this.cause = cause;
  }
}