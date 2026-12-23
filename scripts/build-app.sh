#!/bin/bash
# Builds dist/Trug.app from source.
#
# Signing: ad-hoc by default, which is all a locally built app needs. With ad-hoc signing macOS
# ties the Screen Recording permission to the exact build, so it asks again after every rebuild.
# To keep the permission across rebuilds, sign with a certificate instead:
#   TRUG_SIGN_IDENTITY="<certificate name>" scripts/build-app.sh
# or put the name in ~/.config/trug/signing-identity (see scripts/create-signing-cert.sh).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(sed -n 's/^let trugVersion = "\(.*\)"/\1/p' Sources/trug/Version.swift)
BUNDLE_ID=$(sed -n 's/^let trugBundleID = "\(.*\)"/\1/p' Sources/trug/Version.swift)
APP="dist/Trug.app"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/trug"

rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/trug"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>Trug</string>
  <key>CFBundleDisplayName</key><string>Trug</string>
  <key>CFBundleExecutable</key><string>trug</string>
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

IDENTITY="${TRUG_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ] && [ -f "$HOME/.config/trug/signing-identity" ]; then
  IDENTITY="$(head -n 1 "$HOME/.config/trug/signing-identity")"
fi
if [ -n "$IDENTITY" ] && security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$APP"
  echo "Signed with: $IDENTITY"
else
  codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
  echo "Signed ad-hoc"
fi
echo "Built $APP (version $VERSION)"
