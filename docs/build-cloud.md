# ArkSpeed 云端构建操作指引

> 适用场景：本地环境无 DevEco Studio / hvigor 工具链（如远端沙箱），通过云端完成 ArkTS + C++ NAPI 编译、签名与云真机调试。
> 本文对应设计文档 §12「构建与调试方案」，含两条主路径与一条本地回退路径。

## 0. 工程准备

工程已按 DevEco Studio 标准 stage 模型组织，可直接上传，无需云端专用适配：

```
fluxdown/
├── build-profile.json5          # 根构建配置（API 26 / 26.0.1，externalNativeOptions 指向 cpp/CMakeLists.txt）
├── oh-package.json5
├── hvigorfile.ts
├── hvigor/hvigor-config.json5
├── AppScope/
└── entry/
    ├── build-profile.json5      # abiFilters: arm64-v8a / x86_64
    ├── oh-package.json5         # 依赖 libarktspeed.so 类型包
    └── src/main/
        ├── module.json5         # 权限：INTERNET / GET_NETWORK_INFO / KEEP_BACKGROUND_RUNNING
        ├── ets/                 # ArkTS（UI/core/parser/protocol/native）
        ├── cpp/                 # C++ NAPI 内核 + CMakeLists.txt + host 测试
        └── resources/           # 图标/文案/路由
```

打包命令（本地沙箱执行）：

```sh
cd /storage/Users/currentUser/IDEProjects/fluxdown
zip -r arkspeed-project.zip . -x ".codeartsdoer/*" "docs/*" "scripts/*"
# 产物：arkspeed-project.zip（上传用最小集，docs/scripts 可选携带）
```

## 1. 主路径：DevEco Studio 云端构建调试

前置：本地或云端桌面环境安装 DevEco Studio ≥ 5.0（含 HarmonyOS SDK + NDK）。

1. **导入工程**：File → Open，选择工程根目录（含 `build-profile.json5` 的目录）。
2. **同步依赖**：File → Sync and Refresh Project（会拉取 @ohos/hypium 等 devDependencies）。
3. **确认 NAPI 编译配置**：
   - `entry/build-profile.json5` 已含 `externalNativeOptions.path = ./src/main/cpp/CMakeLists.txt`；
   - Build → Build Hap(s)/APP(s) → Build Hap(s) 时 hvigor 会自动调用 CMake + OHOS NDK clang 交叉编译出 `libarktspeed.so`。
4. **调试签名**（首次需执行一次）：
   - File → Project Structure → Signing Configs → 勾选 `Automatically generate signature`；
   - 登录华为账号 → 自动生成调试证书与 Profile（bundleName `com.arkspeed.downloader`）；
   - 或在 AGC 控制台手动创建调试证书/Profile 后填入 `signingConfigs`。
5. **构建**：
   ```sh
   # CLI 方式（DevEco 自带 hvigorw）
   hvigorw assembleHap --mode module -p product=default
   # 产物：entry/build/default/outputs/default/entry-default-signed.hap
   ```
6. **云真机 / 云模拟器调试**：
   - DevEco Studio → Tools → Device Manager → Remote Device（云真机/云模拟器）；
   - 选择远端设备 → Run ▶ 自动安装并启动 HAP；
   - 日志回传：Log 窗口过滤 TAG `ArkSpeed`，或：
     ```sh
     hdc shell hilog | grep ArkSpeed
     ```

## 2. 回退 A：AGC 云端构建流水线

适合无交互 IDE 的持续集成场景：

1. 登录 [AppGallery Connect](https://developer.huawei.com/consumer/cn/service/josp/agc/index.html) → 我的项目 → 选择/创建应用（包名 `com.arkspeed.downloader`）。
2. 构建 → HarmonyOS 构建 → 新建任务，绑定代码仓（或上传工程 zip）。
3. 流水线默认执行：`ohpm install --all` → `hvigorw assembleHap` → 产物归档。
4. 签名配置：流水线「签名」节点选择调试/发布证书（AGC 证书页创建，Profile 与包名匹配）。
5. 构建完成后在产物页下载 HAP，可再通过云真机服务（质量 → 云调试）部署验证。

## 3. 回退 B：恢复本地构建

本地安装 DevEco Studio 后无需任何改造：

```sh
cd fluxdown
hvigorw clean
hvigorw assembleHap
# 或 DevEco Studio 内 Build → Build Hap(s)
```

## 4. C++ 纯函数单测（任意带编译器的环境）

host 测试目标不依赖 OpenHarmony SDK，标准 C++17 即可：

```sh
cd fluxdown/entry/src/main/cpp
# 方式一：g++/clang++ 直接编译
g++ -std=c++17 -I./ -o arktspeed_test \
  test/test_main.cpp test/test_sha1_md4.cpp test/test_bencode.cpp \
  test/test_url.cpp test/test_peer_wire.cpp \
  core/url_parse.cpp core/sha1.cpp core/md4.cpp core/ed2k_hash.cpp \
  core/bencode.cpp core/torrent_meta.cpp core/tracker_resp.cpp core/peer_wire.cpp
./arktspeed_test
# 期望输出：=== N checks, 0 failed ===（退出码 0）

# 方式二：CMake
cmake -S . -B build && cmake --build build --target arktspeed_test
./build/arktspeed_test
```

## 5. ArkTS 单元测试

- 本地单测（不依赖设备）：DevEco Studio 中右键 `entry/src/test` → Run Tests；
- 设备侧测试：`hvigorw assembleHap --mode module -p module=entry@ohosTest` 构建测试包，
  `hdc install` 后由 AbilityDelegator 执行（含 NAPI 14 接口冒烟）。

## 6. 构建期常见问题对照

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `libarktspeed.so` 未生成 | externalNativeOptions 未生效 | 确认 entry/build-profile.json5 的 abiFilters 与 CMakeLists 路径 |
| Index.d.ts 类型不匹配 | NAPI 返回结构与声明不一致 | 以 `entry/src/main/cpp/types/libarktspeed/Index.d.ts` 为准核对 napi_*.cpp 返回对象字段 |
| 云端 SDK 版本不匹配 | compatibleSdkVersion 与云端 SDK 差异 | 云端选择 HarmonyOS 26.0.1（API 26）运行时 |
| 签名失败（安装被拒） | Profile 包名不匹配 | 确认 AGC Profile 绑定 `com.arkspeed.downloader` |

## 7. 本环境（沙箱）验证能力记录

| 项 | 结论 |
| --- | --- |
| hvigorw / devecocli / hdc / ohpm | 不存在（`which` 全部为空） |
| node / 编译器（gcc/clang） | 不存在（electron 目录存在但无执行权限；llvm/bin 为空） |
| 已完成替代验证 | scripts/static_check.sh 四项全绿；scripts/gen_icons.sh 生成的 PNG 结构字节级校验通过（IEND CRC 与 PNG 规范标准值一致） |
| 待云端验证 | HAP 编译、签名、安装、云真机运行、C++ host 测试执行 |