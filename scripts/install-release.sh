#!/bin/bash
# Installs the latest released Trug.app without building it. For Macs that do not have
# Apple's Command Line Tools. Needs only what ships with macOS. Asks no questions and is safe
# to run again.
#
#   curl -fsSLO https://raw.githubusercontent.com/agpablo1998/trug/main/scripts/install-release.sh
#   bash install-release.sh
#
# It checks the download against the release's SHA-256, and, when the GitHub CLI is installed,
# against the build attestation that proves the zip was built by this repository's workflow.
#
# Environment:
#   TRUG_INSTALL_DIR   where to put Trug.app (default /Applications, else ~/Applications)
#   TRUG_NO_START=1    unpack and verify only; do not start it or add a login item
#   TRUG_KEEP_MACOS_SHORTCUTS=1   do not turn off the built-in macOS screenshot shortcuts
set -euo pipefail

REPO="agpablo1998/trug"
BUNDLE_ID="io.github.agpablo1998.trug"
BASE="https://github.com/$REPO/releases/latest/download"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 26 ]; then
  echo "error: Trug needs macOS 26 or later (this Mac runs $(sw_vers -productVersion))." >&2
  exit 1
fi
if [ "$(uname -m)" != "arm64" ]; then
  echo "error: the released app is for Apple silicon. On an Intel Mac, build from source: make install" >&2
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

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT

echo "Downloading the latest release..."
curl -fsSL -o "$WORK/Trug.zip" "$BASE/Trug.zip"
curl -fsSL -o "$WORK/Trug.zip.sha256" "$BASE/Trug.zip.sha256"

EXPECTED="$(cut -d' ' -f1 "$WORK/Trug.zip.sha256")"
ACTUAL="$(shasum -a 256 "$WORK/Trug.zip" | cut -d' ' -f1)"
if [ "$EXPECTED" != "$ACTUAL" ]; then
  echo "error: checksum mismatch. Expected $EXPECTED, got $ACTUAL. Nothing was installed." >&2
  exit 1
fi
echo "Checksum OK: $ACTUAL"

if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  if gh attestation verify "$WORK/Trug.zip" --repo "$REPO" >/dev/null 2>&1; then
    echo "Build attestation OK: built by $REPO's release workflow"
  else
    echo "error: the build attestation did not verify. Nothing was installed." >&2
    exit 1
  fi
else
  echo "Note: GitHub CLI not available, so the build attestation was not checked."
fi

ditto -x -k "$WORK/Trug.zip" "$WORK/unpacked"
codesign --verify --deep --strict "$WORK/unpacked/Trug.app"

if [ "${TRUG_NO_START:-}" != "1" ]; then
  # Stop every running copy, and keep a single copy on the Mac (see scripts/install.sh).
  launchctl bootout "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || true
  pkill -f "/Trug.app/Contents/MacOS/trug" 2>/dev/null || true
  # Trug was called Copista in 0.1.0. Remove that install and carry its settings over.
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
  for OTHER in "/Applications/Trug.app" "$HOME/Applications/Trug.app"; do
    if [ "$OTHER" != "$APP" ] && [ -d "$OTHER" ]; then
      rm -rf "${OTHER:?}"
      echo "Removed the older copy at $OTHER"
    fi
  done
fi

mkdir -p "$INSTALL_DIR"
rm -rf "${APP:?}"
mv "$WORK/unpacked/Trug.app" "$APP"
echo "Trug $("$CLI" --version | cut -d' ' -f2) installed at $APP"

if [ "${TRUG_NO_START:-}" = "1" ]; then
  exit 0
fi

"$LSREGISTER" -f "$APP" 2>/dev/null || true
# Trug's shortcuts are ⇧⌘2 to ⇧⌘5. macOS's own screenshot shortcuts sit on ⇧⌘3, ⇧⌘4 and ⇧⌘5 and
# would swallow those key presses, so the clashing ones are turned off. Trug remembers which,
# and `trug macos-shortcuts on` (or uninstalling) turns them back on.
if [ "${TRUG_KEEP_MACOS_SHORTCUTS:-}" != "1" ]; then
  "$CLI" macos-shortcuts off
fi

"$CLI" login-item on >/dev/null
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"

sleep 2
if "$CLI" status >/dev/null 2>&1; then
  echo "Status: ready."
else
  echo "Status: running, but it still needs Screen Recording permission."
  echo "Next: \"$CLI\" setup"
  echo "  It opens the right settings pane and waits while the person at the Mac turns Trug on."
fi
