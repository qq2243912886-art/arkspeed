// ArkSpeed 设置页（设计文档 §8.5，FR-1201~1206）
// 每任务并发（1-16）/ 任务上限（1-10）/ 保存路径 / 全局限速（留桩标注）
import { AppContext } from '../core/AppContext';
import { SpeedSettings } from '../core/SettingsStore';
import { TaskEvent, TaskEventPayload } from '../core/EventBus';

@Component
export struct SettingsPage {
  @State perTaskConcurrency: number = 4;
  @State maxConcurrentTasks: number = 3;
  @State defaultSavePath: string = '';
  @State speedLimitKb: number = 0;
  @State savedHint: string = '';
  private appCtx: AppContext = AppContext.getInstance();

  aboutToAppear(): void {
    const s = this.appCtx.settings.get();
    this.perTaskConcurrency = s.perTaskConcurrency;
    this.maxConcurrentTasks = s.maxConcurrentTasks;
    this.defaultSavePath = s.defaultSavePath;
    this.speedLimitKb = s.speedLimitKb;
  }

  private async save(): Promise<void> {
    const next: SpeedSettings = {
      perTaskConcurrency: this.perTaskConcurrency,
      maxConcurrentTasks: this.maxConcurrentTasks,
      defaultSavePath: this.defaultSavePath,
      speedLimitKb: this.speedLimitKb,
    };
    const ok = await this.appCtx.settings.update(next);
    if (ok) {
      const payload: TaskEventPayload = { taskId: '' };
      this.appCtx.bus.emit(TaskEvent.SETTINGS_CHANGED, payload);
      this.appCtx.engine.applyConcurrencyChange(); // FR-1203 上限收缩
      this.savedHint = '已保存';
    } else {
      this.savedHint = '保存失败：数值超出允许范围';
    }
    setTimeout(() => {
      this.savedHint = '';
    }, 2000);
  }

  private changePerTask(delta: number): void {
    const next = this.perTaskConcurrency + delta;
    if (next < 1 || next > 16) {
      this.savedHint = '允许范围 1–16'; // FR-1202 越界提示
      setTimeout(() => {
        this.savedHint = '';
      }, 2000);
      return;
    }
    this.perTaskConcurrency = next;
    this.save();
  }

  private changeMaxTasks(delta: number): void {
    const next = this.maxConcurrentTasks + delta;
    if (next < 1 || next > 10) {
      this.savedHint = '允许范围 1–10';
      setTimeout(() => {
        this.savedHint = '';
      }, 2000);
      return;
    }
    this.maxConcurrentTasks = next;
    this.save();
  }

  build() {
    Scroll() {
      Column() {
        Text('设置')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor('#E6EAF2')
          .width('100%')
          .padding(16)

        // 每任务并发连接数（FR-1202）
        Column() {
          Row() {
            Text('每任务并发连接数')
              .fontSize(14)
              .fontColor('#E6EAF2')
              .layoutWeight(1)
            Button('-')
              .width(34)
              .height(34)
              .onClick(() => {
                this.changePerTask(-1);
              })
            Text(`${this.perTaskConcurrency}`)
              .fontSize(16)
              .fontColor('#0D9FFB')
              .width(40)
              .textAlign(TextAlign.Center)
            Button('+')
              .width(34)
              .height(34)
              .onClick(() => {
                this.changePerTask(1);
              })
          }
          .width('100%')
          Text('范围 1–16；运行中任务在下次暂停-继续后应用新值')
            .fontSize(11)
            .fontColor('#5A6478')
            .width('100%')
            .margin({ top: 4 })
        }
        .width('100%')
        .padding(14)
        .borderRadius(12)
        .backgroundColor('#141A24')

        // 同时进行任务数上限（FR-1201/1203）
        Column() {
          Row() {
            Text('同时进行任务数上限')
              .fontSize(14)
              .fontColor('#E6EAF2')
              .layoutWeight(1)
            Button('-')
              .width(34)
              .height(34)
              .onClick(() => {
                this.changeMaxTasks(-1);
              })
            Text(`${this.maxConcurrentTasks}`)
              .fontSize(16)
              .fontColor('#0D9FFB')
              .width(40)
              .textAlign(TextAlign.Center)
            Button('+')
              .width(34)
              .height(34)
              .onClick(() => {
                this.changeMaxTasks(1);
              })
          }
          .width('100%')
          Text('范围 1–10；调小后立即收缩运行中任务（按创建时间保留最早的 N 个）')
            .fontSize(11)
            .fontColor('#5A6478')
            .width('100%')
            .margin({ top: 4 })
        }
        .width('100%')
        .padding(14)
        .borderRadius(12)
        .backgroundColor('#141A24')
        .margin({ top: 12 })

        // 默认保存路径（FR-1204）
        Column() {
          Text('默认保存路径')
            .fontSize(14)
            .fontColor('#E6EAF2')
            .width('100%')
          TextInput({ text: this.defaultSavePath, placeholder: '（留空使用应用沙箱 Download 目录）' })
            .height(40)
            .fontSize(12)
            .fontColor('#E6EAF2')
            .placeholderColor('#5A6478')
            .caretColor('#0D9FFB')
            .backgroundColor('#1C2536')
            .borderRadius(8)
            .margin({ top: 8 })
            .onChange((v: string) => {
              this.defaultSavePath = v;
            })
          Button('保存路径')
            .width('100%')
            .height(36)
            .margin({ top: 8 })
            .onClick(() => {
              this.save();
            })
        }
        .width('100%')
        .padding(14)
        .borderRadius(12)
        .backgroundColor('#141A24')
        .margin({ top: 12 })

        // 全局限速（FR-1205 留桩）
        Column() {
          Row() {
            Text('全局限速（KB/s）')
              .fontSize(14)
              .fontColor('#E6EAF2')
              .layoutWeight(1)
            TextInput({ text: `${this.speedLimitKb === 0 ? '' : this.speedLimitKb}`,
              placeholder: '0 = 不限速' })
              .width(120)
              .height(36)
              .type(InputType.NUMBER_DECIMAL)
              .fontColor('#E6EAF2')
              .placeholderColor('#5A6478')
              .caretColor('#0D9FFB')
              .backgroundColor('#1C2536')
              .borderRadius(8)
              .onChange((v: string) => {
                const n = parseInt(v, 10);
                this.speedLimitKb = isNaN(n) ? 0 : n;
              })
          }
          .width('100%')
          Text('（该设置暂未生效）') // FR-1205 桩标注
            .fontSize(11)
            .fontColor('#F5A623')
            .width('100%')
            .margin({ top: 4 })
        }
        .width('100%')
        .padding(14)
        .borderRadius(12)
        .backgroundColor('#141A24')
        .margin({ top: 12 })

        if (this.savedHint.length > 0) {
          Text(this.savedHint)
            .fontSize(12)
            .fontColor('#37C978')
            .width('100%')
            .textAlign(TextAlign.Center)
            .margin({ top: 12 })
        }

        Blank().height(30)
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0A0E14')
    .scrollBar(BarState.Auto)
  }
}