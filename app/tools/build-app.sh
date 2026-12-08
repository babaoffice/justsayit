#!/usr/bin/env bash
# Build JustSayIt.app (all Swift: no Python, no local server) in .build/package and, by default, install it in
# ~/Applications. Needs Apple's Command Line Tools and the native libraries from tools/fetch-vendor.sh.
#   tools/fetch-vendor.sh             # once: sherpa-onnx, whisper.cpp, llama.cpp into Vendor/
#   tools/build-app.sh                # build + install in ~/Applications (development copy)
#   tools/build-app.sh --no-install   # build only (build-dmg.sh uses this)
# The app holds only code (about 40 MB). The speech models (about 3.3 GB) download on first run.
# Signing (see docs/release-signing.md): by default ad hoc. SIGN_IDENTITY="<certificate name>" signs with that
# certificate instead (a local self-signed one from tools/make-local-cert.sh, or a Developer ID Application one).
# If a certificate called "JustSayIt Local Signing" is in your keychain it is used without setting anything.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
INSTALL=1
for a in "$@"; do
  case "$a" in
    --no-install) INSTALL=0 ;;
    *) echo "unknown option: $a" >&2; exit 2 ;;
  esac
done
VERSION="0.4.1"
BUNDLE_ID="com.kennylim.justsayit"
OUT=".build/package"
APP="$OUT/JustSayIt.app"
DEST="$HOME/Applications/JustSayIt.app"

[ -d Vendor/whisper ] && [ -d Vendor/llama ] && [ -d Vendor/sherpa-onnx ] || { echo "Vendor/ is empty: run tools/fetch-vendor.sh first" >&2; exit 1; }
# Vendor/ is a plain folder: check it is still exactly the pinned libraries before anything is compiled from it.
tools/fetch-vendor.sh --verify

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN/JustSayIt" "$APP/Contents/MacOS/JustSayIt"
# Remove debug symbols BEFORE signing (strip would break the signature): they carry the build machine's source paths.
strip -S "$APP/Contents/MacOS/JustSayIt"
# And fail the build if the builder's home folder is still in the binary (a release must not name who built it).
if LC_ALL=C grep -a -q "/Users/${USER:-$(id -un)}" "$APP/Contents/MacOS/JustSayIt"; then
  echo "the binary still contains /Users/${USER:-$(id -un)} (a build-machine path)" >&2
  exit 1
fi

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
cp Resources/Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/Icon/MenuBarTemplate.png Resources/Icon/MenuBarTemplate@2x.png "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>JustSayIt</string>
  <key>CFBundleDisplayName</key><string>JustSayIt</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>JustSayIt</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>LSMultipleInstancesProhibited</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>JustSayIt listens while you hold the push-to-talk key, to turn your speech into text.</string>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"

# SIGNING AND WHAT IT MEANS FOR USERS (details: docs/release-signing.md)
# There is no Apple Developer ID on this Mac, so by default the app is signed ad hoc. Consequences:
#  - Gatekeeper does not know the developer. A downloaded copy (DMG) is quarantined and macOS refuses the first
#    launch ("cannot verify the developer"): the user must right-click > Open, or System Settings > Privacy &
#    Security > Open Anyway. After that it runs normally. Copies that never came through a browser are not quarantined.
#  - Ad-hoc signing proves nothing about who built the app; it only detects accidental change. Users who want to
#    check a download compare the SHA-256 that build-dmg.sh writes next to the DMG.
#  - No notarization (needs a paid Apple Developer ID, US$99/year; steps in docs/release-signing.md).
#  - Hardened runtime is on (blocks DYLD_* injection, debugger attach, unsigned code pages) with one entitlement:
#    Microphone. Ad-hoc and self-signed code has no Team ID, so macOS library validation can never accept the two
#    embedded frameworks (tested: a self-signed certificate fails the same way), and the app also carries
#    disable-library-validation (reason in tools/JustSayIt.entitlements). Signed with an Apple Team ID
#    (Developer ID), the app AND the frameworks share a Team ID, and that entitlement is left out.
# macOS keeps the Microphone / Accessibility / Input Monitoring permissions for a signed app by its "designated
# requirement". An ad-hoc signature's is the exact build (cdhash), so every rebuild asks again. Pinning it to the bundle
# ID alone (the old way) keeps the permissions but lets ANY ad-hoc program that names itself com.kennylim.justsayit
# inherit them: Accessibility and Input Monitoring included. So:
#  - certificate (SIGN_IDENTITY, or "JustSayIt Local Signing"): requirement = this bundle ID AND this certificate.
#    Stable across rebuilds, and only the holder of the certificate's key can match it. Use this for your own Mac.
#  - Developer ID / Apple Development: codesign's own requirement (bundle ID + Team ID).
#  - ad hoc, packaged for others (--no-install, i.e. the DMG): the exact-build requirement. Permissions are asked
#    again on each update, as for any ad-hoc app.
#  - ad hoc, installed on this Mac by this script: the bundle-ID-only requirement (the old behaviour), with a warning.
IDENT="${SIGN_IDENTITY:-}"
KC_ARGS=()
if [ -n "${SIGN_KEYCHAIN:-}" ]; then KC_ARGS=(--keychain "$SIGN_KEYCHAIN"); fi
if [ -z "$IDENT" ] && security find-certificate -c "JustSayIt Local Signing" ${SIGN_KEYCHAIN:+"$SIGN_KEYCHAIN"} >/dev/null 2>&1; then
  IDENT="JustSayIt Local Signing"
