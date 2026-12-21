# ArkSpeed 实施任务拆解文档

| 项目 | 内容 |
| --- | --- |
| 应用名称 | ArkSpeed |
| bundleName | com.arkspeed.downloader |
| 平台 | HarmonyOS NEXT（API 26，Stage 模型） |
| 技术栈 | ArkTS/ArkUI + C++ NAPI 原生内核 |
| 依据文档 | docs/spec/requirements.md（V1.0 已确认）、docs/spec/design.md（V1.0，工程目录树以第 2 章为准，NAPI 接口以第 3 章 14 个接口为准） |
| 文档版本 | V1.0 |
| 文档日期 | 2026-12-17 |
| 文档状态 | 待评审 |

---

## 0. 总体说明

### 0.1 优先级定义

- **P0（必做）**：最小可运行集。达成后应用可编译、四页可导航、链接解析可用、HTTP/HTTPS 多连接分段下载可跑通，并附带可执行的 C++ 纯函数 host 测试与静态自检。
- **P1（增强）**：BT / ed2k / DASH / FTP / HLS 协议增强、详情页协议专区、设备侧测试等。P0 完成后再实施，不阻塞最小可运行集。

### 0.2 P0 最小可运行集范围

P0 任务集 = **T-01 ~ T-07、T-12 ~ T-17、T-19、T-20、T-22、T-23、T-28 ~ T-35、T-37、T-39 ~ T-41**（共 29 个）。

P0 达成判据：

1. DevEco Studio 环境下 `hvigorw` 构建产出 HAP 并可安装启动（T-40）；
2. 四页（首页任务列表 / 新建任务页 / 任务详情页 / 设置页）可互相导航（T-04、T-32~T-35）；
3. 在新建任务页粘贴 `http(s)://` 链接可解析出类型 / 文件名 / 大小（T-19、T-20），点击开始下载后 HTTP 分段并发下载、暂停 / 继续 / 完成 / 重启恢复全链路可用（T-23、T-28、T-29、T-30）；
4. C++ 纯函数 host 测试（URL 解析 + SHA-1）可用标准 C++17 编译执行并全部通过（T-05 ~ T-07、T-12）；
5. 静态自检（JSON5 语法、ArkTS import 路径、C++ 头文件包含）记录成文（T-39）。

P1 任务集 = **T-08 ~ T-11、T-18、T-21、T-24 ~ T-27、T-36、T-38**（共 12 个），对应 BT / ed2k / DASH / FTP / HLS 增强、NAPI 全量接口、详情页协议专区、设备侧测试与限速桩等。

### 0.3 构建环境限制与验证策略

当前环境**无 DevEco Studio / hvigor / node / C++ 编译器**，验证策略分三层：

1. **静态自检**（T-39，P0）：JSON5 语法核对、ArkTS import 路径核对、C++ 头文件包含核对、资源键引用核对，全部给出可在任意环境执行的 grep / 人工核对清单；
2. **C++ 纯函数测试**（T-12，P0）：`cpp/core/` 全部为无 OH 依赖的标准 C++17 纯函数，在具备 g++/clang 的环境下用 `g++ -std=c++17` 直接编译运行（或经 CMake 目标 `arktspeed_test`）；
3. **构建与设备验证**（T-40，P0）：构建 / 安装 / 导航 / HTTP 下载主链路验收只能在具备 DevEco Studio 的环境执行，任务中明确标注移交条件。

### 0.4 任务依赖总览（编码顺序）

```text
T-01 (工程根配置)
 └─ T-02 (entry 模块配置)
     └─ T-03 (资源文件)
         └─ T-04 (入口与四页骨架)
             └─ T-13 (数据模型) ─┬─ T-14 (错误码)
                                 ├─ T-15 (通用工具)
                                 └─ T-16 (设置/事件/速度)
T-05 (CMake + 测试 harness) ─┬─ T-06 (url_parse, P0)
                             ├─ T-07 (sha1, P0)
                             ├─ T-08 (md4+ed2k_hash, P1, 依赖 T-07)
                             ├─ T-09 (bencode, P1)
                             │    └─ T-10 (torrent_meta+tracker_resp, P1, 依赖 T-07/T-09)
                             │         └─ T-11 (peer_wire, P1, 依赖 T-07/T-09/T-10)
                             └─ T-12 (C++ host 测试汇总, P0, 依赖 T-06~T-11)
T-17 (NAPI 桥接 + P0 接口, 依赖 T-06/T-07/T-14)
 └─ T-18 (NAPI 全量接口, P1, 依赖 T-08~T-11/T-17)
T-19 (链接解析器, 依赖 T-17)          T-21 (HLS/DASH 解析器, P1, 依赖 T-13)
 └─ T-20 (HttpMetaParser, 依赖 T-14)
T-22 (IDownloader 契约, 依赖 T-13/T-16)
 └─ T-23 (HttpDownloader, P0, 依赖 T-20/T-22/T-15)
      ├─ T-24 (FtpDownloader, P1)
      ├─ T-25 (Hls/DashDownloader, P1, 依赖 T-21/T-22/T-23)
      ├─ T-26 (BT 三件套, P1, 依赖 T-18/T-22)
      └─ T-27 (ed2k, P1, 依赖 T-18/T-22)
T-28 (TaskStore, 依赖 T-13/T-15/T-16)
 └─ T-29 (TaskEngine, 依赖 T-23/T-22/T-16/T-28)
      └─ T-30 (AppContext/NetworkMonitor/BackgroundKeeper, 依赖 T-29)
T-31 (基础 UI 组件, 依赖 T-13/T-14)
 └─ T-32 (首页, 依赖 T-30/T-31)
 └─ T-33 (新建任务页, 依赖 T-30/T-19/T-20)
 └─ T-34 (详情页基础, 依赖 T-30/T-31/T-23)
 └─ T-35 (设置页, 依赖 T-30/T-16)
      └─ T-36 (详情页协议增强区, P1, 依赖 T-34/T-25/T-26/T-27)
T-37 (ArkTS 本地单测, 依赖 T-15/T-19/T-21)
T-38 (设备侧测试, P1, 依赖 T-30/T-18)
T-39 (静态自检, 依赖 T-01~T-36)
 └─ T-40 (构建与真机验证, 依赖 T-39)
      └─ T-41 (设计回顾与需求覆盖评审, 依赖 T-39/T-40)
```

> 产出文件路径均为**相对工程仓库根**（`/storage/Users/currentUser/IDEProjects/fluxdown/`）的路径，与 design.md 第 2 章目录树（其根目录 `ArkSpeed/` 即仓库根）一一对应。

---

## 1. 里程碑 M1：工程脚手架与文档（T-01 ~ T-04）

### T-01 搭建工程根配置与 AppScope（P0）

- **依赖**：无
- **产出文件**：
  - `AppScope/app.json5`
  - `AppScope/resources/base/element/string.json`
  - `build-profile.json5`
  - `hvigorfile.ts`
  - `hvigor/hvigor-config.json5`
  - `oh-package.json5`
- **验收标准**：
  - [ ] `AppScope/app.json5` 存在，`bundleName` 为 `com.arkspeed.downloader`，`versionCode`/`versionName` 已填写，图标配置指向 AppScope 资源
  - [ ] `build-profile.json5` 存在，`compileSdkVersion` / `compatibleSdkVersion` / `targetSdkVersion` 均为 `26.0.1`，`externalNativeOptions` 指向 `entry/src/main/cpp/CMakeLists.txt`
  - [ ] `hvigor/hvigor-config.json5` 存在并锁定 hvigor 版本号
  - [ ] `oh-package.json5` 存在，`devDependencies` 含 `@ohos/hypium`
  - [ ] `AppScope/resources/base/element/string.json` 定义 `app_label` 为 `ArkSpeed`
  - [ ] `hvigorfile.ts` 存在且为 stage 模型根构建脚本惯例写法
- **自检命令/方法**：人工逐字段对照 design.md §2.1 注释核对；（可选）在具备 node 的环境执行：`npm i json5 && node -e "const J=require('json5'),F=require('fs');['AppScope/app.json5','build-profile.json5','hvigor/hvigor-config.json5','oh-package.json5'].forEach(f=>{J.parse(F.readFileSync(f,'utf8'));console.log(f+' OK')})"`

### T-02 创建 entry 模块配置与模块声明（P0）

- **依赖**：T-01
- **产出文件**：
  - `entry/build-profile.json5`
  - `entry/hvigorfile.ts`
  - `entry/oh-package.json5`
  - `entry/src/main/module.json5`
- **验收标准**：
  - [ ] `entry/build-profile.json5` 的 `abiFilters` 含 `arm64-v8a` 与 `x86_64`
  - [ ] `entry/oh-package.json5` 的 `dependencies` 含 `"libarktspeed.so": "file:./src/main/cpp/types/libarktspeed"`
  - [ ] `module.json5` 声明 `EntryAbility`（mainElement）与入口页 `pages/Index`
  - [ ] `module.json5` 含分享接收 filter：`actions` 含 `ohos.want.action.sendData`、`type` 含 `text/plain`（FR-0209）
  - [ ] `module.json5` `requestPermissions` 含 `ohos.permission.INTERNET`、`ohos.permission.GET_NETWORK_INFO`（网络监测）与 `ohos.permission.KEEP_BACKGROUND_RUNNING`（NFR-11）
