#!/bin/zsh
# Stops Battery Island, removes it from login and deletes the installed app.
set -uo pipefail

LABEL="com.thekloudwiz.batteryisland"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
pkill -x BatteryIsland 2>/dev/null
rm -rf "$HOME/Applications/Battery Island.app"
echo "Battery Island removed."
