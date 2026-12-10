#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

VERSION="${CLIPSTRIP_VERSION:-1.0.2}"
BUILD_NUMBER="${CLIPSTRIP_BUILD:-2}"
CODESIGN_IDENTITY="${CLIPSTRIP_CODESIGN_IDENTITY:--}"
GITHUB_REPO="${CLIPSTRIP_GITHUB_REPO:-jasonmuxuan/clipstrip}"
DOWNLOAD_URL="${CLIPSTRIP_DOWNLOAD_URL:-https://github.com/${GITHUB_REPO}/releases/download/v${VERSION}/ClipStrip.zip}"
RELEASE_NOTES="${CLIPSTRIP_NOTES:-ClipStrip v${VERSION} 更新}"

echo "==> Running Swift tests..."
swift test

echo "==> Building Release binary (v${VERSION}, build ${BUILD_NUMBER})..."
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
EXECUTABLE="$BIN_DIR/ClipStrip"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/ClipStrip.app"
ZIP_PATH="$DIST_DIR/ClipStrip.zip"
MANIFEST_PATH="$DIST_DIR/manifest.json"
CONTENTS_DIR="$APP_DIR/Contents"

rm -rf "$APP_DIR" "$ZIP_PATH" "$MANIFEST_PATH"
mkdir -p "$CONTENTS_DIR/MacOS" "$CONTENTS_DIR/Resources"

cp "$EXECUTABLE" "$CONTENTS_DIR/MacOS/ClipStrip"

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh-Hans</string>
    <key>CFBundleExecutable</key>
    <string>ClipStrip</string>
    <key>CFBundleIdentifier</key>
    <string>com.clipstrip.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ClipStrip</string>
    <key>CFBundleDisplayName</key>
    <string>ClipStrip</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>ClipStrip 仅在您主动开启 Tailscale 直连同步时访问虚拟私网接口。</string>
</dict>
</plist>
EOF

echo "==> Signing $APP_DIR (identity: ${CODESIGN_IDENTITY})..."
codesign --force --deep --sign "$CODESIGN_IDENTITY" "$APP_DIR"

echo "==> Creating $ZIP_PATH..."
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"

SHA256="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
PUBLISHED_AT="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

python3 - <<PYEOF > "$MANIFEST_PATH"
import json
print(json.dumps({
    "version": "${VERSION}",
    "build": int("${BUILD_NUMBER}"),
    "downloadURL": "${DOWNLOAD_URL}",
    "sha256": "${SHA256}",
    "notes": "${RELEASE_NOTES}",
    "publishedAt": "${PUBLISHED_AT}"
}, ensure_ascii=False, indent=2))
PYEOF

echo "✅ Built:"
echo "  App:      $APP_DIR"
echo "  Archive:  $ZIP_PATH (sha256: $SHA256)"
echo "  Manifest: $MANIFEST_PATH"
echo "提示：可将其拖入 /Applications/ClipStrip.app；若开发重签后辅助功能失效，请执行："
echo "  tccutil reset Accessibility com.clipstrip.app"
