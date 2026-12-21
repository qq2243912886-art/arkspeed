#!/usr/bin/env zsh
# 已停用：正式图标是 1024×1024 分层 PNG，放在
# entry/src/main/resources/base/media/ 与 AppScope/resources/base/media/。
# 本脚本原先生成 64×64 占位图，直接运行会覆盖正式图标。
# 仅在明确需要恢复占位图时使用：scripts/gen_icons.sh --force [输出目录]
if [[ "${1:-}" != "--force" ]]; then
  print "ArkSpeed 图标已是设计稿，拒绝覆盖。若要生成旧的 64×64 占位图，请加 --force。"
  exit 0
fi
shift
OUT_DIR="${1:-.}"
typeset -A CRC_TABLE

# —— CRC32 表 ——
for n in {0..255}; do
  c=$n
  for k in {1..8}; do
    if (( c & 1 )); then
      c=$(( (0xEDB88320 ^ (c >> 1)) & 0xFFFFFFFF ))
    else
      c=$(( c >> 1 ))
    fi
  done
  CRC_TABLE[$n]=$c
done

crc_hex() {
  local crc=0xFFFFFFFF i len byte idx
  len=${#1}
  for (( i=0; i<len; i+=2 )); do
    byte=$(( 16#${1:$i:2} ))
    idx=$(( (crc ^ byte) & 0xFF ))
    crc=$(( CRC_TABLE[$idx] ^ (crc >> 8) ))
    crc=$(( crc & 0xFFFFFFFF ))
  done
  crc=$(( crc ^ 0xFFFFFFFF ))
  printf '%08X' $crc
}

adler_hex() {
  local a=1 b=0 i len byte
  len=${#1}
  for (( i=0; i<len; i+=2 )); do
    byte=$(( 16#${1:$i:2} ))
    a=$(( (a + byte) % 65521 ))
    b=$(( (b + a) % 65521 ))
  done
  printf '%08X' $(( (b << 16) | a ))
}

emit_png() {
  local path="$1" size=$2 mode=$3
  local w=$size h=$size
  local raw="" x y r g b a

  for (( y=0; y<h; y++ )); do
    raw+="00"
    for (( x=0; x<w; x++ )); do
      case "$mode" in
        icon)
          local dx=$(( x - 32 )) dy=$(( y - 32 )) d2=$(( dx*dx + dy*dy ))
          if (( d2 <= 1000 )); then
            if (( dy > -12 && dy < 8 && dx > -5 && dx < 5 )); then
              r=255; g=255; b=255
            elif (( dy >= 8 && dy < 18 && dx > -(26-dy) && dx < (26-dy) )); then
              r=255; g=255; b=255
            else
              r=13; g=159; b=251
            fi
            a=255
          else
            r=10; g=14; b=20; a=255
          fi
          ;;
        fg)
          local dyf=$(( y - 32 ))
          if (( dyf > -16 && dyf < 6 && x > 27 && x < 37 )); then
            r=255; g=255; b=255; a=255
          elif (( dyf >= 6 && dyf < 22 && x > (37-dyf) && x < (27+dyf) )); then
            r=255; g=255; b=255; a=255
          else
            r=0; g=0; b=0; a=0
          fi
          ;;
        bg)
          r=10; g=14; b=20; a=255
          ;;
      esac
      raw+="$(printf '%02X%02X%02X%02X' $r $g $b $a)"
    done
  done

  local rawBytes=$(( ${#raw} / 2 ))

  # zlib: CMF/FLG + stored block + adler32
  local zlib="7801"
  zlib+="01"
  zlib+="$(printf '%02X%02X' $(( rawBytes & 0xFF )) $(( (rawBytes >> 8) & 0xFF )))"
  zlib+="$(printf '%02X%02X' $(( (~rawBytes) & 0xFF )) $(( ((~rawBytes) >> 8) & 0xFF )))"
  zlib+="$raw"
  zlib+="$(adler_hex "$raw")"

  # IHDR（13 字节 data）+ CRC
  local ihdr="$(printf '%02X%02X%02X%02X%02X%02X%02X%02X08060000' \
    $(( (w >> 24) & 255 )) $(( (w >> 16) & 255 )) $(( (w >> 8) & 255 )) $(( w & 255 )) \
    $(( (h >> 24) & 255 )) $(( (h >> 16) & 255 )) $(( (h >> 8) & 255 )) $(( h & 255 )))"
  local ihdrFull="${ihdr}$(crc_hex "49484452${ihdr}")"

  # IDAT 长度 + CRC
  local idatLen=$(( ${#zlib} / 2 ))
  local idatLenHex="$(printf '%08X' $idatLen)"
  local idatCrc="$(crc_hex "49444154${zlib}")"
  local iendCrc="$(crc_hex "49454E44")"

  # 输出二进制
  {
    printf '\x89\x50\x4E\x47\x0D\x0A\x1A\x0A'
    printf '\x00\x00\x00\x0D'
    hex2bin "$ihdrFull"
    hex2bin "$idatLenHex"
    printf '\x49\x44\x41\x54'
    hex2bin "$zlib"
    hex2bin "$idatCrc"
    printf '\x00\x00\x00\x00\x49\x45\x4E\x44'
    hex2bin "$iendCrc"
  } > "$path"
  print "generated: $path"
}

hex2bin() {
  local i
  for (( i=0; i<${#1}; i+=2 )); do
    printf "\x${1:$i:2}"
  done
}

mkdir -p "$OUT_DIR"
emit_png "$OUT_DIR/app_icon.png" 64 icon
emit_png "$OUT_DIR/foreground.png" 64 fg
emit_png "$OUT_DIR/background.png" 64 bg