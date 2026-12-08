#!/usr/bin/env bash
# Regenerate AppIcon.icns, MenuBarTemplate.png and MenuBarTemplate@2x.png from one concept.
#   tools/make-icon.sh concept-a.svg        (default: the concept named in README.md)
# Needs: macOS sips + iconutil, and rsvg-convert OR Google Chrome (headless) to rasterise the SVG.
# The menu bar glyph is the sibling file <concept>-glyph.svg (black, 18x18 viewBox).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SVG="${1:-$HERE/concept-a.svg}"
[ -f "$SVG" ] || SVG="$HERE/$1"
[ -f "$SVG" ] || { echo "no such concept: $1" >&2; exit 1; }
GLYPH="${SVG%.svg}-glyph.svg"
[ -f "$GLYPH" ] || { echo "missing glyph file: $GLYPH" >&2; exit 1; }
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# render <svg> <out.png> <px>: transparent background
render() {
  if command -v rsvg-convert >/dev/null 2>&1; then
    rsvg-convert -w "$3" -h "$3" "$1" -o "$2"
  elif [ -x "$CHROME" ]; then
    printf '<html><body style="margin:0;background:transparent"><img src="file://%s" width="%s" height="%s" style="display:block"></body></html>' "$1" "$3" "$3" > "$TMP/p.html"
    "$CHROME" --headless=new --disable-gpu --hide-scrollbars --default-background-color=00000000 \
      --window-size="$3,$3" --screenshot="$2" "file://$TMP/p.html" >/dev/null 2>&1
  else
    echo "need rsvg-convert or Google Chrome" >&2; exit 1
  fi
  [ -s "$2" ] || { echo "render failed: $1" >&2; exit 1; }
}

render "$SVG" "$TMP/master.png" 1024
SET="$TMP/AppIcon.iconset"; mkdir "$SET"
for spec in 16:16x16 32:16x16@2x 32:32x32 64:32x32@2x 128:128x128 256:128x128@2x 256:256x256 512:256x256@2x 512:512x512 1024:512x512@2x; do
  px="${spec%%:*}"; name="${spec#*:}"
  if [ "$px" = 1024 ]; then cp "$TMP/master.png" "$SET/icon_$name.png"
  else sips -z "$px" "$px" "$TMP/master.png" --out "$SET/icon_$name.png" >/dev/null; fi
done
iconutil -c icns "$SET" -o "$HERE/AppIcon.icns"

# Menu bar template glyph: black on transparent, 18 pt (18 px and 36 px)
render "$GLYPH" "$TMP/glyph.png" 1024
sips -z 18 18 "$TMP/glyph.png" --out "$HERE/MenuBarTemplate.png" >/dev/null
sips -z 36 36 "$TMP/glyph.png" --out "$HERE/MenuBarTemplate@2x.png" >/dev/null
echo "OK from $(basename "$SVG"): AppIcon.icns, MenuBarTemplate.png, MenuBarTemplate@2x.png in $HERE"
