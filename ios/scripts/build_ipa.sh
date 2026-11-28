#!/usr/bin/env bash
# 在 macOS 上本地打包未签名 IPA（用于 TrollStore / Sideloadly / AltStore 安装）
# 依赖：Xcode 命令行工具 + XcodeGen（brew install xcodegen）
set -euo pipefail

cd "$(dirname "$0")/.."

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "缺少 XcodeGen，请先执行：brew install xcodegen"
  exit 1
fi

echo "==> 生成 Xcode 工程"
xcodegen generate

echo "==> 清理旧产物"
rm -rf build dist
mkdir -p dist/Payload

echo "==> 编译（不签名）"
xcodebuild \
  -project BLEMouse.xcodeproj \
  -scheme BLEMouse \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

APP="build/Build/Products/Release-iphoneos/BLEMouse.app"
if [ ! -d "$APP" ]; then
  echo "编译失败：找不到 $APP"
  exit 1
fi

echo "==> 打包 IPA"
cp -R "$APP" dist/Payload/
(cd dist && zip -qry BLEMouse-unsigned.ipa Payload)

echo ""
echo "完成：$(pwd)/dist/BLEMouse-unsigned.ipa"
echo "用 TrollStore / Sideloadly / AltStore 安装到 iPhone 即可。"
