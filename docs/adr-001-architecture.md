# ADR 001: v0.1 architecture

Date: 2026-12-08 · Status: accepted (reversible)

## Decision
- Native Swift menu bar app for everything the user touches (hotkey, mic, overlay, paste).
- Speech + cleanup run in a separate local Python process (`engine/`) on 127.0.0.1:47821, started and stopped by the app.
- Speech: SenseVoice-Small (int8 ONNX via sherpa-onnx). Chosen for Cantonese + code-switching quality and speed.
- Cleanup: Qwen3-4B-Instruct-2507 4-bit via MLX, temperature 0, with a guard that falls back to the raw text if the output length is off (stops the model from answering instead of fixing). Skipped for very short phrases.
- Output converted to Traditional Chinese (HK) with OpenCC.

## Why
Fastest path to a working app for Kenny's Mac: the Python packages for both models already work on Apple silicon, so v0.1 needs no model porting.

## Cost / how to revert
The Python engine makes the app harder to ship to other people (needs uv + Python). For a public release, move both models in-process: sherpa-onnx has a Swift/C API and MLX has mlx-swift. The HTTP contract (`/health`, `/transcribe`) stays the same, so only `engine/` is replaced.
