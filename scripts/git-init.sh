#!/bin/sh
# ArkSpeed 本地 git 初始化 + 首次提交 + 推送脚本
# 用法：
#   1) 把整个工程目录（含 .gitignore，不含 .codeartsdoer/）同步到有 git 的环境
#   2) sh scripts/git-init.sh <远端仓库地址>
# 示例：
#   sh scripts/git-init.sh git@codearts.example.com:group/arkspeed.git
#   sh scripts/git-init.sh https://gitee.com/<user>/arkspeed.git

set -e

REMOTE="$1"
if [ -z "$REMOTE" ]; then
  echo "用法: sh scripts/git-init.sh <远端仓库地址>"
  exit 1
fi

git init -b master
git add -A
git -c user.name="${GIT_AUTHOR_NAME:-arkspeed}" \
    -c user.email="${GIT_AUTHOR_EMAIL:-arkspeed@example.com}" \
    commit -m "feat: ArkSpeed v1.0.0 HarmonyOS 多协议下载器

- ArkTS/ArkUI UI + C++ NAPI 内核（14 个 NAPI 接口）
- 支持 HTTP/HTTPS(多连接分段)、FTP、HLS、DASH、BT/磁力、ed2k(实验性)
- TaskEngine 并发调度、TaskStore 持久化恢复
- SDD 规格文档与云端构建指引"

git remote add origin "$REMOTE"
git push -u origin master

echo "=== 完成：已推送到 $REMOTE，可在 AGC 构建任务中绑定该仓库 ==="