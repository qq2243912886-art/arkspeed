# ArkSpeed 下载提速方案调研（2026-12-25）

> 目标：在现有代码基础上，找出下载速度的主要限制，并给出按性价比排序的可落地方案。
> 当前重心：eD2k（刚完成的实现）；文末附带 HTTP / HLS / DASH / BT 的通用杠杆。
> 说明：本文不设道德约束，只按「实现成本 × 预期收益 × 风险（被限速/被踢/被服务器策略影响）」排序。

## 0. 度量口径（先定尺，再做 A/B）

- 单任务稳态速率：SpeedMeter 1s 滑窗的 30s 中位数（排除启动爬坡）。
- 启动耗时：从点「开始」到 **首字节落盘**（含服务器查询、登录、来源查询、排队、握手）。
- 每源贡献：每个 peer 的 EWMA 速率（KB/s），以及 0 字节源占比、排队源占比。
- 建议加一组 fixture：本地/内网 eD2k 服务器或可控 stub 响应回放（FOUNDSOURCES/HASHSETANSWER/SENDINGPART），用于离线压测。

## 1. 当前实现的速度瓶颈画像（读代码得出）

### eD2k（`entry/src/main/ets/protocol/Ed2kDownloader.ets`）

1. **单一活动源、串行尝试**：`start()` 里 `for i < min(8, sources)` 顺序 `downloadFromPeer`；一个源跑完（或出错）才试下一个。一个 5 KB/s 的慢源会把整个任务卡在 5 KB/s。
2. **`OP_QUEUERANK` 直接判失败**：`downloadFromPeer` 收到 `OP_QUEUERANK` 抛错换源。而 eMule 系客户端的正常行为就是先回 `OP_QUEUERANK` 让你排队，等空出上传槽再发 `OP_ACCEPTUPLOADREQ`（可能几十秒到几十分钟）。等于主动放弃了大批真实可用源。
3. **来源只取第一个响应的服务器**：`findSources` 一旦 `collected.length > 0` 就停止；且返回第一包 `OP_FOUNDSOURCES` 就退出。真实客户端是几百个源、多个服务器并集，并周期刷新。
4. **不支持的来源形态**：`OP_FOUNDSOURCES_OBFU (0x44)` 直接放弃；没有服务器列表下载（`OP_GETSERVERLIST` / server.met）；没有 Ask Sources；没有 UDP reask；没有协议混淆。
5. **请求-等待式取块**：每块 9,728,000 B 发一次 `REQUESTPARTS`，等收满再发下一块；没有跨块流水线，没有多块在途窗口，没有 endgame 冗余请求。eMule 侧按 184,320 B 的块、每包 3 块、缓冲低于阈值就补请求；一次要 9.7 MB 可能让对端缓冲/调度不友好。
6. **多连接/多源无分片调度**：目前一个 part 文件由单个源按顺序写；没有「块调度器 + 多 peer 各领一段」的结构。
7. **哈希只在末尾做一次**：`calcFileEd2kHash` 全量读文件同步计算，没有逐 piece 校验（多源分片下载的前提是逐 piece 校验）。同步执行还会阻塞 UI 线程。

### 传输路径的纯本地开销（每个字节被反复搬运）

`onData()` 每来一包都 `new Uint8Array(recvBuf.length + data.length)` 合并旧缓冲 → 1 个 9.7 MB 帧按 64 KB 到达，累计拷贝约 **0.7 GB**（O(n²)）；`parseFrames` 的 `slice` 再拷 9.7 MB，`parseSendingPart` 的 `payload.slice` 再拷 9.7 MB，`writePartAt` 的 `buffer.slice` 再拷一份。合计约 **80 倍放大**，全在 ArkTS 主线程。这条不修，源再多也会被本地搬运卡住。

`emit('progress')` / `emit('chunks')` 每个 SENDINGPART 触发一次（若对端按 180 KB 发块，每 piece 54 次事件、每次触发 UI 状态更新），未按设计文档的 200 ms 节流。

## 2. 方案清单（按 Tier 排序）

### T0 本地零协议改动（收益确定、成本低）

