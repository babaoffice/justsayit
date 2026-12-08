#!/usr/bin/env bash
# Builds a beta release and prepares it for the in-app updater (Sparkle 2). Nothing is deployed or pushed.
#
#   tools/release.sh 0.5.0 "Faster start. Fixes the paste delay in Chrome."
#     (several lines in the notes become a bullet list)
#
# What it does:
#   1. tools/build-app.sh --no-install --version <version>  (signed with "JustSayIt Local Signing" when it exists)
#   2. JustSayIt-<version>.zip (ditto, keeps the signature) signed with the EdDSA key ~/.config/justsayit/sparkle_ed25519
#   3. beta/updates/appcast.xml (committed): this version added as the NEWEST item (minimumSystemVersion 14.0, short HTML
#      notes); an older entry with the same version is replaced, the others stay
#   4. the zip -> beta/updates/ (git-ignored by beta/.gitignore; the Worker deploy carries it), the DMG
#      (tools/build-dmg.sh) -> dist/, and DMG_NAME in beta/cf/wrangler.jsonc is set to it
# Then it prints the steps that are left (deploy and push are yours).
#
# Everything lives in this repo's beta/ folder (JSI_BETA_DIR=<dir> for another one, tests only). The enclosure URL is
# https://justsayit-beta.justsayit.workers.dev/updates/<zip>; the Worker adds the ?k= key to it (JSI_FEED_BASE=<url> to change the host).
# Update test (never for a real release): JSI_BUNDLE_ID=com.kennylim.justsayit.updatetest JSI_FEED_URL=http://127.0.0.1:8099/appcast.xml
# JSI_FEED_BASE=http://127.0.0.1:8099/updates JSI_BETA_DIR=<scratch dir with updates/ and cf/> JSI_TEST_AUTOINSTALL=1 tools/release.sh 0.5.0 "test"
# (a test bundle ID skips the DMG).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
APP_DIR="$(pwd)"
[ $# -eq 2 ] || { echo 'usage: tools/release.sh <version> "<notes>"   e.g. tools/release.sh 0.5.0 "Faster start."' >&2; exit 2; }
VERSION="$1"; NOTES="$2"
case "$VERSION" in [0-9]*.[0-9]*) ;; *) echo "version \"$VERSION\" is not like 0.5.0" >&2; exit 2 ;; esac
[ -n "${NOTES//[[:space:]]/}" ] || { echo "the release notes are empty" >&2; exit 2; }

ROOT="$(cd .. && pwd)"
BETA="${JSI_BETA_DIR:-$ROOT/beta}"
FEED_BASE="${JSI_FEED_BASE:-https://justsayit-beta.justsayit.workers.dev}"
case "$FEED_BASE" in */updates) ENC_BASE="$FEED_BASE" ;; *) ENC_BASE="$FEED_BASE/updates" ;; esac
KEY_FILE="${JSI_SPARKLE_KEY_FILE:-$HOME/.config/justsayit/sparkle_ed25519}"
[ -s "$KEY_FILE" ] || { echo "EdDSA private key not found: $KEY_FILE" >&2; exit 1; }
[ -d "$BETA" ] || { echo "beta folder not found: $BETA" >&2; exit 1; }
TEST_BUILD=0
case "${JSI_BUNDLE_ID:-}" in *.updatetest) TEST_BUILD=1 ;; esac

export JSI_VERSION="$VERSION"
tools/build-app.sh --no-install --version "$VERSION"
APP=".build/package/JustSayIt.app"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")" = "$VERSION" ] || { echo "the built app is not version $VERSION" >&2; exit 1; }

SIGN_UPDATE="$(echo .build/artifacts/sparkle/Sparkle/bin/sign_update)"
[ -x "$SIGN_UPDATE" ] || { echo "sign_update not found (swift package resolve)" >&2; exit 1; }

ZIP_NAME="JustSayIt-$VERSION.zip"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/jsi-release.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
ditto -c -k --keepParent "$APP" "$STAGE/$ZIP_NAME"
# --ed-key-file reads the private key from the file; nothing is printed except the signature and length.
SIG_LINE="$("$SIGN_UPDATE" --ed-key-file "$KEY_FILE" "$STAGE/$ZIP_NAME")"
ED_SIG="$(printf '%s' "$SIG_LINE" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p')"
LENGTH="$(printf '%s' "$SIG_LINE" | sed -n 's/.*length="\([0-9]*\)".*/\1/p')"
[ -n "$ED_SIG" ] && [ -n "$LENGTH" ] || { echo "sign_update gave no signature" >&2; exit 1; }
"$SIGN_UPDATE" --ed-key-file "$KEY_FILE" --verify "$STAGE/$ZIP_NAME" "$ED_SIG" >/dev/null || { echo "the zip signature does not verify" >&2; exit 1; }

