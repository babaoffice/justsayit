#!/usr/bin/env bash
# Fetches the native libraries JustSayIt links (sherpa-onnx, whisper.cpp, llama.cpp) into app/Vendor/.
# Uses app/Vendor/downloads/* when present, else downloads from the pinned release URLs. Every file is checked
# against a pinned SHA-256 before it is unpacked. Safe to run again.
set -euo pipefail
cd "$(dirname "$0")/.."
V="$PWD/Vendor"; D="$V/downloads"
mkdir -p "$D"

SHERPA_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.3/sherpa-onnx-v2.0.3-osx-arm64-static-no-tts-lib.tar.bz2"
SHERPA_SHA="02d0059b66a8fcd20d711962943b37b59b499536077e6c3a42bb64c3d750455f"
WHISPER_URL="https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-b5907-xcframework.zip"
WHISPER_SHA="2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c"
LLAMA_URL="https://github.com/ggml-org/llama.cpp/releases/download/b13065/llama-b13065-xcframework.zip"
LLAMA_SHA="1b55630e6f37dc157c1e68805c7a76146226458aafdbeb55dc98eb94ee5309b5"
HEADER_URL="https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v2.0.3/sherpa-onnx/c-api/c-api.h"

sha() { shasum -a 256 "$1" | awk '{print $1}'; }
fetch() { # fetch <url> <file> <sha256|"">
  local url="$1" file="$2" want="$3"
  if [ ! -f "$file" ]; then
    echo "downloading $(basename "$file")"
    curl -fL --proto '=https' --tlsv1.2 --retry 3 -o "$file.part" "$url"
    mv "$file.part" "$file"
  fi
  if [ -n "$want" ] && [ "$(sha "$file")" != "$want" ]; then
    echo "FAIL: $(basename "$file") does not match its pinned SHA-256" >&2
    rm -f "$file"; exit 1
  fi
}

fetch "$SHERPA_URL"  "$D/sherpa-onnx-static.tar.bz2" "$SHERPA_SHA"
fetch "$WHISPER_URL" "$D/whisper-xcframework.zip"    "$WHISPER_SHA"
fetch "$LLAMA_URL"   "$D/llama-xcframework.zip"      "$LLAMA_SHA"
fetch "$HEADER_URL"  "$D/c-api.h"                    ""   # raw source file at a tag; not an archive, no digest published

# unpack into fresh folders (never into an existing one)
unpack() { # unpack <name> <command...>
  local name="$1"; shift
  [ -e "$V/$name/.ok" ] && return 0
  rm -rf "$V/$name"; mkdir -p "$V/$name"
  "$@"; touch "$V/$name/.ok"
}
unpack sherpa-onnx tar -xjf "$D/sherpa-onnx-static.tar.bz2" -C "$V/sherpa-onnx" --strip-components=1
unpack whisper     unzip -q "$D/whisper-xcframework.zip" -d "$V/whisper"
unpack llama       unzip -q "$D/llama-xcframework.zip"   -d "$V/llama"

# the header goes next to the C module map that Package.swift uses
mkdir -p "$V/sherpa-onnx/include"
cp "$D/c-api.h" "$V/sherpa-onnx/include/sherpa-onnx-c-api.h"
echo "vendor ready:"; ls "$V"
