#!/bin/bash
# Build Understudy.app (universal, macOS 13+), ad-hoc signed, with the `understudy` command-line tool inside.
#   ./macos/make_app.sh            -> build/Understudy.app
#   ./macos/make_app.sh --install  also copy to /Applications
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
VERSION=$(sed -n 's/.*understudyVersion = "\(.*\)".*/\1/p' Sources/UnderstudyCore/Model.swift)
APP="$ROOT/build/Understudy.app"

echo "== engine + command-line tool"
swift build -c release --arch arm64 --arch x86_64 --product understudy
CLI="$ROOT/.build/apple/Products/Release/understudy"

echo "== app"
( cd app && swift build -c release --arch arm64 --arch x86_64 )
BIN="$ROOT/app/.build/apple/Products/Release/Understudy"

echo "== bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Understudy"
cp "$CLI" "$APP/Contents/MacOS/understudy-cli"
cp NOTICE.md "$APP/Contents/Resources/NOTICE.md"
cp third_party/xxHash-LICENSE "$APP/Contents/Resources/xxHash-LICENSE.txt"

if python3 -c "import PIL" 2>/dev/null; then
  T=$(mktemp -d)
  python3 macos/make_icon.py "$T/icon.png"
  mkdir "$T/Understudy.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$T/icon.png" --out "$T/Understudy.iconset/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2)); sips -z $d $d "$T/icon.png" --out "$T/Understudy.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$T/Understudy.iconset" -o "$APP/Contents/Resources/Understudy.icns"
else
  echo "(no Pillow: building without an icon; pip3 install pillow)"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Understudy</string>
  <key>CFBundleDisplayName</key><string>Understudy</string>
  <key>CFBundleIdentifier</key><string>me.hotmags.understudy</string>
  <key>CFBundleExecutable</key><string>Understudy</string>
  <key>CFBundleIconFile</key><string>Understudy</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSRemovableVolumesUsageDescription</key><string>Understudy copies camera cards and checks your drives.</string>
  <key>NSHumanReadableCopyright</key><string>Burning Monk. xxHash by Yann Collet (BSD-2).</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP/Contents/MacOS/understudy-cli"
codesign --force --sign - "$APP"
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
  rm -rf /Applications/Understudy.app
  cp -R "$APP" /Applications/
  echo "Installed /Applications/Understudy.app"
fi
