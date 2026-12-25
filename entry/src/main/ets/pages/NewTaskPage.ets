// ArkSpeed 新建任务页（设计文档 §8.3，FR-0201~0210）
// 输入/粘贴链接 → 解析（15s 超时）→ 元数据展示（类型/文件名/大小/目录）→ 开始下载
import router from '@ohos.router';
import { promptAction } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';import { AppContext } from '../core/AppContext';
import { parseLink, ParsedLink } from '../parser/LinkParser';
import { probeHttpMeta } from '../parser/HttpMetaParser';
import { PathPlanner } from '../core/PathPlanner';
import { FormatUtil } from '../core/FormatUtil';
import { genTaskId, DownloadTask } from '../model/DownloadTask';
import { makeHttpExt, makeBtExt, makeEd2kExt } from '../model/ProtocolExt';

enum ParseState {
  IDLE,
  PARSING,
  OK,
  TIMEOUT,
  INVALID,
}

@Entry
@Component
struct NewTaskPage {
  @State input: string = '';
  @State parseState: ParseState = ParseState.IDLE;
  @State errMsg: string = '';
  @State parsedType: string = '';
  @State parsedSize: number = -1;
  @State fileName: string = '';
  @State saveDir: string = '';
  @State isExperimental: boolean = false;
  private parsed: ParsedLink | null = null;
  private appCtx: AppContext = AppContext.getInstance();
  private parseAborted: boolean = false;

  aboutToAppear(): void {
    // 分享/路由参数预填并自动解析一次（FR-0209/0110）
    const params = router.getParams() as Record<string, Object> | undefined;
    if (params !== undefined && params !== null) {
      const shared = params['sharedUrl'];
      if (typeof shared === 'string' && (shared as string).length > 0) {
        this.input = shared as string;
        this.doParse();
      }
    }
  }

  private async doParse(): Promise<void> {
    if (this.input.trim().length === 0) {
      return;
    }
    this.parseAborted = false;
    this.parseState = ParseState.PARSING;
    this.errMsg = '';
    this.parsed = null;

    // 15s 解析超时（FR-0108）
    const timeout = new Promise<boolean>((resolve: (v: boolean) => void) => {
      setTimeout(() => {
        resolve(true);
      }, 15000);
    });
    const parseWork = this.doParseWork();
    const timedOut = await Promise.race([parseWork.then(() => false), timeout]);
    if (timedOut && !this.parseAborted && this.parseState === ParseState.PARSING) {
      this.parseState = ParseState.TIMEOUT;
    }
  }

  private async doParseWork(): Promise<void> {
    try {
      const link = parseLink(this.input.trim());
      if (this.parseAborted) {
        return;
      }
      this.parsed = link;
      this.isExperimental = link.type === 'ed2k';
      this.parsedType = typeLabel(link.type);
      this.parsedSize = link.fileSize;

      // 文件名：静态提取优先；HTTP 场景 probe 补充元数据（FR-0107）
      let name = link.fileName;
      let size = link.fileSize;
      if (link.type === 'http' || link.type === 'https') {
        try {
          const probe = await probeHttpMeta(link.url);
          if (this.parseAborted) {
            return;
          }
          if (probe.fileName.length > 0) {
            name = probe.fileName;
          }
          if (probe.contentLength > 0) {
            size = probe.contentLength;
          }
          if (name.length === 0) {
            name = '未命名文件';
          }
          // probe 失败/成功均保留静态解析结果（m3u8 内容规则判定由 HlsDownloader 兜底）
        } catch (e) {
          // probe 失败：保留静态解析结果
        }
      }
      this.fileName = name;
      this.parsedSize = size;

      // 保存目录默认值（FR-0204/0205 回落）
      const appCtx = this.appCtx;
      if (appCtx.appContext !== null) {
        this.saveDir = PathPlanner.resolveSaveDir(
          appCtx.settings.get().defaultSavePath, appCtx.appContext);
      }
      this.parsed = link;
      this.parseState = ParseState.OK;
    } catch (e) {
      if (!this.parseAborted) {
        this.errMsg = e instanceof Error ? (e as Error).message : '无法识别的链接，请检查格式';
        this.parseState = ParseState.INVALID;
      }
    }
  }

