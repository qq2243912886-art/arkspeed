# ArkSpeed 技术设计文档

| 项目 | 内容 |
| --- | --- |
| 应用名称 | ArkSpeed |
| bundleName | com.arkspeed.downloader |
| 技术栈 | ArkTS/ArkUI + C++ NAPI 原生内核 |
| 应用模型 | Stage 模型 |
| API 版本 | API 26（compileSdkVersion / compatibleSdkVersion / targetSdkVersion 均为 26.0.1） |
| 文档版本 | V1.0 |
| 文档日期 | 2026-12-17 |
| 设计依据 | docs/spec/requirements.md（V1.0，已确认） |
| 文档状态 | 待评审 |

---

## 0. 设计总述与需求覆盖映射

### 0.1 工程背景与设计输入

ArkSpeed 为**全新绿地工程**（仓库当前不含任何存量业务代码），因此本设计不涉及存量功能改造分析，全部功能均为增量新增。设计输入为已确认的《ArkSpeed 需求规格文档 V1.0》，包含：

- **13 个功能模块**（5.1 链接解析 ~ 5.13 NAPI 原生内核，共 113 条功能需求）；
- **12 条非功能需求**（NFR-01 ~ NFR-12）；
- **已确认技术决策**（8 项，本文全部遵循，详见各章节落地）。

设计目标：将需求中"做什么"逐条映射为"怎么做"——明确分层职责、接口契约、数据模型、状态机与并发/持久化/错误处理策略，使后续编码任务可以按文件粒度直接拆解执行。

### 0.2 功能模块覆盖映射表

| 需求模块 | 需求范围 | 主要设计位置 |
| --- | --- | --- |
| 5.1 链接解析 | FR-0101~0110 | §3.2（parseUrl 接口）、§5.8（解析器组）、§8.3（新建任务页交互） |
| 5.2 新建任务 | FR-0201~0210 | §8.3、§4.7（ID/命名）、§7.2（创建即持久化）、§9.2（非法字符文案） |
| 5.3 任务列表与操作 | FR-0301~0312 | §6（调度）、§8.2（首页）、§4.3（状态枚举）、§9（错误文案） |
| 5.4 任务详情 | FR-0401~0407 | §8.4、§4.4（Chunk/Peer/Log 模型）、§9.3（日志环形缓冲） |
| 5.5 HTTP/HTTPS 下载 | FR-0501~0510 | §5.2（HttpDownloader）、§5.9（分块布局）、§5.10（重试） |
| 5.6 FTP 下载 | FR-0601~0608 | §5.3（FtpDownloader） |
| 5.7 HLS 下载 | FR-0701~0708 | §5.4（HlsDownloader） |
| 5.8 DASH 下载 | FR-0801~0806 | §5.5（DashDownloader） |
| 5.9 BitTorrent/磁力 | FR-0901~0913 | §5.6（BtDownloader）、§3.4~3.6（BT 相关 NAPI） |
| 5.10 ed2k（实验性） | FR-1001~1007 | §5.7（Ed2kDownloader）、§3.2（calcEd2kHash*） |
| 5.11 持久化与重启恢复 | FR-1101~1107 | §7（持久化设计） |
| 5.12 设置 | FR-1201~1206 | §8.5（SettingsPage）、§7.1（设置键）、§6.1/6.2（并发配置） |
| 5.13 NAPI 原生内核 | FR-1301~1307 | §3（NAPI 接口设计全文） |

### 0.3 非功能需求设计映射表

| 非功能需求 | 设计落点 |
| --- | --- |
| NFR-01 断点续传可靠性 | §5.9（统一临时文件布局与合并）、§7.3（恢复流程与偏移修正） |
| NFR-02 重启恢复性能 | §7.3（Preferences 同步加载 + 惰性修正偏移，3 秒内渲染） |
| NFR-03 并发约束生效 | §6.1（全局任务上限）、§6.2（单任务连接上限） |
| NFR-04 内存约束 | §6.2（接收缓冲 ≤2 MiB）、§5.6.5（BT piece 缓存 ≤16 MiB）、§11 |
| NFR-05 错误提示与降级 | §9.1/§9.2（错误码 → 中文文案映射，不暴露堆栈） |
| NFR-06 UI 响应性 | §8.6（200 ms 状态反馈策略） |
| NFR-07 兼容性 | §2（工程基线：stage 模型、API 26）、§0.5 |
| NFR-08 安全性 | §7.4（凭据本地存储与脱敏）、§9.4（日志脱敏） |
| NFR-09 稳定性 | §6.4（事件与资源释放）、§9.3（环形缓冲防内存增长）、§11 |
| NFR-10 速度显示精度 | §6.3（滑动窗口 1s 采样 + 平滑） |
| NFR-11 后台策略 | §6.6（长时任务申请/降级） |
| NFR-12 体积与启动 | §2（纯原生实现无三方大依赖）、§11（启动路径优化） |

### 0.4 全局设计原则

1. **网络 IO 唯一入口在 ArkTS 协议层**：`@ohos.net.http`、`@ohos.net.socket` 只被 `protocol/` 目录引用；C++ NAPI 内核仅提供无副作用的编解码/摘要纯函数，不做任何网络 IO（已确认技术决策 1）。
2. **六协议一个抽象**：所有 Downloader 实现 `IDownloader` 契约，TaskEngine 只面向契约调度，新增协议不改动引擎（开闭原则）。
3. **状态机五态固定**：`pending/running/paused/completed/failed`（FR-0302），协议内部细分（如 BT「校验中」）一律表达为 `running` 的子状态，不扩散到持久化枚举。
4. **进度与元数据分离持久化**：任务元数据（低频变更）与下载进度（高频变更）拆分存储，降低 Preferences 重写放大。
5. **一切失败皆中文可读**：错误码体系贯穿 NAPI/协议/UI 三层，UI 只呈现映射后的中文文案（NFR-05）。
6. **类型安全**：ArkTS 侧禁用 `any`，NAPI 边界用 discriminated union（`NativeResult<T>`）显式表达成功/失败；64 位数值语义在边界显式约定（FR-1307）。

### 0.5 技术栈与版本基线

| 项 | 取值 | 用途 |
| --- | --- | --- |
| UI 框架 | ArkUI（声明式） | 全部页面与组件 |
| 语言 | ArkTS（应用层）+ C++17（内核） | 业务编排 / 算法内核 |
| 网络 | @ohos.net.http（HTTP(S)）、@ohos.net.socket（TCPSocket / TLSSocketConnection） | 全部网络 IO |
| 持久化 | @ohos.data.preferences | 任务、进度、设置、凭据 |
| 系统能力 | @ohos.router、@ohos.app.ability.common、@ohos.net.connection、@ohos.resourceschedule.backgroundTaskManager、@ohos.promptAction、@ohos.file.fs、@ohos.request | 路由 / 网络监测 / 长时任务 / 提示 / 文件 |
| 原生桥 | NAPI（libarktspeed.so） | 纯函数内核 |
| 单测 | @ohos/hypium（ArkTS）、自研断言 harness（C++ host） | §10 |

---

## 1. 总体架构

### 1.1 分层架构图

```text
┌──────────────────────────────────────────────────────────────────────────┐
│ UI 层（ArkUI / ArkTS）                                                    │
│                                                                          │
│  pages/                          components/                             │
│  ├─ Index.ets（Tab：任务/设置）   ├─ TaskCard.ets      ├─ FilterBar.ets    │
│  ├─ NewTaskPage.ets              ├─ LogPanel.ets      ├─ PeerList.ets     │
│  ├─ TaskDetailPage.ets           ├─ ChunkList.ets     ├─ SegProgress.ets  │
│  └─ SettingsPage.ets             └─ ConfirmDialog.ets                     │
│                                                                          │
│  交互：router.pushUrl 路由；EventBus 订阅；@State/@Provide 数据绑定        │
└───────────────┬──────────────────────────────────────────────────────────┘
                │ 调用 / 事件（EventBus 回调注册，同步派发）
┌───────────────▼──────────────────────────────────────────────────────────┐
│ 应用层（ArkTS）                                                           │
│                                                                          │
│  TaskEngine   ── 全局任务调度、并发上限（默认 3）、队列管理                 │
│  TaskStore    ── Preferences 持久化、重启恢复、偏移修正                    │
│  SettingsStore── 四项设置读写（并发数/任务上限/保存路径/限速桩）            │
│  SpeedMeter   ── 速度滑动窗口统计                                          │
│  EventBus     ── 类型化事件总线（回调注册）                                │
│  NetworkMonitor── 网络可用性监测（FR-0312）                                │
│  BackgroundKeeper── 后台长时任务申请/释放（NFR-11）                        │
│  FileUtil / FormatUtil / RingBuffer / PathPlanner                    │
└───────────────┬──────────────────────────────────────────────────────────┘
                │ IDownloader 契约（start/pause/resume/retry/destroy）
┌───────────────▼──────────────────────────────────────────────────────────┐
│ 协议层（ArkTS —— 全部网络 IO 唯一入口）                                     │
│                                                                          │
│  HttpDownloader(@ohos.net.http, requestInStream + Range)                  │
│  FtpDownloader(@ohos.net.socket TCPSocket，FTPS: upgradeToTLS)            │
│  HlsDownloader / DashDownloader（清单分片并发，http 复用 HttpDownloader）  │
│  BtDownloader + BtPeerSession + PieceManager（tracker/peer wire 编排）     │
│  Ed2kDownloader（实验性骨架）+ Ed2kFrame（消息帧拼装）                      │
│  parser/：LinkParser MagnetParser Ed2kParser HlsParser DashParser         │
│           HttpMetaParser（元数据 15s 超时探测）                            │
└───────────────┬──────────────────────────────────────────────────────────┘
                │ NativeBridge.ets（import arktspeed from 'libarktspeed.so'）
┌───────────────▼──────────────────────────────────────────────────────────┐
│ 原生内核 libarktspeed.so（C++ / NAPI —— 纯函数，无网络 IO，无文件 IO）       │
│                                                                          │
│  core/bencode      bencode 解析/编码                                      │
│  core/sha1         SHA-1 摘要（piece 校验、info_hash）                     │
│  core/md4          MD4 摘要（eD2k 基础）                                   │
│  core/ed2k_hash    eD2k 分块哈希（9728000 字节块）                          │
│  core/url_parse    URL 结构化解析（协议/主机/端口/路径/凭据）               │
│  core/torrent_meta .torrent 元数据提取（info_hash/name/size/files）        │
│  core/tracker_resp tracker compact peers 解析（IPv4/IPv6）                 │
│  core/peer_wire    BT 握手与 10 类消息编解码                               │
│                                                                          │
│  napi/：NAPI 绑定层（参数校验、类型转换、错误对象构造）                      │
└──────────────────────────────────────────────────────────────────────────┘
                外部系统（均为协议层主动连接，见需求 §3.3）
   HTTP/HTTPS 服务器 · FTP/FTPS 服务器 · Tracker 服务器 · BT Peer · eD2k 服务器
```

### 1.2 分层职责与依赖规则

| 层 | 职责 | 允许依赖 | 禁止依赖 |
| --- | --- | --- | --- |
| UI 层 | 页面渲染、用户交互、路由 | 应用层、EventBus | 直接调用协议层/NAPI |
| 应用层 | 调度、持久化、统计、系统监测 | 协议层、NativeBridge、@ohos.data.preferences | 直接持有 http/socket 连接 |
| 协议层 | 协议编排与网络 IO、文本协议解析 | NativeBridge、@ohos.net.*、@ohos.file.fs | 直接写 Preferences（只经 EventBus 上报） |
| 原生内核 | 编解码/摘要纯函数 | 仅 C++ 标准库 + napi 头 | 网络库、文件库、线程库 |

依赖方向严格自上而下、单向；跨层通信仅两条通道：**同步调用**（上层调下层）与 **EventBus 事件**（下层报上层）。

### 1.3 运行时数据流（以新建 HTTP 任务为例）

```plantuml
@startuml
autonumber
actor User
participant "NewTaskPage" as NP
participant "LinkParser" as LP
participant "HttpMetaParser" as HM
participant "TaskEngine" as TE
participant "TaskStore" as TS
participant "HttpDownloader" as HD
participant "NativeBridge" as NB
participant "EventBus" as EB

User -> NP : 输入链接点「解析」
NP -> LP : parse(input)
LP -> NB : parseUrl(url)
NB --> LP : UrlParseResult（类型/主机/端口/路径）
LP -> HM : probe(url)（15s 超时，FR-0108）
HM -> NB : （元数据）Content-Disposition/Length 提取
HM --> NP : ParseResult{type,name,size}
NP -> TE : createTask(task)
TE -> TS : saveMeta（创建即持久化，FR-1101）
TE -> HD : start(task)（受全局并发上限约束）
loop 每个分段连接
  HD -> HD : GET Range: bytes=start-end（requestInStream 流式写盘）
  HD -> EB : EVT_TASK_PROGRESS（≤1s 节流上报）
end
EB --> NP : 刷新列表速度/进度（≤1s，FR-0303）
HD -> TS : saveProgress（≤5s 周期持久化，FR-1103）
HD -> TE : 完成 → mergePartFiles → completed
TE -> TS : saveMeta（状态变更 1s 内，FR-1102）
@enduml
```

### 1.4 关键架构决策记录（ADR）

| 编号 | 决策 | 理由与依据 |
| --- | --- | --- |
| AD-01 | 网络 IO 全部收敛在 ArkTS 协议层，NAPI 仅纯函数 | `requestInStream` 流式接收、`upgradeToTLS` 原生 TLS 升级已满足全部协议需求；纯函数放 C++ 可获得确定性性能与可 host 单测性，且避免跨语言异步回调复杂度（已确认技术决策 1） |
| AD-02 | 自研类型化 EventBus（回调注册）而非 @ohos.events.emitter | 单线程事件循环下回调零序列化开销、强类型可编译期校验、便于 hypium 单测；Emitter 仅在出现跨 Ability 广播需求时引入（已确认技术决策 6 二选一，选定回调注册） |
| AD-03 | Preferences 双层键：`task_list`（元数据）+ `progress_{taskId}`（进度明细） | FR-1102（1 秒内状态落盘）与 FR-1103（5 秒进度落盘）变更频率差 5 倍以上，拆键避免高频进度写放大重写整个任务列表 |
| AD-04 | 六协议统一临时文件布局 `.arkspeed_part-{taskId}-{index}`，完成后合并改名 | 统一断点续传语义（NFR-01）与恢复校验逻辑（FR-1105），降低协议间差异带来的正确性风险 |
| AD-05 | 任务状态机五态固定，协议私有细分用子状态表达 | FR-0302 明确枚举封闭；BT「校验中」（FR-0913）= running + protocolExt.verifying=true，避免枚举膨胀 |
| AD-06 | 速度统计采用 1 秒滑动窗口 + 指数平滑 | NFR-10 要求偏差 ≤±15%，1s 窗口满足 FR-0303 刷新周期上限，平滑消除瞬时毛刺 |
| AD-07 | NAPI 解析类接口返回 `NativeResult<T>` discriminated union，构造类接口失败抛 Error | FR-1301/1304/1305 要求区分「格式非法/数据截断/需更多数据」等状态且不得崩溃；union 方式类型安全、无异常开销歧义，同时错误码随 Error 对象可捕获（FR-1306） |
| AD-08 | 64 位数值边界约定：NAPI 侧 int64，ArkTS 侧 number | 文件偏移/大小实际 ≤ 2^53 时 number 无损（>4 GB 场景满足 FR-1307）；NAPI 绑定层负责 int64→number 显式转换并校验越界 |

