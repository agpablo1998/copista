#!/bin/bash
# Stops Copista and removes the app and its login item. Settings in ~/.config/copista are kept
# unless you pass --purge.
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE_ID=$(sed -n 's/^let copistaBundleID = "\(.*\)"/\1/p' Sources/copista/Version.swift)
launchctl bootout "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || true
for APP in "$HOME/Applications/Copista.app" "/Applications/Copista.app"; do
  pkill -f "$APP/Contents/MacOS/copista" 2>/dev/null || true
  if [ -d "$APP" ]; then
    rm -rf "${APP:?}"
    echo "Removed $APP"
  fi
done
rm -f "$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
tccutil reset ScreenCapture "$BUNDLE_ID" >/dev/null 2>&1 || true
if [ "${1:-}" = "--purge" ]; then
  rm -rf "${HOME:?}/.config/copista"
  echo "Removed settings"
fi
echo "Copista uninstalled."