mkdir -p "$BETA/updates"
cp "$STAGE/$ZIP_NAME" "$BETA/updates/$ZIP_NAME"

python3 -I - "$BETA/updates/appcast.xml" "$VERSION" "$NOTES" "$ENC_BASE/$ZIP_NAME" "$LENGTH" "$ED_SIG" <<'PY'
import re, sys, html, email.utils, os
path, version, notes, url, length, sig = sys.argv[1:7]
lines = [l.strip() for l in notes.splitlines() if l.strip()]
body = "<p>%s</p>" % html.escape(lines[0]) if len(lines) == 1 else "<ul>%s</ul>" % "".join("<li>%s</li>" % html.escape(l.lstrip("-* ")) for l in lines)
item = f"""    <item>
      <title>Version {version}</title>
      <pubDate>{email.utils.formatdate(localtime=False)}</pubDate>
      <sparkle:version>{version}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <description><![CDATA[{body}]]></description>
      <enclosure url="{html.escape(url, quote=True)}" length="{length}" type="application/octet-stream" sparkle:edSignature="{sig}"/>
    </item>
"""
head = """<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschek.com/xmlns/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>JustSayIt</title>
    <link>https://justsayit-beta.justsayit.workers.dev/</link>
    <description>JustSayIt beta updates</description>
    <language>en</language>
"""
tail = "  </channel>\n</rss>\n"
items = []
if os.path.exists(path):
    old = open(path, encoding="utf-8").read()
    items = re.findall(r"    <item>.*?</item>\n", old, flags=re.S)
    items = [i for i in items if "<sparkle:version>%s</sparkle:version>" % version not in i]
open(path + ".tmp", "w", encoding="utf-8").write(head + item + "".join(items) + tail)
os.replace(path + ".tmp", path)
PY
xmllint --noout "$BETA/updates/appcast.xml"

DMG_OUT=""
if [ "$TEST_BUILD" = 0 ]; then
  tools/build-dmg.sh --no-build
  DMG="$ROOT/dist/JustSayIt-$VERSION-arm64.dmg"
  [ -f "$DMG" ] || { echo "DMG not found: $DMG" >&2; exit 1; }
  DMG_OUT="$DMG"
  # the Worker serves the DMG named in wrangler.jsonc (beta/cf/build.sh copies it from dist/)
  sed -i '' "s/\"DMG_NAME\": *\"[^\"]*\"/\"DMG_NAME\": \"$(basename "$DMG")\"/" "$BETA/cf/wrangler.jsonc"
fi

echo
echo "Release $VERSION prepared (nothing deployed, nothing pushed):"
echo "  zip      $BETA/updates/$ZIP_NAME  ($LENGTH bytes, EdDSA signed, git-ignored)"
echo "  appcast  $BETA/updates/appcast.xml  (newest first)"
[ -z "$DMG_OUT" ] || echo "  dmg      $DMG_OUT  (DMG_NAME in beta/cf/wrangler.jsonc updated)"
cat <<EOF

Next steps (yours):
  1. Read the appcast and the notes:  less "$BETA/updates/appcast.xml"
  2. Commit:                          git add beta/updates/appcast.xml beta/cf/wrangler.jsonc && git commit -m "beta: JustSayIt $VERSION"
  3. Deploy the Worker (the zip and DMG are not in git, so deploy from this Mac):
       cd beta/cf && ./build.sh && set -a && . ~/.config/justsayit/cloudflare.env && set +a && npx wrangler deploy
     (once, if not done yet: npx wrangler secret put UPDATE_KEY, value = the contents of ~/.config/justsayit/update.key)
  4. Check the live feed:              curl -s "https://justsayit-beta.justsayit.workers.dev/updates/appcast.xml?k=\$(cat ~/.config/justsayit/update.key)" | head -20
  5. Push when you are happy (and bump DEFAULT_VERSION in app/tools/build-app.sh when the version is final).
EOF