---

## 2. 工程目录树

### 2.1 目录总览

工程为标准 DevEco Studio stage 模型单模块（entry）工程，文件命名与后续编码任务一一对应：**每个文件即一个编码任务的最小可测单元**。

```text
ArkSpeed/
├── AppScope/
│   ├── app.json5                          # bundleName com.arkspeed.downloader、版本号、图标配置
│   └── resources/base/element/string.json # app_label（ArkSpeed）
├── build-profile.json5                    # 根构建配置（API 26，compile/compatible/target SDK 均为 26.0.1，externalNativeOptions 指向 cpp/CMakeLists.txt）
├── hvigorfile.ts                          # 根 hvigor 构建脚本
├── hvigor/
│   └── hvigor-config.json5                # hvigor 版本锁定
├── oh-package.json5                       # 根依赖（@ohos/hypium 等）
└── entry/
    ├── build-profile.json5                # 模块构建配置（abiFilters: arm64-v8a / x86_64）
    ├── hvigorfile.ts                      # 模块 hvigor 脚本
    ├── oh-package.json5                   # 模块依赖：libarktspeed.so（file:./src/main/cpp/types/libarktspeed）
    └── src/main/
        ├── module.json5                   # stage 模块配置： abilities、路由页注册、分享接收 filter（ACTION_SEND_TEXT）、权限
        ├── ets/
        │   ├── entryability/
        │   │   └── EntryAbility.ets       # 入口 Ability：初始化 AppContext、恢复任务（§7.3）、分享参数转发（FR-0209）
        │   ├── pages/
        │   │   ├── Index.ets              # 首页（Tabs：任务 / 设置）
        │   │   ├── NewTaskPage.ets        # 新建任务页（FR-02xx）
        │   │   ├── TaskDetailPage.ets     # 任务详情页（FR-04xx）
        │   │   └── SettingsPage.ets       # 设置页（FR-12xx）
        │   ├── components/
        │   │   ├── TaskCard.ets           # 任务卡片（进度/速度/剩余时间/操作按钮，FR-0301/0311）
        │   │   ├── FilterBar.ets          # 状态筛选栏（FR-0310）
        │   │   ├── LogPanel.ets           # 运行日志面板（FR-0405）
        │   │   ├── ChunkList.ets          # HTTP 分段 / HLS-DASH 分片进度组件
        │   │   ├── PeerList.ets           # BT peer 列表组件（FR-0403）
        │   │   ├── SegProgress.ets        # 分片 x/y 进度条（FR-0708/FR-0404）
        │   │   └── ConfirmDialog.ets      # 通用二次确认对话框（删除/批量删除，FR-0307/0308）
        │   ├── model/
        │   │   ├── TaskEnums.ets          # TaskType / TaskStatus / ChunkStatus / LogLevel 枚举
        │   │   ├── DownloadTask.ets       # DownloadTask 领域对象（§4.2）
        │   │   ├── ChunkInfo.ets          # 分段/分片/piece 进度对象（§4.4.1）
        │   │   ├── PeerInfo.ets           # BT peer 对象（§4.4.2）
        │   │   ├── TaskLog.ets            # 任务日志对象（§4.4.3）
        │   │   ├── ProtocolExt.ets        # 各协议扩展对象（HttpExt/FtpExt/HlsDashExt/BtExt/Ed2kExt，§4.5）
        │   │   ├── AppError.ets           # 应用错误对象（错误码 + 中文文案，§9.1）
        │   │   └── ErrorCodes.ets         # 错误码枚举与文案映射表（§9.1/§9.2）
        │   ├── parser/
        │   │   ├── LinkParser.ets         # 链接总入口：分发到具体解析器（FR-0101~0109）
        │   │   ├── HttpMetaParser.ets     # HTTP 元数据探测（Content-Disposition RFC5987/URL 兜底/15s 超时，FR-0107/0108）
        │   │   ├── MagnetParser.ets       # 磁力解析：btih hex/Base32 归一、dn、tr 去重（FR-0105）
        │   │   ├── Ed2kParser.ets         # ed2k 链接解析（FR-0106）
        │   │   ├── HlsParser.ets          # m3u8 两级清单解析（FR-0701~0704 检测部分）
        │   │   └── DashParser.ets         # MPD XML 轻量解析（FR-0801/0802/0804 检测部分）
        │   ├── core/
        │   │   ├── AppContext.ets         # 全局单例容器（engine/store/settings/monitor 装配与生命周期）
        │   │   ├── TaskEngine.ets         # 任务调度器（§6.1）
        │   │   ├── TaskStore.ets          # 持久化与恢复（§7）
        │   │   ├── SettingsStore.ets      # 设置读写与校验（§8.5）
        │   │   ├── SpeedMeter.ets         # 速度滑动窗口（§6.3）
        │   │   ├── EventBus.ets           # 类型化事件总线（§6.4）
        │   │   ├── NetworkMonitor.ets     # 网络监测（§6.5）
        │   │   ├── BackgroundKeeper.ets   # 长时任务管理（§6.6）
        │   │   ├── FileUtil.ets           # 临时文件写入/偏移定位/合并改名/校验（§5.9）
        │   │   ├── RingBuffer.ets         # 泛型环形缓冲（TaskLog 上限 500，§9.3）
        │   │   └── PathPlanner.ets        # 保存目录回落与同名后缀规划（FR-0204~0207）
        │   ├── protocol/
        │   │   ├── IDownloader.ets        # 六协议统一契约与生命周期状态机（§5.1）
        │   │   ├── HttpDownloader.ets     # HTTP/HTTPS 多连接分段（§5.2）
        │   │   ├── FtpDownloader.ets      # FTP/FTPS 最小客户端（§5.3）
        │   │   ├── HlsDownloader.ets      # HLS 分片下载（§5.4）
        │   │   ├── DashDownloader.ets     # DASH 分片下载（§5.5）
        │   │   ├── BtDownloader.ets       # BT 编排：tracker/piece 调度/组装（§5.6）
        │   │   ├── BtPeerSession.ets      # 单 peer 会话：握手/消息循环/互惠上传（§5.6.4）
        │   │   ├── PieceManager.ets       # piece 位图/稀少度调度/SHA-1 校验（§5.6.5）
        │   │   ├── Ed2kDownloader.ets     # ed2k 实验性骨架（§5.7）
        │   │   └── Ed2kFrame.ets          # eD2k 消息帧拼装/解析（小端帧头，实验性）
        │   ├── native/
        │   │   └── NativeBridge.ets       # NAPI 唯一入口封装：错误码转换、结果解包（§3.7）
        │   └── native/type/               # （如类型声明未随 so 包提供时的人工补充声明目录；默认使用 cpp/types）
        ├── cpp/
        │   ├── CMakeLists.txt             # add_library(arktspeed SHARED ...) + libace_napi.z.so + host 测试 target（§3.1）
        │   ├── arktspeed_module.cpp       # napi_module 注册（nm_modname="arktspeed"）+ constructor 注册函数
        │   ├── napi/
        │   │   ├── napi_registry.h        # 导出函数表 napi_property_descriptor 集中声明
        │   │   ├── napi_url_parse.cpp     # parseUrl 绑定
        │   │   ├── napi_sha1.cpp          # sha1Hex / md4Hex 绑定
        │   │   ├── napi_md4_ed2k.cpp      # calcEd2kHashBlock / calcEd2kHashFinal 绑定
        │   │   ├── napi_bencode.cpp       # parseBencode / encodeBencode 绑定
        │   │   ├── napi_torrent.cpp       # parseTorrentFile 绑定
        │   │   ├── napi_tracker.cpp       # parseTrackerResponse 绑定
        │   │   └── napi_peer_wire.cpp     # buildHandshake / parsePeerHandshake / buildPeerMessage / parsePeerMessage 绑定
        │   ├── core/
        │   │   ├── url_parse.h / url_parse.cpp          # URL 结构化解析（ftp/http 用户名密码/端口默认值）
        │   │   ├── sha1.h / sha1.cpp                    # SHA-1 纯函数实现
        │   │   ├── md4.h / md4.cpp                      # MD4 纯函数实现（RFC 1320）
        │   │   ├── ed2k_hash.h / ed2k_hash.cpp          # eD2k 分块哈希编排（9728000 字节）
        │   │   ├── bencode.h / bencode.cpp              # bencode 解析/编码
        │   │   ├── torrent_meta.h / torrent_meta.cpp    # info 字典提取 + info_hash 计算
        │   │   ├── tracker_resp.h / tracker_resp.cpp    # announce 响应（含 compact peers）解析
        │   │   └── peer_wire.h / peer_wire.cpp          # 握手与 10 类消息编解码
        │   ├── test/
        │   │   ├── test_main.cpp          # host 测试入口 + 轻量断言 harness（无三方依赖）
        │   │   ├── test_sha1_md4.cpp      # SHA-1 / MD4 / eD2k 标准向量用例（§10.3）
        │   │   ├── test_bencode.cpp       # bencode 用例
        │   │   ├── test_url.cpp           # url_parse 用例
        │   │   └── test_peer_wire.cpp     # peer_wire / tracker_resp / torrent_meta 用例
        │   └── types/libarktspeed/
        │       ├── Index.d.ts             # NAPI 接口 ArkTS 类型声明（§3.2/§3.3，官方约定位置）
        │       └── oh-package.json5       # types 包描述（name: libarktspeed.so / types: ./Index.d.ts）
        ├── resources/
        │   ├── base/element/
        │   │   ├── string.json            # 界面中文文案（含错误文案，§9.2）
        │   │   ├── color.json             # 主题色（含失败红/实验性橙）
        │   │   └── float.json             # 尺寸常量
        │   ├── base/media/
        │   │   ├── app_icon.png           # 应用图标
        │   │   ├── foreground.png         # 分层图标前景
        │   │   ├── background.png         # 分层图标背景
        │   │   ├── layered_image.json     # 分层图标描述
        │   │   ├── ic_type_http.svg       # 任务类型标识（HTTP/FTP/HLS/DASH/BT/ed2k 共 6 枚）
        │   │   ├── ic_type_ftp.svg
        │   │   ├── ic_type_hls.svg
        │   │   ├── ic_type_dash.svg
        │   │   ├── ic_type_bt.svg
        │   │   ├── ic_type_ed2k.svg
        │   │   ├── ic_pause.svg / ic_resume.svg / ic_retry.svg / ic_delete.svg   # 操作按钮图标
        │   │   └── ic_experimental.svg    # 「实验性」标识图标
        │   └── base/profile/
        │       └── main_pages.json        # 路由页注册：Index/NewTaskPage/TaskDetailPage/SettingsPage
        └── resources/zh_CN/element/string.json  # 简体中文文案（与 base 同结构，主语言）
    └── src/test/                          # 本地 ArkTS 单测（hypium，不依赖设备）
        ├── List.test.ets                  # 测试集入口（聚合各测试文件）
        ├── LinkParser.test.ets            # §10.2.1 用例
        ├── MagnetParser.test.ets          # §10.2.2 用例
        ├── HlsParser.test.ets             # §10.2.3 用例
        ├── Ed2kParser.test.ets            # §10.2.4 用例
        └── FormatUtil.test.ets            # §10.2.5 用例
    └── src/ohosTest/                      # 设备侧测试（AbilityDelegator）
        ├── module.json5                   # 测试模块配置
        └── ets/
            ├── test/
            │   ├── List.test.ets          # 设备测试入口
            │   ├── TaskEngine.test.ets    # 调度/并发约束用例（NFR-03 实测）
            │   ├── TaskStore.test.ets     # 持久化/恢复/损坏容错用例（FR-110x）
            │   └── NativeBridge.test.ets  # NAPI 接口设备侧冒烟（FR-13xx）
            └── testability/
                ├── TestAbility.ets        # 测试宿主 Ability
                └── pages/Index.ets        # 测试宿主页
```

### 2.2 文件 ↔ 需求追溯要点

- `parser/LinkParser.ets` 承载 FR-0101~0110 全部分支；`HttpMetaParser.ets` 单独成文件以隔离 15 秒超时（FR-0108）的可测性。
- `core/PathPlanner.ets` 独立封装目录回落（FR-0205：设置路径 → 沙箱 `Download`）与同名后缀 `name(1).ext`（FR-0207），使路径策略可脱离网络单独单测。
- `protocol/BtDownloader.ets` 与 `BtPeerSession.ets`、`PieceManager.ets` 拆分，分别对应 FR-0902~0904（tracker）、FR-0905~0908/0912（peer 会话）、FR-0907/0909/0913（piece 调度与校验）。
- `cpp/core/*` 与 `cpp/napi/*` 分离：core 目录零 NAPI 依赖，可在 host 直接编译测试（§10.3）。
- `module.json5` 声明分享接收 filter（`ohos.want.action.sendData` / `text/plain`）与 `backgroundTaskManager` 所需的 `ohos.permission.KEEP_BACKGROUND_RUNNING` 权限，对应 FR-0209 与 NFR-11。

---

## 3. NAPI 原生内核接口设计

### 3.1 模块注册与构建约定（官方惯例，强制执行）

**C++ 侧模块注册**（`entry/src/main/cpp/arktspeed_module.cpp`）：

- 模块描述结构：`static napi_module arktspeedModule = { .nm_version = 1, .nm_register_func = Init, .nm_modname = "arktspeed", .nm_priv = nullptr, .reserved = {} }`；
- 注册入口：`extern "C" __attribute__((constructor)) void RegisterArktspeedModule(void) { napi_module_register(&arktspeedModule); }`；
- `Init(env, exports)` 内以 `napi_property_descriptor desc[]` 集中声明全部导出函数，调用 `napi_define_properties(env, exports, count, desc)` 完成导出；导出函数表集中在 `napi/napi_registry.h` 便于审阅。

**CMakeLists.txt**（`entry/src/main/cpp/CMakeLists.txt`）：

- `add_library(arktspeed SHARED <源文件列表>)`；
- `target_link_libraries(arktspeed PUBLIC libace_napi.z.so)`；
- 头文件统一 `#include "napi/native_api.h"`；
- 另定义 host 测试目标 `add_executable(arktspeed_test ...)`，仅链接 `core/` 纯函数源（不链接 NAPI），用于 §10.3 的 C++ 单测。

**ArkTS 侧接入**（官方约定，不可偏离）：

- 类型声明：`entry/src/main/cpp/types/libarktspeed/Index.d.ts`，同目录 `oh-package.json5` 声明 `name: "libarktspeed.so"`、`types: "./Index.d.ts"`；
- 模块依赖：`entry/oh-package.json5` 中 `"dependencies": { "libarktspeed.so": "file:./src/main/cpp/types/libarktspeed" }`；
- 导入方式：`import arktspeed from 'libarktspeed.so'`；应用内**只允许** `native/NativeBridge.ets` 一处 import，其余代码一律经 NativeBridge 调用（便于错误码统一解包与 §3.7 装饰）。