  private async pasteFromClipboard(): Promise<void> {
    try {
      // 官方 API：getSystemPasteboard().getPasteData() → PasteData.getRecord(i).toPlainText()
      const pasteData = await pasteboard.getSystemPasteboard().getPasteData();
      const count = pasteData.getRecordCount();
      if (count > 0) {
        const text = pasteData.getRecord(0).toPlainText();
        if (text.length > 0) {
          this.input = text;
          this.doParse();
        }
      }
    } catch (e) {
      promptAction.showToast({ message: '剪贴板为空' });
    }
  }

  private async startDownload(force: boolean): Promise<void> {
    if (this.parsed === null) {
      if (force) {
        // 「仍要创建」路径（FR-0108）：同步静态解析兜底（不 probe 网络）
        try {
          this.parsed = parseLink(this.input.trim());
        } catch (e) {
          promptAction.showToast({ message: '链接无法解析，无法创建' });
          return;
        }
      } else {
        promptAction.showToast({ message: '请先解析有效链接' }); // FR-0208
        return;
      }
    }
    if (this.fileName.length === 0 || FormatUtil.isInvalidFileName(this.fileName)) {
      this.errMsg = '文件名包含非法字符';
      return;
    }
    if (this.saveDir.length === 0 && this.appCtx.appContext !== null) {
      this.saveDir = PathPlanner.resolveSaveDir('', this.appCtx.appContext);
    }
    // 同名后缀规划（FR-0207）
    const finalName = await PathPlanner.planFinalName(this.saveDir, this.fileName);

    const task = new DownloadTask(genTaskId(), this.parsed.url, this.parsed.type,
      finalName, this.saveDir);
    task.totalBytes = this.parsedSize;
    const magnetInfo = this.parsed.magnet;
    if (this.parsed.type === 'bt' && magnetInfo !== undefined) {
      task.protocolExt = makeBtExt(magnetInfo.infoHashHex, magnetInfo.trackers);
    } else if (this.parsed.type === 'ed2k' && this.parsed.ed2k !== undefined) {
      const ed2kInfo = this.parsed.ed2k;
      task.protocolExt = makeEd2kExt('', 4661, ed2kInfo.hash, ed2kInfo.size);
      task.totalBytes = ed2kInfo.size;
    } else {
      task.protocolExt = makeHttpExt(this.parsedSize, false);
    }
    if (this.parsed.type === 'ed2k') {
      promptAction.showToast({ message: 'eD2k 任务已创建：将通过公共服务器查询来源并下载' });
    }
    this.appCtx.engine.submit(task);
    router.back();
  }

