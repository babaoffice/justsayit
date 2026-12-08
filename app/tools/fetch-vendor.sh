#!/usr/bin/env bash
# Fetches the native libraries JustSayIt links (sherpa-onnx, whisper.cpp, llama.cpp) into app/Vendor/.
#   tools/fetch-vendor.sh            download (HTTPS only), check, unpack, check again. Safe to run again.
#   tools/fetch-vendor.sh --verify   only check that Vendor/ is exactly what is pinned below (build-app.sh runs this)
#
# What is pinned (all in this file, so a change shows up in git):
#  1. SHA-256 of every downloaded file: the three archives and c-api.h.
#  2. A digest of the UNPACKED files the build actually uses (sherpa-onnx lib/ + include/, the macOS slice of each
#     xcframework). Vendor/ is a plain folder anyone with write access can edit between builds; without (2) a
#     swapped libwhisper or libonnxruntime.a would be linked and shipped without a word. With it, build-app.sh stops.
#     The digest is of file contents and symlink targets, not of dates or permissions.
# Updating a library: change its URL + SHA, run this script, copy the "digest" it prints for the new tree into the
# *_TREE line below (the script tells you), run it again.
set -euo pipefail
cd "$(dirname "$0")/.."
V="${JSI_VENDOR_DIR:-$PWD/Vendor}"; D="$V/downloads"
MODE="fetch"
case "${1:-}" in
  "") ;;
  --verify) MODE="verify" ;;
  *) echo "unknown option: $1" >&2; exit 2 ;;
esac

SHERPA_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.3/sherpa-onnx-v2.0.3-osx-arm64-static-no-tts-lib.tar.bz2"
SHERPA_SHA="02d0059b66a8fcd20d711962943b37b59b499536077e6c3a42bb64c3d750455f"
WHISPER_URL="https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-b5907-xcframework.zip"
WHISPER_SHA="2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c"
LLAMA_URL="https://github.com/ggml-org/llama.cpp/releases/download/b13065/llama-b13065-xcframework.zip"
LLAMA_SHA="1b55630e6f37dc157c1e68805c7a76146226458aafdbeb55dc98eb94ee5309b5"
# A raw source file at a release tag: the project publishes no digest, so this one was computed here (and checked
# against a second download) and is pinned from now on.
HEADER_URL="https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v2.0.3/sherpa-onnx/c-api/c-api.h"
HEADER_SHA="1f738de63a206328253ff471edda96b011fa1bd6f2a028f82967a7761abc2edd"
# Digests of the unpacked trees (see tree_digest). Empty until pinned: the script then prints the value to paste.
SHERPA_TREE="d24b406b7b5b3182754f49c0e3283e9706dbfaf60c5561d842690d231a6a3df6"
WHISPER_TREE="acab64175eabbedbdc7bc226e8c0766695069d880f25ccd8a5c5bacd2c1e2d78"
LLAMA_TREE="6237ff6a555950da4753f52a1750f797bebf01604b70ebdd6a27492a9f1160e8"
# What counts for each library: only what is linked or embedded (the iOS / tvOS / visionOS slices are never built).
SHERPA_PATHS="lib include"
WHISPER_PATHS="build-apple/whisper.xcframework/Info.plist build-apple/whisper.xcframework/macos-arm64_x86_64"
LLAMA_PATHS="build-apple/llama.xcframework/Info.plist build-apple/llama.xcframework/macos-arm64_x86_64"

sha() { shasum -a 256 "$1" | awk '{print $1}'; }

# tree_digest <dir> <paths relative to dir...>: SHA-256 over one line per file ("F <sha256> <path>") or symlink
# ("L <path> -> <target>"), sorted by path. Finder's .DS_Store is ignored.
tree_digest() {
  ( cd "$1"; shift
    find "$@" \( -type f -o -type l \) ! -name .DS_Store -print0 | LC_ALL=C sort -z | while IFS= read -r -d '' p; do
      if [ -L "$p" ]; then printf 'L %s -> %s\n' "$p" "$(readlink "$p")"
      else printf 'F %s %s\n' "$(sha "$p")" "$p"; fi
    done | shasum -a 256 | awk '{print $1}' )
}

# check_tree <name> <pin> "<paths>": 0 = matches its pin, 1 = missing or different, 2 = no pin yet (digest printed)
check_tree() {
  local name="$1" want="$2" paths="$3" got
  [ -d "$V/$name" ] || return 1
  # shellcheck disable=SC2086
  got="$(tree_digest "$V/$name" $paths 2>/dev/null)" || return 1
  if [ -z "$want" ]; then echo "  $name digest: $got" >&2; return 2; fi
  [ "$got" = "$want" ] || return 1
}