### 3.2 NAPI 接口清单总表（共 14 个）

| # | ArkTS 签名（Index.d.ts） | 对应 C++ 实现 | 用途 | 需求追溯 |
| --- | --- | --- | --- | --- |
| 1 | `nativeVersion(): string` | arktspeed_module.cpp | 返回内核版本号（如 `arktspeed-core 1.0.0`），用于启动自检 | FR-1306 冒烟 |
| 2 | `parseUrl(url: string): NativeResult<UrlParseResult>` | napi/napi_url_parse.cpp | URL 结构化解析：scheme/host/port/path/query/凭据，ftp 默认 21、ftps 默认 990 | FR-0101/0102 |
| 3 | `sha1Hex(data: Uint8Array): NativeResult<string>` | napi/napi_sha1.cpp | SHA-1 摘要（40 位 hex），piece 校验与 info_hash 基础；单次输入 ≤ 16 MiB | FR-1302 |
| 4 | `md4Hex(data: Uint8Array): NativeResult<string>` | napi/napi_sha1.cpp（MD4 部分） | MD4 摘要（32 位 hex），eD2k 块哈希基础与测试校验 | FR-1303 |
| 5 | `calcEd2kHashBlock(block: Uint8Array): NativeResult<string>` | napi/napi_md4_ed2k.cpp | 对**单个块**（≤ 9728000 字节）计算 MD4，返回该块哈希 hex | FR-1303 |
| 6 | `calcEd2kHashFinal(blockHashes: string[]): NativeResult<string>` | napi/napi_md4_ed2k.cpp | 对块哈希列表（串接后）求 MD4，返回 eD2k 终哈希；输入 0 块时返回 MD4("")= `31d6cfe0...`（空文件语义） | FR-1303 |
| 7 | `parseBencode(data: Uint8Array): NativeResult<BencodeValue>` | napi/napi_bencode.cpp | bencode 解析，区分「格式非法」与「数据截断」 | FR-1301 |
| 8 | `encodeBencode(value: BencodeValue): Uint8Array` | napi/napi_bencode.cpp | bencode 编码（announce 参数构造等场景），非法值抛 Error | FR-1301 |
| 9 | `parseTorrentFile(data: Uint8Array): NativeResult<TorrentMeta>` | napi/napi_torrent.cpp | .torrent 元数据提取 + info_hash 计算 | FR-0901/0905 |
| 10 | `parseTrackerResponse(peersField: Uint8Array): NativeResult<PeerEndpoint[]>` | napi/napi_tracker.cpp | tracker 响应 `peers` 字段 compact 解析：长度 %6==0 → IPv4，%18==0 → IPv6，其余报错 | FR-1305/0903 |
| 11 | `buildHandshake(infoHashHex: string, peerId: string): Uint8Array` | napi/napi_peer_wire.cpp | 构造 68 字节 BT 握手（0x13 + 协议串 + 8 保留字节 + info_hash + peerId），非法参数抛 Error | FR-0905 |
| 12 | `parsePeerHandshake(data: Uint8Array): NativeResult<PeerHandshake>` | napi/napi_peer_wire.cpp | 解析对端握手（68 字节），校验协议串与长度 | FR-0905 |
| 13 | `buildPeerMessage(msg: PeerWireMessage): Uint8Array` | napi/napi_peer_wire.cpp | 10 类 peer wire 消息编码（4 字节长度前缀 + 1 字节 id + payload） | FR-1304/0908 |
| 14 | `parsePeerMessage(data: Uint8Array): NativeResult<PeerParseResult>` | napi/napi_peer_wire.cpp | 字节流解析为消息序列；数据不足返回 `NEED_MORE`；握手外长度前缀 > 128 KiB 返回错误 | FR-1304/0908 |

### 3.3 核心数据结构定义（Index.d.ts 契约）

```typescript
// types/libarktspeed/Index.d.ts（契约节选，完整声明以此为准）

export type NativeResult<T> =
  | { ok: true; value: T }
  | { ok: false; code: NativeErrCode; message: string };

export enum NativeErrCode {
  OK = 0,
  E_INVALID_ARG = 1001,     // 参数非法（类型/长度/取值范围）
  E_FORMAT = 2001,          // 格式非法（bencode 非法结构 / 链接语法错）
  E_TRUNCATED = 2002,       // 数据截断（bencode 提前结束 / URL 不完整）
  E_NEED_MORE = 2003,       // 需更多数据（peer wire 流式解析，非错误）
  E_LENGTH_LIMIT = 2004,    // 超长（消息前缀 > 128 KiB / 输入超上限）
  E_NOT_FOUND = 2005,       // 必需字段缺失（info 字典 / peers 字段）
  E_INTERNAL = 9001,        // 内部错误（内存分配失败等，进程不崩溃）
}

export interface UrlParseResult {
  scheme: string;            // 归一小写：http/https/ftp/ftps/unknown
  host: string;
  port: number;              // 已应用默认端口：ftp→21、ftps→990、http→80、https→443
  path: string;              // URL 解码后路径（保留原始于 rawPath）
  rawPath: string;
  query: string;
  user: string;              // 无则空串（FTP 凭据提取）
  password: string;          // 无则空串
}

export type BencodeValue = string | number | BencodeValue[] | { [key: string]: BencodeValue };
// 字典键为 string；整数为 number（≤2^53 无损）；注意 ArkTS 侧禁用 any

export interface TorrentFileEntry {
  path: string[];            // info.files[].path 逐级目录
  length: number;            // 字节数
}

export interface TorrentMeta {
  infoHashHex: string;       // 40 位小写 hex（info 字典原始字节 SHA-1）
  name: string;              // info.name（单文件名 / 多文件根目录名）
  size: number;              // 总字节数（单文件 = length；多文件 = Σ files.length）
  pieceLength: number;       // piece 长度
  pieceCount: number;        // piece 数量（= ceil(size / pieceLength)）
  pieces: Uint8Array;        // 原始 piece 哈希区（20×pieceCount 字节，供逐片校验切片）
  files: TorrentFileEntry[]; // 单文件种子 files 为单元素
  trackers: string[];        // announce + announce-list 展平去重（保持原顺序）
  isPrivate: boolean;        // info.private
}

export interface PeerEndpoint {
  ip: string;                // 点分 IPv4 或冒号 IPv6 文本
  port: number;
}

export interface PeerHandshake {
  infoHashHex: string;       // 对端声明的 info_hash（40 位 hex）
  peerId: string;            // 对端 20 字节 peerId（UTF-8 安全转码为字符串）
  extensions: Uint8Array;    // 8 字节保留字段（bit 位读取由 ArkTS 完成）
}

export type PeerWireMessage =
  | { kind: 'keepalive' }
  | { kind: 'choke' }
  | { kind: 'unchoke' }
  | { kind: 'interested' }
  | { kind: 'not_interested' }
  | { kind: 'have'; pieceIndex: number }
  | { kind: 'bitfield'; bitfield: Uint8Array }
  | { kind: 'request'; pieceIndex: number; begin: number; length: number }
  | { kind: 'piece'; pieceIndex: number; begin: number; block: Uint8Array }
  | { kind: 'cancel'; pieceIndex: number; begin: number; length: number };

export interface PeerParseResult {
  messages: PeerWireMessage[];   // 本次完整解析出的消息序列
  consumedBytes: number;         // 已消费字节数
  needMore: boolean;             // true = 尾部含不完整消息（E_NEED_MORE），调用方保留剩余字节
}
```

### 3.4 接口行为规约

1. **成功/失败表达**：可能失败的解析类接口（#2/3/4/5/6/7/9/10/12/14）统一返回 `NativeResult<T>`；确定性构造类接口（#8/11/13）直接返回值，参数非法时抛出 `Error`（`name = "ArkSpeedNativeError"`，`message` 含 `NativeErrCode`），ArkTS 侧 try/catch 可捕获（FR-1306）。
2. **不完整流语义**：`parsePeerMessage` 遇到不完整消息**不报错**，返回 `needMore=true`（对应 `E_NEED_MORE` 仅出现在 result 失败分支时的描述文本），调用方保留未消费字节与下一批数据拼接（FR-1304）。
3. **超长防护**：`parsePeerMessage` 中握手消息外任何消息长度前缀 > 128 KiB → `E_LENGTH_LIMIT`（FR-1304）；`sha1Hex` 单次输入 > 16 MiB → `E_LENGTH_LIMIT`（FR-1302）。
4. **64 位数值语义**：C++ 内部一律 `uint64_t`；返回 ArkTS 前校验 ≤ `Number.MAX_SAFE_INTEGER`（2^53−1），超出则 `E_LENGTH_LIMIT`。文件分块（eD2k 9728000 字节/块、BT piece 偏移）在该范围内均无损（FR-1307）。
5. **空输入语义**：`calcEd2kHashFinal([])` 返回空文件哈希 `31d6cfe0d16ae931b73c59d7e0c089c0`；`calcEd2kHashBlock` 输入 > 9728000 字节 → `E_INVALID_ARG`（分块职责在 ArkTS 流式读取侧）。
6. **内存约束**：所有接口输入由 ArkTS 显式传入（无文件读取），单次 `Uint8Array` 上限 16 MiB；`parsePeerMessage` 的 `piece.block` 受消息长度前缀约束天然 ≤ 128 KiB（满足 NFR-04 缓冲上限）。

### 3.5 接口 → C++ 实现文件映射

| C++ 文件 | 职责 | 导出接口 # |
| --- | --- | --- |
| arktspeed_module.cpp | 模块注册 + Init + 版本接口 | 1 |
| napi/napi_url_parse.cpp + core/url_parse.cpp | URL 解析 | 2 |
| napi/napi_sha1.cpp + core/sha1.cpp + core/md4.cpp | 摘要函数 | 3, 4 |
| napi/napi_md4_ed2k.cpp + core/ed2k_hash.cpp | eD2k 分块哈希 | 5, 6 |
| napi/napi_bencode.cpp + core/bencode.cpp | bencode 编解码 | 7, 8 |
| napi/napi_torrent.cpp + core/torrent_meta.cpp（依赖 sha1/bencode） | 种子元数据 | 9 |
| napi/napi_tracker.cpp + core/tracker_resp.cpp | compact peers | 10 |
| napi/napi_peer_wire.cpp + core/peer_wire.cpp | BT 握手与消息编解码 | 11, 12, 13, 14 |

### 3.6 NAPI 错误码 ↔ 应用错误码桥接

NativeBridge 将 `NativeErrCode` 映射为应用层 `AppError`（§9.1）：`E_FORMAT/E_TRUNCATED` → `E_PARSE` 类；`E_LENGTH_LIMIT/E_NOT_FOUND` → `E_PROTO` 类；`E_INVALID_ARG/E_INTERNAL` → `E_INTERNAL` 类。映射表以静态字典实现于 `native/NativeBridge.ets`，保证三层错误语义一致（NFR-05）。

### 3.7 NativeBridge 职责边界

- **唯一 import 点**：全工程仅此文件 import `libarktspeed.so`；
- **结果解包**：`NativeResult<T>` → 成功返回 T / 失败抛 `AppError`；
- **参数前置校验**：hex 长度（40 位）、块大小（≤ 9728000）等在 ArkTS 侧先行校验，减少跨层调用失败率；
- **不做业务**：不持有任务状态、不触发事件，保持无状态纯转发。

---

## 4. 数据模型

### 4.1 领域对象总览

```text
┌────────────────────────┐ 1       0..* ┌──────────────────┐
│     DownloadTask       │──────────────│    ChunkInfo     │
│────────────────────────│              │──────────────────│
│ id: string             │              │ index: number    │
│ url: string            │              │ kind: ChunkKind  │
│ type: TaskType         │              │ startByte        │
│ name: string           │              │ endByte          │
│ savePath: string       │              │ segUrl: string   │
│ totalBytes: number     │              │ downloaded       │
│ receivedBytes: number  │              │ status           │
│ status: TaskStatus     │              │ retryCount       │
│ progress: number       │              │ lastError: string│
│ chunks: ChunkInfo[]    │              └──────────────────┘
│ peers: PeerInfo[]      │ 1       0..* ┌──────────────────┐
│ logs: RingBuffer<TaskLog>│────────────│     PeerInfo     │（仅 BT 任务填充）
│ createdAt: number      │              │──────────────────│
│ completedAt?: number   │              │ ip / port        │
│ speedBps: number       │              │ peerId?          │
│ avgSpeedBps: number    │              │ state: PeerState │
│ errorMsg?: string      │              │ downloadSpeed    │
│ protocolExt: ProtocolExt│             │ peerProgress: number │
└────────────────────────┘              │ isSeeder: boolean│
          │ 1                           └──────────────────┘
          │ 0..*
┌────────────────────────┐
│        TaskLog         │
│────────────────────────│
│ timestamp: number      │
│ level: LogLevel        │
│ event: LogEvent        │  连接建立/断开/重试/错误/校验/announce 等
│ message: string        │  已脱敏文本（§9.4）
└────────────────────────┘
```

组合关系：`DownloadTask` 聚合 `ChunkInfo[]`、`PeerInfo[]`（BT 专属）、`TaskLog`（环形缓冲，上限 500）；`protocolExt` 为按协议类型的**判别联合**，`type` 为判别字段。

### 4.2 DownloadTask 字段定义

