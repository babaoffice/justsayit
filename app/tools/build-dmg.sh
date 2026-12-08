#!/usr/bin/env bash
# Build the app (code only, about 40 MB; the models download on first run) and wrap it in a disk image for Apple silicon Macs (macOS 14+):
#   tools/build-dmg.sh      -> ~/projects/justsayit/dist/JustSayIt-<version>-arm64.dmg
# The image holds JustSayIt.app and an /Applications shortcut. By default it is signed ad hoc (no Developer ID on this
# Mac), so on another Mac the first launch needs right-click > Open (or System Settings > Privacy & Security > Open Anyway).
#
# With an Apple Developer ID (see docs/release-signing.md):
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=justsayit tools/build-dmg.sh
# signs app + DMG with that identity, sends the DMG to Apple's notary service (profile made once with
# `xcrun notarytool store-credentials justsayit`), waits, and staples the ticket, so Gatekeeper opens it with no warning.
# (The notarization step is written from Apple's documentation and has not been run: there is no Developer ID yet.)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
ROOT="$(cd .. && pwd)"
VERSION="$(sed -n 's/^VERSION="\(.*\)"/\1/p' tools/build-app.sh | head -1)"
DIST="$ROOT/dist"
DMG="$DIST/JustSayIt-$VERSION-arm64.dmg"
STAGE=".build/dmg-stage"

tools/build-app.sh --no-install

rm -rf "$STAGE"; mkdir -p "$STAGE" "$DIST"
ditto .build/package/JustSayIt.app "$STAGE/JustSayIt.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
hdiutil create -volname "JustSayIt" -srcfolder "$STAGE" -ov -format UDZO -imagekey zlib-level=9 -fs HFS+ "$DMG" >/dev/null
rm -rf "$STAGE"

IDENT="${SIGN_IDENTITY:--}"
KC_ARGS=()
if [ -n "${SIGN_KEYCHAIN:-}" ]; then KC_ARGS=(--keychain "$SIGN_KEYCHAIN"); fi
case "$IDENT" in
  "Developer ID Application"*)
    codesign --force --sign "$IDENT" --timestamp ${KC_ARGS[@]+"${KC_ARGS[@]}"} "$DMG"
    codesign --verify --strict "$DMG"
    if [ -n "${NOTARY_PROFILE:-}" ]; then
      xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
      xcrun stapler staple "$DMG"
      xcrun stapler validate "$DMG"
      spctl -a -t open --context context:primary-signature -vv "$DMG"
    else
      echo "signed with Developer ID but NOT notarized: set NOTARY_PROFILE to notarize" >&2
    fi
    ;;
  *)
    # Ad hoc (or a local certificate): signing the image proves nothing to Gatekeeper, it only detects damage.
    codesign --force --sign - "$DMG"
    codesign --verify --strict "$DMG"
    ;;
esac
hdiutil verify "$DMG" >/dev/null
# A checksum to publish beside the download: the ad-hoc signature doesn't say who built it, this lets users compare.
( cd "$DIST" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256" )
echo "Built $DMG ($(du -h "$DMG" | cut -f1))  sha256 in $DMG.sha256"
