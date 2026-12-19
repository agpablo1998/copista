#!/bin/bash
# Builds dist/Copista.app from source.
#
# Signing: ad-hoc by default, which is all a locally built app needs. With ad-hoc signing macOS
# ties the Screen Recording permission to the exact build, so it asks again after every rebuild.
# To keep the permission across rebuilds, sign with a certificate instead:
#   COPISTA_SIGN_IDENTITY="<certificate name>" scripts/build-app.sh
# or put the name in ~/.config/copista/signing-identity (see scripts/create-signing-cert.sh).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(sed -n 's/^let copistaVersion = "\(.*\)"/\1/p' Sources/copista/Version.swift)
BUNDLE_ID=$(sed -n 's/^let copistaBundleID = "\(.*\)"/\1/p' Sources/copista/Version.swift)
APP="dist/Copista.app"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/copista"

rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/copista"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>Copista</string>
  <key>CFBundleDisplayName</key><string>Copista</string>
  <key>CFBundleExecutable</key><string>copista</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict></plist>
PL

IDENTITY="${COPISTA_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ] && [ -f "$HOME/.config/copista/signing-identity" ]; then
  IDENTITY="$(head -n 1 "$HOME/.config/copista/signing-identity")"
fi
if [ -n "$IDENTITY" ] && security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$APP"
  echo "Signed with: $IDENTITY"
else
  codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
  echo "Signed ad-hoc"
fi
echo "Built $APP (version $VERSION)"
