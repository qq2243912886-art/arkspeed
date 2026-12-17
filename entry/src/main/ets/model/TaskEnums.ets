// ArkSpeed 数据模型 - 枚举定义（设计文档 §4.3 / §4.4）
export enum TaskType {
  HTTP = 'http',
  HTTPS = 'https',
  FTP = 'ftp',
  FTPS = 'ftps',
  HLS = 'hls',
  DASH = 'dash',
  BT = 'bt',
  ED2K = 'ed2k',
}

export enum TaskStatus {
  PENDING = 'pending',       // 等待中：在调度队列，尚未启动
  RUNNING = 'running',       // 下载中：存在活跃连接或活跃处理
  PAUSED = 'paused',         // 暂停：用户主动暂停，进度保留
  COMPLETED = 'completed',   // 已完成
  FAILED = 'failed',         // 失败：errorMsg 标注中文原因
}

export enum ChunkKind {
  RANGE = 'range',       // HTTP 字节区间
  SEGMENT = 'segment',   // 清单分片（HLS/DASH）
  PIECE = 'piece',       // BT piece
}

export enum ChunkStatus {
  PENDING = 'pending',
  RUNNING = 'running',
  DONE = 'done',
  FAILED = 'failed',
}

export enum PeerState {
  CONNECTING = 'connecting',
  HANDSHAKING = 'handshaking',
  CHOKED = 'choked',
  UNCHOKED = 'unchoked',
  DOWNLOADING = 'downloading',
  UPLOADING = 'uploading',
  CLOSED = 'closed',
  BAD = 'bad',
}

export enum LogLevel {
  INFO = 'info',
  WARN = 'warn',
  ERROR = 'error',
}

export enum LogEvent {
  CONNECT = 'connect',
  DISCONNECT = 'disconnect',
  REDIRECT = 'redirect',
  RETRY = 'retry',
  ANNOUNCE = 'announce',
  VERIFY = 'verify',
  ERROR = 'error',
  QUIT = 'quit',
}

// 应用层错误码（设计文档 §9.1）
export enum AppErrCode {
  E_PARSE = 1001,
  E_NET = 2001,
  E_NET_UNAVAILABLE = 2002,
  E_HTTP_STATUS = 2003,
  E_REDIRECT = 2004,
  E_SSL = 2005,
  E_FILE = 3001,
  E_SIZE_CHECK = 3002,
  E_PROTO = 4001,
  E_UNSUPPORTED = 4002,
  E_TIMEOUT = 5001,
  E_CANCELLED = 5002,
  E_INTERNAL = 9001,
}