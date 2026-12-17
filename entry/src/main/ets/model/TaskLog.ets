// ArkSpeed 数据模型 - 任务日志对象（设计文档 §4.4.3，FR-0405）
import { LogEvent, LogLevel } from './TaskEnums';

export class TaskLog {
  timestamp: number;   // 毫秒时间戳
  level: LogLevel;
  event: LogEvent;
  message: string;     // 已脱敏文本（FormatUtil.sanitize 处理后）

  constructor(level: LogLevel, event: LogEvent, message: string) {
    this.timestamp = Date.now();
    this.level = level;
    this.event = event;
    this.message = message;
  }
}