#!/bin/bash
# Builds Copista from source, installs it, starts it and sets it to start at login.
# Safe to run again: it replaces the installed copy. Asks no questions.
#
# Where it installs: /Applications if you can write there (the usual case), otherwise
# ~/Applications. Set COPISTA_INSTALL_DIR to choose.
#
# The one thing it cannot do is grant Screen Recording: the person at the Mac has to allow
# Copista in System Settings. `copista status` reports whether that has been done.
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE_ID=$(sed -n 's/^let copistaBundleID = "\(.*\)"/\1/p' Sources/copista/Version.swift)
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

if ! xcrun --find swift >/dev/null 2>&1; then
  echo "error: Swift is not installed. Install Apple's Command Line Tools first: xcode-select --install" >&2
  exit 1
fi
if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 26 ]; then
  echo "error: Copista needs macOS 26 or later (this Mac runs $(sw_vers -productVersion))." >&2
  exit 1
fi

if [ -n "${COPISTA_INSTALL_DIR:-}" ]; then
  INSTALL_DIR="$COPISTA_INSTALL_DIR"
elif [ -w /Applications ]; then
  INSTALL_DIR="/Applications"
else
  INSTALL_DIR="$HOME/Applications"
fi
APP="$INSTALL_DIR/Copista.app"
CLI="$APP/Contents/MacOS/copista"

scripts/build-app.sh

# Stop every running copy, however and from wherever it was started.
launchctl bootout "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || true
pkill -f "/Copista.app/Contents/MacOS/copista" 2>/dev/null || true

# One copy only. macOS identifies an app by its bundle identifier, and a second bundle with the
# same identifier (an older install in the other Applications folder) confuses the permission
# system. So the other standard location is cleared, and the build output is moved, not copied.
for OTHER in "/Applications/Copista.app" "$HOME/Applications/Copista.app"; do
  if [ "$OTHER" != "$APP" ] && [ -d "$OTHER" ]; then
    rm -rf "${OTHER:?}"
    echo "Removed the older copy at $OTHER"
  fi
done
mkdir -p "$INSTALL_DIR"
rm -rf "${APP:?}"
mv dist/Copista.app "$APP"
rmdir dist 2>/dev/null || true
"$LSREGISTER" -f "$APP" 2>/dev/null || true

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
