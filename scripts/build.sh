#!/usr/bin/env bash
# 干净构建并自动覆盖安装：
# 1. 清除旧构建产物（build/、.build/、DerivedData/ 及 Xcode DerivedData 残留）
# 2. 生成工程并编译最新版本（默认 Release，可通过 CONFIGURATION=Debug 切换）
# 3. 清除旧安装版本并覆盖安装到 /Applications/Flowrr.app（FLOWRR_SKIP_INSTALL=1 可跳过）
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIGURATION:-Release}"
INSTALL_DIR="${FLOWRR_INSTALL_DIR:-/Applications}"
DEST_APP="${INSTALL_DIR}/Flowrr.app"

echo "==> 清除旧构建产物"
rm -rf build .build DerivedData
rm -rf "$HOME/Library/Developer/Xcode/DerivedData"/Flowrr-* 2>/dev/null || true

echo "==> 生成 Xcode 工程"
xcodegen generate --quiet

echo "==> 编译最新版本（${CONFIG}）"
xcodebuild \
  -project Flowrr.xcodeproj \
  -scheme Flowrr \
  -configuration "$CONFIG" \
  -derivedDataPath build \
  -destination 'platform=macOS' \
  build

APP="build/Build/Products/${CONFIG}/Flowrr.app"
ls -d "$APP" >/dev/null

echo "==> ad-hoc 签名"
# Xcode signs the embedded extension with its own sandbox entitlements.
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

ln -s "${APP#build/}" build/Flowrr.app
if [[ -x "build/Build/Products/${CONFIG}/flowrrctl" ]]; then
  ln -s "Build/Products/${CONFIG}/flowrrctl" build/flowrrctl
fi
echo "==> 构建产物：build/Flowrr.app"

if [[ "${FLOWRR_SKIP_INSTALL:-0}" == "1" ]]; then
  echo "==> 已跳过安装（FLOWRR_SKIP_INSTALL=1）"
  exit 0
fi

WAS_RUNNING=0
if pgrep -x Flowrr >/dev/null 2>&1; then
  WAS_RUNNING=1
  echo "==> 关闭正在运行的旧版 Flowrr"
  pkill -x Flowrr || true
  for _ in {1..25}; do
    pgrep -x Flowrr >/dev/null 2>&1 || break
    sleep 0.2
  done
  if pgrep -x Flowrr >/dev/null 2>&1; then
    pkill -9 -x Flowrr || true
    sleep 0.2
  fi
fi

echo "==> 清除旧安装版本并覆盖安装到 ${DEST_APP}"
rm -rf "/Applications/Flowrr.app" "$HOME/Applications/Flowrr.app" "$DEST_APP"
mkdir -p "$INSTALL_DIR"
ditto "$APP" "$DEST_APP"
codesign --verify --deep --strict "$DEST_APP"

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREGISTER" ]]; then
  "$LSREGISTER" -u "$PWD/$APP" >/dev/null 2>&1 || true
  "$LSREGISTER" -f "$DEST_APP" >/dev/null 2>&1 || true
fi

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$DEST_APP/Contents/Info.plist")
BUILD_NUM=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$DEST_APP/Contents/Info.plist")
echo "==> 已安装最新版本：${DEST_APP} (${VERSION} build ${BUILD_NUM}, ${CONFIG})"

if [[ "$WAS_RUNNING" == "1" && "${FLOWRR_NO_RELAUNCH:-0}" != "1" ]]; then
  echo "==> 重新启动新版 Flowrr"
  open "$DEST_APP"
fi
