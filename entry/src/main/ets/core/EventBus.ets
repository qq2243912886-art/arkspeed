// ArkSpeed 核心 - 类型化事件总线（设计文档 §6.4，AD-02）
// 单线程事件循环下同步回调零序列化开销；页面销毁必须 Unsubscribe（NFR-09）
export enum TaskEvent {
  TASK_CREATED = 'task_created',
  TASK_STATUS_CHANGED = 'task_status_changed',
  TASK_PROGRESS = 'task_progress',
  TASK_LOG_APPEND = 'task_log_append',
  TASK_CHUNKS_UPDATED = 'task_chunks_updated',
  TASK_PEERS_UPDATED = 'task_peers_updated',
  NETWORK_CHANGED = 'network_changed',
  SETTINGS_CHANGED = 'settings_changed',
  TASK_COMPLETED = 'task_completed',
}

export interface TaskEventPayload {
  taskId: string;
  detail?: string;
}

type Callback = (payload: TaskEventPayload) => void;
type Unsubscribe = () => void;

export class EventBus {
  private subs: Map<TaskEvent, Map<number, Callback>> = new Map();
  private nextId: number = 1;

  on(event: TaskEvent, cb: Callback): Unsubscribe {
    let m = this.subs.get(event);
    if (m === undefined) {
      m = new Map<number, Callback>();
      this.subs.set(event, m);
    }
    const id = this.nextId++;
    m.set(id, cb);
    return () => {
      const map = this.subs.get(event);
      if (map !== undefined) {
        map.delete(id);
      }
    };
  }

  emit(event: TaskEvent, payload: TaskEventPayload): void {
    const m = this.subs.get(event);
    if (m === undefined) {
      return;
    }
    // 同步派发；回调异常不阻断其它订阅者（NFR-09）
    m.forEach((cb: Callback) => {
      try {
        cb(payload);
      } catch (e) {
        console.warn(`[EventBus] callback error: ${JSON.stringify(e)}`);
      }
    });
  }
}