- **自检命令/方法**：人工核对上述五个要点与 design.md §2.2 说明一致；JSON5 语法人工核对（或沿用 T-01 的 node 校验脚本扩展文件清单）

### T-03 创建资源文件（P0）

- **依赖**：T-02
- **产出文件**：
  - `entry/src/main/resources/base/element/string.json`
  - `entry/src/main/resources/base/element/color.json`
  - `entry/src/main/resources/base/element/float.json`
  - `entry/src/main/resources/base/profile/main_pages.json`
  - `entry/src/main/resources/zh_CN/element/string.json`
  - `entry/src/main/resources/base/media/app_icon.png`、`foreground.png`、`background.png`、`layered_image.json`
  - `entry/src/main/resources/base/media/ic_type_http.svg`、`ic_type_ftp.svg`、`ic_type_hls.svg`、`ic_type_dash.svg`、`ic_type_bt.svg`、`ic_type_ed2k.svg`
  - `entry/src/main/resources/base/media/ic_pause.svg`、`ic_resume.svg`、`ic_retry.svg`、`ic_delete.svg`、`ic_experimental.svg`
- **验收标准**：
  - [ ] `main_pages.json` 注册四页：`pages/Index`、`pages/NewTaskPage`、`pages/TaskDetailPage`、`pages/SettingsPage`
  - [ ] `base/element/string.json` 包含界面文案与 design.md §9.2 全量中文错误文案键（含「无法识别的链接，请检查格式」「ed2k 链接格式错误」「HTTPS 证书校验失败」「网络不可用」「文件名包含非法字符」等 22 条核心文案）
  - [ ] `color.json` 含失败红与实验性橙主题色；`float.json` 含尺寸常量
  - [ ] `zh_CN/element/string.json` 与 base 同结构且为简体中文
  - [ ] `media/` 目录含 6 枚任务类型标识 svg（ic_type_http 为 P0 主用，其余 5 枚服务 P1 类型显示）、4 枚操作按钮 svg、`ic_experimental.svg` 与应用分层图标三件套
- **自检命令/方法**：`ls entry/src/main/resources/base/media/` 核对文件齐全；JSON 语法人工核对；文案与 design.md §9.2 表逐行比对

### T-04 创建应用入口与四页骨架（P0）

- **依赖**：T-02、T-03
- **产出文件**：
  - `entry/src/main/ets/entryability/EntryAbility.ets`
  - `entry/src/main/ets/pages/Index.ets`（骨架：Tabs 任务/设置）
  - `entry/src/main/ets/pages/NewTaskPage.ets`（骨架）
  - `entry/src/main/ets/pages/TaskDetailPage.ets`（骨架）
  - `entry/src/main/ets/pages/SettingsPage.ets`（骨架）
- **验收标准**：
  - [ ] `EntryAbility.ets` 存在，`onWindowStageCreate` 中 `loadContent` 指向 `pages/Index`，预留 AppContext 初始化与分享参数转发占位（FR-0209 在 T-30 完善）
  - [ ] `Index.ets` 为 Tabs 结构，含「任务」「设置」两个 TabContent（设置 Tab 内嵌 SettingsPage）
  - [ ] 四页均在 `main_pages.json` 注册且 `router.pushUrl` 互相可达：首页 FAB → NewTaskPage，列表项 → TaskDetailPage
  - [ ] 四页 import 语句与实际文件一一对应，无悬空引用
- **自检命令/方法**：`grep -rEn "from '\.\.?/" entry/src/main/ets/pages/` 逐条核对相对路径目标文件存在；（DevEco 环境）构建安装后四页可导航（汇总于 T-40）

---

## 2. 里程碑 M2：C++ 原生内核（T-05 ~ T-12）

> 本里程碑全部为无 OH 依赖的标准 C++17 纯函数，可在 host 直接编译测试；`cpp/core/` 禁止包含任何 napi / OH 头文件（design.md §1.2、§2.2）。

### T-05 创建 C++ 构建配置、测试 harness 与 NAPI 类型声明（P0）

- **依赖**：无
- **产出文件**：
  - `entry/src/main/cpp/CMakeLists.txt`
  - `entry/src/main/cpp/test/test_main.cpp`
  - `entry/src/main/cpp/types/libarktspeed/Index.d.ts`（初版）
  - `entry/src/main/cpp/types/libarktspeed/oh-package.json5`
- **验收标准**：
  - [ ] `CMakeLists.txt` 存在：`add_library(arktspeed SHARED <源文件列表>)`、`target_link_libraries(arktspeed PUBLIC libace_napi.z.so)`、`add_executable(arktspeed_test ...)` 仅链接 `core/` 纯函数源（不链接 NAPI）
  - [ ] `test_main.cpp` 实现无三方依赖断言 harness：CHECK 宏、失败计数、结束按失败数返回非 0 退出码
  - [ ] `Index.d.ts` 初版声明 `NativeResult<T>`（discriminated union，ok:true/false 两分支）、`NativeErrCode` 七个错误码（E_INVALID_ARG=1001/E_FORMAT=2001/E_TRUNCATED=2002/E_NEED_MORE=2003/E_LENGTH_LIMIT=2004/E_NOT_FOUND=2005/E_INTERNAL=9001）、`UrlParseResult` 接口，以及 `nativeVersion`/`parseUrl`/`sha1Hex` 三接口签名
  - [ ] `types/libarktspeed/oh-package.json5` 的 `name` 为 `libarktspeed.so`、`types` 指向 `./Index.d.ts`
- **自检命令/方法**：`g++ -std=c++17 entry/src/main/cpp/test/test_main.cpp -o /tmp/as_harness && /tmp/as_harness && echo HARNESS_OK`（需具备 g++ 的环境；无编译器时人工核对 CHECK 宏与退出码逻辑）

### T-06 实现 URL 结构化解析纯函数（P0）

- **依赖**：T-05
- **产出文件**：
  - `entry/src/main/cpp/core/url_parse.h`
  - `entry/src/main/cpp/core/url_parse.cpp`
  - `entry/src/main/cpp/test/test_url.cpp`
- **验收标准**：
  - [ ] 解析输出 scheme（归一小写）/host/port/path（URL 解码，保留 rawPath）/query/user/password，端口默认 ftp→21、ftps→990、http→80、https→443（FR-0102、§3.2 #2）
  - [ ] 支持 IPv6 主机（如 `http://[2001:db8::1]:8080/f`）与 `user:pass@` 凭据提取（FTP 场景）
  - [ ] 非法输入返回 `E_FORMAT`，任何输入不崩溃
  - [ ] `test_url.cpp` 覆盖 design.md §10.3.3 TC-U01 ~ TC-U06 全部 6 例
  - [ ] `core/` 源文件仅 include C++ 标准库与同目录头文件
- **自检命令/方法**：`g++ -std=c++17 -I entry/src/main/cpp entry/src/main/cpp/core/url_parse.cpp entry/src/main/cpp/test/test_main.cpp entry/src/main/cpp/test/test_url.cpp -o /tmp/url_test && /tmp/url_test && echo URL_PASS`

### T-07 实现 SHA-1 摘要纯函数（P0）

- **依赖**：T-05
- **产出文件**：
  - `entry/src/main/cpp/core/sha1.h`
  - `entry/src/main/cpp/core/sha1.cpp`
  - `entry/src/main/cpp/test/test_sha1_md4.cpp`（先含 SHA-1 用例）
- **验收标准**：
  - [ ] SHA-1 对任意长度 ≤ 16 MiB 输入输出 40 位小写 hex（FR-1302）
  - [ ] `test_sha1_md4.cpp` 覆盖 §10.3.1 TC-C01 ~ TC-C04：`"abc"`→`a9993e364706816aba3e25717850c26c9cd0d89d`、空串、fox 句、64 字节整块 / 55 字节 padding 边界 / 16 MiB 上限（与 sha1sum 比对口径写明于注释）
  - [ ] 纯函数无 OH 依赖
- **自检命令/方法**：`g++ -std=c++17 -I entry/src/main/cpp entry/src/main/cpp/core/sha1.cpp entry/src/main/cpp/test/test_main.cpp entry/src/main/cpp/test/test_sha1_md4.cpp -o /tmp/sha1_test && /tmp/sha1_test && echo SHA1_PASS`

### T-08 实现 MD4 与 eD2k 分块哈希纯函数（P1）

- **依赖**：T-05、T-07
- **产出文件**：
  - `entry/src/main/cpp/core/md4.h`、`entry/src/main/cpp/core/md4.cpp`
  - `entry/src/main/cpp/core/ed2k_hash.h`、`entry/src/main/cpp/core/ed2k_hash.cpp`
  - `entry/src/main/cpp/test/test_sha1_md4.cpp`（增补 MD4 / eD2k 用例）
