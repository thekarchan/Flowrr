#!/usr/bin/env bash
# 打包：调用干净 Release 构建（含覆盖安装）→ 生成版本化 zip
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIGURATION=Release ./scripts/build.sh

APP="build/Build/Products/Release/Flowrr.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
ZIP="build/Flowrr-${VERSION}.zip"

echo "==> 打包 $ZIP"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

echo "==> 完成：build/Flowrr.app、/Applications/Flowrr.app 和 $ZIP"
ls -lh "$ZIP"