| 字段 | 类型 | 说明 | 约束 |
| --- | --- | --- | --- |
| id | string | 任务唯一标识，`task_` + 时间戳毫秒 + 4 位随机（如 `task_1765947200000_a3f2`） | 创建后不可变 |
| url | string | 原始链接（FTP 凭据保留，展示层一律脱敏，§9.4） | — |
| type | TaskType | `http / https / ftp / ftps / hls / dash / bt / ed2k` | 由 LinkParser 判定 |
| name | string | 最终文件名（经 FR-0203 非法字符校验、FR-0207 后缀规划） | 不含 `/`、`\`、空字符 |
| savePath | string | 目标目录（含目录回落结果） | 沙箱内或已授权目录 |
| totalBytes | number | 总字节数，未知为 `-1` | ≤ 2^53 无损（FR-1307） |
| receivedBytes | number | 已下载字节数（合并前 = 各 chunk 之和） | — |
| status | TaskStatus | 五态枚举（§4.3） | 封闭集合 |
| progress | number | 百分比 0~100，totalBytes=-1 时恒为 -1（由已下载量替代展示） | — |
| speedBps | number | 当前速度（B/s），由 SpeedMeter 写入 | 展示层换算 KB/MB（§6.3） |
| avgSpeedBps | number | 平均速度（receivedBytes / 运行时长），FR-0401 | 完成后冻结 |
| errorMsg | string? | 失败时的中文错误文案（含类别前缀，§9.2） | 仅 failed 时非空 |
| chunks | ChunkInfo[] | 分段/分片/piece 进度明细 | HTTP=分段；HLS/DASH=分片；BT=piece |
| peers | PeerInfo[] | BT 活跃 peer 列表 | 仅 bt 类型 |
| logs | RingBuffer\<TaskLog\> | 运行日志环形缓冲（内存 500 条） | 持久化时截断（§7.2） |
| createdAt / completedAt | number | 创建时间 / 完成时间（毫秒） | FR-0401/0309 |
| protocolExt | ProtocolExt | 协议扩展数据（§4.5） | 判别联合 |

### 4.3 TaskStatus 枚举与状态语义

```typescript
export enum TaskStatus {
  PENDING = 'pending',       // 等待中：在调度队列，尚未启动
  RUNNING = 'running',       // 下载中：存在活跃连接或活跃处理
  PAUSED = 'paused',         // 暂停：用户主动暂停，进度保留
  COMPLETED = 'completed',   // 已完成
  FAILED = 'failed',         // 失败：errorMsg 标注中文原因
}
```

- **封闭性**（FR-0302）：持久化与 UI 仅允许以上五值；
- **「校验中」表达**（FR-0913）：BT 重新校验期间 `status=RUNNING` 且 `protocolExt.verifying=true`，UI 渲染为「校验中」标签，不入持久化枚举；
- **网络不可用语义**（FR-0312）：置 `FAILED` 且 `errorMsg` 含「网络不可用」标记位（`protocolExt.netFail=true`），网络恢复时由 NetworkMonitor 批量回置 `PENDING` 重新入队——以子状态区分该类失败与普通失败，保证自动续传不误伤手动失败任务。

### 4.4 子对象字段定义

#### 4.4.1 ChunkInfo（分段 / 分片 / piece 通用）

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| index | number | 序号：HTTP=分段号；HLS/DASH=分片清单序号；BT=piece 序号 |
| kind | ChunkKind | `range`（HTTP 字节区间）/ `segment`（清单分片）/ `piece`（BT） |
| startByte / endByte | number | 字节闭区间；segment 类型 BYTERANGE 场景填写，否则 -1 |
| segUrl | string | 分片绝对 URL（segment 专用） |
| downloaded | number | 该 chunk 已写字节数（BT=piece 已收块字节） |
| status | ChunkStatus | `pending / running / done / failed` |
| retryCount | number | 已重试次数（上限 3，§5.10） |
| lastError | string | 最近一次失败简述（日志引用） |

#### 4.4.2 PeerInfo（BT 专属，FR-0403）

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| ip:port | string / number | 对端地址（compact peers 解析结果） |
| peerId | string? | 握手后获得 |
| state | PeerState | `connecting / handshaking / choked / unchoked / downloading / uploading / closed / bad` |
| downloadSpeed | number | 该 peer 实时速度（滑动窗口同源） |
| peerProgress | number | 对端拥有进度百分比（bitfield 统计） |
| isSeeder | boolean | bitfield 全量即视为种子 |

#### 4.4.3 TaskLog（FR-0405）

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| timestamp | number | 毫秒时间戳 |
| level | LogLevel | `info / warn / error` |
| event | LogEvent | `connect / disconnect / redirect / retry / announce / verify / error / quit`（FTP QUIT 记录为 quit，FR-0607） |
| message | string | 脱敏后文本（§9.4） |

内存为 `RingBuffer<TaskLog>` 容量 500；详情页展示与「复制全部日志」取最近 200 条（同时满足 FR-0405 的 200 条保留与 §9.3 的 500 条内存上限）。

### 4.5 ProtocolExt 判别联合

```typescript
export type ProtocolExt =
  | { type: 'http' | 'https'; acceptRanges: boolean; contentLength: number; redirects: number; netFail?: boolean }
  | { type: 'ftp' | 'ftps'; host: string; port: number; restSupported: boolean; sizeKnown: boolean; netFail?: boolean }
  | { type: 'hls'; manifestUrl: string; variantBandwidth: number; doneSegments: number; totalSegments: number;
      cursorIndex: number;   // 当前按序写入的分片序号（FR-0404）
      encrypted: boolean; live: boolean; netFail?: boolean }
  | { type: 'dash'; mpdUrl: string; representationId: string; bandwidth: number; doneSegments: number;
      totalSegments: number; cursorIndex: number; audioOnlyHint: boolean; netFail?: boolean }
  | { type: 'bt'; infoHashHex: string; peerId: string; pieceLength: number; pieceCount: number;
      bitfieldHex: string;      // 本地 piece 位图（hex，持久化，FR-0913）
      trackers: TrackerState[]; // {url, ok, interval, lastAnnounceAt}
      verifying?: boolean;      // 「校验中」子状态
      metadataFromMagnet: boolean; netFail?: boolean }
  | { type: 'ed2k'; serverAddr: string; serverPort: number; linkHash: string; fileSize: number;
      skeletonDone: boolean; experimental: true };  // 恒为 true（FR-1001）
```

### 4.6 序列化 JSON Schema

持久化拆两层键（AD-03），恢复时合并还原。

**键 `task_list`**：任务元数据数组（不含 chunks 明细与 logs，仅含其摘要），JSON 数组：

```jsonc
[
  {
    "v": 1,                       // schema 版本，向前兼容字段升级
    "id": "task_1765947200000_a3f2",
    "url": "https://example.com/file.zip",
    "type": "https",
    "name": "file.zip",
    "savePath": "/data/storage/.../files/Download",
    "totalBytes": 104857600,
    "receivedBytes": 3145728,
    "status": "paused",
    "createdAt": 1765947200000,
    "completedAt": null,
    "errorMsg": null,
    "ext": { "...": "ProtocolExt 对应分支（bitfieldHex/trackers 等含进度摘要）" },
    "chunksDigest": { "count": 8, "done": 2 }   // 明细在 progress 键中
  }
]
```

**键 `progress_{taskId}`**：进度明细对象（5 秒周期写入，FR-1103）：

```jsonc
{
  "v": 1,
  "receivedBytes": 3145728,
  "chunks": [ { "index": 0, "kind": "range", "startByte": 0, "endByte": 13107199,
                "downloaded": 3145728, "status": "running", "retryCount": 0 } ],
  "bitfieldHex": "ff0000...",    // 仅 BT
  "doneSegments": 12, "totalSegments": 60, "cursorIndex": 11   // 仅 HLS/DASH
}
```

**键 `settings`**：四项设置 JSON（FR-1206）；**键 `credentials_{taskId}`**：FTP/FTPS 凭据独立存储（NFR-08，§7.4）。

序列化规则：`v` 版本号恒为对象首字段；未知字段解析时**忽略**（向前兼容）；`progress_{taskId}` 缺失视为无进度（从头下载）；单任务 JSON 异常仅跳过该任务（FR-1107）。

### 4.7 大数与 ID 语义

- 字节数、时间戳均为 number，上限 2^53−1（≈ 9 PB），覆盖 >4 GB 文件场景（FR-1307）；NAPI 返回 int64 由绑定层显式转换；
- 任务 ID 使用「时间戳 + 随机」而非 UUID 库，避免引入三方依赖（NFR-12 体积约束）；
- piece 序号 × piece 长度最大偏移仍 < 2^53，直接 number 运算安全。

---

## 5. 协议模块设计

### 5.1 通用契约：IDownloader 与生命周期状态机

**接口契约**（`protocol/IDownloader.ets`）：

```typescript
export interface IDownloader {
  readonly task: DownloadTask;
  start(): Promise<void>;                       // pending → running（受 TaskEngine 并发闸门控制）
  pause(): Promise<void>;                       // running → paused：终止全部连接、进度保留（FR-0304）
  resume(): Promise<void>;                      // 由 TaskEngine 从断点调度（FR-0305/0306）
  retry(): Promise<void>;                       // failed → pending：重置错误计数、续传（FR-0306）
  destroy(): Promise<void>;                     // 删除任务：关闭连接、清理临时资源（FR-0307）
  on(event: DownloaderEvent, cb: (payload: EventPayload) => void): void;  // 事件注册（§6.4）
}
```

**生命周期状态机**（六协议共用；PlantUML 状态图）：

```plantuml
@startuml
[*] --> pending : 任务创建（FR-0206）
pending --> running : TaskEngine 调度（并发槽位可用）
running --> completed : 全部分段/分片/piece 完成 + 校验通过
running --> failed : 重试超限 / 4xx / 校验失败 / 网络不可用 / 不支持类错误
running --> paused : 用户暂停（FR-0304）/ 长时任务失败降级（NFR-11）
paused --> pending : 用户继续（FR-0305，入调度队列）
failed --> pending : 用户重试（FR-0306）/ 网络恢复自动回置（FR-0312，仅 netFail 类）
completed --> [*] : 记录完成时间（FR-0309）
note right of running
  BT「校验中」= running + ext.verifying（FR-0913）
  五态封闭（FR-0302），细分全部为子状态
end note
@enduml
```

**状态转换条件表**：

| 转换 | 触发条件 | 副作用 |
| --- | --- | --- |
| pending → running | TaskEngine 分配槽位 | 创建/复用连接；进度文件校验（FR-1105） |
| running → paused | pause() / 后台降级 | 全部连接 abort/close；写入进度；速度清零 |
| running → completed | 完成条件（各协议 §5.2~5.7 定义） | 临时文件合并改名（§5.9）；FR-0509/0910 校验 |
| running → failed | 分段重试 3 次超限 / HTTP 4xx / 证书失败 / HLS 加密 / DASH DRM 等 | 保留全部进度（FR-0504）；errorMsg 中文文案 |
| failed → pending | retry() 重置 retryCount / netFail 自动恢复 | 从既有断点续传，不清零（FR-0306） |

### 5.2 HttpDownloader（FR-0501~0510）

**类接口**：

```typescript
export class HttpDownloader implements IDownloader {
  // 探测：HEAD（优先）→ 失败/405 时降级 GET Range: bytes=0-0（206 → 支持 Range，
  // Content-Range 提取总长）；15s 超时（FR-0108 复用）
  probe(): Promise<ProbeResult>;        // {acceptRanges, contentLength, fileName}
  start(): Promise<void>;               // 分段调度
  pause(): Promise<void>;               // 全连接 abort（httpRequest.destroy）
  // 内部方法：planChunks() / runChunk(chunk) / retryChunk(chunk)
}
```

**执行流程**：

```plantuml
@startuml
start
:probe() HEAD / Range 0-0;
if (Accept-Ranges: bytes 或 206?) then (是)
  :分段规划 N = min(每任务并发数, max(1, ceil(size/1MiB)))（FR-0501）;
  :均匀切分 [start,end] 区间，生成 ChunkInfo[]（kind=range）;
  loop 每个分段（受单任务并发闸门）
    :GET Range: bytes=start-(start+downloaded-偏移)（FR-0503/0505）;
    :requestInStream 流式接收，写 .arkspeed_part-{taskId}-{index} 对应偏移;
    if (网络错误 / 5xx?) then (是)
      :仅该分段重试（1s/2s/4s，≤3 次，FR-0504）;
    else (否)
      if (4xx?) then (是)
        :立即 failed，错误含状态码，不重试（FR-0508）;
      endif
    endif
  endloop
else (否)
  :降级单连接顺序下载，不产生分段记录（FR-0502）;
endif
:全部分段完成 → 长度校验 Content-Length（FR-0509）;
:合并 part 文件 → 改名为最终文件（§5.9）;
:completed（FR-0510）;
stop
@enduml
```

**设计要点**：

1. **重定向**：3xx 跟随 ≤ 5 次（FR-0507）；重定向后若目标响应丢失 Range 语义（返回 200），该分段降级为单连接逻辑并重算区间。
2. **证书强校验**（FR-0506）：HTTPS 一律校验证书链（默认行为，无豁免开关），失败 → `failed`，文案「HTTPS 证书校验失败」。
3. **断点续传**：续传请求 `Range: bytes={start+downloaded}-{end}`；响应 206 校验 `Content-Range` 起点与预期一致，不一致（服务器返回 200 全量）则重置该分段 downloaded=0 重来。
4. **内存**（NFR-04）：`requestInStream` 的 `dataReceive` 回调数据直接写文件句柄偏移位置，单连接在途接收缓冲 ≤ 2 MiB（数据事件积压时暂停读、写盘后继续）。
5. **元数据提取**（FR-0107）：文件名优先级 Content-Disposition（含 RFC 5987 `filename*`）→ URL 最后一段 URL 解码 → 「未命名文件」；该逻辑在 HttpMetaParser，probe 时一并复用。

### 5.3 FtpDownloader（FR-0601~0608）

**类接口**：

```typescript
export class FtpDownloader implements IDownloader {
  private ctrl: TCPSocket;              // 控制通道
  private data: TCPSocketConnection;    // 数据通道（PASV 建立）
  // 命令会话：sendCmd/expectReply（带状态码匹配）
  start(): Promise<void>;               // 登录→TYPE I→SIZE→PASV→RETR（§命令序列）
  pause(): Promise<void>;               // ABOR + QUIT（记录日志，FR-0607）
}
```

**命令会话序列**（单数据连接，FR-0608）：

```text
connect(控制通道, host:port)
→ 220                → USER <user>（URL 凭据或 anonymous / anonymous@example.com，FR-0601）
→ 331                → PASS <pass>
→ 230                → TYPE I（二进制，FR-0602）
→ 200                → SIZE <path>          【213 → totalBytes；502/550 → sizeKnown=false，单连接】
→ [FTPS 分支] AUTH TLS → PBSZ 0 → PROT P（FR-0606；握手失败 → failed）
→ PASV               → 227 解析 (h1,h2,h3,h4,p1,p2) 建立数据连接（解析失败 → failed「无法建立数据连接」，FR-0603）
→ [续传且 REST 支持] REST <offset>（FR-0604；502 → 从头下载 + 日志「服务器不支持断点续传」）
→ RETR <path>        → 150/125 开始流式接收写入
→ 226 完成           → QUIT → 221（QUIT 事件写日志，FR-0607）
```

**设计要点**：

1. **FTPS TLS 升级**：控制通道 AUTH TLS 后调用 `TCPSocketConnection.upgradeToTLS()` 升级；数据通道同样经 PBSZ 0 / PROT P 后以 TLS 建立（FR-0606）。
2. **错误区分**（FR-0605）：530 → 「FTP 登录失败，请检查用户名/密码」；550 → 「文件不存在或无权限」，错误码不同（E_PROTO 细分）。
3. **凭据**：来自 URL 的用户名密码仅存 `credentials_{taskId}`（NFR-08），日志输出前脱敏（§9.4）。
4. **无多连接**：FTP 恒为单数据连接，详情页连接区显示「FTP 单连接下载」（FR-0608）。

### 5.4 HlsDownloader（FR-0701~0708）

**类接口**：

```typescript
export class HlsDownloader implements IDownloader {
  // 清单获取复用 @ohos.net.http；解析委托 parser/HlsParser（纯文本解析）
  loadMasterManifest(): Promise<MediaPlaylist>;   // 主清单 → 选带宽最高变体（FR-0701）
  loadMediaManifest(url: string): Promise<Segment[]>;
  start(): Promise<void>;                         // 分片调度（§片池）
  pause(): Promise<void>;                         // 在途分片 abort，已完成分片保留（FR-0707）
}
```

**执行流程**：

1. **清单两级解析**（FR-0701）：含 `#EXT-X-STREAM-INF` → 主清单 → 选 BANDWIDTH 最高变体 → 下载其媒体清单；否则直接按媒体清单处理。前 1024 字节 `#EXTM3U` 检测在 LinkParser 阶段完成（FR-0103）。
2. **前置校验**（不下载任何分片即失败）：
   - 任一分片声明 `#EXT-X-KEY`（METHOD=AES-128 / SAMPLE-AES）→ `failed`「HLS 加密流暂不支持」（FR-0703）；
   - 清单不含 `#EXT-X-ENDLIST`（直播）→ `failed`「暂不支持直播流」（FR-0704）。
