#!/bin/sh
# ArkSpeed 一键命令行构建脚本（无需 DevEco Studio）
# 依据官方《搭建流水线》：https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/ide-command-line-building-app
#
# 前置：
#   1. 已下载并解压 DevEco Command Line Tools（内嵌 HarmonyOS SDK）
#   2. 已安装 JDK 17/21，java -version 可用
#   3. 工程目录每级不以 . 开头
#
# 用法（先按需改下面两个变量，或用环境变量覆盖）：
#   sh scripts/build-linux.sh [debug|release]

set -e

BUILD_MODE="${1:-debug}"
COMMANDLINE_TOOL_DIR="${COMMANDLINE_TOOL_DIR:-/opt}"
JAVA_HOME="${JAVA_HOME:-/opt/jdk-17}"

export JAVA_HOME
export PATH="$JAVA_HOME/bin:${COMMANDLINE_TOOL_DIR}/command-line-tools/bin:$PATH"
export HDC_HOME="${COMMANDLINE_TOOL_DIR}/command-line-tools/sdk/default/openharmony/toolchains"
export PATH="$HDC_HOME:$PATH"

PROJECT_PATH="$(cd "$(dirname "$0")/.." && pwd)"
echo "=== 工程: $PROJECT_PATH  模式: $BUILD_MODE ==="

echo "=== 1/3 安装 ohpm 依赖 ==="
ohpm config set registry https://ohpm.openharmony.cn/ohpm/ 2>/dev/null || true
ohpm config set strict_ssl false 2>/dev/null || true
cd "$PROJECT_PATH" && ohpm install --all
cd "$PROJECT_PATH/entry" && ohpm install --all

echo "=== 2/3 hvigor 构建 HAP（含 C++ NAPI 交叉编译 libarktspeed.so）==="
cd "$PROJECT_PATH"
hvigorw clean --no-daemon
hvigorw assembleHap --mode module -p product=default -p buildMode="$BUILD_MODE" --no-daemon

HAP="$PROJECT_PATH/entry/build/default/outputs/default/entry-default-unsigned.hap"
if [ -f "$HAP" ]; then
  echo "=== 3/3 构建成功 ==="
  echo "产物（未签名）: $HAP"
  echo "签名步骤见 docs/build-cloud.md §2 第 5 步（hap-sign-tool.jar + AGC 调试证书）"
else
  echo "=== 构建失败：未找到 HAP 产物，请把上方完整构建日志发回给智能体回修 ==="
  exit 1
fi