# ArkSpeed 开发进度快照

> 更新时间：2026-12-17 20:50　状态：**开发完成（待云端构建验证）**

## 项目定位

- **应用名**：ArkSpeed（对标 Gopeed 的简洁命名：Ark + Speed）
- **目标**：HarmonyOS NEXT 原生多协议下载管理器，参考 Gopeed / FluxDown / aMule
- **目录**：`/storage/Users/currentUser/IDEProjects/fluxdown`
- **打包**：`arkspeed-project.zip`（工程最小集，可直接上传云端构建）

## 已确认技术决策

1. **架构**：ArkTS/ArkUI UI 层 + C++ NAPI 原生内核（core 纯函数 / napi 绑定分离）
2. **协议策略**：HTTP 多连接分段 / FTP 最小客户端 / HLS+DASH 分片合并 / BT 最小路径（bencode+tracker+peer wire）/ ed2k 实验性骨架（解析+MD4+帧编解码）
3. **构建验证**：云端构建调试方案（用户确认）——design.md §12 + docs/build-cloud.md；环境内无构建入口，已产出打包件与完整操作指引
4. **OP-01 裁定**：每任务并发连接数默认 4（SettingsStore.DEFAULT_PER_TASK_CONCURRENCY）

## 完成状态（122 个文件）

### 规格文档（SDD 全流程）
- `docs/spec/requirements.md`（111 FR + 12 NFR，EARS）
- `docs/spec/design.md`（14 NAPI 接口 + §12 云端构建方案）
- `docs/spec/tasks.md`（41 任务：P0×29 / P1×12）
- `docs/build-cloud.md`（云端构建操作指引）

### C++ 原生内核（entry/src/main/cpp/）
- `core/` 8 对 .h/.cpp：url_parse、sha1、md4、ed2k_hash、bencode、torrent_meta、tracker_resp、peer_wire
- `napi/` 7 绑定 + napi_registry.h + arktspeed_module.cpp（14 接口全部导出）
- `types/libarktspeed/` Index.d.ts + oh-package.json5
- `test/` host 测试套件（test_main + 4 套件，标准向量断言）

### ArkTS 层（51 个 .ets）
- `model/` 8：TaskEnums、ChunkInfo、PeerInfo、TaskLog、DownloadTask、ProtocolExt、AppError、ErrorCodes
- `core/` 14：TaskEngine、TaskStore、SettingsStore、AppContext、EventBus、SpeedMeter、FileUtil、PathPlanner、RingBuffer、FormatUtil、NetworkMonitor、BackgroundKeeper、AppContextRef、UiStrings
- `parser/` 6：LinkParser、HttpMetaParser、HlsParser、DashParser、MagnetParser、Ed2kParser
- `protocol/` 10：IDownloader、HttpDownloader、FtpDownloader、HlsDownloader、DashDownloader、BtDownloader、BtPeerSession、PieceManager、Ed2kDownloader、Ed2kFrame
- `native/` 1：NativeBridge（唯一 libarktspeed.so import 点）
- `pages/` 4 + `components/` 7 + `entryability/` 1

### 测试
- 本地单测：`entry/src/test/`（LinkParser/MagnetParser/HlsParser/Ed2kParser/FormatUtil，TC-L/M/H/E/F 全覆盖）
- 设备侧：`entry/src/ohosTest/`（NAPI 14 接口冒烟 + RingBuffer 语义）

### 资源
- 图标三件套（app_icon/foreground/background.png，zsh 手写 PNG 编码器生成，IEND CRC 与规范标准值一致）+ layered_image.json + zh_CN 文案

### 脚本
- `scripts/static_check.sh`（import 路径 / CMake 双向覆盖 / 资源引用 / JSON 配对——全绿）
- `scripts/gen_icons.sh`（PNG 生成器）

## 待办（云端环境）

1. 上传 `arkspeed-project.zip`，按 `docs/build-cloud.md` §1 在 DevEco Studio / AGC 流水线执行云端构建
2. 云端执行 C++ host 测试（`docs/build-cloud.md` §4 命令）与 ArkTS hypium 单测
3. 云真机部署验证（HAP 安装、四页导航、HTTP 分段下载实链路）
4. 构建报错回修（预期主要风险点：ArkUI 状态管理细节 / ohos.data.preferences API 版本差异）

## 恢复方式

- 鸿蒙开发 agent 任务 ID：`ses_d80713b9bffeeqHRvMryyxPSph`
- 本轮完成于会话内直跑（无需续跑）；云端构建结果回传后按「待办」继续