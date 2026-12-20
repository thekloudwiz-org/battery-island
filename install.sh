#!/bin/zsh
# Builds Battery Island, installs it to ~/Applications and starts it at login.
# Run: ./install.sh        Remove: ./uninstall.sh
set -euo pipefail
cd "$(dirname "$0")"

LABEL="com.thekloudwiz.batteryisland"
DEST="$HOME/Applications/Battery Island.app"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"

./build.sh

pkill -x BatteryIsland 2>/dev/null || true
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
rm -rf "$DEST"
cp -R "Battery Island.app" "$DEST"

cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/open</string>
    <string>-a</string>
    <string>$DEST</string>
  </array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
PLIST

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$AGENT"
echo "Installed to $DEST. It is running now and will start at every login."
