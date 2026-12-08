#!/usr/bin/env bash
# Build the app (code only, about 40 MB; the models download on first run) and wrap it in a disk image for Apple silicon Macs (macOS 14+):
#   tools/build-dmg.sh      -> ~/projects/justsayit/dist/JustSayIt-<version>-arm64.dmg
# The image holds JustSayIt.app and an /Applications shortcut. It is signed ad hoc (no Developer ID on this Mac),
# so on another Mac the first launch needs right-click > Open (or System Settings > Privacy & Security > Open Anyway).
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
codesign --force --sign - "$DMG"
codesign --verify --strict "$DMG"
hdiutil verify "$DMG" >/dev/null
# A checksum to publish beside the download: the ad-hoc signature doesn't say who built it, this lets users compare.
( cd "$DIST" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256" )
echo "Built $DMG ($(du -h "$DMG" | cut -f1))  sha256 in $DMG.sha256"
