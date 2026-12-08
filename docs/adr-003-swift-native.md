# ADR 003: v0.3 — all Swift, no Python, no localhost server

Date: 2026-12-08 · Status: accepted (Kenny: "rewrite with swift") · Supersedes the engine part of ADR 001

## Decision
Everything runs inside the one app process. The Python engine (`engine/`) and its HTTP server go away once v0.3 passes the same checks.

| Job | Library (linked into the app) | Model file (downloaded on first run) |
|---|---|---|
| Voice activity (skip silence, stop "Thank you." hallucinations, trim) | sherpa-onnx C API, static | Silero VAD v5 (2 MB) |
| Chinese / Cantonese (+ English mixing) | sherpa-onnx C API | SenseVoice-Small int8 (239 MB) |
| Language detection + 97 other languages | whisper.cpp xcframework (Metal) | ggml large-v3-turbo q5_0 (574 MB) |
| Cleanup | llama.cpp xcframework (Metal) | Qwen3-4B-Instruct-2507 Q4_K_M GGUF (2.5 GB) |
| Simplified → Traditional | macOS ICU transform `Hans-Hant` (built in) | — |

Library versions: sherpa-onnx v2.0.3, whisper.cpp b5907, llama.cpp b13065. Pinned by SHA-256 in `app/tools/fetch-vendor.sh`.

## Package layout
```
app/
  Package.swift                 JustSayIt app + JSIEngine + JSICore + C/binary targets
  Packages/JSICore/             pure Swift, no native deps, unit-tested with `swift test`
     text rules (to-traditional, 係 fix, sanitize), cleanup guard, language routing,
     prompts + vocabulary, model manifest + downloader (HTTPS, SHA-256, atomic install)
  Sources/JSIEngine/            wraps sherpa-onnx, whisper.cpp, llama.cpp; one actor
  Sources/JustSayIt/            existing UI: hotkey, recorder, overlay, paster, menu
  Vendor/                       fetched libraries (gitignored)
```

## Pipeline (per dictation)
1. VAD on the 16 kHz samples → no speech: return empty, paste nothing. Else keep speech segments (+ small padding).
2. whisper.cpp language detection on the first 30 s. zh/yue share ≥ 0.25 → SenseVoice; else Whisper transcribes with that language and the vocabulary as initial prompt.
3. Chinese → ICU Hans-Hant + 係 fix (not inside 系統/系列/…).
4. Cleanup with Qwen (temperature 0, per-language prompts, neutral examples) unless mode = raw or text < 6 chars. Guard rejects wrong length, translation, script change (kana+kanji count as one script for Japanese).
5. Known Whisper hallucination phrases on near-silent input are dropped.

## What this removes
- The localhost server, its token, Host/Origin checks and port squatting (whole class of security issues from the v0.2 review).
- 600 MB of bundled Python; app target < 100 MB.
- Second process, start-up delay, parent-death handling.

## Kept from v0.2
Security decisions that still apply: pinned + hashed model downloads, HTTPS-only, no transcripts in logs by default, transient/concealed pasteboard, hardened runtime. The 5 bugs found by the v0.2 test suite are fixed in the port, with tests.

## Revert
v0.2 (Python) stays in git (`27b04ed`) and its DMG in `dist/`. If a native library blocks us, swap that one library behind the same Swift protocol (e.g. WhisperKit for whisper.cpp, MLX Swift for llama.cpp).