- **验收标准**：
  - [ ] MD4 通过 RFC 1320 标准向量 TC-C05 ~ TC-C10（空串→`31d6cfe0d16ae931b73c59d7e0c089c0` 等）
  - [ ] eD2k 分块哈希按 9728000 字节分块：0 块返回空文件哈希；单块文件终哈希 = MD4(内容)（TC-C11/C12）；两块自洽断言（TC-C13）
  - [ ] 9728000 整数倍大小文件行为对齐 aMule 参考实现（design.md §11 R-06），特例以注释固化（TC-C14）
  - [ ] 单块输入 > 9728000 字节返回 `E_INVALID_ARG`（TC-C15）
- **自检命令/方法**：`g++ -std=c++17 -I entry/src/main/cpp entry/src/main/cpp/core/sha1.cpp entry/src/main/cpp/core/md4.cpp entry/src/main/cpp/core/ed2k_hash.cpp entry/src/main/cpp/test/test_main.cpp entry/src/main/cpp/test/test_sha1_md4.cpp -o /tmp/ed2k_test && /tmp/ed2k_test && echo ED2K_PASS`

### T-09 实现 bencode 编解码纯函数（P1）

- **依赖**：T-05
- **产出文件**：
  - `entry/src/main/cpp/core/bencode.h`
  - `entry/src/main/cpp/core/bencode.cpp`
  - `entry/src/main/cpp/test/test_bencode.cpp`
- **验收标准**：
  - [ ] 解析支持字符串 / 整数 / 列表 / 字典四类值；非法结构返回 `E_FORMAT`、提前结束返回 `E_TRUNCATED`（FR-1301 区分，TC-B05/B06）
  - [ ] 编码实现且满足 `parse(encode(x)) == x` 往返一致（TC-B07）
  - [ ] `test_bencode.cpp` 覆盖 §10.3.2 TC-B01 ~ TC-B07 全部 7 例
- **自检命令/方法**：`g++ -std=c++17 -I entry/src/main/cpp entry/src/main/cpp/core/bencode.cpp entry/src/main/cpp/test/test_main.cpp entry/src/main/cpp/test/test_bencode.cpp -o /tmp/ben_test && /tmp/ben_test && echo BENCODE_PASS`

### T-10 实现种子元数据与 tracker 响应解析纯函数（P1）

- **依赖**：T-07、T-09
- **产出文件**：
  - `entry/src/main/cpp/core/torrent_meta.h`、`entry/src/main/cpp/core/torrent_meta.cpp`
  - `entry/src/main/cpp/core/tracker_resp.h`、`entry/src/main/cpp/core/tracker_resp.cpp`
  - `entry/src/main/cpp/test/test_peer_wire.cpp`（先含 tracker / torrent 用例）
- **验收标准**：
  - [ ] torrent_meta 输出 infoHashHex（info 字典原始字节 SHA-1）/name/size/pieceLength/pieceCount/pieces/files（单文件种子 files 为单元素）/trackers（announce + announce-list 展平去重保序）/isPrivate；缺 info 字典返回 `E_NOT_FOUND`（TC-P12/P13）
  - [ ] tracker_resp：长度 %6==0 解析为 IPv4 端点、%18==0 解析为 IPv6 端点、其余返回 `E_LENGTH_LIMIT`（FR-1305，TC-P09~P11）
  - [ ] `test_peer_wire.cpp` 先覆盖 §10.3.4 TC-P09 ~ TC-P13
- **自检命令/方法**：`g++ -std=c++17 -I entry/src/main/cpp entry/src/main/cpp/core/bencode.cpp entry/src/main/cpp/core/sha1.cpp entry/src/main/cpp/core/torrent_meta.cpp entry/src/main/cpp/core/tracker_resp.cpp entry/src/main/cpp/test/test_main.cpp entry/src/main/cpp/test/test_peer_wire.cpp -o /tmp/meta_test && /tmp/meta_test && echo META_PASS`

### T-11 实现 BT 握手与 peer wire 消息编解码纯函数（P1）

- **依赖**：T-07、T-09、T-10
- **产出文件**：
  - `entry/src/main/cpp/core/peer_wire.h`
  - `entry/src/main/cpp/core/peer_wire.cpp`
  - `entry/src/main/cpp/test/test_peer_wire.cpp`（增补握手 / 消息用例）
- **验收标准**：
  - [ ] `buildHandshake` 输出 68 字节：首字节 0x13 + `BitTorrent protocol` + 8 保留字节 + info_hash + peerId（TC-P01）；`parsePeerHandshake` 校验协议串与长度，不符返回 `E_FORMAT`（TC-P02/P03）
  - [ ] `buildPeerMessage` 十类消息编解码：长度前缀 = 1+payload，id 正确（choke=0/unchoke=1/interested=2/not_interested=3/have=4/bitfield=5/request=6/piece=7/cancel=8，keepalive 无 id）（TC-P04/P05）
  - [ ] `parsePeerMessage`：不完整消息返回 `needMore=true` 且 consumedBytes 精确（TC-P06/P07）；握手外长度前缀 > 128 KiB 返回 `E_LENGTH_LIMIT`（TC-P08）（FR-1304/0908）
  - [ ] `test_peer_wire.cpp` 覆盖 §10.3.4 TC-P01 ~ TC-P13 全部用例
- **自检命令/方法**：见 T-12 全量编译命令；单独验证：`g++ -std=c++17 -I entry/src/main/cpp entry/src/main/cpp/core/*.cpp entry/src/main/cpp/test/test_main.cpp entry/src/main/cpp/test/test_peer_wire.cpp -o /tmp/pw_test && /tmp/pw_test && echo PW_PASS`

### T-12 C++ host 纯函数测试汇总执行（P0，验证型）

- **依赖**：T-06 ~ T-11
- **产出文件**：无新增源文件（`arktspeed_test` 目标已在 T-05 的 CMakeLists 中定义；本任务执行全量验证并记录结果）
- **验收标准**：
  - [ ] 单条命令完成全量编译，0 错误 0 警告（-Wall 级别）
  - [ ] 测试可执行文件运行退出码 0，全部断言通过
  - [ ] `cpp/core/` 无任何 napi / OH 依赖头（纯函数约束成立）
  - [ ] 测试结果记录于 `docs/spec/static_check.md`（T-39 汇总，本任务先留记录段）
- **自检命令/方法**：
  ```bash
  g++ -std=c++17 -Wall -I entry/src/main/cpp \
    entry/src/main/cpp/core/*.cpp entry/src/main/cpp/test/*.cpp \
    -o /tmp/arktspeed_test && /tmp/arktspeed_test && echo ALL_PASS
  grep -rln "napi\|ohos" entry/src/main/cpp/core/   # 期望无输出
  ```

---

## 3. 里程碑 M3：ArkTS 数据模型、工具与 NAPI 桥接（T-13 ~ T-18）

### T-13 实现数据模型枚举与领域对象（P0）

- **依赖**：T-04
- **产出文件**：
  - `entry/src/main/ets/model/TaskEnums.ets`
  - `entry/src/main/ets/model/DownloadTask.ets`
  - `entry/src/main/ets/model/ChunkInfo.ets`
  - `entry/src/main/ets/model/PeerInfo.ets`
  - `entry/src/main/ets/model/TaskLog.ets`
  - `entry/src/main/ets/model/ProtocolExt.ets`
- **验收标准**：
  - [ ] `TaskStatus` 枚举恰为五值 `pending/running/paused/completed/failed`（FR-0302 封闭集合）
  - [ ] `TaskType` 含 `http/https/ftp/ftps/hls/dash/bt/ed2k` 八值；`ChunkKind` 三值、`ChunkStatus` 四值、`LogLevel` 三值、`LogEvent` 八值（connect/disconnect/redirect/retry/announce/verify/error/quit）
  - [ ] `DownloadTask` 字段与 design.md §4.2 逐项一致：id 规则 `task_+毫秒时间戳+4 位随机`、totalBytes=-1 表未知、progress 未知时恒为 -1、logs 为 RingBuffer 类型引用
  - [ ] `ChunkInfo`/`PeerInfo`/`TaskLog` 字段与 §4.4 一致（PeerState 八值、TaskLog.message 为脱敏文本）
  - [ ] `ProtocolExt` 判别联合六分支与 §4.5 一致（type 为判别字段；ed2k 分支 `experimental` 恒 true；bt 分支含 bitfieldHex/trackers/verifying）
  - [ ] 全部文件禁用 `any`（design.md 全局原则 6）
- **自检命令/方法**：人工对照 design.md §4 字段表逐项核对；`grep -rn ": any\| any\[" entry/src/main/ets/model/` 期望无输出

### T-14 实现统一错误码体系（P0）

- **依赖**：T-13
- **产出文件**：
  - `entry/src/main/ets/model/AppError.ets`
  - `entry/src/main/ets/model/ErrorCodes.ets`
  - `entry/src/main/resources/base/element/string.json`（增补错误文案键）