  build() {
    Column() {
      Row() {
        Button('< 返回')
          .backgroundColor('#1C2536')
          .onClick(() => {
            this.parseAborted = true; // 取消未完成解析且不产生任务（FR-0210）
            router.back();
          })
        Text('新建任务')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor('#E6EAF2')
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
        Blank().width(64)
      }
      .width('100%')
      .padding(16)

      // 输入区 + 粘贴 + 解析（FR-0201）
      Row() {
        TextInput({ text: this.input, placeholder: '输入 URL / 磁力 / ed2k 链接' })
          .layoutWeight(1)
          .height(44)
          .fontColor('#E6EAF2')
          .placeholderColor('#5A6478')
          .caretColor('#0D9FFB')
          .backgroundColor('#1C2536')
          .borderRadius(8)
          .onChange((v: string) => {
            this.input = v;
          })
        Button('粘贴')
          .margin({ left: 8 })
          .height(44)
          .onClick(() => {
            this.pasteFromClipboard();
          })
        Button('解析')
          .margin({ left: 8 })
          .height(44)
          .backgroundColor('#0D9FFB')
          .enabled(this.parseState !== ParseState.PARSING)
          .onClick(() => {
            this.doParse();
          })
      }
      .width('100%')

      // 解析提示区（FR-0106/0109 红色错误文案）
      if (this.parseState === ParseState.INVALID || this.parseState === ParseState.TIMEOUT) {
        Text(this.parseState === ParseState.TIMEOUT ? '解析超时' : this.errMsg)
          .fontSize(13)
          .fontColor('#E5484D')
          .width('100%')
          .margin({ top: 8 })
        if (this.parseState === ParseState.TIMEOUT) {
          Button('仍要创建')
            .margin({ top: 8 })
            .onClick(() => {
              this.startDownload(true);
            })
        }
      }

      // 元数据展示区（解析成功）
      if (this.parseState === ParseState.OK) {
        Column() {
          Row() {
            Text(this.parsedType)
              .fontSize(12)
              .fontColor('#E6EAF2')
              .backgroundColor('#26334D')
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(4)
            if (this.isExperimental) {
              Text('实验性')
                .fontSize(12)
                .fontColor('#F5A623')
                .border({ width: 1, color: '#F5A623', radius: 4 })
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .margin({ left: 8 }) // FR-0202 醒目标识
            }
            Blank()
          }
          .width('100%')

          Row() {
            Text('文件名')
              .fontSize(13)
              .fontColor('#8A94A6')
            TextInput({ text: this.fileName })
              .layoutWeight(1)
              .height(38)
              .fontColor('#E6EAF2')
              .placeholderColor('#5A6478')
              .caretColor('#0D9FFB')
              .backgroundColor('#1C2536')
              .borderRadius(8)
              .margin({ left: 10 })
              .onChange((v: string) => {
                this.fileName = v;
              })
          }
          .width('100%')
          .margin({ top: 10 })

          Row() {
            Text('大小')
              .fontSize(13)
              .fontColor('#8A94A6')
            Text(this.parsedSize >= 0 ? FormatUtil.formatBytes(this.parsedSize) : '未知大小')
              .fontSize(13)
              .fontColor('#E6EAF2')
              .margin({ left: 10 })
          }
          .width('100%')
          .margin({ top: 8 })

          Row() {
            Text('保存目录')
              .fontSize(13)
              .fontColor('#8A94A6')
            Text(this.saveDir.length > 0 ? this.saveDir : '（默认沙箱 Download 目录）')
              .fontSize(12)
              .fontColor('#B8C0D0')
              .maxLines(2)
              .layoutWeight(1)
              .margin({ left: 10 })
          }
          .width('100%')
          .margin({ top: 8 })
        }
        .width('100%')
        .padding(14)
        .borderRadius(12)
        .backgroundColor('#141A24')
        .margin({ top: 12 })
      }

      Blank()

      // 开始下载（FR-0208：禁用态点击提示）
      Button('开始下载')
        .width('100%')
        .height(46)
        .backgroundColor('#0D9FFB')
        .fontColor('#FFFFFF')
        .enabled(this.parseState === ParseState.OK)
        .opacity(this.parseState === ParseState.OK ? 1 : 0.5)
        .onClick(() => {
          if (this.parseState !== ParseState.OK) {
            promptAction.showToast({ message: '请先解析有效链接' });
            return;
          }
          this.startDownload(false);
        })
        .margin({ bottom: 20 })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16 })
    .backgroundColor('#0A0E14')
  }
}

function typeLabel(type: string): string {
  switch (type) {
    case 'http': return 'HTTP';
    case 'https': return 'HTTPS';
    case 'ftp': return 'FTP';
    case 'ftps': return 'FTPS';
    case 'hls': return 'HLS';
    case 'dash': return 'DASH';
    case 'bt': return 'BitTorrent';
    case 'ed2k': return 'eD2K';
    default: return type;
  }
}