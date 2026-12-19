#!/bin/bash
# Installs the latest released Copista.app without building it. For Macs that do not have
# Apple's Command Line Tools. Needs only what ships with macOS. Asks no questions and is safe
# to run again.
#
#   curl -fsSLO https://raw.githubusercontent.com/agpablo1998/copista/main/scripts/install-release.sh
#   bash install-release.sh
#
# It checks the download against the release's SHA-256, and, when the GitHub CLI is installed,
# against the build attestation that proves the zip was built by this repository's workflow.
#
# Environment:
#   COPISTA_INSTALL_DIR   where to put Copista.app (default /Applications, else ~/Applications)
#   COPISTA_NO_START=1    unpack and verify only; do not start it or add a login item
set -euo pipefail

REPO="agpablo1998/copista"
BUNDLE_ID="io.github.agpablo1998.copista"
BASE="https://github.com/$REPO/releases/latest/download"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 26 ]; then
  echo "error: Copista needs macOS 26 or later (this Mac runs $(sw_vers -productVersion))." >&2
  exit 1
fi
if [ "$(uname -m)" != "arm64" ]; then
  echo "error: the released app is for Apple silicon. On an Intel Mac, build from source: make install" >&2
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

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT

echo "Downloading the latest release..."
curl -fsSL -o "$WORK/Copista.zip" "$BASE/Copista.zip"
curl -fsSL -o "$WORK/Copista.zip.sha256" "$BASE/Copista.zip.sha256"

EXPECTED="$(cut -d' ' -f1 "$WORK/Copista.zip.sha256")"
ACTUAL="$(shasum -a 256 "$WORK/Copista.zip" | cut -d' ' -f1)"
if [ "$EXPECTED" != "$ACTUAL" ]; then
  echo "error: checksum mismatch. Expected $EXPECTED, got $ACTUAL. Nothing was installed." >&2
  exit 1
fi
echo "Checksum OK: $ACTUAL"

if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  if gh attestation verify "$WORK/Copista.zip" --repo "$REPO" >/dev/null 2>&1; then
    echo "Build attestation OK: built by $REPO's release workflow"
  else
    echo "error: the build attestation did not verify. Nothing was installed." >&2
    exit 1
  fi
else
  echo "Note: GitHub CLI not available, so the build attestation was not checked."
fi

ditto -x -k "$WORK/Copista.zip" "$WORK/unpacked"
codesign --verify --deep --strict "$WORK/unpacked/Copista.app"

if [ "${COPISTA_NO_START:-}" != "1" ]; then
  # Stop every running copy, and keep a single copy on the Mac (see scripts/install.sh).
  launchctl bootout "gui/$(id -u)/$BUNDLE_ID" 2>/dev/null || true
  pkill -f "/Copista.app/Contents/MacOS/copista" 2>/dev/null || true
  for OTHER in "/Applications/Copista.app" "$HOME/Applications/Copista.app"; do
    if [ "$OTHER" != "$APP" ] && [ -d "$OTHER" ]; then
      rm -rf "${OTHER:?}"
      echo "Removed the older copy at $OTHER"
    fi
  done
fi

mkdir -p "$INSTALL_DIR"
rm -rf "${APP:?}"
mv "$WORK/unpacked/Copista.app" "$APP"
echo "Copista $("$CLI" --version | cut -d' ' -f2) installed at $APP"

if [ "${COPISTA_NO_START:-}" = "1" ]; then
  exit 0
fi

"$LSREGISTER" -f "$APP" 2>/dev/null || true
"$CLI" login-item on >/dev/null
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"

sleep 2
if "$CLI" status >/dev/null 2>&1; then
  echo "Status: ready."
else
  echo "Status: running, but it still needs Screen Recording permission."
  echo "Next: \"$CLI\" setup"
  echo "  It opens the right settings pane and waits while the person at the Mac turns Copista on."
fi
