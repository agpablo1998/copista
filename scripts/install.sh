#!/bin/bash
# Builds Trug from source, installs it, starts it and sets it to start at login.
# Safe to run again: it replaces the installed copy. Asks no questions.
#
# Where it installs: /Applications if you can write there (the usual case), otherwise
# ~/Applications. Set TRUG_INSTALL_DIR to choose.
#
# The one thing it cannot do is grant Screen Recording: the person at the Mac has to allow
# Trug in System Settings. `trug status` reports whether that has been done.
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE_ID=$(sed -n 's/^let trugBundleID = "\(.*\)"/\1/p' Sources/trug/Version.swift)
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

if ! xcrun --find swift >/dev/null 2>&1; then
  echo "error: Swift is not installed. Install Apple's Command Line Tools first: xcode-select --install" >&2
  exit 1
fi
if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 26 ]; then
  echo "error: Trug needs macOS 26 or later (this Mac runs $(sw_vers -productVersion))." >&2
  exit 1
fi

if [ -n "${TRUG_INSTALL_DIR:-}" ]; then
  INSTALL_DIR="$TRUG_INSTALL_DIR"
elif [ -w /Applications ]; then
  INSTALL_DIR="/Applications"
else
  INSTALL_DIR="$HOME/Applications"
fi
APP="$INSTALL_DIR/Trug.app"
CLI="$APP/Contents/MacOS/trug"

# Trug was called Copista in 0.1.0. Remove that install and carry its settings over. This comes
# before the build, because the build reads its signing settings from the settings folder.
OLD_ID="io.github.agpablo1998.copista"
launchctl bootout "gui/$(id -u)/$OLD_ID" 2>/dev/null || true
pkill -f "/Copista.app/Contents/MacOS/copista" 2>/dev/null || true
for OLD in "/Applications/Copista.app" "$HOME/Applications/Copista.app"; do
  if [ -d "$OLD" ]; then
    tccutil reset ScreenCapture "$OLD_ID" >/dev/null 2>&1 || true
    rm -rf "${OLD:?}"
    echo "Removed the previous version at $OLD"
  fi
done
rm -f "$HOME/Library/LaunchAgents/$OLD_ID.plist"
if [ -d "$HOME/.config/copista" ] && [ ! -e "$HOME/.config/trug" ]; then
  mv "$HOME/.config/copista" "$HOME/.config/trug"
  echo "Moved settings to ~/.config/trug"
fi

scripts/build-app.sh

# Stop every running copy, however and from wherever it was started.
launchctl bootout "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || true
pkill -f "/Trug.app/Contents/MacOS/trug" 2>/dev/null || true

# One copy only. macOS identifies an app by its bundle identifier, and a second bundle with the
# same identifier (an older install in the other Applications folder) confuses the permission
# system. So the other standard location is cleared, and the build output is moved, not copied.
for OTHER in "/Applications/Trug.app" "$HOME/Applications/Trug.app"; do
  if [ "$OTHER" != "$APP" ] && [ -d "$OTHER" ]; then
    rm -rf "${OTHER:?}"
    echo "Removed the older copy at $OTHER"
  fi
done
mkdir -p "$INSTALL_DIR"
rm -rf "${APP:?}"
mv dist/Trug.app "$APP"
rmdir dist 2>/dev/null || true
"$LSREGISTER" -f "$APP" 2>/dev/null || true

# Trug's shortcuts are ⇧⌘2 to ⇧⌘5. macOS's own screenshot shortcuts sit on ⇧⌘3, ⇧⌘4 and ⇧⌘5 and
# would swallow those key presses, so the clashing ones are turned off. Trug remembers which,
# and `trug macos-shortcuts on` (or uninstalling) turns them back on.
# Set TRUG_KEEP_MACOS_SHORTCUTS=1 to leave macOS alone and pick other keys in the config instead.
if [ "${TRUG_KEEP_MACOS_SHORTCUTS:-}" != "1" ]; then
  "$CLI" macos-shortcuts off
fi

"$CLI" login-item on >/dev/null
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"

# Give it a moment to start, then report.
sleep 2
echo
echo "Trug $("$CLI" --version | cut -d' ' -f2) installed at $APP"
if "$CLI" status >/dev/null 2>&1; then
  echo "Status: ready."
else
  echo "Status: running, but it still needs Screen Recording permission."
  echo "ACTION NEEDED (a person, not a script): System Settings > Privacy & Security >"
  echo "  Screen & System Audio Recording > turn on Trug, then choose Quit & Reopen."
fi
echo "Check any time with: \"$CLI\" status"
