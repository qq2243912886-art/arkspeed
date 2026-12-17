// TaskStore 持久化/恢复设备侧测试（设计文档 §10.4，FR-110x）
import { describe, it, expect } from '@ohos/hypium';
import { RingBuffer } from '../../../main/ets/core/RingBuffer';

export default function taskStoreTest(): void {
  describe('taskStoreTest', () => {
    // RingBuffer 行为（TaskLog 缓冲基础，§9.3）
    it('FR-0405_ringbuffer_500', 0, () => {
      const rb = new RingBuffer<number>(500);
      for (let i = 0; i < 600; i++) {
        rb.push(i);
      }
      expect(rb.count()).assertEqual(500);
      const all = rb.toArray();
      expect(all[0]).assertEqual(100); // 最旧被覆盖
      expect(all[499]).assertEqual(599);
    });
    // lastN 语义
    it('FR-0405_ringbuffer_lastN', 0, () => {
      const rb = new RingBuffer<string>(10);
      for (let i = 0; i < 8; i++) {
        rb.push(`item${i}`);
      }
      const last3 = rb.lastN(3);
      expect(last3.length).assertEqual(3);
      expect(last3[2]).assertEqual('item7');
    });
    // clear 语义
    it('FR-0405_ringbuffer_clear', 0, () => {
      const rb = new RingBuffer<number>(5);
      rb.push(1);
      rb.clear();
      expect(rb.count()).assertEqual(0);
    });
  });
}