- **验收标准**：
  - [ ] `AppErrCode` 十三个错误码与 design.md §9.1 一致（E_PARSE=1001 ~ E_INTERNAL=9001）
  - [ ] `AppError` 结构为 `{code, message, cause?}`，message 恒为用户可读中文、cause 仅入任务日志（NFR-05 不暴露堆栈）
  - [ ] `ErrorCodes.ets` 提供错误码 → 中文文案映射表，覆盖 §9.2 全部 22 行核心文案
  - [ ] `string.json` 同步增补交互提示文案（「请先解析有效链接」「解析超时」「仍要创建」「请先配置 eD2k 服务器」等）
- **自检命令/方法**：人工将 ErrorCodes.ets 映射表与 design.md §9.2 表逐行比对（含文案与需求编号注释）

### T-15 实现通用工具类（P0）

- **依赖**：T-13
- **产出文件**：
  - `entry/src/main/ets/core/RingBuffer.ets`
  - `entry/src/main/ets/core/FileUtil.ets`
  - `entry/src/main/ets/core/PathPlanner.ets`
  - `entry/src/main/ets/core/FormatUtil.ets`（补充文件：design.md 正文 §6.3/§9.4/§10.2.5 多处引用且 §10.2.5 存在对应测试文件 `src/test/FormatUtil.test.ets`，但 §2.1 目录树未列出，需按正文规格补建）
- **验收标准**：
  - [ ] `RingBuffer<T>` 泛型实现：容量可配（TaskLog 用 500）、写满覆盖最旧条目、O(1) 追加无搬移（§9.3）
  - [ ] `FileUtil` 支持：part 文件按偏移写入与定位、stat 实际文件长度（FR-1105 恢复修正）、按序合并 part 文件并改名为最终文件、按 taskId 通配清理 part 文件（FR-1106）
  - [ ] `PathPlanner` 实现目录回落（设置路径 → 沙箱 files/Download，FR-0205）与同名后缀规划 `name(1).ext`（FR-0207）
  - [ ] `FormatUtil` 实现：速度换算（< 1024 KB/s 显示整数 KB/s；≥ 1024 换算 MB/s 保留 1 位小数，FR-0303）、字节格式化、剩余时间格式化、`sanitize(url)` 凭据脱敏（`user:pass@` → `***@`，NFR-08）、文件名非法字符（`/` `\` 空字符）校验（FR-0203）
- **自检命令/方法**：人工对照 §5.9/§6.3/§9.4/§9.3 规格核对方法签名与行为；import 路径核对（grep）

### T-16 实现设置存储、事件总线与速度统计（P0）

- **依赖**：T-13
- **产出文件**：
  - `entry/src/main/ets/core/SettingsStore.ets`
  - `entry/src/main/ets/core/EventBus.ets`
  - `entry/src/main/ets/core/SpeedMeter.ets`
- **验收标准**：
  - [ ] `SettingsStore` 含集中常量 `DEFAULT_PER_TASK_CONCURRENCY = 4`（**OP-01 已裁定值，一处定义可改**）；并发数校验范围 1–16、任务上限 1–10（FR-1202/1203）
  - [ ] 四项设置与 §7.1 `settings` 键一致（perTaskConcurrency/maxConcurrentTasks/defaultSavePath/speedLimitKb），修改即时写 Preferences（FR-1206）
  - [ ] `EventBus` 类型化 `on/emit/Unsubscribe`，`TaskEvent` 九类事件与 §6.4 一致（TASK_CREATED/TASK_STATUS_CHANGED/TASK_PROGRESS/TASK_LOG_APPEND/TASK_CHUNKS_UPDATED/TASK_PEERS_UPDATED/NETWORK_CHANGED/SETTINGS_CHANGED/TASK_COMPLETED）；进度类 emit 侧 ≤1s 节流、日志类 ≤2s 聚合
  - [ ] `SpeedMeter`：1 秒滑动窗口采样、最近 3 样本加权平均、指数平滑 α=0.5（NFR-10）
- **自检命令/方法**：`grep -n "DEFAULT_PER_TASK_CONCURRENCY" entry/src/main/ets/core/SettingsStore.ets` 确认取值 4 且仅一处定义；人工核对事件枚举与 §6.4 一致

### T-17 实现 NAPI 桥接层与 P0 接口绑定（P0）

- **依赖**：T-06、T-07、T-14
- **产出文件**：
  - `entry/src/main/cpp/arktspeed_module.cpp`
  - `entry/src/main/cpp/napi/napi_registry.h`
  - `entry/src/main/cpp/napi/napi_url_parse.cpp`
  - `entry/src/main/cpp/napi/napi_sha1.cpp`（sha1Hex 部分）
  - `entry/src/main/ets/native/NativeBridge.ets`
- **验收标准**：
  - [ ] `arktspeed_module.cpp` 按官方惯例注册：`nm_version=1`、`nm_modname="arktspeed"`、`__attribute__((constructor))` 注册入口、`Init` 内经 `napi_property_descriptor` 导出，函数表集中于 `napi_registry.h`（§3.1）
  - [ ] `nativeVersion()`/`parseUrl()`/`sha1Hex()` 三接口可导出；解析类接口返回 `NativeResult<T>`（§3.4 规约 1）
  - [ ] `NativeBridge.ets` 为全工程唯一 `import arktspeed from 'libarktspeed.so'` 处；实现 NativeResult 解包（ok:false → 抛 `AppError`）与 `NativeErrCode → AppErrCode` 静态映射表（§3.6：E_FORMAT/E_TRUNCATED→E_PARSE 类；E_LENGTH_LIMIT/E_NOT_FOUND→E_PROTO 类；E_INVALID_ARG/E_INTERNAL→E_INTERNAL 类）
  - [ ] int64 → number 显式转换并校验 ≤ 2^53−1，越界返回 `E_LENGTH_LIMIT`（FR-1307）；参数前置校验（40 位 hex、块大小 ≤ 9728000）在 ArkTS 侧先行（§3.7）
  - [ ] NativeBridge 无状态：不持有任务状态、不触发事件（§3.7）
- **自检命令/方法**：`grep -rn "libarktspeed.so" entry/src/main/ets/ --include="*.ets"` 期望仅命中 `native/NativeBridge.ets`；`grep -rn "#include" entry/src/main/cpp/napi/` 核对仅含 `napi/native_api.h` 与 core 头

### T-18 补齐 NAPI 全量 14 接口绑定（P1）

- **依赖**：T-08、T-09、T-10、T-11、T-17
- **产出文件**：
  - `entry/src/main/cpp/napi/napi_md4_ed2k.cpp`
  - `entry/src/main/cpp/napi/napi_bencode.cpp`
  - `entry/src/main/cpp/napi/napi_torrent.cpp`
  - `entry/src/main/cpp/napi/napi_tracker.cpp`
  - `entry/src/main/cpp/napi/napi_peer_wire.cpp`
  - `entry/src/main/cpp/types/libarktspeed/Index.d.ts`（补齐至 14 接口全量）
  - `entry/src/main/ets/native/NativeBridge.ets`（补齐对应封装方法）
- **验收标准**：
  - [ ] 14 个接口全部注册于 `napi_registry.h` 并可导出，与 design.md §3.2 清单逐一对应（nativeVersion/parseUrl/sha1Hex/md4Hex/calcEd2kHashBlock/calcEd2kHashFinal/parseBencode/encodeBencode/parseTorrentFile/parseTrackerResponse/buildHandshake/parsePeerHandshake/buildPeerMessage/parsePeerMessage）
  - [ ] `Index.d.ts` 数据结构与 §3.3 契约逐字段一致：TorrentMeta/TorrentFileEntry/PeerEndpoint/PeerHandshake/PeerWireMessage（十类判别联合）/PeerParseResult（messages/consumedBytes/needMore）
  - [ ] 行为规约落实：构造类接口（#8/11/13）非法参数抛 Error（name=`ArkSpeedNativeError`）；`calcEd2kHashFinal([])` 返回空文件哈希；`parsePeerMessage` 不完整流返回 needMore=true 不报错（§3.4 规约 2/3/5）
  - [ ] `CMakeLists.txt` 源文件列表同步补齐新增 napi 源文件
- **自检命令/方法**：`grep -c "napi_property_descriptor\|DECLARE_NAPI_FUNCTION" entry/src/main/cpp/napi/napi_registry.h` 结合人工清点 = 14；Index.d.ts 接口签名人工对照 §3.2 表逐行核对

---

## 4. 里程碑 M4：协议解析器与下载器（T-19 ~ T-27）

> 本里程碑为网络 IO 唯一入口层：`@ohos.net.http`、`@ohos.net.socket` 仅允许被本里程碑文件引用（design.md §1.2 依赖规则）。

### T-19 实现链接解析器组（P0）

- **依赖**：T-17
- **产出文件**：
  - `entry/src/main/ets/parser/LinkParser.ets`
  - `entry/src/main/ets/parser/MagnetParser.ets`
  - `entry/src/main/ets/parser/Ed2kParser.ets`
- **验收标准**：
  - [ ] `LinkParser` 按 scheme 前缀分发：http/https→HTTP(S)、ftp/ftps（端口经 parseUrl 默认值）、`.m3u8` 后缀→HLS、`.mpd` 后缀→DASH、magnet→磁力、ed2k→ed2k；全不匹配返回「无法识别的链接，请检查格式」（FR-0101~0104/0109）
  - [ ] `MagnetParser`：40 位 hex 直用；32 位 Base32 解码 20 字节转 40 位 hex 归一显示；`dn` URL 解码；`tr` 去重且保持原顺序（FR-0105）
  - [ ] `Ed2kParser` 严格匹配 `ed2k://|file|<名称>|<字节数>|<32位hex>|/`，任一段不匹配返回「ed2k 链接格式错误」（FR-0106）
  - [ ] 解析器为纯同步函数（网络探测不在本组，§5.8）；磁力仅含 btmh 时返回 v2 不支持提示（§5.6.1）