3. **分片提取**（FR-0702）：`#EXTINF` 序列化出分片 URL，相对路径基于清单 URL 解析为绝对 URL；`#EXT-X-BYTERANGE` 声明 → 记录 startByte/endByte，下载时携带 Range 头。
4. **分片调度**：并发在途分片数 ≤ 每任务并发连接数（FR-0705）；完成即写 `.arkspeed_part-{taskId}-{index}`（index=清单序号）；按序合并语义见 §5.9。
5. **失败重试**：单分片独立重试 ≤ 3 次（1s/2s/4s，FR-0706），超限 → `failed`，已完成分片文件保留用于续传。
6. **续传**：恢复时按持久化分片状态跳过 `done` 分片（FR-0707）；详情页显示「分片 x/y」与当前分片序号（FR-0708/0404）。

### 5.5 DashDownloader（FR-0801~0806）

**类接口**：

```typescript
export class DashDownloader implements IDownloader {
  loadMpd(): Promise<RepresentationPlan>;   // parser/DashParser 轻量 XML 解析
  buildSegmentUrls(plan: RepresentationPlan): string[];  // SegmentTemplate/SegmentList URL 构造
  start(): Promise<void>; pause(): Promise<void>;
}
```

**设计要点**：

1. **Representation 选择**（FR-0801）：选带宽最高视频 Representation，固定不变（FR-0805）；检测到独立音频 AdaptationSet → UI 提示「音视频分离流暂不支持完整下载，仅下载视频轨」并继续仅下视频轨。
2. **寻址支持**（FR-0802）：
   - SegmentTemplate：支持 `$RepresentationID$`、`$Bandwidth$`、`$Number$`、`$Time$` 标识符替换（Number/Time 按 SegmentTimeline 展开或 duration×count 枚举）；
   - SegmentList：按 `<SegmentURL media=...>` 列表逐一构造；
   - 仅 SegmentBase(indexRange) → `failed`「该 DASH 寻址方式暂不支持」。
3. **DRM 检测**（FR-0804）：MPD 声明 ContentProtection → `failed`「DASH 加密内容暂不支持」，不下载。
4. **调度与合并**：与 HLS 共用分片调度器（并发 ≤ 设置值、按序合并写入，FR-0803）；恢复按分片粒度跳过已完成（FR-0806）；详情页复用 SegProgress 组件（FR-0404）。

### 5.6 BtDownloader（FR-0901~0913）

由三个协作类构成：`BtDownloader`（编排）、`BtPeerSession`（单 peer 会话）、`PieceManager`（piece 调度与校验）。网络 IO：tracker 用 `@ohos.net.http`（GET announce）；peer 用 `@ohos.net.socket` TCPSocket；编解码全部委托 NAPI 内核（§3）。

#### 5.6.1 元数据获取路径

```text
.torrent 文件（FR-0901）──→ NAPI parseTorrentFile → TorrentMeta（解析失败→「种子文件无效」）
磁力链接（FR-0105）──→ MagnetParser
  ├─ 无 HTTP(S) tr= 参数 → failed「磁力链接缺少可用 tracker（本版本不支持 DHT）」
  ├─ 仅 urn:btmh（v2）→ 提示「暂不支持 BitTorrent v2 磁力链接」
  └─ 有 btih + tr → 连接 peer 后经 ut_metadata 扩展（BEP-9）获取元数据（FR-0906）：
        扩展握手（m.ut_metadata 端口声明）→ 分片 request（16 KiB 元数据分片）
        → 拼装 info 字典 → SHA-1 == info_hash 校验 → 60 秒超时 → failed「无法获取种子元数据」
```

#### 5.6.2 tracker 交互（FR-0902~0904/0911）

- **announce**：对每个 HTTP(S) tracker 发送 GET（`info_hash`、`peer_id`、`port`、`uploaded`、`downloaded`、`left`、`compact=1`、`numwant=50`、`event=started`）；响应 `peers` 字段经 NAPI `parseTrackerResponse` 解析 compact peers，去重后入候选池（FR-0903）。
- **失败隔离**（FR-0904）：单 tracker 失败/`failure reason` → 标记不可用 + 记日志，不影响其他 tracker；全部失败且候选池为空 → `failed`。
- **周期 announce**（FR-0911）：按响应 `interval` 定时重发（event 为空）；任务暂停/删除 → 向已成功 tracker 发送 `event=stopped`。

#### 5.6.3 peer 接入与握手（FR-0905）

1. 候选池取出 peer → TCPSocket 连接 → 发送 68 字节握手（NAPI `buildHandshake`：0x13 + `BitTorrent protocol` + 8 字节保留 + info_hash + 本端 peerId，前缀 `-AS0001-` + 12 字符随机）；
2. 对端握手经 `parsePeerHandshake` 解析，`info_hash` 不一致 → 立即断开；
3. 随后互发 bitfield / interested（§5.6.4 消息循环）。

#### 5.6.4 BtPeerSession 消息循环（FR-0908/0909/0912）

```text
TCP 数据流 ──累积缓冲──→ NAPI parsePeerMessage（needMore=true 时保留尾部字节）
  ├─ keepalive        → 重置该 peer 超时计时
  ├─ choke            → 1 秒内停止向该 peer 发新 request（FR-0908，本地 request 队列标记暂停）
  ├─ unchoke          → 恢复 request 发送
  ├─ have             → 更新 peer 位图；本地已完成 piece 不再请求（FR-0909）
  ├─ bitfield         → 更新 peer 位图与 peerProgress（FR-0403 展示）
  ├─ request          → 若本端已 unchoke 对端且任务下载中 → 回 piece 消息上传（FR-0912 互惠）
  ├─ piece            → 写入 piece 缓冲；PieceManager 记账（见 5.6.5）
  ├─ cancel           → 从 request 在途表移除
  └─ 未支持扩展消息    → 忽略，不断开（FR-0908）
```

- **上传互惠边界**（FR-0912）：任务 completed/paused/destroy 后停止全部 piece 响应与上传（本版本不做种）。
- **坏 peer 处理**（FR-0907）：piece SHA-1 校验失败 → 丢弃该 piece 已收数据、来源 peer 记 `bad`、该 piece 重新调度。

#### 5.6.5 PieceManager 调度与校验（FR-0907/0909/0913）

- **块大小**：固定 16 KiB（末块可小于），request 消息 length=16 KiB；
- **稀少度优先**：按各 piece 在 peer 位图中出现次数升序调度（稀少优先，FR-0907）；
- **在途窗口**：单 peer 在途 request ≤ 8 个、全任务在途块总字节 ≤ 16 MiB（NFR-04）；piece 数据先写 `.arkspeed_part-{taskId}-{pieceIndex}`，校验通过后保留待组装；
- **位图维护**：本地 bitfield（hex 存储）随 piece 校验通过置位；「重新校验」（FR-0913）→ 对全部 piece 逐片 SHA-1（NAPI `sha1Hex`，每片 ≤ 16 MiB 上限内）→ 更新位图，期间 `ext.verifying=true` UI 显示「校验中」；
- **组装**（FR-0910）：全 piece 校验通过 → 按 piece 索引顺序拼接；多文件种子按 info path 逐级建目录写文件；padding 属性文件跳过不落盘；完成 → 断开全部 peer、停止上传、`completed`。

### 5.7 Ed2kDownloader（实验性，FR-1001~1007）

**类接口**：

```typescript
export class Ed2kDownloader implements IDownloader {   // 实验性骨架，不实现完整传输
  start(): Promise<void>;   // 最小骨架流程（§三步）
  calcLocalFileHash(path: string): Promise<string>;  // 详情页「计算文件哈希」（FR-1006）
}
```

**骨架流程**（FR-1003，每步写任务日志）：

```text
未配置服务器（FR-1002）→ 保持 pending + 提示「请先配置 eD2k 服务器」
① TCP 连接 server:4661（默认端口；失败/10s 无响应 → failed「eD2k 服务器连接失败（实验性功能）」，FR-1004）
② 发送登录请求（Ed2kFrame.buildLogin：协议版本 + 客户端标识 tag 构造）
③ 发送文件请求 GetFileSources（Ed2kFrame.buildGetFileSource：文件哈希 + 大小）
→ 骨架完成后无法进入传输 → failed「完整 ed2k 文件传输将在后续版本提供（当前为实验性骨架）」（FR-1005）
```

**Ed2kFrame（`protocol/Ed2kFrame.ets`）**：eD2k 协议帧为 `4 字节小端长度 + 1 字节协议标识(0xE3) + 1 字节消息类型 + 负载`；本文件以 DataView 拼装/解析登录（0x01）与 GetFileSource（0x4A）两类消息，标注实验性。

**本地哈希计算**（FR-1006）：流式读取文件（@ohos.file.fs），按 9728000 字节分块调 NAPI `calcEd2kHashBlock`，最后 `calcEd2kHashFinal` 得终哈希；与链接哈希比对一致 → 「哈希匹配」。

**调度**：ed2k 任务与普通任务共用 TaskEngine 并发上限（FR-1007）；UI 卡片与详情页恒显示「实验性」标识（FR-1001）。

### 5.8 链接解析器组（FR-0101~0110，文件 `parser/`）

| 解析器 | 输入 | 输出 | 关键规则 |
| --- | --- | --- | --- |
| LinkParser | 用户输入字符串 | ParseResult（判别联合） | 按 scheme 前缀分发；全不匹配 → 「无法识别的链接，请检查格式」+ 开始按钮禁用（FR-0109） |
| HttpMetaParser | URL | {name, size, acceptRanges} | HEAD→Range 0-0 降级探测；文件名三级提取（FR-0107）；15s 超时 → 可「仍要创建」（FR-0108） |
| MagnetParser | magnet 链接 | {infoHashHex, dn, tr[]} | 40 位 hex 直用；32 位 Base32 → 解码 20 字节 → 40 位 hex 归一显示（FR-0105）；`tr` 去重保序；`dn` URL 解码 |
| Ed2kParser | ed2k 链接 | {name, size, hash} | 严格匹配 `ed2k://|file|<名>|<字节>|<32位hex>|/`，任一段不匹配 → 「ed2k 链接格式错误」（FR-0106） |
| HlsParser | m3u8 文本 | 主清单/媒体清单结构 | 后缀 .m3u8 或前 1024 字节含 `#EXTM3U`（FR-0103）；两级解析见 §5.4 |
| DashParser | MPD 文本 | RepresentationPlan | 后缀 .mpd 或含 `<MPD` 根元素（FR-0104）；§5.5 规则 |

设计约束：解析器全部为**纯同步/纯文本函数**（网络探测除外，收敛在 HttpMetaParser），无副作用，可直接 hypium 单测（§10.2）。

### 5.9 统一断点续传文件布局（NFR-01 / FR-1105）

**临时文件命名**（六协议统一）：

```text
{savePath}/.arkspeed_part-{taskId}-{index}     # HTTP=分段号 / HLS·DASH=分片清单号 / BT=piece 序号
```

**布局与合并策略**：

| 协议 | 写入方式 | 完成动作 |
| --- | --- | --- |
| HTTP（多分段） | 各分段独立 part 文件，按自身偏移写 | 按分段序号顺序拼接 → 最终文件 → 校验长度（FR-0509）→ 改名 |
| HTTP（单连接降级） | 单 part 文件（index=0）顺序写 | 同上（无分段记录，FR-0502） |
| FTP | 单 part 文件顺序写（REST 偏移续传） | 改名为最终文件 |
| HLS / DASH | 分片独立 part 文件（index=清单序号） | 按清单序号顺序拼接（FR-0705/0803）→ 改名 |
| BT | piece 独立 part 文件，SHA-1 通过后保留 | 按 piece 序号拼接；多文件按 path 分发（FR-0910） |

**恢复修正**（FR-1105）：恢复时以 `FileUtil.stat` 实际文件长度修正持久化 `downloaded`（取 `min(记录值, 实际长度)`），修正后才发起续传——保证本地为准、不重复下载（NFR-01）。

**清理**（FR-1106）：删除任务时同步删除全部 `.arkspeed_part-{taskId}-*` 文件与 `progress_{taskId}` 记录。

### 5.10 重试与退避策略总表

| 场景 | 重试范围 | 退避间隔 | 次数上限 | 超限行为 | 需求 |
| --- | --- | --- | --- | --- | --- |
| HTTP 分段网络错误/5xx | 仅失败分段 | 1s → 2s → 4s | 3 | 任务 failed，进度全保留 | FR-0504 |
| HTTP 4xx | 不重试 | — | 0 | 立即 failed（含状态码） | FR-0508 |
| HTTP 重定向 | 计数内自动跟随 | — | ≤5 次 | 超限 failed「重定向次数超限」 | FR-0507 |
| HLS 分片 | 仅失败分片 | 1s → 2s → 4s | 3 | 任务 failed，已完成分片保留 | FR-0706 |
| DASH 分片 | 同 HLS | 1s → 2s → 4s | 3 | 同 HLS | FR-0803/0806 |
| tracker announce | 单 tracker | 按 interval | 不限周期 | 全失败且无 peer → failed | FR-0904 |
| eD2k 服务器 | 不重试（骨架） | — | 0 | 10s 无响应 failed | FR-1004 |
| 网络不可用 | 任务级 | 恢复事件触发 | — | 自动回置 pending 续传 | FR-0312 |

退避实现统一封装于 TaskEngine 提供的 `scheduleRetry(chunk, cb)` 工具，各 Downloader 复用，保证行为一致。

---

## 6. 并发与调度

### 6.1 TaskEngine 全局调度（NFR-03 / FR-1203 / FR-1007）

```typescript
export class TaskEngine {
  private runningTasks: Map<string, IDownloader>;   // 状态为 running 的任务
  private queue: DownloadTask[];                    // pending 队列（FIFO）
  maxConcurrentTasks(): number;                     // 设置值（默认 3，范围 1-10，FR-1201）
  submit(task: DownloadTask): void;                 // 入队 + 尝试调度
  pause(taskId: string) / resume(taskId: string) / retry(taskId: string) / remove(taskId: string, withFile: boolean): void;
  applyConcurrencyChange(): void;                   // FR-1203：上限调小时收缩
}
```

