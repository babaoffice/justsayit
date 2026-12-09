#!/usr/bin/env bash
# Archives JustSayIt for iPhone and uploads it to App Store Connect (TestFlight), signing with an App Store Connect API key.
#
#   ASC_KEY_ID=ABC123DEFG ASC_ISSUER_ID=69a6de7e-... ASC_KEY_PATH=~/keys/AuthKey_ABC123DEFG.p8 TEAM_ID=XXXXXXXXXX \
#     tools/testflight.sh
#
# Options:  --dry-run   print every command, run nothing that signs or uploads
# Env:      BUILD_NUMBER (default: date +%Y%m%d%H%M, must go up for every upload)
#           UPLOAD_MODE  xcodebuild (default) | altool
#
# Steps: xcodegen -> fetch vendor libs -> xcodebuild archive (automatic signing, -allowProvisioningUpdates with the API key,
# which creates / refreshes the profiles for the app, the keyboard and the App Group) -> upload.
#  - xcodebuild (default): `xcodebuild -exportArchive` with `destination = upload` in ExportOptions.plist signs the .ipa
#    and sends it to App Store Connect in one step. This is Apple's current way (it replaced Xcode's Organizer upload).
#  - altool: exports an .ipa, then `xcrun altool --upload-app`. Still works with an API key, but Apple points to
#    Transporter / xcodebuild for new setups. Needs the key at ~/.appstoreconnect/private_keys/AuthKey_<ID>.p8 (copied here).
#  (`notarytool` is for Mac apps outside the Mac App Store; iOS never uses it.)
set -euo pipefail
cd "$(dirname "$0")/.."

DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1
run() { if [ "$DRY" = 1 ]; then printf 'DRY RUN:'; printf ' %q' "$@"; echo; else "$@"; fi; }

: "${ASC_KEY_ID:?set ASC_KEY_ID (the key id, e.g. ABC123DEFG)}"
: "${ASC_ISSUER_ID:?set ASC_ISSUER_ID (the issuer UUID shown above the keys list in App Store Connect)}"
: "${ASC_KEY_PATH:?set ASC_KEY_PATH (path to AuthKey_<id>.p8)}"
: "${TEAM_ID:?set TEAM_ID (10-character Apple Developer Team ID)}"
[ -f "$ASC_KEY_PATH" ] || { echo "ASC_KEY_PATH does not exist: $ASC_KEY_PATH" >&2; exit 1; }

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
UPLOAD_MODE="${UPLOAD_MODE:-xcodebuild}"
OUT="$PWD/build/testflight"
ARCHIVE="$OUT/JustSayIt.xcarchive"
AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")

command -v xcodegen >/dev/null || { echo "install XcodeGen first: brew install xcodegen" >&2; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT"

echo "== 1/4 project + libraries"
xcodegen generate
tools/fetch-vendor.sh

echo "== 2/4 archive (build $BUILD_NUMBER)"
run xcodebuild archive \
  -project JustSayIt.xcodeproj -scheme JustSayIt -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" \
  DEVELOPMENT_TEAM="$TEAM_ID" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  "${AUTH[@]}"

echo "== 3/4 export options"
cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>destination</key><string>$( [ "$UPLOAD_MODE" = altool ] && echo export || echo upload )</string>
</dict></plist>
PLIST

echo "== 4/4 upload ($UPLOAD_MODE)"
if [ "$UPLOAD_MODE" = altool ]; then
  run xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT/export" -exportOptionsPlist "$OUT/ExportOptions.plist" "${AUTH[@]}"
  mkdir -p "$HOME/.appstoreconnect/private_keys"
  [ "$DRY" = 1 ] || cp -n "$ASC_KEY_PATH" "$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8"
  run xcrun altool --upload-app -f "$OUT/export/JustSayIt.ipa" -t ios --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"
else
  run xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT/export" -exportOptionsPlist "$OUT/ExportOptions.plist" "${AUTH[@]}"
fi
echo "done. The build shows up in App Store Connect > TestFlight after processing (a few minutes)."
