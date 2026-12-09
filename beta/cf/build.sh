#!/bin/sh
# Fill public/ for the Worker: the site straight from ../../site (one copy of the site) and the DMG named in
# wrangler.jsonc (DMG_NAME) from ../../dist. Update archives (Sparkle) come from ../updates when present.
set -e; cd "$(dirname "$0")"
DMG=$(sed -n 's/.*"DMG_NAME": *"\([^"]*\)".*/\1/p' wrangler.jsonc)
[ -f "../../dist/$DMG" ] || { echo "missing dist/$DMG (build it with app/tools/build-dmg.sh)"; exit 1; }
rm -rf public && mkdir -p public/_files
cp -R ../../site/. public/ && cp "../../dist/$DMG" public/_files/
WIN=$(sed -n 's/.*"WIN_NAME": *"\([^"]*\)".*/\1/p' wrangler.jsonc)
if [ -n "$WIN" ]; then [ -f "../../dist/$WIN" ] || { echo "missing dist/$WIN (Windows installer from the Windows app CI)"; exit 1; }; cp "../../dist/$WIN" public/_files/; fi
if [ -d ../updates ]; then mkdir -p public/_updates && cp -R ../updates/. public/_updates/; fi
echo "public/ ready: site + $DMG${WIN:+ + $WIN}"