- **自检命令/方法**：人工对照 design.md §10.2.1（TC-L01~L10）/§10.2.2（TC-M01~M06）/§10.2.4（TC-E01~E05）用例表逐条走查代码分支；import 路径核对

### T-20 实现 HTTP 元数据探测解析器（P0）

- **依赖**：T-13、T-14
- **产出文件**：
  - `entry/src/main/ets/parser/HttpMetaParser.ets`
- **验收标准**：
  - [ ] 探测三级降级：HEAD 优先 → 失败/405 时 GET `Range: bytes=0-0`（206 判定支持 Range 并从 Content-Range 提取总长）→ 200 全量单连接（design.md §5.2、§11 R-01）
  - [ ] 文件名三级提取：Content-Disposition（含 RFC 5987 `filename*` 解码）→ URL 路径最后一段 URL 解码 → 「未命名文件」；Content-Length 存在时回显大小（FR-0107）
  - [ ] 15 秒超时终止并返回超时结果，UI 可据此提供「仍要创建」（FR-0108）
  - [ ] 支持取消语义（解析中途 abort 无副作用，FR-0210）；15s 超时逻辑隔离在本文件保证可测性（§2.2）
- **自检命令/方法**：人工走查三级提取与超时/取消分支；网络探测行为在 DevEco 环境（T-40）对接真实服务器验证

### T-21 实现 HLS/DASH 清单解析器（P1）

- **依赖**：T-13
- **产出文件**：
  - `entry/src/main/ets/parser/HlsParser.ets`
  - `entry/src/main/ets/parser/DashParser.ets`
- **验收标准**：
  - [ ] `HlsParser`：前 1024 字节 `#EXTM3U` 检测（FR-0103 内容规则）；主清单（`#EXT-X-STREAM-INF`）判定并选 BANDWIDTH 最高变体（FR-0701）；`#EXTINF` 分片提取、相对路径基于清单 URL 转绝对、`#EXT-X-BYTERANGE` 解析 startByte/endByte（FR-0702）；`#EXT-X-KEY`（AES-128/SAMPLE-AES）与无 `#EXT-X-ENDLIST`（直播）标记输出（FR-0703/0704 检测部分）
  - [ ] `DashParser`：`<MPD` 根元素检测（FR-0104 内容规则）；带宽最高视频 Representation 选择；SegmentTemplate（`$RepresentationID$/$Bandwidth$/$Number$/$Time$`）/SegmentList 寻址识别、SegmentBase 判定不支持；ContentProtection 检测；独立音频 AdaptationSet 提示标记（FR-0801/0802/0804 检测部分）
  - [ ] 两者均为纯文本解析函数，无副作用（§5.8）
- **自检命令/方法**：人工对照 §10.2.3（TC-H01~H06）走查；构造最小 m3u8/MPD 样本文本核对解析输出

### T-22 定义 IDownloader 统一契约（P0）

- **依赖**：T-13、T-16
- **产出文件**：
  - `entry/src/main/ets/protocol/IDownloader.ets`
- **验收标准**：
  - [ ] 接口含 `task`（readonly）与 `start/pause/resume/retry/destroy/on` 七个成员，签名与 design.md §5.1 代码契约一致
  - [ ] `DownloaderEvent`/`EventPayload` 类型齐备，与 EventBus TaskEvent 对接
  - [ ] 五态状态机转换条件（pending→running/running→completed/running→failed/running→paused/paused→pending/failed→pending）以注释形式固化，与 §5.1 状态转换表一致；BT「校验中」= running + ext.verifying 子状态说明在注释中（FR-0302/0913）
- **自检方法**：人工比对 §5.1 契约代码逐行核对

### T-23 实现 HTTP/HTTPS 多连接分段下载器（P0，核心）

- **依赖**：T-20、T-22、T-15、T-16
- **产出文件**：
  - `entry/src/main/ets/protocol/HttpDownloader.ets`
- **验收标准**：
  - [ ] `probe()` 三级降级探测（HEAD → Range 0-0 → 200 全量）；支持 Range 时按 `N = min(perTaskConcurrency, max(1, ceil(size/1MiB)))` 分段并发，不支持时降级单连接且不产生分段记录（FR-0501/0502）
  - [ ] 分段请求携带 `Range: bytes=<start>-<end>`，`requestInStream` 流式接收并写入 `.arkspeed_part-{taskId}-{index}` 对应偏移，各分段区间互不重叠（FR-0503）
  - [ ] 分段网络错误/5xx 仅该分段重试（1s/2s/4s ≤3 次，复用 TaskEngine scheduleRetry）；4xx 立即失败含状态码不重试；3xx 跟随 ≤5 次超限失败（FR-0504/0507/0508）
  - [ ] 暂停 abort 全部连接（httpRequest.destroy）；续传从持久化偏移发 Range，响应 206 且 Content-Range 起点不符（返回 200）时重置该分段（FR-0505）
  - [ ] HTTPS 一律证书强校验、无豁免开关，失败文案「HTTPS 证书校验失败」（FR-0506）；完成校验文件总长与 Content-Length 一致后按序合并 part 文件改名（FR-0509/0510）
  - [ ] 单连接在途接收缓冲 ≤ 2 MiB（dataReceive 直接写文件句柄，积压时暂停读背压）（NFR-04）
- **自检命令/方法**：人工对照 FR-0501~0510 十条逐条核对代码路径存在；import 范围核对（仅本文件引用 `@ohos.net.http`）；DevEco 环境对接真实 HTTP 服务器分段下载验证（T-40）

### T-24 实现 FTP/FTPS 最小客户端下载器（P1）

- **依赖**：T-22、T-15
- **产出文件**：
  - `entry/src/main/ets/protocol/FtpDownloader.ets`
- **验收标准**：
  - [ ] 命令会话序列完整实现 §5.3 流程：connect→USER/PASS（URL 凭据优先，否则 anonymous/anonymous@example.com）→TYPE I→SIZE（502/550 时 sizeKnown=false 单连接）→PASV→RETR→QUIT（FR-0601/0602/0603/0607）
  - [ ] REST 续传：支持时先 `REST <offset>` 再 RETR；不支持时从头下载并记日志「服务器不支持断点续传」（FR-0604）；530/550 错误文案可区分（FR-0605）
  - [ ] FTPS 分支：控制通道 AUTH TLS → `TCPSocketConnection.upgradeToTLS()` → PBSZ 0 / PROT P，数据通道同样 TLS；握手失败文案「FTPS 安全连接建立失败」（FR-0606）
  - [ ] 凭据仅存 `credentials_{taskId}` 键，日志输出前经 sanitize 脱敏（NFR-08）；恒单数据连接，详情数据含「FTP 单连接下载」标记（FR-0608）
- **自检方法**：人工对照 §5.3 命令序列逐行核对；DevEco 环境对接 vsftpd/FileZilla Server 验证（T-40，R-03）

### T-25 实现 HLS/DASH 分片下载器（P1）

- **依赖**：T-21、T-22、T-23
- **产出文件**：
  - `entry/src/main/ets/protocol/HlsDownloader.ets`
  - `entry/src/main/ets/protocol/DashDownloader.ets`
- **验收标准**：
  - [ ] HLS：加密/直播前置校验失败时不下载任何分片（FR-0703/0704）；分片并发 ≤ 每任务并发设置（内部信号量闸门）、按清单序号写 `.arkspeed_part-{taskId}-{index}`（FR-0705）；失败分片独立重试 ≤3 次，超限失败且已完成分片保留（FR-0706）；恢复跳过 done 分片（FR-0707）
  - [ ] DASH：SegmentTemplate/SegmentList 分片 URL 构造、SegmentBase 失败提示；固定 Representation 不自适应切换（FR-0802/0805）；与 HLS 共用分片调度与按序合并（FR-0803）；恢复按分片粒度跳过已完成（FR-0806）；独立音轨提示「仅下载视频轨」并继续（FR-0801）
  - [ ] 详情数据上报 doneSegments/totalSegments/cursorIndex（FR-0404/0708）
- **自检方法**：人工对照 §5.4/§5.5 设计要点逐条核对；DevEco 环境对接近真实清单源验证（T-40）

### T-26 实现 BT 下载器三件套（P1）

- **依赖**：T-18、T-22、T-15
- **产出文件**：
  - `entry/src/main/ets/protocol/BtDownloader.ets`
  - `entry/src/main/ets/protocol/BtPeerSession.ets`
  - `entry/src/main/ets/protocol/PieceManager.ets`