- **调度规则**：队列 FIFO；槽位空闲即取队首 pending 任务 start；手动「继续/重试」的任务直接入队（与新建任务同优先级，创建时间序天然成立）。
- **上限收缩**（FR-1203）：设置调小后，按 createdAt 升序保留最早的 N 个运行任务，其余运行中任务强制 pause（连接关闭、进度保留、状态转 pending）。
- **ed2k 一视同仁**：ed2k 任务占用与其他任务相同的槽位（FR-1007）。
- **兜底**：downloader 异常抛出未被捕获时由 TaskEngine catch → 任务 failed（含中文文案），引擎本身不崩溃（NFR-09）。

### 6.2 单任务并发控制（NFR-03 / NFR-04）

| 参数 | 默认值 | 范围 | 生效规则 | 需求 |
| --- | --- | --- | --- | --- |
| 每任务并发连接数（perTaskConcurrency） | **4** | 1–16 | 新任务即时生效；运行中任务在下次暂停-继续后应用新值（FR-1202） | FR-1202 |
| 同时进行任务数上限 | 3 | 1–10 | 即时生效（§6.1 收缩逻辑） | FR-1201/1203 |

> **备注（开放问题 OP-01）**：需求规格 FR-1201 记录每任务并发连接数出厂默认为 8，本设计按已确认技术决策取 **4** 作为出厂默认；两者差异已在 §11 开放问题列出，最终以产品确认结果为准（常量集中定义于 `SettingsStore.DEFAULT_PER_TASK_CONCURRENCY`，一处可改）。

**闸门实现**：每任务一个内部信号量（计数 = perTaskConcurrency），分段/分片/peer 请求执行前 acquire、完成 finally release；活跃连接数在任何时刻 ≤ 设置值（NFR-03 实测口径：详情页活跃连接计数）。

**内存上限控制**（NFR-04）：单连接在途接收缓冲 ≤ 2 MiB（写盘背压暂停接收）；BT 在途块总量 ≤ 16 MiB（§5.6.5）；3 任务 × 8 连接 × 2 MiB ≈ 48 MiB 缓冲峰值，加上运行时余量满足 ≤ 350 MB 约束。

### 6.3 速度统计（NFR-10 / FR-0303 / FR-0401）

```typescript
export class SpeedMeter {
  sample(receivedBytes: number): void;    // 每 1s 采样一次字节差值
  currentBps(): number;                   // 最近 3 个样本加权平均（指数平滑 α=0.5）
}
```

- 每任务一个 SpeedMeter，1 秒定时采样（滑动窗口），满足 FR-0303 ≤1s 刷新与 NFR-10 ±15% 精度；
- 显示换算（FormatUtil）：`< 1024 KB/s` 显示 KB/s 整数；`≥ 1024 KB/s` 显示 MB/s 保留 1 位小数（FR-0303）；
- 平均速度（FR-0401）= receivedBytes / 有效下载时长（剔除暂停期）；
- 未知大小任务仅显示已下载量与速度（FR-0301）。

### 6.4 事件通知机制（EventBus，AD-02）

```typescript
export enum TaskEvent {
  TASK_CREATED / TASK_STATUS_CHANGED / TASK_PROGRESS /   // 列表刷新（≤1s）
  TASK_LOG_APPEND /                                       // 详情日志（≤2s，FR-0405）
  TASK_CHUNKS_UPDATED / TASK_PEERS_UPDATED /              // 详情分段/peer 区
  NETWORK_CHANGED / SETTINGS_CHANGED / TASK_COMPLETED
}
export class EventBus {
  on(event: TaskEvent, cb: (payload: object) => void): Unsubscribe;   // 类型化回调注册
  emit(event: TaskEvent, payload: object): void;                      // 同步派发
}
```

- **选型理由**：单线程事件循环下同步回调零序列化开销、编译期类型检查、hypium 可直接断言（AD-02）；Emitter 不引入。
- **节流约定**：进度类事件 emit 侧 ≤1s 节流（FR-0303）；日志类 ≤2s 聚合（FR-0405）。
- **内存安全**（NFR-09）：页面销毁必须 Unsubscribe（§8.6 统一处理），避免悬挂回调。

### 6.5 网络监测（FR-0312）

```typescript
export class NetworkMonitor {
  start(): void;   // @ohos.net.connection.createNetConnection 注册 on(netAvailable/netLost)
  isAvailable(): boolean;
}
```

- 检测到网络不可用 → TaskEngine 将 running 任务转 `failed`（`ext.netFail=true`，errorMsg「网络不可用」）；
- 恢复 → 仅将 `netFail=true` 的失败任务批量回置 pending 入队续传（FR-0312，与手动失败区分）。

### 6.6 后台长时任务（NFR-11）

```typescript
export class BackgroundKeeper {
  acquire(): Promise<void>;   // backgroundTaskManager.startContinuousTask（DATA_TRANSFER 模式）
  release(): void;            // 前台 / 无运行任务时释放
}
```

- 申请时机：应用退至后台且存在 running 任务；
- 申请失败 → 全部 running 任务 pause，回前台时自动入队续传（FR-0305 路径）；
- 与 UI 无直接耦合，经 EventBus 上报后台降级事件。

---

## 7. 持久化设计

### 7.1 Preferences 键规划（FR-1101~1106 / FR-1206 / NFR-08）

| 键 | 内容 | 写入时机 | 需求 |
| --- | --- | --- | --- |
| `task_list` | 任务元数据 JSON 数组（§4.6） | 创建即时 + 状态变更节流 1s + 退出 flush | FR-1101/1102 |
| `progress_{taskId}` | 进度明细 JSON（chunks/bitfield 等，§4.6） | 5 秒周期定时器 | FR-1103 |
| `settings` | {perTaskConcurrency, maxConcurrentTasks, defaultSavePath, speedLimitKb} | 修改即时写入 | FR-1206 |
| `credentials_{taskId}` | FTP/FTPS 凭据 {user, pass}，独立于 task_list | 任务创建时 | NFR-08 |
| `seedling_flags` | 一次性提示标记（数据损坏提示已展示等） | 按需 | FR-1107 |

统一使用 @ohos.data.preferences 单实例（context 为 AbilityStage 级）；全部写入经 TaskStore 统一收口，协议层禁止直接读写（§1.2）。

### 7.2 写入时机与节流策略

1. **状态变更**：status 变更后由 TaskStore 防抖合并，1 秒内落盘（FR-1102）；高频变更（1s 内多次）只写最终值。
2. **进度持久化**：下载期间 5 秒定时器批量写入对应 `progress_{taskId}`（FR-1103），异常退出丢失上限 = 最近 5 秒增量。
3. **退出强制 flush**：EntryAbility `onDestroy` / `onBackground` 时同步 `preferences.flush()`（等待完成），保证暂停/退出场景进度完整。
4. **删除清理**（FR-1106）：删除任务 → 删除 `task_list` 条目 + `progress_{taskId}` + `credentials_{taskId}` + 本地 part 文件。
5. **日志不持久化**：TaskLog 仅内存环形缓冲（§9.3），重启后日志区从空开始（恢复流程产生新日志）。

### 7.3 恢复流程（FR-1104 / FR-1105 / FR-1107 / NFR-02）

```plantuml
@startuml
start
:EntryAbility.onCreate;
:TaskStore.loadAll() 同步读取 task_list;
if (JSON 解析失败?) then (是)
  :跳过损坏记录 + 一次性提示「检测到任务数据异常，部分任务可能丢失」（FR-1107）;
  :保证不崩溃、正常启动;
endif
:逐条还原 DownloadTask（含 protocolExt / 位图等）;
:状态映射:
  completed → completed
  paused → paused
  running / pending → pending（自动入调度队列，FR-1104）
  failed → failed（保留原错误信息）;
:HTTP/HLS/DASH 任务 → 以本地 part 文件实际长度修正持久化偏移（FR-1105，惰性：任务启动时修正）;
:TaskEngine.submit 全部 pending 任务;
:UI 3 秒内渲染列表（元数据同步加载，偏移修正惰性执行不阻塞，NFR-02）;
stop
@enduml
```

- **性能设计**（NFR-02）：恢复路径只做「读 Preferences + 对象重建 + 入队」，偏移修正（文件 stat）延后到各任务 start 时执行，200 条任务规模下远低于 3 秒上限。
- **恢复后自动续传**：pending 任务由 §6.1 调度（并发上限内立即启动）。

### 7.4 凭据与安全（NFR-08）

- FTP/FTPS 凭据存独立键 `credentials_{taskId}`（本地 Preferences），不进 task_list JSON 的展示路径；删除任务时同步清除；
- **日志与 UI 脱敏**：任何日志/详情页展示 URL 前，`user:pass@` 段替换为 `***@`；TaskLog.message 写入前经 `FormatUtil.sanitize(url)` 统一脱敏；
- HTTPS 全量强制证书校验，无豁免开关（FR-0506）；
- Preferences 为应用沙箱内私有存储，满足「仅保存在本地」要求。

---

## 8. UI 设计

### 8.1 页面与路由总览

| 路由（main_pages.json） | 页面文件 | 入参（router params） | 需求 |
| --- | --- | --- | --- |
| pages/Index | Index.ets | 分享链接可选（`sharedUrl`） | FR-0209/0301 |
| pages/NewTaskPage | NewTaskPage.ets | {sharedUrl?: string} | FR-0201~0210 |
| pages/TaskDetailPage | TaskDetailPage.ets | {taskId: string} | FR-0401~0407 |
| pages/SettingsPage | SettingsPage.ets | 无（Tab 内嵌 + 可独立路由） | FR-1201~1206 |

- 路由方式：`router.pushUrl({ url: 'pages/NewTaskPage', params: { taskId } })`，目标页 `router.getParams()` 取参；
- 分享接收：module.json5 filter（`ohos.want.action.sendData` / text/plain）→ EntryAbility `onCreate/onNewWant` 提取 sharedText → 路由 NewTaskPage 并传参 → 页面自动填入 + 自动解析一次（FR-0209/0110）。

### 8.2 Index（首页，FR-0301~0312）

```text
┌──────────────────────────────┐
│ Tabs                         │
│ ├─ TabContent[任务]           │
│ │   ├─ FilterBar（全部/下载中/│
│ │   │   已完成/失败/暂停，     │      FR-0310：筛选仅改显示不改数据
│ │   │   复选单选 Chips）       │
│ │   ├─ List{ TaskCard }       │      按创建时间倒序（FR-0301）
│ │   │    ├─ 名称 / 类型标识图标 │      ic_type_*.svg；ed2k 加「实验性」角标（FR-1001）
│ │   │    ├─ 状态 + 进度条       │      running 状态进度条
│ │   │    ├─ 已下载/总大小       │      totalBytes=-1 → 仅显示已下载量（FR-0301）
│ │   │    ├─ 速度 / 剩余时间     │      SpeedMeter ≤1s 刷新（FR-0303）
│ │   │    └─ 操作按钮组          │      按 FR-0311 状态→操作映射，仅显示合法操作
│ │   ├─ 多选模式（长按进入）      │      批量暂停/继续/删除（删除二次确认，FR-0308）
│ │   └─ FAB「新建任务」          │      → router.pushUrl(NewTaskPage)（FR-0201）
│ └─ TabContent[设置]            │      内嵌 SettingsPage（FR-1201）
└──────────────────────────────┘
```

**数据绑定方式**：

- `@State taskList: DownloadTask[]` —— EventBus `TASK_STATUS_CHANGED/TASK_PROGRESS` 订阅驱动更新；速度类字段由 1s 定时器统一刷新视图（FR-0303 ≤1s）；
- 筛选状态 `@State filter: TaskStatus | 'all'`，computed 过滤显示列表，不修改任务数据（FR-0310）；
- 任务操作按钮 → 调用 AppContext.engine 对应方法（§6.1），先本地乐观更新状态再等事件回推，保证 ≤200ms 反馈（NFR-06）；
- 删除/批量删除 → ConfirmDialog（「仅删除任务」/「删除任务并删除文件」，FR-0307/0308）。

### 8.3 NewTaskPage（FR-0201~0210）

```text
┌──────────────────────────────┐
│ [输入框 + 粘贴按钮]  [解析按钮]   │  粘贴：@ohos.pasteboard 取文本并自动解析一次（FR-0110）
│ 解析提示区（红色错误文案）        │  「无法识别的链接，请检查格式」（FR-0109）
│                              │  「ed2k 链接格式错误」（FR-0106）
│ 元数据展示区（解析成功时）        │  类型标识 / 文件名 / 大小（未知→「未知大小」）/ 保存目录
│   ├─ 文件名编辑行               │  含 / \ 空字符 → 「文件名包含非法字符」禁止创建（FR-0203）
│   ├─ 保存目录选择器             │  默认与授权目录列表 + 回显（FR-0204）；未选→回落（FR-0205）
│   └─ [实验性] 标识（ed2k）       │  醒目展示（FR-0202）
│ 解析超时区（15s）               │  「解析超时」+ [仍要创建]（FR-0108）
│ [开始下载]（禁用态置灰）         │  禁用时点击 → 「请先解析有效链接」（FR-0208）
└──────────────────────────────┘
```

**状态与流程**：

- `@State input / parseState(Idle|Parsing|Ok|Timeout|Invalid) / parseResult / fileName / saveDir`；
- 解析成功 → 开启「开始下载」（FR-0208 反向条件）；点击开始 → `PathPlanner.plan(name, saveDir)`（同名追加 `name(1).ext`，FR-0207）→ `TaskEngine.submit` → router.back 回首页，新任务置顶显示（FR-0206）；
- 取消/返回 → 取消未完成解析（HttpMetaParser 的 AbortController 语义）且不产生任务记录（FR-0210）；
- 目录选择：DocumentViewPicker（FOLDER 模式）获取用户授权目录 + 应用沙箱默认 Download 目录列表（FR-0204/0205）。

### 8.4 TaskDetailPage（FR-0401~0407）

```text
┌──────────────────────────────┐
│ 基本信息：完整链接（脱敏）/保存路径/│
│ 创建时间/总大小/已下载/平均速度/状态 │  FR-0401
├─ 协议详情区（按 type 切换）       │
│   http/https → ChunkList        │  每分段字节区间 + 分段百分比；无活跃 → 「暂无活跃连接」（FR-0402）
│   bt         → PeerList         │  peer 总数/活跃列表（IP:端口/速度/进度）+ piece 比例 128/1024（FR-0403）
│               └─ [重新校验] 按钮  │  verifying 期间显示「校验中」（FR-0913）
│   hls/dash   → SegProgress      │  「分片 x/y」+ 当前分片序号（FR-0404/0708）
│   ed2k       → 实验性提示条       │  顶部醒目（FR-0407）+ [计算文件哈希]（FR-1006）
├─ LogPanel（运行日志）             │  ≤2s 追加、展示最近 200 条、[复制全部日志]（FR-0405）
├─ 操作按钮（按状态，同 FR-0311）    │
│ └─ 已完成 → [分享文件]           │  调起系统分享面板（FR-0406）
└──────────────────────────────┘
```

**数据绑定**：`@State task: DownloadTask`；进入页面按 taskId 从 engine 取任务对象；`TASK_CHUNKS_UPDATED/PEERS_UPDATED/LOG_APPEND` 事件按 taskId 过滤驱动局部刷新（≤2s 节流）；离开页面 Unsubscribe。

### 8.5 SettingsPage（FR-1201~1206）