if [ "$MODE" = "verify" ]; then
  bad=0
  hdr="$V/sherpa-onnx/include/sherpa-onnx-c-api.h"
  if [ ! -f "$hdr" ] || [ "$(sha "$hdr")" != "$HEADER_SHA" ]; then echo "FAIL: sherpa-onnx c-api.h is not the pinned file" >&2; bad=1; fi
  check_tree sherpa-onnx "$SHERPA_TREE" "$SHERPA_PATHS" || { echo "FAIL: Vendor/sherpa-onnx is not what is pinned" >&2; bad=1; }
  check_tree whisper "$WHISPER_TREE" "$WHISPER_PATHS" || { echo "FAIL: Vendor/whisper is not what is pinned" >&2; bad=1; }
  check_tree llama "$LLAMA_TREE" "$LLAMA_PATHS" || { echo "FAIL: Vendor/llama is not what is pinned" >&2; bad=1; }
  if [ "$bad" != 0 ]; then
    echo "Vendor/ was changed or is incomplete. Run tools/fetch-vendor.sh: it unpacks the pinned archives again." >&2
    exit 1
  fi
  echo "vendor verified (pinned archives, header and unpacked trees)"
  exit 0
fi

mkdir -p "$D"
# HTTPS only, for the first request and for every redirect (GitHub redirects to its CDN).
fetch() { # fetch <url> <file> <sha256>
  local url="$1" file="$2" want="$3"
  if [ ! -f "$file" ]; then
    echo "downloading $(basename "$file")"
    curl -fL --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 3 -o "$file.part" "$url"
    mv "$file.part" "$file"
  fi
  if [ "$(sha "$file")" != "$want" ]; then
    echo "FAIL: $(basename "$file") does not match its pinned SHA-256" >&2
    rm -f "$file"; exit 1
  fi
}

fetch "$SHERPA_URL"  "$D/sherpa-onnx-static.tar.bz2" "$SHERPA_SHA"
fetch "$WHISPER_URL" "$D/whisper-xcframework.zip"    "$WHISPER_SHA"
fetch "$LLAMA_URL"   "$D/llama-xcframework.zip"      "$LLAMA_SHA"
fetch "$HEADER_URL"  "$D/c-api.h"                    "$HEADER_SHA"

PINNING=0
# ensure <name> <pin> "<paths>" <unpack command...>: keep the folder if it matches its pin, else unpack it again
# (into a fresh folder, never into an existing one) from the archive checked above, and check the result.
ensure() {
  local name="$1" pin="$2" paths="$3" rc=0
  shift 3
  check_tree "$name" "$pin" "$paths" 2>/dev/null || rc=$?
  if [ "$rc" = 0 ]; then return 0; fi
  if [ "$rc" = 1 ] && [ -d "$V/$name" ]; then
    echo "Vendor/$name does not match its pin: unpacking it again from the verified archive"
  fi
  rm -rf "${V:?}/$name"; mkdir -p "$V/$name"
  "$@"
  if [ "$name" = sherpa-onnx ]; then  # the header goes next to the C module map that Package.swift uses
    mkdir -p "$V/sherpa-onnx/include"
    cp "$D/c-api.h" "$V/sherpa-onnx/include/sherpa-onnx-c-api.h"
  fi
  rc=0
  check_tree "$name" "$pin" "$paths" || rc=$?
  if [ "$rc" = 2 ]; then PINNING=1
  elif [ "$rc" != 0 ]; then
    echo "FAIL: the unpacked $name does not match its pin (the pin is stale, or the archive unpacks differently here)" >&2
    exit 1
  fi
}
ensure sherpa-onnx "$SHERPA_TREE"  "$SHERPA_PATHS"  tar -xjf "$D/sherpa-onnx-static.tar.bz2" -C "$V/sherpa-onnx" --strip-components=1
ensure whisper     "$WHISPER_TREE" "$WHISPER_PATHS"  unzip -q "$D/whisper-xcframework.zip" -d "$V/whisper"
ensure llama       "$LLAMA_TREE"   "$LLAMA_PATHS"    unzip -q "$D/llama-xcframework.zip"   -d "$V/llama"
if [ "$PINNING" = 1 ]; then
  echo "Tree digests are not pinned yet: put the values above into SHERPA_TREE / WHISPER_TREE / LLAMA_TREE at the top of this script, then run it again." >&2
  exit 1
fi
echo "vendor ready:"; ls "$V"
