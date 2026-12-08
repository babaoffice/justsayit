# JustSayIt app icon

**Default: concept A "Wave to Caret".** Four white sound-wave bars end in a green text caret (I-beam): your voice becomes text at the cursor. It is the most direct picture of the product, stays readable at 16 px (bars plus one stroke), uses Theo blue with green only on the caret, and is clearly not a microphone, ChatDaddy, Typeless, Wispr Flow or SayIt mark.

Switch concept: `tools/make-icon.sh concept-b.svg` (or `concept-c.svg`). It rebuilds `AppIcon.icns`, `MenuBarTemplate.png` and `MenuBarTemplate@2x.png`. Each concept needs a sibling `<name>-glyph.svg` (black 18x18 menu bar glyph). Preview: `python3 -m http.server 4391` here, open `/preview.html`.

Rebuild the .icns after editing an SVG with the same script. Needs Google Chrome (or rsvg-convert), sips and iconutil.
