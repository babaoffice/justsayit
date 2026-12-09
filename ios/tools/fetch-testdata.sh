#!/usr/bin/env bash
# Fetches the five sample WAVs that ship with the SenseVoice model (test_wavs/) into ios/Vendor/testwavs/, for the
# recognition test (Tests/RecognitionTests.swift). Pinned to the same model commit and SHA-256 as the app's models.json.
# They are the model authors' samples, not recordings of anyone, and are never committed (Vendor/ is gitignored).
set -euo pipefail
cd "$(dirname "$0")/.."
D="${JSI_TESTWAVS_DIR:-$PWD/Vendor/testwavs}"
BASE="https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/2365baeacb507f821a0c8120fcee3d484dba7a07/test_wavs"
mkdir -p "$D"
fetch() { # name sha256
  local f="$D/$1.wav"
  if [ -f "$f" ] && [ "$(shasum -a 256 "$f" | awk '{print $1}')" = "$2" ]; then return 0; fi
  curl -fsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 3 -o "$f.part" "$BASE/$1.wav"
  if [ "$(shasum -a 256 "$f.part" | awk '{print $1}')" != "$2" ]; then echo "FAIL: $1.wav does not match its pinned SHA-256" >&2; rm -f "$f.part"; exit 1; fi
  mv "$f.part" "$f"
}
fetch zh  b77f1794fe374a0ba1ee1dc458bfaf9349496cbbfc32780c50ba3c5a7ad8e373
fetch en  eb1eb008904465b74c304aad8342e8c7d3c6e61ffe9f66adcaca9cf0f76a93f4
fetch yue 0960b2db54ae202071d250e6462fbf74a3c863f0e3e7f01273e4939c996875a0
fetch ja  460bd8dccb0d2a5f4e29c628f837be4082d13defc64c3fc21dd1b6bb0e119095
fetch ko  0dc797a5c81ed30fc339d91f3da718ab02854e17ffa37cb93c4c039ac5c6bb9c
echo "test wavs ready: $D"
