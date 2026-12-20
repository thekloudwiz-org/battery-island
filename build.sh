#!/bin/zsh
# Builds Battery Island.app next to this script. Run: ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

APP="Battery Island.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

# Universal binary: runs natively on Apple Silicon and Intel Macs.
BUILD=$(mktemp -d)
for ARCH in arm64 x86_64; do
  swiftc -O -swift-version 5 -target $ARCH-apple-macos13.0 main.swift -o "$BUILD/$ARCH" \
    -framework AppKit -framework SwiftUI -framework IOKit
done
lipo -create "$BUILD/arm64" "$BUILD/x86_64" -output "$APP/Contents/MacOS/BatteryIsland"
rm -rf "$BUILD"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Battery Island</string>
  <key>CFBundleDisplayName</key><string>Battery Island</string>
  <key>CFBundleIdentifier</key><string>com.thekloudwiz.batteryisland</string>
  <key>CFBundleExecutable</key><string>BatteryIsland</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null
echo "Built $(pwd)/$APP"
