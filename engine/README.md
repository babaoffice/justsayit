# JustSayIt engine

Local speech recognition + text cleanup, on `127.0.0.1:47821` only. The Mac app starts and stops it.

```sh
uv sync
uv run python server.py          # JUSTSAYIT_PORT, JUSTSAYIT_LLM, JUSTSAYIT_NO_LLM=1 to override
```

## Models (download once, then fully offline)
- SenseVoice-Small int8: `sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17` from the sherpa-onnx `asr-models` release, unpacked into `~/Library/Application Support/JustSayIt/models/`
- Cleanup: `mlx-community/Qwen3-4B-Instruct-2507-4bit` (Hugging Face cache)

## API
- `GET /health` → `{"asr": bool, "llm": bool}`
- `POST /transcribe?mode=spoken|written|raw`, body = 16 kHz mono 16-bit WAV → `{"raw","text","asr_ms","llm_ms","cleaned"}`

Prompts live in `prompts/` and are re-read on every request, so edits apply without a restart. Names to spell right: `~/Library/Application Support/JustSayIt/vocab.txt`.
