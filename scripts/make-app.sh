#!/bin/bash
# SnapCap.app 번들 생성 스크립트 (아이콘 포함)
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
if [ "$CONFIG" == "debug" ]; then
    swift build -c debug
    BIN=.build/out/Products/Debug
else
    swift build -c release
    BIN=.build/out/Products/Release
fi

APP=dist/SnapCap.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN/SnapCapApp" "$APP/Contents/MacOS/SnapCap"
cp "$BIN/SnapCapCLI" "$APP/Contents/MacOS/snapcap-cli"

# 아이콘 (가능하면 생성, 실패해도 번들은 계속)
ICNS=dist/SnapCap.icns
if [ ! -f "$ICNS" ]; then
    bash scripts/make-icon.sh "$ICNS" || echo "아이콘 생성 실패 — 아이콘 없이 진행"
fi
[ -f "$ICNS" ] && cp "$ICNS" "$APP/Contents/Resources/SnapCap.icns"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>app.snapcap.menubar</string>
    <key>CFBundleName</key>
    <string>SnapCap</string>
    <key>CFBundleDisplayName</key>
    <string>SnapCap</string>
    <key>CFBundleExecutable</key>
    <string>SnapCap</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>CFBundleIconFile</key>
    <string>SnapCap</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>SnapCap이 화면을 캡처하려면 화면 녹화 권한이 필요합니다.</string>
    <key>NSAccessibilityUsageDescription</key>
    <string>SnapCap이 스크롤 캡처를 위해 자동 스크롤 이벤트를 보내려면 접근성 권한이 필요합니다.</string>
</dict>
</plist>
EOF

codesign --force --sign - "$APP" >/dev/null 2>&1 || true

echo "완료: $APP"
echo "실행: open $APP"
echo "CLI:  $APP/Contents/MacOS/snapcap-cli --help"
