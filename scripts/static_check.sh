#!/bin/sh
# ArkSpeed 静态自检（无 node/编译器环境的工程自洽性检查）
# 1. .ets/.ts 文件相对 import 路径存在性
# 2. CMakeLists.txt 源文件覆盖（列出=存在，存在=列出）
# 3. module.json5 / app.json5 资源引用（$string/$color/$media/$profile）
# 4. JSON 资源文件括号配对粗校验
ROOT="${1:-/storage/Users/currentUser/IDEProjects/fluxdown}"
cd "$ROOT" || exit 1
FAIL=0

echo "=== 1. ArkTS import 路径核对 ==="
# 提取所有 from 'xxx' 的相对导入，解析为文件路径
grep -rn "from '\.\.\?/" entry/src --include='*.ets' --include='*.ts' 2>/dev/null | while IFS= read -r line; do
  f=$(echo "$line" | sed 's/^\([^:]*\):.*/\1/')
  imp=$(echo "$line" | sed "s/.*from '\([^']*\)'.*/\1/")
  dir=$(dirname "$f")
  target="$dir/$imp"
  found=0
  for ext in "" ".ets" ".ts" "/index.ets" ".json5"; do
    if [ -f "$target$ext" ]; then
      found=1
      break
    fi
  done
  if [ "$found" -eq 0 ]; then
    echo "  [MISS] $f -> $imp"
  fi
done | sort -u
echo "  import 核对完成（无 [MISS] 行即通过）"

echo ""
echo "=== 2. CMakeLists 源文件覆盖 ==="
CMAKE=entry/src/main/cpp/CMakeLists.txt
# CMake 列出的文件 → 存在性
grep -oE '[a-z_0-9/]+\.(cpp|h)' "$CMAKE" | sort -u | while read -r rel; do
  if [ ! -f "entry/src/main/cpp/$rel" ]; then
    echo "  [MISS-IN-DISK] entry/src/main/cpp/$rel（CMakeLists 列出但文件不存在）"
  fi
done
# 磁盘上的 cpp → CMakeLists 覆盖
find entry/src/main/cpp -name '*.cpp' | sed 's|entry/src/main/cpp/||' | sort > /tmp/arkspeed_disk_cpp.txt
grep -oE '[a-z_0-9/]+\.(cpp)' "$CMAKE" | sort -u > /tmp/arkspeed_cmake_cpp.txt
echo "  --- 磁盘有但 CMake 未列（除 test_main 集合外应为空）:"
comm -23 /tmp/arkspeed_disk_cpp.txt /tmp/arkspeed_cmake_cpp.txt | while read -r rel; do
  echo "  [MISS-IN-CMAKE] $rel"
done
echo "  --- CMake 列出但磁盘无:"
comm -13 /tmp/arkspeed_disk_cpp.txt /tmp/arkspeed_cmake_cpp.txt | while read -r rel; do
  echo "  [MISS-IN-DISK] $rel"
done
rm -f /tmp/arkspeed_disk_cpp.txt /tmp/arkspeed_cmake_cpp.txt

echo ""
echo "=== 3. module.json5 / app.json5 资源引用核对 ==="
for ref in $(grep -oE '\$string:[a-z_0-9]+' entry/src/main/module.json5 | sed 's/\$string://'); do
  grep -q "\"$ref\"" entry/src/main/resources/base/element/string.json || \
    echo "  [MISS-RES] string:$ref"
done
for ref in $(grep -oE '\$color:[a-z_0-9]+' entry/src/main/module.json5 | sed 's/\$color://'); do
  grep -q "\"$ref\"" entry/src/main/resources/base/element/color.json || \
    echo "  [MISS-RES] color:$ref"
done
for ref in $(grep -oE '\$media:[a-z_0-9]+' entry/src/main/module.json5 entry/src/main/module.json5 AppScope/app.json5 2>/dev/null | sed 's/.*\$media://' | sort -u); do
  [ -f "entry/src/main/resources/base/media/$ref.png" ] || [ -f "entry/src/main/resources/base/media/$ref.json" ] || \
    echo "  [MISS-RES] media:$ref"
done
for ref in $(grep -oE '\$profile:[a-z_0-9]+' entry/src/main/module.json5 | sed 's/\$profile://'); do
  [ -f "entry/src/main/resources/base/profile/$ref.json" ] || \
    echo "  [MISS-RES] profile:$ref"
done
grep -oE '\$string:[a-z_0-9]+' AppScope/app.json5 | sed 's/\$string://' | while read -r ref; do
  grep -q "\"$ref\"" AppScope/resources/base/element/string.json || echo "  [MISS-RES] appscope string:$ref"
done
grep -oE '\$media:[a-z_0-9]+' AppScope/app.json5 | sed 's/\$media://' | while read -r ref; do
  [ -f "entry/src/main/resources/base/media/$ref.json" ] || echo "  [MISS-RES] appscope media:$ref"
done

echo ""
echo "=== 4. JSON 资源文件括号配对粗校验 ==="
find entry/src/main/resources entry/src/ohosTest/resources AppScope/resources -name '*.json' | while read -r jf; do
  opens=$(grep -o '{' "$jf" | wc -l)
  closes=$(grep -o '}' "$jf" | wc -l)
  if [ "$opens" -ne "$closes" ]; then
    echo "  [UNBALANCED] $jf (open=$opens close=$closes)"
  fi
done

echo ""
echo "=== 自检完成（以上无 [MISS]/[UNBALANCED] 输出即自洽） ==="