| # | 做法 | 预期 | 成本 |
|---|---|---|---|
| T0-1 | **流式零拷贝帧解析**：接收入缓冲改为 chunk 列表，先解析帧头，载荷直接引用到达的 chunk 区间；`SENDINGPART` 的数据段按 offset 直接 `fs.writeSync`，不组装整帧、不 slice 整块数据 | 去掉约 80× 的内存搬运与大量 `Uint8Array` 分配/GC 停顿；高吞吐下是硬上限解除 | 1~2 天 |
| T0-2 | 大块文件写：合并连续到达段再写，减少 `writeSync` 调用次数（当前每次 SENDINGPART 一次写，次数不算多，主要省 slice） | 小 | 随 T0-1 |
| T0-3 | 事件节流：`progress/chunks` 按 ≥100~200 ms 合批；`log` 不再为每个帧触发 | 中（UI 线程释放） | 半天 |
| T0-4 | 哈希进 Worker/native 线程；逐 piece 哈希改为在 native 侧对 buffer 计算（扩展 `calcEd2kHashBlock`） | 中（解除 UI 阻塞） | 1 天 |

### T1 eD2k 协议层吞吐（主菜）

| # | 做法 | 预期 | 成本 |
|---|---|---|---|
| T1-1 | **并行排队 + 多源并发**：保留所有发过 `STARTUPLOADREQ` 的 socket，在队列里等 `OP_ACCEPTUPLOADREQ`；同时保持 N（16~64）个排队连接，谁被接受谁开始拉数据；不再因 QUEUERANK 丢弃 | 极高（真实速度瓶颈往往就是「同时在传的源太少」） | 2~3 天 |
| T1-2 | **块级调度器**：`BlockScheduler` 管理全局块图（eMule 块 184,320 B；或按 256 KB 自定），每个 peer 用窗口拉取（每 `REQUESTPARTS` 3 段，≥2 个在途包），写同一 part 文件；补齐后按 `HASHSETANSWER` 的逐 piece MD4 校验 | 极高（多源带宽叠加，单 peer 槽位限速被绕开） | 3~5 天 |
| T1-3 | **Endgame 模式**：剩余 < 阈值（如 2 个 piece）时，把未完成块同时向多个 peer 请求，先到先得，其余发 `CANCELTRANSFER` | 中高（消除最慢尾巴） | 1 天 |
| T1-4 | **来源最大化**：多服务器并行查询并取并集（`Promise.all` + 各自超时）；在服务器返回 FOUNDSOURCES 后再等 1~2 个包/2 秒窗口；下载 server.met / `OP_SERVERLIST` 扩充列表；每 60s 刷新一次来源 | 高（源数量↑ → 可并发槽位↑） | 1~2 天 |
| T1-5 | **解析混淆来源 0x44**：按 eMule 约定用文件哈希异或还原 IP/端口（实现前对照 eMule 源码确认字节序），能直接用大量新客户端源 | 中高 | 1 天 |
| T1-6 | **连接对冲**：不要 6s 连接超时串行等；按源并发拨号（每次 8~16 个、错峰 300~500 ms 发起），先完成登录/接受的进入池子，慢的死源直接弃；连接失败源做负缓存 | 高（首字节时间大幅下降） | 1 天 |
| T1-7 | **速率评分与踢源**：每个 peer 记 EWMA 速率；若 < 阈值且还有候选/排队源，放弃它并把它的未完成块回收重派；优先服务器返回的 complete 源（FILESTATUS 位）与 QUEUERANK 小的 | 中 | 1 天 |
| T1-8 | **续传**：暂停/重启时读回 part 里已校验的 piece（逐 piece 哈希校验通过即算完成），不再 resetPartFile 截断 | 中（感知提速） | 1 天 |
| T1-9 | Ask Sources（eMule 扩展协议 0xC5 下，opcode 对照 eMule 源码）向已连 peer 索要更多源；eMule 超大文件/大文件变体已部分支持 | 中（冷门文件） | 2 天 |
| T1-10 | 协议混淆（eMule `OP_OBFUSCATION` 0x60，DH 384 + RC4） | 视 ISP 是否对 eD2k 流量整形而定，可能是 2~10×；否则 0 | 3~5 天 |
| T1-11 | UDP reask（需要混淆与 UDP 端口；eMule UDP 来源查询） | 低~中 | 2 天 |
| T1-12 | Kad / DHT 取源 | 高但工程量大（另开模块） | 2 周+ |

### 「不考虑道德」的激进项（技术上可行，列出代价）

- **纯吸血**：不上传（现状）。在 eMule 的学分/上传槽机制下，长期看会把你排到队尾甚至被「好友/积分」策略降权；下行占满上行链路的家宽场景反而有利。
- **小额上传换学分**：对连上的 peer 应答其 `STARTUPLOADREQ` 并上传少量数据，提高它对我们的 credit，从而在它的下载队列里排前面。成本 = 上传实现（可只从已下载 piece 读）。
- **服务器层规避**：轮换 clientHash 可绕开部分服务器的 leech/重复连接检测，但会清零学分与排队位置，只适合「一次性新 hash 优先」的服务器；需实测。
- **多出口并发**：WiFi + 蜂窝同时拨流（若 `@ohos.net.socket` 允许绑定到指定网络接口），把 eD2k 的块请求分到两个出口；总量上限 = 两路带宽之和。系统层限制需实测。
- **伪装客户端标识/版本**：让对端按「高版本 eMule」而不是未知客户端分配上传槽。实现=HELLO 里补客户端标识 tag；收益不确定。

