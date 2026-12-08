#!/usr/bin/env bash
# Build JustSayIt.app (all Swift: no Python, no local server) in .build/package and, by default, install it in
# ~/Applications. Needs Apple's Command Line Tools and the native libraries from tools/fetch-vendor.sh.
#   tools/fetch-vendor.sh             # once: sherpa-onnx, whisper.cpp, llama.cpp into Vendor/
#   tools/build-app.sh                # build + install in ~/Applications (development copy)
#   tools/build-app.sh --no-install   # build only (build-dmg.sh uses this)
# The app holds only code (about 40 MB). The speech models (about 3.3 GB) download on first run.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
INSTALL=1
for a in "$@"; do
  case "$a" in
    --no-install) INSTALL=0 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done
VERSION="0.3.0"
BUNDLE_ID="com.kennylim.justsayit"
OUT=".build/package"
APP="$OUT/JustSayIt.app"
DEST="$HOME/Applications/JustSayIt.app"

[ -d Vendor/whisper ] && [ -d Vendor/llama ] && [ -d Vendor/sherpa-onnx ] || { echo "Vendor/ is empty: run tools/fetch-vendor.sh first" >&2; exit 1; }

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN/JustSayIt" "$APP/Contents/MacOS/JustSayIt"

# whisper.cpp and llama.cpp are dynamic frameworks (each with its own ggml). Take the copies SwiftPM put beside the
# binary, else the ones in Vendor/. They ship as x86_64+arm64; this app is arm64 only, so thin them (saves ~22 MB).
for fw in whisper llama; do
  src="$BIN/$fw.framework"
  [ -d "$src" ] || src="$(echo Vendor/$fw/build-apple/$fw.xcframework/macos-*/$fw.framework)"
  [ -d "$src" ] || { echo "$fw.framework not found (run tools/fetch-vendor.sh)" >&2; exit 1; }
  ditto "$src" "$APP/Contents/Frameworks/$fw.framework"
  while IFS= read -r -d '' f; do
    if lipo -info "$f" 2>/dev/null | grep -q "Architectures in the fat file"; then
      lipo -thin arm64 "$f" -output "$f.arm64" && mv "$f.arm64" "$f"
    fi
  done < <(find "$APP/Contents/Frameworks/$fw.framework/Versions" -maxdepth 2 -type f -name "$fw" -print0)
done

# SwiftPM resource bundle of JSICore (prompts, models.json), read through Bundle.module.
cp -R "$BIN/JSICore_JSICore.bundle" "$APP/Contents/Resources/JSICore_JSICore.bundle"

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
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"

# SIGNING AND WHAT IT MEANS FOR USERS
# There is no Apple Developer ID on this Mac, so the app is signed ad hoc (like BabaTerm). Consequences:
#  - Gatekeeper does not know the developer. A downloaded copy (DMG) is quarantined and macOS refuses the first
#    launch ("cannot verify the developer"): the user must right-click > Open, or System Settings > Privacy &
#    Security > Open Anyway. After that it runs normally. Copies that never came through a browser are not quarantined.
#  - Ad-hoc signing proves nothing about who built the app; it only detects accidental change. Users who want to
#    check a download compare the SHA-256 that build-dmg.sh writes next to the DMG.
#  - No notarization. Notarizing needs a paid Apple Developer ID certificate (US$99/year): sign with
#    `codesign --options runtime --timestamp --sign "Developer ID Application: ..."` (frameworks first, then the app),
#    then `xcrun notarytool submit --wait` and `xcrun stapler staple`.
#  - Hardened runtime is on for the app (blocks DYLD_* injection, debugger attach, unsigned code pages) with one
#    entitlement: Microphone (a hardened app gets silence without it). The two embedded frameworks are signed the same
#    way first. Ad-hoc frameworks need disable-library-validation as well (reason in tools/JustSayIt.entitlements).
# An ad-hoc signature normally changes with every build, which makes macOS forget the Microphone / Accessibility
# permissions. Pinning the designated requirement to the bundle ID keeps them across rebuilds.
for fw in "$APP"/Contents/Frameworks/*.framework; do
  codesign --force --sign - --options runtime "$fw"
done
codesign --force --sign - --options runtime --entitlements tools/JustSayIt.entitlements \
  -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
codesign --verify --deep --strict "$APP"
# Every Mach-O in the app must carry a valid signature of its own, and be arm64 only.
bad=0
while IFS= read -r -d '' f; do
  if [ "$(head -c 4 "$f" | xxd -p)" = "cffaedfe" ]; then
    codesign --verify --strict "$f" 2>/dev/null || { echo "unsigned: $f"; bad=1; }
    lipo -info "$f" | grep -q "x86_64" && { echo "not thinned: $f"; bad=1; }
  fi
done < <(find "$APP/Contents" -type f -print0)
[ "$bad" = 0 ] || exit 1
# The frameworks must be found through @rpath inside the bundle.
otool -l "$APP/Contents/MacOS/JustSayIt" | grep -q "@executable_path/../Frameworks" || { echo "rpath missing" >&2; exit 1; }
echo "Built $APP ($(du -sh "$APP" | cut -f1))"
[ "$INSTALL" = 1 ] || exit 0

# Quit a running copy (ours only) before replacing it.
if pgrep -f "$DEST/Contents/MacOS/JustSayIt" >/dev/null 2>&1; then
  osascript -e 'tell application id "com.kennylim.justsayit" to quit' >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$DEST/Contents/MacOS/JustSayIt" >/dev/null 2>&1 || break; sleep 0.5; done
fi
mkdir -p "$HOME/Applications"
rm -rf "$OUT/new"; ditto "$APP" "$OUT/new"
rm -rf "$DEST"
mv "$OUT/new" "$DEST"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true
echo "Installed JustSayIt $VERSION in $DEST"
echo "Start it with: open ~/Applications/JustSayIt.app"
