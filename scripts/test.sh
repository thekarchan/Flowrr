#!/usr/bin/env bash
# 跑单元测试（不落 UI）
set -euo pipefail
cd "$(dirname "$0")/.."

xcodegen generate --quiet
xcodebuild \
  -project Flowrr.xcodeproj \
  -scheme Flowrr \
  -configuration Debug \
  -derivedDataPath build \
  -destination 'platform=macOS' \
  test