### T2 其它协议（顺带）

| 协议 | 现状 | 提速杠杆 |
|---|---|---|
| HTTP | 每任务并发默认 4、上限 16（`HttpDownloader` 构造限幅）；分块 ≥1 MiB | 调高默认与上限、并发试探（同 URL 开 8/16/32 测服务器是否按连接限速）；块切小做 endgame/慢段重派；断点重试带 Range |
| HLS / DASH | 分片顺序/有限并发 | 提升分片并发数、预取清单+并发拉取、按分片大小自适应并发、失败分片换 CDN 节点 |
| BT | `MAX_PEER_SESSIONS = 4`；最多试 32 个 peer；piece 16 KiB 请求 | 会话 4→32、块请求流水线（在途窗口）、endgame、rarest-first、允许上传换 tit-for-tat 的 unchoke；tracker 多路并发 + 兼容性 Udp |

## 3. 建议落地顺序

1. **T0-1/2/3**（搬运开销 + 事件节流）——任何提速的前提，1~2 天。
2. **T1-1 + T1-6**（排队等待 + 并发拨号）——改动小、收益最直接；改完就能实测「同时传输源数」从 1 到 N。
3. **T1-2 + T0-4 + T1-3**（块调度器 + 逐 piece 校验 + endgame）——吞吐的主结构。
4. **T1-4 / T1-5 / T1-7**（源的数量与质量）。
5. **T1-8** 续传；**T1-9** Ask Sources；**T1-10** 混淆视实测是否被限速再上。

## 4. 风险与验证注意

- `OP_QUEUERANK` 等待会显著拉长任务「无进展」时间，要有超时与取消（pause/destroy 能立刻回收）。
- 多源写同一文件必须严格页对齐/不重叠；每块到达先写、piece 收齐后校验，失败只重下该 piece。
- 逐 piece 校验依赖 `HASHSETANSWER`，单 piece 文件回退用文件哈希。
- 并发拨号可能触发对端/服务器反滥用策略（连接频次、同 IP 并发），要限总并发与退避。
- 本文的数字均为按代码结构做的估算，需先用 fixture 压测确认瓶颈（先测 T0 前后单源速率，再测并发源数）。

---

## 5. 实施记录（2026-12-25 改造完成情况）

### 已实现

| 项 | 落地 |
|---|---|
| T0-1 流式零拷贝解码 | 新增 `FrameDecoder`（`Ed2kFrame.ets`）：chunk 列表按需 peek/consume，不再合并历史缓冲；`SENDINGPART` 数据区只做一次拷贝到独立 `ArrayBuffer` 供直接写盘；新增 `Ed2kConnection.ets` 封装 socket/帧队列/超时等待 |
| T0-2 直写 | `handleSendingPart` 按块边界把已到数据 `writeAt` 到 part 文件偏移，整段命中时零额外拷贝；校验 piece 时按偏移同步读 9.7MB 计算 MD4 |
| T0-3 事件节流 | `progress` / `chunks` 仅在 tick（150ms）中合批触发；日志只在关键事件写 |
| T0-4 哈希 | piece 校验仍调用 native MD4（单 piece ~几十 ms），**未下放到 worker**；已去掉收尾阶段对整文件再读一遍的冗余哈希（依据：piece 逐一校验 + 哈希集用终哈希验证通过） |
| T1-1 多源排队并发 | `OP_QUEUERANK` 改为保留会话等待 `OP_ACCEPTUPLOADREQ`（排队上限 15 分钟）；同时最多 24 个排队会话 + 拨号并发 6、总会话上限 32，被接受的源全部进入并行下载；不再有「单源串行」 |
| T1-2 块调度 | 全局 `Ed2kBlock` 数组，块大小 184320B（每 piece 53 块）；`pickBlock` 按「完成度高的 piece 优先、块序」分配；每源 6 块在途窗口，每 3 块打包一个 `REQUESTPARTS`；下载完成逐 piece 用 `HASHSETANSWER` 的 MD4 校验，失败 `resetPiece` 重下 |
| T1-3 Endgame | 剩余未完成块 ≤ 8 时，允许同一在途块分配给第二个源（最多 2 个 owner），先到先得；块完成后从所有 owner 的在途表摘除 |
| T1-4 来源最大化 | 初始发现与每 45s（空源时 12s）刷新均并行查询全部候选服务器；按源去重取并集；按时序边发现边拨号；服务器支持时用 `OP_GETSOURCES_OBFU`；**未做** server.met / `OP_SERVERLIST` 扩充 |
| T1-5 OBFU 来源 | 解析 `OP_FOUNDSOURCES_OBFU (0x44)`：hash + count + [ip(4) + port(2LE) + settings(1) (+ userHash 16 若 0x80)] |
| T1-6 对冲拨号 | 6 路并发 TCP 连接（超时 4s），连接成功即让出拨号位继续拨下一个；失败源 180s 后才重试；握手/查询阶段各有超时 |
| T1-7 评分淘汰 | 活跃源每 3s 计算 EWMA 速率；活跃 >12s 且 <8KB/s、且存在其它候选中继（活跃/排队/可拨号/可重试）时放弃该源并回收其未完成块；45s 无数据空闲超时 |
| T1-8 续传 | 启动时对已有 part 文件逐 piece 读盘算 MD4，与哈希集/链接哈希一致的 piece 直接标记完成；多 piece 文件在首个对端返回哈希集后执行；单 piece 文件启动即执行；暂停后恢复走同一路径 |
| 边界处理 | 整块倍数文件（含 9728000 字节）特判：需向对端取哈希集，终哈希按追加空块哈希验证；无源/30s 无进展等失败路径统一走 `failWith` → TaskEngine 标 FAILED |