| 设置项 | 控件 | 校验与生效 |
| --- | --- | --- |
| 每任务并发连接数 | 步进器/数字输入 | 越界（非 1–16）拒绝保存并提示（FR-1202） |
| 同时进行任务数上限 | 步进器 | 1–10；调小触发 §6.1 收缩（FR-1203） |
| 默认保存路径 | 目录选择行（DocumentViewPicker） | 持久化 + 新任务默认值（FR-1204） |
| 全局限速（KB/s） | 数字输入 | 保存但标注「该设置暂未生效」（FR-1205） |

- `@Provide settings`（Tab 内嵌共享）+ SettingsStore 落盘（FR-1206）；
- 每项修改即时写 Preferences（§7.1），下次冷启动保持。

### 8.6 状态绑定与刷新策略汇总（NFR-06）

| 策略 | 实现 |
| --- | --- |
| 200ms 反馈 | 操作按钮点击 → 引擎方法同步返回已受理 → 本地乐观更新 @State，事件回推兜底 |
| 1s 周期刷新 | 首页速度/进度由统一 1s 定时器触发视图更新（FR-0303） |
| 2s 日志追加 | 详情页 LogPanel 订阅聚合事件（FR-0405） |
| 订阅释放 | 页面 `aboutToDisappear` 统一 Unsubscribe（防泄漏，NFR-09） |
| 禁用反馈 | 禁用按钮点击 → promptAction.showToast 提示（FR-0208） |

---

## 9. 错误处理与日志

### 9.1 统一错误码体系

**应用层错误码**（`model/ErrorCodes.ets`，贯穿协议层与应用层）：

```typescript
export enum AppErrCode {
  E_PARSE = 1001,        // 链接/清单/种子解析失败
  E_NET = 2001,          // 网络错误（连接失败/超时/中断）
  E_NET_UNAVAILABLE = 2002, // 网络不可用（FR-0312 专属标记）
  E_HTTP_STATUS = 2003,  // 4xx/5xx 响应（携带状态码）
  E_REDIRECT = 2004,     // 重定向超限
  E_SSL = 2005,          // HTTPS 证书校验失败
  E_FILE = 3001,         // 文件 IO 错误（创建/写入/合并失败）
  E_SIZE_CHECK = 3002,   // 文件大小校验失败（FR-0509）
  E_PROTO = 4001,        // 协议错误（FTP 530/550、PASV 解析、BT 握手不符等）
  E_UNSUPPORTED = 4002,  // 不支持类（HLS 加密/DASH DRM/直播流/SegmentBase/BT v2/无 tracker）
  E_TIMEOUT = 5001,      // 超时（解析 15s/eD2k 10s/BT 元数据 60s）
  E_CANCELLED = 5002,    // 用户取消（FR-0210，静默处理）
  E_INTERNAL = 9001,     // 内部错误（兜底）
}
```

**错误对象**：`AppError { code: AppErrCode; message: string; cause?: string }`——`message` 恒为用户可读中文文案；`cause` 仅入任务日志（不展示给用户，NFR-05 不暴露堆栈）。

**NAPI 错误码桥接**：`NativeErrCode`（§3.3）→ `AppErrCode` 映射集中在 NativeBridge（§3.6），三层语义一致。

### 9.2 中文错误文案映射表（节选核心，全量落在 string.json）

| 错误码 | 触发场景 | 用户文案 | 需求 |
| --- | --- | --- | --- |
| E_PARSE | 链接无法识别 | 无法识别的链接，请检查格式 | FR-0109 |
| E_PARSE | ed2k 格式不匹配 | ed2k 链接格式错误 | FR-0106 |
| E_PARSE | .torrent 非法 | 种子文件无效 | FR-0901 |
| E_PARSE | 磁力无 HTTP tracker | 磁力链接缺少可用 tracker（本版本不支持 DHT） | FR-0902 |
| E_PARSE | btmh 磁力 | 暂不支持 BitTorrent v2 磁力链接 | FR-0902 |
| E_TIMEOUT | 元数据请求 15s | 解析超时（提供「仍要创建」） | FR-0108 |
| E_SSL | 证书校验失败 | HTTPS 证书校验失败 | FR-0506 |
| E_REDIRECT | 重定向 > 5 次 | 重定向次数超限 | FR-0507 |
| E_HTTP_STATUS | 4xx/5xx | 服务器错误（HTTP {状态码}） | FR-0508 |
| E_SIZE_CHECK | 长度不一致 | 文件大小校验失败 | FR-0509 |
| E_PROTO | FTP 530 | FTP 登录失败，请检查用户名/密码 | FR-0605 |
| E_PROTO | FTP 550 | 文件不存在或无权限 | FR-0605 |
| E_PROTO | PASV 失败 | 无法建立数据连接 | FR-0603 |
| E_PROTO | FTPS TLS 失败 | FTPS 安全连接建立失败 | FR-0606 |
| E_UNSUPPORTED | HLS 加密 | HLS 加密流暂不支持 | FR-0703 |
| E_UNSUPPORTED | 直播流 | 暂不支持直播流 | FR-0704 |
| E_UNSUPPORTED | DASH DRM | DASH 加密内容暂不支持 | FR-0804 |
| E_UNSUPPORTED | SegmentBase | 该 DASH 寻址方式暂不支持 | FR-0802 |
| E_TIMEOUT | BT 元数据 60s | 无法获取种子元数据 | FR-0906 |
| E_TIMEOUT | eD2k 10s | eD2k 服务器连接失败（实验性功能） | FR-1004 |
| E_PROTO | ed2k 骨架终止 | 完整 ed2k 文件传输将在后续版本提供（当前为实验性骨架） | FR-1005 |
| E_NET_UNAVAILABLE | 断网 | 网络不可用 | FR-0312 |
| E_FILE | 名非法字符 | 文件名包含非法字符 | FR-0203 |

规则：所有 failed 任务 UI 仅显示 message（含类别语境），原始错误细节只进 TaskLog（NFR-05）。

### 9.3 TaskLog 环形缓冲（FR-0405）

- **内存结构**：`RingBuffer<TaskLog>`（`core/RingBuffer.ets`，泛型），容量 **500** 条；写满后新条目覆盖最旧条目，O(1) 追加、无搬移；
- **UI 截取**：详情页展示与「复制全部日志」读取最近 **200** 条（兼容 FR-0405 的保留要求并预留 2.5 倍调试余量）；
- **写入点**：连接建立/断开、重试、错误事件（FR-0405 必选），以及 FTP QUIT（FR-0607）、announce 成败（FR-0904）、ed2k 骨架步骤（FR-1003）；
- **追加节流**：经 EventBus 聚合 ≤2s 批量通知 UI（§6.4）；
- **不持久化**：日志仅内存态，重启后清空（§7.2），避免 Preferences 膨胀。

### 9.4 脱敏与稳定性防护（NFR-08 / NFR-09）

- **URL 脱敏**：`FormatUtil.sanitize(url)` 将 `scheme://user:pass@host` 中凭据替换为 `***`；所有日志与详情展示经此函数；
- **日志不落盘密码**：TaskLog.message 写入前强制过 sanitize（防止 FTP 命令回显类日志泄露，FR-0607 场景）；
- **兜底防护**：TaskEngine 顶层 try/catch 所有 downloader 异常 → 归一化为 `E_INTERNAL` 任务失败，进程不崩溃；NAPI 层任何异常（§3.4）以错误对象返回不崩溃（FR-1306）；
- **内存防护**：RingBuffer 固定容量、接收缓冲上限（§6.2）、BT 在途块上限（§5.6.5）三处兜底，支撑 8 小时长稳（NFR-09）。

---

## 10. 测试设计

### 10.1 测试分层与工具

| 层级 | 框架/工具 | 运行位置 | 覆盖对象 |
| --- | --- | --- | --- |
| C++ 纯函数单测 | 自研断言 harness（`test_main.cpp`：CHECK 宏 + 失败计数 + 非 0 退出码，无三方依赖） | host（CMake 目标 `arktspeed_test`） | core/ 全部算法 |
| ArkTS 本地单测 | @ohos/hypium（`entry/src/test/`） | 本地 / DevEco | 解析器、格式化工具（纯函数） |
| 设备侧测试 | @ohos/hypium + AbilityDelegator（`entry/src/ohosTest/`） | 真机/模拟器 | 调度并发、持久化恢复、NAPI 冒烟 |
| 手工验收 | 需求验收摘要表（requirements.md §7） | 真机 | FR/NFR 全量验收 |

### 10.2 ArkTS hypium 单测用例表

#### 10.2.1 LinkParser.test.ets（FR-0101~0109）

| 用例 | 输入 | 断言 |
| --- | --- | --- |
| TC-L01 | `http://example.com/file.zip` | type=http，显示「HTTP(S)」（FR-0101） |
| TC-L02 | `ftp://host:2121/dir/a.zip` | type=ftp，port=2121，path=/dir/a.zip（FR-0102） |
| TC-L03 | `ftp://host/a.zip` | port 默认 21（FR-0102） |
| TC-L04 | `ftps://host/a.zip` | port 默认 990（FR-0102） |
| TC-L05 | `https://host/live/index.m3u8` | type=hls（后缀规则，FR-0103） |
| TC-L06 | `https://host/v/manifest.mpd` | type=dash（后缀规则，FR-0104） |
| TC-L07 | `ed2k://|file|a.bin|1024|<32位hex>|/` | 解析出 name=a.bin、size=1024、hash（FR-0106） |
| TC-L08 | `ed2k://|file|a.bin|abc|<32位hex>|/` | 错误文案「ed2k 链接格式错误」（FR-0106） |
| TC-L09 | `hello world` | 未知类型 + 「无法识别的链接，请检查格式」+ 开始按钮禁用（FR-0109） |
| TC-L10 | 磁力链接（见 10.2.2） | 分发到 MagnetParser |

#### 10.2.2 MagnetParser.test.ets（FR-0105）

| 用例 | 输入 | 断言 |
| --- | --- | --- |
| TC-M01 | `magnet:?xt=urn:btih:<40位hex>&dn=name&tr=a&tr=b&tr=a` | infoHashHex 原样；dn=name；tr=[a,b]（去重保序） |
| TC-M02 | xt=`AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA`（32×A） | 归一 hex = `0000000000000000000000000000000000000000`（40 个 0） |
| TC-M03 | xt=`AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB`（31×A+B） | 归一 hex = `0000000000000000000000000000000000000001` |
| TC-M04 | dn 含 URL 编码（如 `%20`） | 解码显示空格 |
| TC-M05 | 仅 `urn:btmh` 无 btih | 错误「暂不支持 BitTorrent v2 磁力链接」 |
| TC-M06 | 无任何 `tr=` | 可解析但标记「无 tracker」（任务创建即失败，FR-0902） |

#### 10.2.3 HlsParser.test.ets（FR-0701~0704 检测部分）

| 用例 | 输入 | 断言 |
| --- | --- | --- |
| TC-H01 | 含 `#EXT-X-STREAM-INF`（BANDWIDTH 800k/2000k 两变体） | 判定主清单，选中 2000k 变体（FR-0701） |
| TC-H02 | 媒体清单 3 个 `#EXTINF` + 相对路径 | 3 个分片，相对 URL 基于清单 URL 转绝对（FR-0702） |
| TC-H03 | 分片带 `#EXT-X-BYTERANGE:1000@2000` | startByte=2000、endByte=2999（FR-0702） |
| TC-H04 | `#EXT-X-KEY:METHOD=AES-128` | encrypted=true → 任务失败「HLS 加密流暂不支持」（FR-0703） |
| TC-H05 | 无 `#EXT-X-ENDLIST` | live=true → 任务失败「暂不支持直播流」（FR-0704） |
| TC-H06 | 前缀含 `#EXTM3U`（无 .m3u8 后缀） | 判定 HLS（内容规则，FR-0103） |

#### 10.2.4 Ed2kParser.test.ets（FR-0106）

| 用例 | 输入 | 断言 |
| --- | --- | --- |
| TC-E01 | `ed2k://|file|name.bin|2048|D5A34F2A5BB1C7D3A1B4E2F6C8A9B0C1|/` | name/size/hash 三字段正确 |
| TC-E02 | 大小段非数字 | 「ed2k 链接格式错误」 |
| TC-E03 | 哈希段 31 位 hex | 「ed2k 链接格式错误」 |
| TC-E04 | 缺少末尾 `|/` | 「ed2k 链接格式错误」 |
| TC-E05 | 名称含 `\|` 竖线 | 「ed2k 链接格式错误」 |

#### 10.2.5 FormatUtil.test.ets（FR-0303/0207/0301/0405 展示规则）

| 用例 | 输入 | 断言 |
| --- | --- | --- |
| TC-F01 | speedBps 使 KB/s=512 | 显示 `512 KB/s` |
| TC-F02 | speedBps 使 KB/s=2048 | 显示 `2.0 MB/s`（≥1024 换算保留 1 位小数，FR-0303） |
| TC-F03 | 字节 1536 | 显示 `1.5 KB` |
| TC-F04 | 剩余时间 3661s | `1小时1分1秒` 格式 |
| TC-F05 | `ftp://user:pass@host/f` | sanitize → `ftp://***@host/f`（NFR-08） |
| TC-F06 | 同名 `a.zip` 已存在 | 规划 `a(1).zip`；再存在 → `a(2).zip`（FR-0207） |
| TC-F07 | 非法名 `a/b.zip` | 判定非法 → 「文件名包含非法字符」（FR-0203） |

### 10.3 C++ 纯函数测试用例表（host，`cpp/test/`）

#### 10.3.1 test_sha1_md4.cpp — SHA-1 / MD4 / eD2k 标准向量

| 用例 | 输入 | 期望断言值 |
| --- | --- | --- |
| TC-C01 | SHA-1("abc") | `a9993e364706816aba3e25717850c26c9cd0d89d`（FR-1302） |
| TC-C02 | SHA-1("") | `da39a3ee5e6b4b0d3255bfef95601890afd80709` |
| TC-C03 | SHA-1("The quick brown fox jumps over the lazy dog") | `2fd4e1c67a2d28fced849ee1bb76e7391b93eb12` |
| TC-C04 | SHA-1 边界（输入恰 64 字节 / 55 字节 padding 边界 / 16 MiB 上限） | 与系统工具 sha1sum 输出比对一致 |
| TC-C05 | MD4("") | `31d6cfe0d16ae931b73c59d7e0c089c0`（FR-1303） |
| TC-C06 | MD4("a") | `bde52cb31de33e46245e05fbdbd6fb24`（RFC 1320） |
| TC-C07 | MD4("abc") | `a448017aaf21d8525fc10ae01aa6ff4d`（RFC 1320） |
| TC-C08 | MD4("message digest") | `d9130a1376e9c3fc7784fe830c0e3cba`（RFC 1320） |
| TC-C09 | MD4("abcdefghijklmnopqrstuvwxyz") | `d79e1c308aa5bbcdeea8ed63df412da9`（RFC 1320） |
| TC-C10 | MD4(0..9 十字符 ×8 串) | `e33b4ddc9c38ed2fdf9b34294a07486f`（RFC 1320） |
| TC-C11 | eD2k：空文件（0 块） | `31d6cfe0d16ae931b73c59d7e0c089c0`（FR-1303） |
| TC-C12 | eD2k：单块文件（内容 "abc"，< 9728000 字节） | 终哈希 = MD4("abc") = `a448017aaf21d8525fc10ae01aa6ff4d`（单块性质） |
| TC-C13 | eD2k：两块文件（b1+b2） | 终哈希 = MD4(concat(MD4(b1), MD4(b2)))，测试内先算块哈希再按算法性质断言自洽 |
| TC-C14 | eD2k：文件大小恰为 9728000 整数倍 | 与 aMule 参考实现对齐（含末尾空块兼容行为，见 §11 R-06） |
| TC-C15 | calcEd2kHashBlock 输入 > 9728000 | 返回 `E_INVALID_ARG`（分块职责在 ArkTS） |