- **验收标准**：
  - [ ] BtDownloader：tracker announce 参数全量（info_hash/peer_id/port/uploaded/downloaded/left/compact=1/numwant=50/event=started）；peers 解析去重入候选池；单 tracker 失败隔离记日志，全部失败且池空才失败；按 interval 周期重发（event 空）、暂停/删除发 stopped（FR-0902~0904/0911）；磁力经 ut_metadata（BEP-9）60 秒超时获取元数据（FR-0906）；无 HTTP tracker/btmh v2 专属失败文案（FR-0902）
  - [ ] BtPeerSession：TCP 连接 + 68 字节握手（peerId 前缀 `-AS0001-`），info_hash 不符立即断开（FR-0905）；消息循环处理十类消息，choke 后 1 秒内停发新 request；本地已完成 piece 不再请求；互惠上传（unchoke 且下载中回 piece），任务完成/暂停/删除后停止全部上传（FR-0908/0909/0912）
  - [ ] PieceManager：16 KiB 固定块请求；稀少度优先调度；单 peer 在途 ≤8、全任务在途块 ≤16 MiB（NFR-04）；SHA-1 校验失败丢弃该 piece 数据、来源 peer 记 bad、重新调度（FR-0907）；位图 hex 随校验通过置位并持久化，「重新校验」逐片 SHA-1 期间 verifying 子状态（FR-0913）；全 piece 通过后按序组装、多文件按 path 建目录、跳过 padding 文件、完成断开 peer 停止上传（FR-0910）
- **自检方法**：人工对照 design.md §5.6.1~§5.6.5 五个小节逐条核对；DevEco 环境局域网自建 tracker + client 端到端验证（T-40，R-04/R-10）

### T-27 实现 ed2k 实验性骨架下载器（P1）

- **依赖**：T-18、T-22、T-15
- **产出文件**：
  - `entry/src/main/ets/protocol/Ed2kDownloader.ets`
  - `entry/src/main/ets/protocol/Ed2kFrame.ets`
- **验收标准**：
  - [ ] `Ed2kFrame`：eD2k 帧格式 `4 字节小端长度 + 1 字节协议标识(0xE3) + 1 字节消息类型 + 负载`，实现登录（0x01）与 GetFileSource（0x4A）两类消息拼装/解析，标注实验性
  - [ ] 骨架流程：未配置服务器保持 pending 并提示「请先配置 eD2k 服务器」（FR-1002）；已配置则 TCP 连接（默认 4661）→ 登录请求 → 文件请求，每步写任务日志（FR-1003）；连接失败/10 秒无响应失败文案「eD2k 服务器连接失败（实验性功能）」（FR-1004）；骨架完成后无法传输时失败文案「完整 ed2k 文件传输将在后续版本提供（当前为实验性骨架）」（FR-1005）
  - [ ] `calcLocalFileHash`：@ohos.file.fs 流式读取，按 9728000 字节分块调 `calcEd2kHashBlock`、终调 `calcEd2kHashFinal`，与链接哈希比对一致显示「哈希匹配」（FR-1006）
- **自检方法**：人工对照 §5.7 骨架流程核对；DevEco 环境连接测试服务器观察日志三步（T-40）

---

## 5. 里程碑 M5：调度、持久化与 UI 四页（T-28 ~ T-36）

### T-28 实现 TaskStore 持久化与恢复（P0）

- **依赖**：T-13、T-15、T-16
- **产出文件**：
  - `entry/src/main/ets/core/TaskStore.ets`
- **验收标准**：
  - [ ] 双层键读写（AD-03）：`task_list`（任务元数据 JSON 数组，`v` 版本号恒为首字段、未知字段解析忽略）+ `progress_{taskId}`（5 秒周期明细）；`settings`/`credentials_{taskId}`/`seedling_flags` 键支持（§7.1）
  - [ ] 写入时机：创建即持久化（FR-1101）；状态变更防抖合并 1 秒内落盘（FR-1102）；下载期间 5 秒定时器写进度（FR-1103）；退出 `flush()` 强制落盘（§7.2）
  - [ ] `loadAll()` 恢复：状态映射 completed→completed、paused→paused、running/pending→pending（自动入队）、failed→failed 保留错误信息（FR-1104）；损坏 JSON 跳过该记录 + 一次性提示「检测到任务数据异常，部分任务可能丢失」不崩溃（FR-1107）
  - [ ] 偏移修正接口：以 `FileUtil.stat` 实际文件长度修正持久化偏移（取 min(记录值, 实际长度)），惰性在任务 start 时执行（FR-1105，NFR-02）
  - [ ] 删除清理：task_list 条目 + progress + credentials + part 文件同步删除（FR-1106）
- **自检方法**：人工对照 design.md §7 全节核对；恢复往返由设备侧测试覆盖（T-38）

### T-29 实现 TaskEngine 任务调度器（P0）

- **依赖**：T-23、T-22、T-16、T-28
- **产出文件**：
  - `entry/src/main/ets/core/TaskEngine.ets`
- **验收标准**：
  - [ ] FIFO 队列 + 槽位调度：`maxConcurrentTasks` 默认 3（范围 1–10）；`submit/pause/resume/retry/remove(withFile)` 全量方法（§6.1）
  - [ ] `applyConcurrencyChange()`：上限调小时按 createdAt 升序保留最早 N 个运行任务，其余强制 pause 转 pending（连接关闭、进度保留）（FR-1203）
  - [ ] `scheduleRetry(chunk, cb)` 退避工具（1s/2s/4s）供各 Downloader 复用（§5.10）；每任务内部信号量闸门控制并发连接 ≤ perTaskConcurrency（NFR-03）
  - [ ] 单任务操作串行化（每任务命令队列，R-11）；顶层 try/catch 兜底 downloader 异常 → 任务 failed 含中文文案，引擎不崩溃（NFR-09）
  - [ ] ed2k 任务占用同等槽位（FR-1007）；状态变更经 TaskStore 落盘、进度经 EventBus ≤1s 节流上报（FR-0303）
- **自检方法**：人工对照 §6.1/§6.2 核对；并发约束由设备侧测试实测（T-38，NFR-03）

### T-30 实现全局装配、网络监测与后台保活（P0）

- **依赖**：T-29
- **产出文件**：
  - `entry/src/main/ets/core/AppContext.ets`
  - `entry/src/main/ets/core/NetworkMonitor.ets`
  - `entry/src/main/ets/core/BackgroundKeeper.ets`
  - `entry/src/main/ets/entryability/EntryAbility.ets`（完善）
- **验收标准**：
  - [ ] `AppContext` 全局单例装配 engine/store/settings/monitor 并管理生命周期，UI 层仅经它获取服务（§1.1 应用层）
  - [ ] `NetworkMonitor`：`@ohos.net.connection.createNetConnection` 监听；网络不可用 → running 任务转 failed（ext.netFail=true，文案「网络不可用」）；恢复 → 仅 netFail 任务批量回置 pending 入队续传，不影响手动失败任务（FR-0312、§4.3）
  - [ ] `BackgroundKeeper`：退后台且存在 running 任务时申请 DATA_TRANSFER 长时任务；申请失败 → 全部 running 任务 pause，回前台自动入队续传（NFR-11、R-08）
  - [ ] `EntryAbility`：onCreate/onNewWant 提取分享文本 → 路由 NewTaskPage 传 sharedUrl（FR-0209）；onCreate 触发 TaskStore.loadAll 恢复（FR-1104，同步加载不阻塞，NFR-02）；onDestroy/onBackground 同步 flush（§7.2）
- **自检方法**：人工核对事件联动路径；设备端断网/回网与前后台切换验证（T-40）

### T-31 实现基础 UI 组件（P0）

- **依赖**：T-13、T-14
- **产出文件**：
  - `entry/src/main/ets/components/TaskCard.ets`
  - `entry/src/main/ets/components/FilterBar.ets`
  - `entry/src/main/ets/components/ConfirmDialog.ets`
- **验收标准**：
  - [ ] `TaskCard`：文件名 / 类型标识图标 / 状态 / 进度条 / 已下载与总大小（totalBytes=-1 时仅显已下载量与速度）/ 实时速度（KB/s、≥1024 转 MB/s 1 位小数）/ 剩余时间（FR-0301）；操作按钮按 FR-0311 映射仅显合法操作（下载中→暂停、删除；暂停→继续、删除；失败→重试、删除；已完成→删除；等待中→暂停、删除）；ed2k 卡片「实验性」角标（FR-1001）
  - [ ] `FilterBar`：全部/下载中/已完成/失败/暂停五态 Chips，仅改显示不改数据（FR-0310）
  - [ ] `ConfirmDialog`：删除确认双选项「仅删除任务」/「删除任务并删除文件」，支持批量删除二次确认（FR-0307/0308）
- **自检方法**：人工对照 §8.2 线框图逐项比对；点击操作乐观更新 ≤200ms 反馈策略核对（NFR-06）

### T-32 完善首页任务列表（P0）

- **依赖**：T-30、T-31
- **产出文件**：
  - `entry/src/main/ets/pages/Index.ets`（完善）
