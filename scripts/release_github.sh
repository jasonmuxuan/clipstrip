#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

REPO="${CLIPSTRIP_GITHUB_REPO:-jasonmuxuan/clipstrip}"
VERSION="${CLIPSTRIP_VERSION:-1.0.2}"
TAG="v${VERSION}"
ZIP_PATH="$ROOT_DIR/dist/ClipStrip.zip"
MANIFEST_PATH="$ROOT_DIR/dist/manifest.json"

if [[ ! -f "$ZIP_PATH" || ! -f "$MANIFEST_PATH" ]]; then
  echo "未找到 dist/ClipStrip.zip 或 dist/manifest.json，先运行 ./scripts/build_app.sh"
  exit 1
fi

if ! gh repo view "$REPO" >/dev/null 2>&1; then
  echo "GitHub 仓库 $REPO 尚未创建。请先执行："
  echo "  gh repo create $REPO --public --source=. --remote=origin --push"
  exit 1
fi

if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  echo "==> Updating existing release $TAG on $REPO..."
  gh release upload "$TAG" "$ZIP_PATH" "$MANIFEST_PATH" --repo "$REPO" --clobber
else
  echo "==> Creating release $TAG on $REPO..."
  gh release create "$TAG" "$ZIP_PATH" "$MANIFEST_PATH" \
    --repo "$REPO" \
    --title "ClipStrip $TAG" \
    --notes "ClipStrip $TAG（支持应用内自动更新）"
fi

echo "✅ Published! 更新清单地址："
echo "https://github.com/${REPO}/releases/latest/download/manifest.json"
