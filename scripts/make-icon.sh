#!/bin/bash
# SnapCap.icns 생성: make-icon.swift → iconset → iconutil
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="${1:-dist/SnapCap.icns}"
mkdir -p "$(dirname "$OUT")"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

swift scripts/make-icon.swift "$TMP/base.png"

I="$TMP/AppIcon.iconset"
mkdir -p "$I"
sips -z 16   16   "$TMP/base.png" --out "$I/icon_16x16.png"      >/dev/null
sips -z 32   32   "$TMP/base.png" --out "$I/icon_16x16@2x.png"   >/dev/null
sips -z 32   32   "$TMP/base.png" --out "$I/icon_32x32.png"      >/dev/null
sips -z 64   64   "$TMP/base.png" --out "$I/icon_32x32@2x.png"   >/dev/null
sips -z 128  128  "$TMP/base.png" --out "$I/icon_128x128.png"    >/dev/null
sips -z 256  256  "$TMP/base.png" --out "$I/icon_128x128@2x.png" >/dev/null
sips -z 256  256  "$TMP/base.png" --out "$I/icon_256x256.png"    >/dev/null
sips -z 512  512  "$TMP/base.png" --out "$I/icon_256x256@2x.png" >/dev/null
sips -z 512  512  "$TMP/base.png" --out "$I/icon_512x512.png"    >/dev/null
cp "$TMP/base.png" "$I/icon_512x512@2x.png"

iconutil -c icns "$I" -o "$OUT"
echo "icns 생성 완료: $OUT"
