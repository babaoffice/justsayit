#!/usr/bin/env bash
# Build JustSayIt.app (self-contained: Python + engine inside) in .build/package and, by default, install it in
# ~/Applications. Needs only Apple's Command Line Tools and uv.
#   tools/build-app.sh                # build + install in ~/Applications (development copy)
#   tools/build-app.sh --no-install   # build only (build-dmg.sh uses this)
#   tools/build-app.sh --no-engine    # fast build without the bundled Python; the app then runs the engine from
#                                     # ~/projects/justsayit/engine with uv (this Mac only)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
INSTALL=1; BUNDLE=1
for a in "$@"; do
  case "$a" in
    --no-install) INSTALL=0 ;;
    --no-engine) BUNDLE=0 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done
VERSION="0.2.0"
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
$([ "$BUNDLE" = 1 ] || echo '  <key>JustSayItDevEngine</key><true/>')
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"

# The engine: relocatable Python with its packages (cached, see bundle-python.sh) + server.py and prompts.
if [ "$BUNDLE" = 1 ]; then
  tools/bundle-python.sh
  ditto .build/pybundle/python "$APP/Contents/Resources/python"
  mkdir -p "$APP/Contents/Resources/engine"
  cp ../engine/server.py "$APP/Contents/Resources/engine/server.py"
  ditto ../engine/prompts "$APP/Contents/Resources/engine/prompts"
fi

# SIGNING AND WHAT IT MEANS FOR USERS
# There is no Apple Developer ID on this Mac, so the app is signed ad hoc (like BabaTerm). Consequences:
#  - Gatekeeper does not know the developer. A downloaded copy (DMG) is quarantined and macOS refuses the first
#    launch ("cannot verify the developer"): the user must right-click > Open, or System Settings > Privacy &
#    Security > Open Anyway. After that it runs normally. Copies that never came through a browser are not quarantined.
#  - Ad-hoc signing proves nothing about who built the app; it only detects accidental change. Users who want to
#    check a download compare the SHA-256 that build-dmg.sh writes next to the DMG.
#  - No notarization. Notarizing needs a paid Apple Developer ID certificate (US$99/year): sign with
#    `codesign --options runtime --timestamp --sign "Developer ID Application: ..."`, then `xcrun notarytool submit
#    --wait` and `xcrun stapler staple`. The bundled Python's Mach-O files would need the same Developer ID signature
#    (bundle-python.sh signs them ad hoc) and the entitlements below.
#  - Hardened runtime is on for the app itself (blocks DYLD_* injection, debugger attach, unsigned code pages) with
#    one entitlement: Microphone (a hardened app gets silence without it). It is NOT on for the bundled Python: the
#    engine loads many separately signed extension modules (numpy, MLX, onnxruntime), so it would need
#    disable-library-validation (and probably JIT entitlements for numba/ctypes), which cancels most of the
#    protection. Not tried; the engine only listens on loopback and is guarded by the token (server.py).
# An ad-hoc signature normally changes with every build, which makes macOS forget the Microphone / Accessibility
# permissions. Pinning the designated requirement to the bundle ID keeps them across rebuilds.
# The Mach-O files in the bundled Python were signed by bundle-python.sh; this seals the app around them.
codesign --force --sign - --options runtime --entitlements tools/JustSayIt.entitlements \
  -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
codesign --verify --deep --strict "$APP"
if [ "$BUNDLE" = 1 ]; then
  # Every Mach-O inside must carry a valid signature of its own (not only be covered by the app's resource seal).
  bad=0
  while IFS= read -r -d '' f; do
    [ "$(head -c 4 "$f" | xxd -p)" = "cffaedfe" ] && { codesign --verify --strict "$f" 2>/dev/null || { echo "unsigned: $f"; bad=1; }; }
  done < <(find "$APP/Contents/Resources/python" -type f -print0)
  [ "$bad" = 0 ] || exit 1
fi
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
