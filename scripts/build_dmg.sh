#!/bin/bash
# 从源码到 DMG：编译 → 拼出 .app → 签名 → 做成磁盘映像。
#
#   scripts/build_dmg.sh            # 结果在 dist/PowerSplit-<版本>.dmg
#   SIGN_ID="Developer ID Application: …" scripts/build_dmg.sh   # 用自己的证书签名
#
# 不设 SIGN_ID 时用“临时签名”（ad-hoc）：Apple Silicon 上没有签名的程序根本不让跑，临时签名能跑，
# 但它不代表任何开发者身份，别的 Mac 第一次打开会被 Gatekeeper 拦下，见 README 的“安装”。
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${VERSION:-0.1.0}
APP=dist/PowerSplit.app
DMG=dist/PowerSplit-$VERSION.dmg

swift build -c release --arch arm64
BIN=$(swift build -c release --arch arm64 --show-bin-path)

rm -rf dist && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/PowerSplit" "$APP/Contents/MacOS/"
# 芯片配置放在 Contents/Resources/chips。SwiftPM 自己的资源包要放在 .app 的根上才找得到，那样签不了名
cp -R Sources/PowerSplitCore/Resources/chips "$APP/Contents/Resources/"

# 图标来自设计稿 assets/brand/：App 图标用 SiLens.icns，菜单栏用单色模板图
cp assets/brand/SiLens.icns "$APP/Contents/Resources/AppIcon.icns"
cp assets/brand/silens_menubar_template.svg "$APP/Contents/Resources/MenuBarIcon.svg"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>PowerSplit</string>
  <key>CFBundleDisplayName</key><string>功耗拆解</string>
  <key>CFBundleIdentifier</key><string>com.leeberty.powersplit</string>
  <key>CFBundleExecutable</key><string>PowerSplit</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST

# 不开 App Sandbox：沙盒里的进程打不开 AppleSMC，一个读数都拿不到。所以这个 App 上不了 Mac App Store，只能用 DMG 发
codesign --force --options runtime --sign "${SIGN_ID:--}" "$APP"
codesign --verify --strict "$APP"

STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "PowerSplit" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
rm -rf "$STAGE"
echo "$DMG"
