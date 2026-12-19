#!/bin/bash
# Builds Copista from source, installs it to ~/Applications, starts it and sets it to start at
# login. Safe to run again: it replaces the installed copy. Asks no questions.
#
# The one thing it cannot do is grant Screen Recording: the person at the Mac has to allow
# Copista in System Settings. `copista status` reports whether that has been done.
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE_ID=$(sed -n 's/^let copistaBundleID = "\(.*\)"/\1/p' Sources/copista/Version.swift)
APP="$HOME/Applications/Copista.app"
CLI="$APP/Contents/MacOS/copista"

if ! xcrun --find swift >/dev/null 2>&1; then
  echo "error: Swift is not installed. Install Apple's Command Line Tools first: xcode-select --install" >&2
  exit 1
fi
if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 26 ]; then
  echo "error: Copista needs macOS 26 or later (this Mac runs $(sw_vers -productVersion))." >&2
  exit 1
fi

scripts/build-app.sh

# Stop the running copy, however it was started.
launchctl bootout "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || true
pkill -f "$CLI" 2>/dev/null || true

mkdir -p "$HOME/Applications"
rm -rf "${APP:?}"
cp -R dist/Copista.app "$APP"

"$CLI" login-item on >/dev/null
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"

# Give it a moment to start, then report.
sleep 2
echo
echo "Copista $("$CLI" --version | cut -d' ' -f2) installed at $APP"
if "$CLI" status >/dev/null 2>&1; then
  echo "Status: ready."
else
  echo "Status: running, but it still needs Screen Recording permission."
  echo "ACTION NEEDED (a person, not a script): System Settings > Privacy & Security >"
  echo "  Screen & System Audio Recording > turn on Copista, then choose Quit & Reopen."
fi
echo "Check any time with: \"$CLI\" status"