### 未完成 / 待验证

- T0-4 哈希 worker 下放（需 `@ohos.taskpool`/native worker，未在真机验证前保留主线程同步 MD4）。
- T1-9 Ask Sources（eMule 扩展协议）；T1-10 协议混淆连接；T1-11 UDP reask；T1-12 Kad；server.met / OP_SERVERLIST 扩充；均按原优先级列为后续。
- 真机/真网络验证：HAP 已通过本地 hvigor 编译（19:04 签名产物），但未在设备上跑真实 eD2k 会话；`entry/src/test` 新增 `Ed2kFrame.test.ets`（帧解码/OBFU/构造帧 6 组断言），本地 `hvigorw test` 在本环境对全部既有单测均报 hypium 类型与路径解析错误（预先存在），无法运行；已用 TypeScript 转译 harness 实跑 `FrameDecoder` 等纯函数 39 项断言全过。
- 高风险点：eD2k 协议行为（QUEUERANK 等待时长、多数服务器是否响应 HASHSETANSWER/STARTUPLOADREQ 的顺序）需真实网络抓包确认；哈希集校验失败会直接拒源，如部分老客户端不返回哈希集需加降级。

## 6. 第二轮：无负面效果的改动（2026-12-25 晚）

只做"只会更快/更稳、不增加外部风险"的项：

- **HLS/DASH：修复并发游标竞态并提高分片并发 3 → 8**（`HlsDownloader.ets` / `DashDownloader.ets`）。原实现多个 worker 在 `await fetchSegment` 后才 `cursor++`，导致启动时分片被重复下载（浪费首段 2 倍流量）——现改为进入循环即原子领取 `nextIndex`；同时把每片的失败重试内聚到单分片循环内，失败不会跳过该片。
- **BT：`MAX_PEER_SESSIONS` 4 → 12**（每会话仍有 8 个在途块请求的流水线）。更多 peer 同时 unchoke，不改变协议行为。
- **BT：修复完成死锁**：所有 piece 校验通过后主动关闭全部会话，`runPeerSessions` 才能结束并进入组装（此前会一直等待 `waitClosed`）。
- **BT：块请求可回收**
  - `PieceManager` 记录每个在途块的请求方与时间戳；peer 断开时 `releaseRequester()` 立即释放其名下块，其它 peer 可接手；
  - 请求超过 20s 未回（peer 卡住/choke 未释放）时允许重新派发；
  - `choke` 时清零该会话在途计数，避免计数虚高导致永远补不满请求窗口。
- **BT：会话空闲看门狗**：连接后 120s 收不到任何帧（含 keepalive）即关闭会话，避免死 peer 永久占用会话槽。
- **未做（有前提或风险）**：HTTP 自适应并发（需先为 429/503 加可重试退避，否则探测并发可能触发源站限流并被当成致命错误）；eD2k/BT 协议混淆；BT 上传换 unchoke；Ask Sources / server.met。

验证：`hvigorw assembleHap` 通过，签名 HAP 更新于 19:37:50。
