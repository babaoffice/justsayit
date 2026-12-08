#!/usr/bin/env bash
# Build JustSayIt.app and install it in ~/Applications. Needs only Apple's Command Line Tools.
#   tools/build-app.sh
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
VERSION="0.1.0"
BUNDLE_ID="com.kennylim.justsayit"
OUT=".build/package"
APP="$OUT/JustSayIt.app"
DEST="$HOME/Applications/JustSayIt.app"

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/JustSayIt" "$APP/Contents/MacOS/JustSayIt"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>JustSayIt</string>
  <key>CFBundleDisplayName</key><string>JustSayIt</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>JustSayIt</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>JustSayIt listens while you hold the push-to-talk key, to turn your speech into text.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"

# No developer certificate on this Mac, so it is signed ad hoc, like BabaTerm. An ad-hoc signature normally
# changes with every build, which makes macOS forget the Microphone / Accessibility permissions. Pinning the
# designated requirement to the bundle ID keeps them across rebuilds.
codesign --force --sign - -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
codesign --verify --strict "$APP"

# Quit a running copy (ours only) before replacing it.
if pgrep -f "$DEST/Contents/MacOS/JustSayIt" >/dev/null 2>&1; then
  osascript -e 'tell application id "com.kennylim.justsayit" to quit' >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$DEST/Contents/MacOS/JustSayIt" >/dev/null 2>&1 || break; sleep 0.5; done
fi
mkdir -p "$HOME/Applications"
rm -rf "$OUT/new"; cp -R "$APP" "$OUT/new"
rm -rf "$DEST"
mv "$OUT/new" "$DEST"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true
echo "Installed JustSayIt $VERSION in $DEST"
echo "Start it with: open ~/Applications/JustSayIt.app"
