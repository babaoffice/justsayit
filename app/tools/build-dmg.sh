#!/usr/bin/env bash
# Build the app (code only, about 40 MB; the models download on first run) and wrap it in a disk image for Apple silicon Macs (macOS 14+):
#   tools/build-dmg.sh      -> ~/projects/justsayit/dist/JustSayIt-<version>-arm64.dmg   (JSI_VERSION=0.5.0 for another number)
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
VERSION="${JSI_VERSION:-$(sed -n 's/^DEFAULT_VERSION="\([^"]*\)".*/\1/p' tools/build-app.sh | head -1)}"
DIST="$ROOT/dist"
DMG="$DIST/JustSayIt-$VERSION-arm64.dmg"
STAGE=".build/dmg-stage"

# --no-build: use the .build/package/JustSayIt.app that is already there (release.sh builds once, then makes the zip and the DMG).
if [ "${1:-}" = "--no-build" ]; then
  [ -d .build/package/JustSayIt.app ] || { echo "no built app: run tools/build-app.sh --no-install first" >&2; exit 1; }
else
  tools/build-app.sh --no-install --version "$VERSION"
fi

rm -rf "$STAGE"; mkdir -p "$STAGE" "$DIST"
ditto .build/package/JustSayIt.app "$STAGE/JustSayIt.app"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/How to open 如何打開.txt" <<NOTE
JustSayIt $VERSION for Apple silicon Macs (M1 or newer), macOS 14+

INSTALL
1. Drag JustSayIt into Applications.
2. Open it. If macOS says it can't check the app (not notarized yet): click Done,
   open System Settings > Privacy & Security, click "Open Anyway", open it again.
3. Allow Microphone and Accessibility (Accessibility lets it type where your cursor is).
4. The first run downloads the speech models (about 3.3 GB) once; then it works offline.

USE: hold Right Option, speak, let go. The text is typed where your cursor is.

安裝
1. 將 JustSayIt 拖入 Applications。
2. 打開。如 macOS 話無法檢查此 App（暫未經 Apple 公證）：按「完成」，
   去「系統設定 > 私隱與安全性」，按「仍要打開」，再打開一次。
3. 允許「咪高峰」及「輔助使用」（用來將文字輸入到游標位置）。
4. 第一次會下載語音模型（約 3.3 GB），之後可完全離線使用。

使用：按住右邊 Option 說話，放開即出字。
NOTE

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