#### 10.3.2 test_bencode.cpp

| 用例 | 输入 | 期望断言 |
| --- | --- | --- |
| TC-B01 | `4:spam` | 字符串 "spam" |
| TC-B02 | `i42e` / `i-42e` | 整数 42 / -42 |
| TC-B03 | `l4:spami42ee` | 列表 ["spam", 42] |
| TC-B04 | `d3:bar4:spam3:fooi42ee` | 字典 {bar:"spam", foo:42} |
| TC-B05 | `4:spa` | `E_TRUNCATED`（FR-1301 区分） |
| TC-B06 | `i4 2e` / `d4:inf` | `E_FORMAT`（FR-1301 区分） |
| TC-B07 | encodeBencode({foo:42}) | 输出 `d3:fooi42ee`（往返一致：parse(encode(x))==x） |

#### 10.3.3 test_url.cpp

| 用例 | 输入 | 期望断言 |
| --- | --- | --- |
| TC-U01 | `ftp://user:pass@h.com:2121/d/f.zip` | host=h.com、port=2121、user/pass 提取（FR-0102） |
| TC-U02 | `ftp://h.com/d/f.zip` | port 默认 21 |
| TC-U03 | `ftps://h.com/d/f.zip` | port 默认 990 |
| TC-U04 | `https://e.com/a%20b.mp4?x=1` | path 解码 `/a b.mp4`、query 保留 |
| TC-U05 | `http://[2001:db8::1]:8080/f` | IPv6 host 解析 |
| TC-U06 | `::::not-a-url` | `E_FORMAT` |

#### 10.3.4 test_peer_wire.cpp — 握手 / 消息编解码 / compact peers / torrent

| 用例 | 输入 | 期望断言 |
| --- | --- | --- |
| TC-P01 | buildHandshake(infoHashHex=40×'0', peerId=`-AS0001-0123456789ab`) | 总长 68 字节；首字节 0x13；[1..19]="BitTorrent protocol"；[27..46]=info_hash 字节；[47..66]=peerId（FR-0905） |
| TC-P02 | parsePeerHandshake(TC-P01 输出) | 回读 infoHashHex/peerId 与输入一致 |
| TC-P03 | parsePeerHandshake（协议串错误） | `E_FORMAT` |
| TC-P04 | buildPeerMessage 十类消息遍历 | 长度前缀 = 1+payload 长度（keepalive=0）；id 正确：choke=0/unchoke=1/interested=2/not_interested=3/have=4/bitfield=5/request=6/piece=7/cancel=8（FR-1304/0908） |
| TC-P05 | buildPeerMessage(request, piece=1, begin=16384, length=16384) | 字节流 `00 00 00 0D 06 00 00 00 01 00 00 40 00 00 00 40 00` |
| TC-P06 | parsePeerMessage(`00 00 00 00`) | keepalive 一条（4 字节全 0 长度前缀） |
| TC-P07 | parsePeerMessage（含 2 条消息 + 5 字节残尾） | messages=2 条、consumedBytes 精确、needMore=true（FR-1304） |
| TC-P08 | parsePeerMessage（长度前缀 > 128 KiB，如 `00 1F 00 00`） | `E_LENGTH_LIMIT`（FR-1304） |
| TC-P09 | parseTrackerResponse(`7F 00 00 01 1F 90`) | [{ip:"127.0.0.1", port:8080}]（FR-1305） |
| TC-P10 | parseTrackerResponse（18n 字节） | IPv6 解析，n 个端点 |
| TC-P11 | parseTrackerResponse（长度非 6/18 倍数） | `E_LENGTH_LIMIT` |
| TC-P12 | parseTorrentFile（构造最小种子） | infoHashHex = 测试内对 info 字典原始字节 sha1Hex 的结果（自洽断言）；name/size/pieceLength/pieceCount/files 正确（FR-0901） |
| TC-P13 | parseTorrentFile（缺 info 字典） | `E_NOT_FOUND` |

### 10.4 设备侧集成验证（ohosTest）

| 文件 | 验证目标 |
| --- | --- |
| TaskEngine.test.ets | 并发上限实测：8 个 pending 任务 + 上限 3 → running 恒为 3（NFR-03）；上限调小收缩按 createdAt 保留（FR-1203） |
| TaskStore.test.ets | 写入-重启恢复往返（状态映射，FR-1104）；损坏 JSON 容错不崩溃（FR-1107）；删除清理（FR-1106） |
| NativeBridge.test.ets | 全部 14 个 NAPI 接口冒烟调用无崩溃（FR-1306）；int64 边界（2^53−1）数值正确（FR-1307） |

---

## 11. 关键技术风险与对策

| 编号 | 风险描述 | 影响（需求） | 对策 | 验证方式 |
| --- | --- | --- | --- | --- |
| R-01 | 部分服务器对 HEAD 不支持或不返回 Accept-Ranges，Range 探测语义歧义（200 全量 vs 206） | FR-0501/0502/0107 | 探测三级降级：HEAD → GET Range 0-0（206 判定）→ 200 全量单连接；探测与元数据合并为一次请求 | 设备侧对接真实/本地服务器矩阵（含 nginx/Apache/静态桶） |
| R-02 | requestInStream 数据回调粒度不均，多连接并发时写盘背压导致内存峰值 | NFR-04 | 单连接在途缓冲 ≤2 MiB、写盘慢时暂停接收（背压）；分段写各自文件无跨段锁竞争 | 3 任务 × 8 连接并发压测，采集内存曲线 |
| R-03 | FTPS 依赖 TCPSocketConnection.upgradeToTLS，个别服务器 TLS 协商参数不兼容 | FR-0606 | TLS 握手失败即任务 failed（可观察）；先行真机验证 FTPS 常见服务器（vsftpd/FileZilla Server） | 设备侧集成用例 |
| R-04 | BT peer 连接在受限网络环境可能被限制，peer 可达性不确定 | FR-0902~0906 | tracker 失败隔离（FR-0904）+ 候选池批量并发握手（受并发闸门）+ 60s 元数据超时可观察文案；局域网自建 tracker+client 做端到端验证 | 局域网双机/模拟器对连测试 |
| R-05 | 200 条任务的 task_list JSON 较大，状态变更 1s 内落盘可能抖动 | FR-1102/NFR-02 | 拆键（AD-03）+ 防抖合并 + flush 批处理；实测 200 条写入耗时 <50ms 量级 | ohosTest 写入-恢复往返基准 |
| R-06 | eD2k 对 9728000 整数倍大小文件的哈希存在历史兼容特例（aMule 追加空块参与终哈希） | FR-1303/1006 | calcEd2kHashFinal 实现对齐 aMule 行为并在注释固化；TC-C14 以参考实现比对锁定 | C++ 测试向量比对 |
| R-07 | 超长 HLS 清单（数千分片）产生大量临时 part 文件，文件系统压力与合并耗时 | FR-0705/NFR-01 | V1 按分片粒度 part 文件（正确性优先）；预留「连续分片窗口聚合写」优化开关（progress 键已含 cursorIndex 字段，无需迁移） | 长清单（>1000 分片）场景压测 |
| R-08 | 后台长时任务申请可能被系统拒绝（场景受限） | NFR-11 | 申请失败 → 自动暂停全部 running 任务 + 回前台自动续传（FR-0305 路径），行为可观察不丢数据 | 前后台切换用例 |
| R-09 | 速度显示与实测偏差（回调粒度、定时器抖动） | NFR-10/FR-0303 | 1s 滑动窗口 + 指数平滑（§6.3）；UI 刷新与采样解耦（采样恒 1s，显示跟随定时器） | 固定速率源（本地 HTTP 服务限速）实测偏差 ≤±15% |
| R-10 | 磁力任务 60s 元数据窗口内可能无可用 peer | FR-0906 | 元数据请求与 piece 调度共用 peer 会话；超时前日志输出候选/连接计数辅助定位；失败文案明确（「无法获取种子元数据」） | 局域网 BT 端到端用例 |
| R-11 | 列表/详情/后台事件并发操作同一任务的状态竞态（多入口 pause/resume） | FR-0304~0306 | TaskEngine 内对单任务操作串行化（每任务命令队列）；状态机非法转换直接拒绝并记日志 | 设备侧并发操作用例 |
| R-12 | 服务器既无 Content-Length 又不支持 Range → totalBytes 恒未知 | FR-0301/0502 | 单连接顺序下载 + 仅显示已下载量与速度；完成以实际字节数为准（FR-0510） | 集成用例（chunked 响应服务器） |

### 开放问题

| 编号 | 问题 | 当前设计取值 | 建议 |
| --- | --- | --- | --- |
| OP-01 | 每任务并发连接数出厂默认值：需求规格 FR-1201 记录为 **8**，已确认技术决策记录为 **4** | **4**（遵循已确认技术决策，范围 1–16 不变） | 常量集中于 `SettingsStore.DEFAULT_PER_TASK_CONCURRENCY`，一处可改；评审时由产品最终确认 |

---

## 附录 A：设计 ↔ 需求总覆盖确认

- **功能模块**：13/13 全覆盖（§0.2 映射表）；
- **非功能需求**：12/12 全覆盖（§0.3 映射表）；
- **NAPI 接口**：14 个（§3.2 清单），完整覆盖用户已确认接口集（nativeVersion/parseUrl/sha1Hex/calcEd2kHash 系列/parseBencode/encodeBencode/parseTorrentFile/parseTrackerResponse/buildHandshake/parsePeerHandshake/buildPeerMessage/parsePeerMessage）并按单一职责拆分出 `md4Hex` 辅助接口；
- **NAPI 官方惯例**：模块注册（nm_version=1 / nm_modname="arktspeed" / constructor 注册）、napi_property_descriptor 导出、CMakeLists（add_library arktspeed SHARED + libace_napi.z.so）、Index.d.ts 位置、oh-package.json5 依赖映射、`import arktspeed from 'libarktspeed.so'` 均已在 §2/§3.1 落位；
- **已确认技术决策 1~9**：分别在 AD-01/AD-02、§5.2、§5.3、§5.4、§5.5、§5.6、§5.7、§7、§8 全部落位。

| 文档信息 | 内容 |
| --- | --- |
| 设计文档版本 | V1.0 |
| 状态 | 待评审 |
| 下游衔接 | 评审通过后由任务规划阶段拆解编码任务（文件粒度与 §2.1 目录树一一对应） |
---

## 12. 构建与调试方案（云端构建调试）

### 12.1 方案背景与选择依据

当前开发环境（远端沙箱）不具备本地 DevEco Studio / hvigor 工具链（已探测确认：无 `hvigorw`、无 `devecocli`、无 `hdc`、无 `ohpm`，且无可执行 node），因此构建验证采用**云端构建调试方案**，与本地构建的差异与回退策略如下。

### 12.2 云端构建调试流程

```text
┌──────────────────────────────────────────────────────────────────┐
│ ① 工程上传                                                        │
│    本地工程（含 C++ NAPI 源码与 CMakeLists）打包上传至云端构建环境：  │
│    · DevEco Studio 云端调试（DevEco Studio 内置云真机/云模拟器）     │
│    · AGC 构建流水线（AppGallery Connect → 构建 → HarmonyOS 流水线） │
│ ② 云端编译                                                        │
│    ArkTS 侧：hvigor build 默认 product → HAP（ArkTS 字节码编译）    │
│    C++ 侧：externalNativeOptions → OHOS CAPI 交叉编译              │
│              （clang for arm64-v8a / x86_64）→ libarktspeed.so     │
│ ③ 签名                                                            │
│    调试构建：AGC 生成调试证书/Profile → signingConfigs 配置          │
│    （无签名 HAP 可编译但不允许安装到真机/云真机）                     │
│ ④ 部署调试                                                        │
│    云真机/云模拟器安装 HAP → hdc shell hilog 回传日志               │
│    DevEco Studio 云端调试支持断点调试 ArkTS 与 native 代码           │
│ ⑤ 日志回传与迭代                                                   │
│    hilog（TAG: ArkSpeed）+ 崩溃日志回传 → 修复 → 重新云端构建        │
└──────────────────────────────────────────────────────────────────┘
```

### 12.3 与本地构建的差异

| 维度 | 本地构建 | 云端构建 |
| --- | --- | --- |
| 工具链 | DevEco Studio 全量 SDK/NDK | 云端托管 SDK/NDK（版本随云端环境） |
| 编译产物 | 本地 HAP/APP | 云端 HAP，可下载回传 |
| 签名 | 本地 p12/cer/p7b | AGC 云端证书或上传本地证书 |
| 调试 | 本地真机/模拟器 + 全功能调试器 | 云真机/云模拟器（日志与基本调试） |
| 迭代速度 | 秒级增量编译 | 分钟级（含上传/排队/打包） |

### 12.4 回退策略

1. **主路径**：DevEco Studio 云端构建调试（操作指引见 `docs/build-cloud.md`）。
2. **回退 A（流水线）**：AGC 云端构建流水线（适合 CI/持续集成，无交互调试）。
3. **回退 B（本地恢复）**：本地安装 DevEco Studio ≥ 5.0 后直接 `hvigorw assembleHap`，工程已按标准结构组织，无需任何云端专用适配。

### 12.5 环境缺失记录（静态自检替代验证）

本环境无法执行编译级验证，已实施的替代验证方式（均可复现，脚本位于 `scripts/`）：

| 验证项 | 方式 | 脚本/位置 | 结果 |
| --- | --- | --- | --- |
| ArkTS import 路径存在性 | 静态扫描全部 from './...' 相对导入 | scripts/static_check.sh §1 | 通过（0 缺失） |
| C++ 源文件 ↔ CMakeLists 双向覆盖 | 列出↔磁盘集合对比 | scripts/static_check.sh §2 | 通过 |
| module/app.json5 资源引用 | $string/$color/$media/$profile 引用存在性 | scripts/static_check.sh §3 | 通过 |
| JSON 资源语法粗校验 | 括号配对 | scripts/static_check.sh §4 | 通过 |
| C++ 纯函数单测 | host 编译运行（g++/CMake arktspeed_test 目标已就绪） | entry/src/main/cpp/test/ | 待有编译器环境执行 |
| ArkTS 单测 | hypium（src/test，DevEco 内执行） | entry/src/test/ | 待 DevEco 执行 |
