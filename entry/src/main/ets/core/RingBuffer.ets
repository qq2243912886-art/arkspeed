// ArkSpeed 核心 - 泛型环形缓冲（设计文档 §9.3，TaskLog 上限 500）
// O(1) 追加、无搬移；写满后覆盖最旧条目
export class RingBuffer<T> {
  private buf: (T | undefined)[];
  private head: number = 0;   // 最旧元素下标
  private size: number = 0;
  private capacity: number;

  constructor(capacity: number) {
    this.capacity = capacity;
    this.buf = new Array<T>(capacity);
  }

  push(item: T): void {
    const tail = (this.head + this.size) % this.capacity;
    this.buf[tail] = item;
    if (this.size < this.capacity) {
      this.size++;
    } else {
      this.head = (this.head + 1) % this.capacity;
    }
  }

  // 按序读取全部有效元素（最旧在前）
  toArray(): T[] {
    const out: T[] = [];
    for (let i = 0; i < this.size; i++) {
      const item = this.buf[(this.head + i) % this.capacity];
      if (item !== undefined) {
        out.push(item);
      }
    }
    return out;
  }

  // 最近 n 条（最新在后）
  lastN(n: number): T[] {
    const all = this.toArray();
    if (all.length <= n) {
      return all;
    }
    return all.slice(all.length - n);
  }

  count(): number {
    return this.size;
  }

  clear(): void {
    this.head = 0;
    this.size = 0;
    this.buf = new Array<T>(this.capacity);
  }
}