- **验收标准**：
  - [ ] 列表按创建时间倒序展示全部任务（FR-0301）；FAB「新建任务」跳转 NewTaskPage（FR-0201）
  - [ ] EventBus 订阅 TASK_STATUS_CHANGED/TASK_PROGRESS 驱动刷新 + 1 秒定时器统一刷新速度/进度（FR-0303 ≤1s）；`aboutToDisappear` 统一 Unsubscribe（NFR-09）
  - [ ] 操作点击先本地乐观更新再等事件回推（NFR-06 ≤200ms）；暂停/继续/重试/删除经 TaskEngine（FR-0304~0307）
  - [ ] 长按进入多选模式，支持批量暂停/继续/删除（删除二次确认）（FR-0308）；筛选栏生效（FR-0310）
- **自检方法**：人工对照 §8.2 数据绑定方式核对；DevEco 环境四页导航与列表操作验证（T-40）

### T-33 完善新建任务页（P0）

- **依赖**：T-30、T-19、T-20
- **产出文件**：
  - `entry/src/main/ets/pages/NewTaskPage.ets`（完善）
- **验收标准**：
  - [ ] 输入框 + 「粘贴」按钮（@ohos.pasteboard 取文本并自动解析一次，FR-0110）+ 「解析」按钮 + 元数据展示区（类型/文件名/大小未知显「未知大小」/保存目录）+ 目录选择器 + 「开始下载」按钮（FR-0201/0202）
  - [ ] 解析状态机 `Idle/Parsing/Ok/Timeout/Invalid`：无法识别红色提示且开始按钮禁用（FR-0109）；超时显示「解析超时」+「仍要创建」（FR-0108）；禁用态点击提示「请先解析有效链接」（FR-0208）
  - [ ] 文件名可编辑：修改后按新名创建；含 `/`、`\`、空字符提示「文件名包含非法字符」禁止创建（FR-0203）；ed2k 显示「实验性」标识（FR-0202）
  - [ ] 目录选择：DocumentViewPicker（FOLDER 模式）+ 应用默认 Download 目录列表 + 回显（FR-0204）；未选时回落 设置路径→沙箱 Download（FR-0205）
  - [ ] 点击开始 → PathPlanner 同名后缀规划（FR-0207）→ TaskEngine.submit → router.back，新任务置顶（FR-0206）；返回/取消终止解析且不产生任务记录（FR-0210）；分享进入时自动填入并解析一次（FR-0209）
- **自检方法**：人工对照 §8.3 线框与状态流转核对；DevEco 环境全交互链路验证（T-40）

### T-34 完善任务详情页基础区（P0）

- **依赖**：T-30、T-31、T-23
- **产出文件**：
  - `entry/src/main/ets/components/LogPanel.ets`
  - `entry/src/main/ets/components/ChunkList.ets`
  - `entry/src/main/ets/pages/TaskDetailPage.ets`（完善基础区）
- **验收标准**：
  - [ ] 基本信息区八项：完整链接（脱敏）/保存路径/创建时间/总大小/已下载/平均速度/当前状态（FR-0401）
  - [ ] HTTP 任务协议详情区 ChunkList：每活跃分段字节区间 + 分段完成百分比；无活跃连接显示「暂无活跃连接」（FR-0402）
  - [ ] LogPanel：TASK_LOG_APPEND 订阅 ≤2 秒追加、展示最近 200 条、「复制全部日志」按钮（FR-0405）
  - [ ] 操作按钮按 FR-0311 状态映射；已完成任务「分享文件」入口调起系统分享面板（FR-0406）；离开页面 Unsubscribe
- **自检方法**：人工对照 §8.4 线框核对；DevEco 环境配合 HTTP 任务验证日志与分段区（T-40）

### T-35 完善设置页（P0）

- **依赖**：T-30、T-16
- **产出文件**：
  - `entry/src/main/ets/pages/SettingsPage.ets`（完善）
- **验收标准**：
  - [ ] 四项设置展示与当前值：每任务并发连接数（默认 4，OP-01）/同时任务数上限（默认 3）/默认保存路径/全局限速（FR-1201）
  - [ ] 并发数 1–16 越界拒绝保存并提示（FR-1202）；上限调小触发 TaskEngine.applyConcurrencyChange 收缩（FR-1203）
  - [ ] 默认路径选择（DocumentViewPicker）持久化并作为新任务默认值（FR-1204）；限速仅保存并显示「该设置暂未生效」（FR-1205）；修改即写 Preferences、冷启动保持（FR-1206）
  - [ ] `@Provide settings` 与 Tab 内嵌共享（§8.5）
- **自检方法**：人工对照 §8.5 表格逐项核对；DevEco 环境修改-重启保持验证（T-40）

### T-36 完善详情页协议增强区（P1）

- **依赖**：T-34、T-25、T-26、T-27
- **产出文件**：
  - `entry/src/main/ets/components/PeerList.ets`
  - `entry/src/main/ets/components/SegProgress.ets`
  - `entry/src/main/ets/pages/TaskDetailPage.ets`（补协议详情区）
- **验收标准**：
  - [ ] `PeerList`（BT）：peer 总数、活跃列表（IP:端口/下载速度/对端拥有进度百分比）、piece 完成比例（如 `128/1024`）（FR-0403）；「重新校验」按钮，verifying 期间显示「校验中」（FR-0913）
  - [ ] `SegProgress`（HLS/DASH）：「分片 x/y」格式 + 当前正在下载的分片序号（FR-0404/0708）
  - [ ] ed2k 详情顶部醒目「实验性功能」提示条与说明（FR-0407）+ 「计算文件哈希」入口（FR-1006）
- **自检方法**：人工对照 §8.4 协议详情区核对；DevEco 环境配合对应协议任务验证（T-40）

---

## 6. 里程碑 M6：测试、静态自检与评审（T-37 ~ T-41）

### T-37 编写 ArkTS 本地单元测试（P0）

- **依赖**：T-15、T-19、T-21
- **产出文件**：
  - `entry/src/test/List.test.ets`
  - `entry/src/test/LinkParser.test.ets`
  - `entry/src/test/MagnetParser.test.ets`
  - `entry/src/test/HlsParser.test.ets`
  - `entry/src/test/Ed2kParser.test.ets`
  - `entry/src/test/FormatUtil.test.ets`
- **验收标准**：
  - [ ] 五个测试文件用例与 design.md §10.2 逐条对应：TC-L01~L10（10 例）、TC-M01~M06（6 例）、TC-H01~H06（6 例）、TC-E01~E05（5 例）、TC-F01~F07（7 例），共 38 例
  - [ ] `List.test.ets` 聚合全部测试文件为测试集入口
  - [ ] 用例不依赖设备（解析器与格式化工具均为纯函数）
- **自检方法**：DevEco 环境执行 hypium 本地单测全绿（T-40）；无环境时人工逐用例核对断言与期望值

### T-38 编写设备侧集成测试（P1）

- **依赖**：T-30、T-18
- **产出文件**：
  - `entry/src/ohosTest/module.json5`
  - `entry/src/ohosTest/ets/test/List.test.ets`
  - `entry/src/ohosTest/ets/test/TaskEngine.test.ets`
  - `entry/src/ohosTest/ets/test/TaskStore.test.ets`
  - `entry/src/ohosTest/ets/test/NativeBridge.test.ets`
  - `entry/src/ohosTest/ets/testability/TestAbility.ets`
  - `entry/src/ohosTest/ets/testability/pages/Index.ets`
- **验收标准**：
  - [ ] `TaskEngine.test.ets`：8 个 pending 任务 + 上限 3 → running 恒为 3（NFR-03 实测）；上限调小收缩按 createdAt 保留（FR-1203）
  - [ ] `TaskStore.test.ets`：写入-重启恢复往返（状态映射 FR-1104）；损坏 JSON 容错不崩溃（FR-1107）；删除同步清理（FR-1106）
  - [ ] `NativeBridge.test.ets`：14 个 NAPI 接口冒烟调用无崩溃（FR-1306）；2^53−1 边界数值正确（FR-1307）
  - [ ] `module.json5`/TestAbility/测试宿主页为 AbilityDelegator 惯例结构
- **自检方法**：DevEco 环境真机/模拟器执行 ohosTest（T-40）

### T-39 执行静态自检并记录（P0）

- **依赖**：T-01 ~ T-36（全部编码任务完成后）
- **产出文件**：
  - `docs/spec/static_check.md`（自检结果记录，含发现的问题与修复项）
- **验收标准**：
  - [ ] **JSON5 语法核对**：`AppScope/app.json5`、`build-profile.json5`、`hvigor/hvigor-config.json5`、`oh-package.json5`、`entry/build-profile.json5`、`entry/oh-package.json5`、`entry/src/main/module.json5`、`entry/src/main/cpp/types/libarktspeed/oh-package.json5` 全部逐字段人工核对（或 node json5 脚本解析通过）
  - [ ] **ArkTS import 路径核对**：全工程 `from '...'` 相对路径逐条核对目标文件存在；`libarktspeed.so` import 仅 `NativeBridge.ets` 一处；`@ohos.net.http`/`@ohos.net.socket` 仅出现在 `protocol/` 与 `parser/HttpMetaParser.ets`
  - [ ] **C++ 头文件包含核对**：`cpp/core/` 无 napi/OH 头；`cpp/napi/` 仅含 `napi/native_api.h` 与 core 头；`cpp/test/` 仅标准库与 core 头
  - [ ] **资源引用核对**：`$r` 引用的 string/color/media 键全部在资源文件中存在；main_pages.json 四页与实际文件一致
  - [ ] 全部核对结果与问题清单记录成文
- **自检命令/方法**：
  ```bash
  # 唯一 import 点核对（期望仅一行命中）
  grep -rn "libarktspeed.so" entry/src/main/ets/ --include="*.ets"
  # 网络 API 收敛核对（期望仅 protocol/ 与 HttpMetaParser.ets 命中）
  grep -rln "@ohos.net.http\|@ohos.net.socket" entry/src/main/ets/
  # C++ 纯函数无 OH 依赖核对（期望无输出）
  grep -rln "napi\|ohos" entry/src/main/cpp/core/
  # import 相对路径核对（人工逐条比对列出的路径）
  grep -rEn "^import .* from '\.\.?/" entry/src/main/ets/ --include="*.ets"
  ```

### T-40 构建安装与真机/模拟器验证（P0，环境受限任务）

- **依赖**：T-39
- **产出文件**：无新增源文件（验证记录追加至 `docs/spec/static_check.md`）
- **验收标准**（**须在具备 DevEco Studio 的环境执行，本任务为移交验证清单**）：
  - [ ] `hvigorw assembleHap` 构建成功产出 HAP，包体 ≤ 30 MB（NFR-12）
  - [ ] 模拟器/真机安装启动成功，冷启动到首页可交互 ≤ 2 秒（NFR-12）
  - [ ] 四页可导航：首页 ↔ 新建任务页 ↔ 详情页 ↔ 设置页
  - [ ] P0 主链路手工验收：粘贴 HTTP 链接 → 解析出类型/文件名/大小 → 创建任务 → HTTP 分段并发下载 → 暂停/继续/完成，文件完整可读（FR-0206/0301~0311/0501~0510 抽验）
  - [ ] 重启应用后任务列表 ≤ 3 秒渲染且未完成任务自动续传（FR-1104/1105，NFR-02）
  - [ ] 设置项修改重启保持（FR-1206）
- **自检方法**：构建日志留存；手工验收清单逐项打勾记录于 `docs/spec/static_check.md`

### T-41 设计回顾与需求覆盖评审（P0）

- **依赖**：T-39、T-40
- **产出文件**：
  - `docs/spec/review_record.md`（评审记录）
- **验收标准**：
  - [ ] 对照 requirements.md §7 验收摘要表，逐模块核对功能需求（FR-0101 ~ FR-1307）实现覆盖情况并记录结论
  - [ ] 对照 design.md §0.3 映射表核对 12 条 NFR 落地情况（NFR-07/12 由 T-40 实测，其余核对实现路径）
  - [ ] OP-01 最终确认：`SettingsStore.DEFAULT_PER_TASK_CONCURRENCY = 4` 与产品裁定一致（常量集中一处可改）
  - [ ] design.md §11 风险 R-01 ~ R-12 对策逐条确认已在实现中落地
  - [ ] P0/P1 交付范围与遗留问题清单成文，作为下版本输入
- **自检方法**：评审核对表逐项打勾；未通过项记录跟进措施

---

## 7. 里程碑汇总与完成判据

| 里程碑 | 任务范围 | 完成判据 |
| --- | --- | --- |
| **M1 脚手架与文档** | T-01 ~ T-04 | 全部构建配置 / 资源 / 四页骨架文件就位；JSON5 语法人工核对通过；import 相对路径核对通过；（DevEco 环境）可编译安装、四页可导航 |
| **M2 原生内核** | T-05 ~ T-12 | `g++ -std=c++17` 全量编译 0 错误；host 测试全部断言通过、退出码 0；`cpp/core/` 无 napi/OH 依赖（grep 核对）；P0 子集（url_parse/sha1/harness）已通过 |
| **M3 ArkTS 核心** | T-13 ~ T-18 | 数据模型 / 错误码 / 工具 / 设置事件速度文件齐备且与 design.md §4/§6/§9 规格一致；NAPI P0 三接口（nativeVersion/parseUrl/sha1Hex）注册可导出（P1 完成后为 14 接口全量）；`libarktspeed.so` 唯一 import 点成立 |
| **M4 协议下载器** | T-19 ~ T-27 | 解析器组 + IDownloader + 六协议下载器齐备；P0 链路（LinkParser → HttpMetaParser → HttpDownloader）静态走查通过；网络 API 仅在协议层引用（grep 核对）；P1 完成后六协议全量 |
| **M5 调度持久化与 UI** | T-28 ~ T-36 | TaskStore/TaskEngine/AppContext/四页/组件齐备；P0 交互链路（列表操作、新建任务、详情、设置）静态走查通过；事件订阅释放策略齐备；P1 完成后详情页协议专区齐备 |
| **M6 测试与评审** | T-37 ~ T-41 | C++ host 测试通过（M2 判据复验）；ArkTS 38 例本地单测文件齐备（DevEco 环境全绿）；设备侧测试文件齐备（P1）；静态自检记录成文；DevEco 环境构建 + 真机 P0 主链路验收通过；需求覆盖评审记录成文 |

## 8. 需求覆盖索引

| 需求模块 | 需求编号 | 覆盖任务 |
| --- | --- | --- |
| 5.1 链接解析 | FR-0101~0110 | T-19、T-20、T-33、T-21（m3u8/mpd 内容识别） |
| 5.2 新建任务 | FR-0201~0210 | T-33、T-15（PathPlanner）、T-30（分享拉起）、T-29（submit） |
| 5.3 任务列表与操作 | FR-0301~0312 | T-31、T-32、T-29、T-30（网络恢复）、T-15（FormatUtil） |
| 5.4 任务详情 | FR-0401~0407 | T-34、T-36、T-26（peer/verifying）、T-27（哈希计算入口） |
| 5.5 HTTP/HTTPS 下载 | FR-0501~0510 | T-23、T-15（FileUtil）、T-28（偏移持久化） |
| 5.6 FTP 下载 | FR-0601~0608 | T-24、T-28（credentials 键） |
| 5.7 HLS 下载 | FR-0701~0708 | T-21、T-25、T-36 |
| 5.8 DASH 下载 | FR-0801~0806 | T-21、T-25、T-36 |
| 5.9 BitTorrent/磁力 | FR-0901~0913 | T-18（NAPI）、T-26、T-36、T-19（MagnetParser） |
| 5.10 ed2k（实验性） | FR-1001~1007 | T-27、T-18（eD2k 哈希接口）、T-36、T-29（同槽位调度） |
| 5.11 持久化与恢复 | FR-1101~1107 | T-28、T-30（启动恢复）、T-23/25/26（续传语义）、T-15（stat 修正） |
| 5.12 设置 | FR-1201~1206 | T-16（OP-01 默认 4）、T-35、T-29（上限收缩） |
| 5.13 NAPI 原生内核 | FR-1301~1307 | T-05~T-12（C++ 纯函数）、T-17/T-18（绑定与桥接）、T-38（设备冒烟） |
| NFR-01 断点续传 | — | T-15、T-23、T-28、T-29 |
| NFR-02 重启恢复性能 | — | T-28、T-30、T-40 |
| NFR-03 并发约束 | — | T-16、T-29、T-38 |
| NFR-04 内存约束 | — | T-23（2 MiB 背压）、T-26（16 MiB 上限） |
| NFR-05 错误提示 | — | T-14、T-17（NativeBridge 映射） |
| NFR-06 UI 响应性 | — | T-31、T-32 |
| NFR-07 兼容性 | — | T-01/T-02（API 26 基线）、T-40 |
| NFR-08 安全性 | — | T-15（sanitize）、T-24、T-28（credentials 键） |
| NFR-09 稳定性 | — | T-29（兜底）、T-15（RingBuffer）、T-32/T-34（Unsubscribe） |
| NFR-10 速度精度 | — | T-16（SpeedMeter）、T-15（FormatUtil） |
| NFR-11 后台策略 | — | T-30（BackgroundKeeper）、T-02（权限） |
| NFR-12 体积与启动 | — | T-01、T-40 |

---

| 文档信息 | 内容 |
| --- | --- |
| 任务总数 | 41（T-01 ~ T-41） |
| P0 任务 | 29 个（最小可运行集，见 §0.2） |
| P1 任务 | 12 个（BT/ed2k/DASH/FTP/HLS 增强、限速桩、设备侧测试等） |
| 里程碑 | M1 脚手架与文档 / M2 原生内核 / M3 ArkTS 核心 / M4 协议下载器 / M5 调度持久化与 UI / M6 测试与评审 |
| 下游衔接 | 评审通过后进入编码阶段（由编码代理按任务 ID 顺序执行） |