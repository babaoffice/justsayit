#!/usr/bin/env bash
# Fetches the native library the iOS app links (sherpa-onnx + onnxruntime, static, no TTS) into ios/Vendor/.
#   tools/fetch-vendor.sh            download (HTTPS only), check, unpack, check again. Safe to run again.
#   tools/fetch-vendor.sh --verify   only check that Vendor/ is exactly what is pinned below
#
# Same rules as the Mac app's app/tools/fetch-vendor.sh: every download is pinned by SHA-256, and so is the unpacked
# tree the build really links, so a swapped file in Vendor/ stops the build instead of being shipped.
#
# What is pinned:
#  - sherpa-onnx v1.13.4 "ios-no-tts" archive. It is the newest release that ships an iOS build: the project stopped
#    publishing iOS archives after v1.13.4 (v1.13.5 to v2.0.3 have none). The Mac app uses v2.0.3; the C functions
#    and structs JustSayIt calls (Silero VAD, SenseVoice) are the same in both. Updating = change the lines below.
#  - The archive holds sherpa-onnx.xcframework (static, iOS device + simulator) and onnxruntime.xcframework (a static
#    library in a framework wrapper, 1.27.0).
set -euo pipefail
cd "$(dirname "$0")/.."
V="${JSI_IOS_VENDOR_DIR:-$PWD/Vendor}"; D="$V/downloads"
MODE="fetch"
case "${1:-}" in
  "") ;;
  --verify) MODE="verify" ;;
  *) echo "unknown option: $1" >&2; exit 2 ;;
esac

SHERPA_VERSION="v1.13.4"
SHERPA_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.13.4/sherpa-onnx-v1.13.4-ios-no-tts.tar.bz2"
SHERPA_SHA="dcc5f1748144e88bdb17dfb7b9e5d06d194f478cdb6047adc133f9480c473b1a"
# SHA-256 over "F <sha256> <path>" lines of the files that are linked (see tree_digest). Filled in by the first run.
SHERPA_TREE="c5d3044003d94bd37847c878899559b855d4018d53f7a29c00f37c5244876c77"
# What counts: the two libraries and the C header. (Paths inside the unpacked archive.)
B="build-ios-no-tts"
SHERPA_PATHS="$B/sherpa-onnx.xcframework/Info.plist $B/sherpa-onnx.xcframework/ios-arm64/sherpa-onnx.a $B/sherpa-onnx.xcframework/ios-arm64_x86_64-simulator/sherpa-onnx.a $B/sherpa-onnx.xcframework/Headers/sherpa-onnx/c-api/c-api.h $B/ios-onnxruntime/1.27.0/onnxruntime.xcframework"

sha() { shasum -a 256 "$1" | awk '{print $1}'; }

# tree_digest <dir> <paths relative to dir...>
tree_digest() {
  ( cd "$1"; shift
    # shellcheck disable=SC2068
    find "$@" \( -type f -o -type l \) ! -name .DS_Store -print0 | LC_ALL=C sort -z | while IFS= read -r -d '' p; do
      if [ -L "$p" ]; then printf 'L %s -> %s\n' "$p" "$(readlink "$p")"
      else printf 'F %s %s\n' "$(sha "$p")" "$p"; fi
    done | shasum -a 256 | awk '{print $1}' )
}

SRC="$V/sherpa-onnx-src"   # the unpacked archive, exactly as shipped
OUT="$V/sherpa-onnx"       # what Xcode uses: two xcframeworks + include/ (header + module map)

link_layout() {
  rm -rf "$OUT"; mkdir -p "$OUT/include"
  cp -R "$SRC/$B/sherpa-onnx.xcframework" "$OUT/sherpa-onnx.xcframework"
  cp -R "$SRC/$B/ios-onnxruntime/1.27.0/onnxruntime.xcframework" "$OUT/onnxruntime.xcframework"
  cp "$SRC/$B/sherpa-onnx.xcframework/Headers/sherpa-onnx/c-api/c-api.h" "$OUT/include/c-api.h"
  # The Swift module name the shared SherpaBackend.swift imports.
  printf 'module CSherpaOnnx {\n  header "c-api.h"\n  export *\n}\n' > "$OUT/include/module.modulemap"
}

if [ "$MODE" = "verify" ]; then
  [ -d "$SRC" ] || { echo "FAIL: Vendor/ is missing, run tools/fetch-vendor.sh" >&2; exit 1; }
  # shellcheck disable=SC2086
  got="$(tree_digest "$SRC" $SHERPA_PATHS)"
  if [ "$got" != "$SHERPA_TREE" ]; then echo "FAIL: Vendor/sherpa-onnx-src is not what is pinned" >&2; exit 1; fi
  [ -f "$OUT/include/module.modulemap" ] && [ -d "$OUT/sherpa-onnx.xcframework" ] && [ -d "$OUT/onnxruntime.xcframework" ] \
    || { echo "FAIL: Vendor/sherpa-onnx is incomplete, run tools/fetch-vendor.sh" >&2; exit 1; }
  echo "vendor verified (sherpa-onnx $SHERPA_VERSION iOS)"
  exit 0
fi

mkdir -p "$D"
file="$D/sherpa-onnx-ios.tar.bz2"
if [ ! -f "$file" ]; then
  echo "downloading sherpa-onnx $SHERPA_VERSION iOS (41 MB)"
  curl -fL --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 3 -o "$file.part" "$SHERPA_URL"
  mv "$file.part" "$file"
fi
if [ "$(sha "$file")" != "$SHERPA_SHA" ]; then
  echo "FAIL: the archive does not match its pinned SHA-256" >&2; rm -f "$file"; exit 1
fi

need_unpack=1
# shellcheck disable=SC2086
if [ -d "$SRC" ] && [ "$(tree_digest "$SRC" $SHERPA_PATHS 2>/dev/null || true)" = "$SHERPA_TREE" ]; then need_unpack=0; fi
if [ "$need_unpack" = 1 ]; then
  rm -rf "$SRC"; mkdir -p "$SRC"
  tar -xjf "$file" -C "$SRC"
  # shellcheck disable=SC2086
  got="$(tree_digest "$SRC" $SHERPA_PATHS)"
  if [ "$SHERPA_TREE" = "@@SHERPA_TREE@@" ]; then
    echo "The unpacked tree is not pinned yet. Put this into SHERPA_TREE at the top of this script, then run it again:" >&2
    echo "  $got" >&2
    exit 1
  fi
  if [ "$got" != "$SHERPA_TREE" ]; then
    echo "FAIL: the unpacked archive does not match its pin" >&2; exit 1
  fi
fi
link_layout
echo "vendor ready: $OUT"