fi
IDENT="${IDENT:--}"
case "$IDENT" in
  -) KIND=adhoc ;;
  "Developer ID Application"*|"Apple Development"*|"Apple Distribution"*|"3rd Party Mac Developer Application"*) KIND=apple ;;
  *) KIND=local ;;
esac

ENT="tools/JustSayIt.entitlements"
TS_ARGS=(--timestamp=none)
DR_ARGS=()
case "$KIND" in
  apple)
    # One Team ID for app + frameworks: library validation can stay ON. A timestamp is required for notarization.
    ENT="$OUT/entitlements.plist"; cp tools/JustSayIt.entitlements "$ENT"
    /usr/libexec/PlistBuddy -c "Delete :com.apple.security.cs.disable-library-validation" "$ENT"
    TS_ARGS=(--timestamp)
    ;;
  local)
    CERT_SHA1="$(security find-certificate -c "$IDENT" -Z ${SIGN_KEYCHAIN:+"$SIGN_KEYCHAIN"} 2>/dev/null | awk '/^SHA-1 hash:/ {print $3; exit}')"
    [ -n "$CERT_SHA1" ] || { echo "certificate \"$IDENT\" not found in the keychain" >&2; exit 1; }
    DR_ARGS=(-r="designated => identifier \"$BUNDLE_ID\" and certificate leaf = H\"$CERT_SHA1\"")
    ;;
  adhoc)
    if [ "$INSTALL" = 1 ]; then
      DR_ARGS=(-r="designated => identifier \"$BUNDLE_ID\"")
      echo "warning: ad-hoc install keeps its permissions across rebuilds only because its requirement is the bundle ID alone," >&2
      echo "         so any ad-hoc program named $BUNDLE_ID would inherit them. Run tools/make-local-cert.sh once to fix that." >&2
    fi
    ;;
esac
SIGN=(codesign --force --sign "$IDENT" --options runtime ${KC_ARGS[@]+"${KC_ARGS[@]}"} "${TS_ARGS[@]}")
echo "Signing as: $IDENT ($KIND)"

# Frameworks first (inside out), then the app.
for fw in "$APP"/Contents/Frameworks/*.framework; do
  "${SIGN[@]}" "$fw"
done
"${SIGN[@]}" --entitlements "$ENT" ${DR_ARGS[@]+"${DR_ARGS[@]}"} "$APP"
codesign --verify --deep --strict "$APP"

# Every Mach-O in the app must carry a valid signature of its own, be arm64 only, and load only system libraries or
# its own bundle's (no build-machine path, nothing a user-writable folder could replace).
bad=0
while IFS= read -r -d '' f; do
  if [ "$(head -c 4 "$f" | xxd -p)" = "cffaedfe" ]; then
    codesign --verify --strict "$f" 2>/dev/null || { echo "unsigned: $f"; bad=1; }
    lipo -info "$f" | grep -q "x86_64" && { echo "not thinned: $f"; bad=1; }
    while read -r lib; do
      case "$lib" in
        /System/*|/usr/lib/*|@rpath/*|@executable_path/*|@loader_path/*) ;;
        *) echo "unexpected load path in $f: $lib"; bad=1 ;;
      esac
    done < <(otool -L "$f" | tail -n +2 | awk '{print $1}')
    while read -r rp; do
      case "$rp" in
        @executable_path/../Frameworks|@loader_path) ;;
        *) echo "unexpected rpath in $f: $rp"; bad=1 ;;
      esac
    done < <(otool -l "$f" | awk '/cmd LC_RPATH/ {getline; getline; print $2}')
  fi
done < <(find "$APP/Contents" -type f -print0)
# Entitlements: only Microphone, plus disable-library-validation when there is no Team ID. Nothing that weakens the
# hardened runtime (no DYLD_* variables, no unsigned/JIT memory, no debugger attach).
GOT_ENT="$(codesign -d --entitlements :- "$APP" 2>/dev/null | grep -o 'com\.apple\.[A-Za-z0-9._-]*' | sort -u | tr '\n' ' ')"
WANT_ENT="com.apple.security.device.audio-input "
[ "$KIND" = apple ] || WANT_ENT="com.apple.security.cs.disable-library-validation $WANT_ENT"
[ "$GOT_ENT" = "$WANT_ENT" ] || { echo "entitlements are [$GOT_ENT], expected [$WANT_ENT]" >&2; bad=1; }
for t in "$APP" "$APP"/Contents/Frameworks/*.framework; do
  info="$(codesign -dv "$t" 2>&1)"   # (not piped into grep -q: with pipefail an early exit would count as a failure)
  case "$info" in *"flags="*runtime*) ;; *) echo "hardened runtime missing on $t" >&2; bad=1 ;; esac
done
[ "$bad" = 0 ] || exit 1
# The frameworks must be found through @rpath inside the bundle.
case "$(otool -l "$APP/Contents/MacOS/JustSayIt")" in *"@executable_path/../Frameworks"*) ;; *) echo "rpath missing" >&2; exit 1 ;; esac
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
