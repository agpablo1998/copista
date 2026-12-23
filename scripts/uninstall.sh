#!/bin/bash
# Stops Trug and removes the app and its login item. Settings in ~/.config/trug are kept
# unless you pass --purge.
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE_ID=$(sed -n 's/^let trugBundleID = "\(.*\)"/\1/p' Sources/trug/Version.swift)
launchctl bootout "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || true
for APP in "$HOME/Applications/Trug.app" "/Applications/Trug.app"; do
  pkill -f "$APP/Contents/MacOS/trug" 2>/dev/null || true
  if [ -d "$APP" ]; then
    # Give macOS its own screenshot shortcuts back, if the installer turned them off.
    "$APP/Contents/MacOS/trug" macos-shortcuts on 2>/dev/null || true
    rm -rf "${APP:?}"
    echo "Removed $APP"
  fi
done
rm -f "$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
tccutil reset ScreenCapture "$BUNDLE_ID" >/dev/null 2>&1 || true
if [ "${1:-}" = "--purge" ]; then
  rm -rf "${HOME:?}/.config/trug"
  echo "Removed settings"
fi
echo "Trug uninstalled."
