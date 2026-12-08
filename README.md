# JustSayIt

Offline voice typing for Mac. Hold Right Option (⌥), speak (Cantonese, Mandarin, English, or all three in one sentence), release, and clean text is pasted where your cursor is. Everything runs on the Mac, so it works in airplane mode.

```
hold ⌥ ─► mic (16 kHz) ─► engine ─► SenseVoice-Small (speech → text, ~0.1 s)
                                  └► Qwen3-4B via MLX (fix words, punctuation, fillers, ~1 s)
       ◄─ paste at cursor ◄────────┘
```

| Folder | What |
|---|---|
| `app/` | Native Swift menu bar app: hotkey, recording, overlay, paste, starts the engine |
| `engine/` | Python service on `127.0.0.1:47821`: speech recognition + cleanup |
| `site/` | Public homepage (static HTML) |
| `docs/` | Architecture decisions |

## Setup (Apple silicon, macOS 14+)

1. Models (~3 GB, needs internet once) go to `~/Library/Application Support/JustSayIt/models` and the Hugging Face cache. See `engine/README.md`.
2. `cd engine && uv sync`
3. `cd app && tools/build-dmg.sh` → `dist/JustSayIt-0.2.0-arm64.dmg` (self-contained: Python + engine inside; drag to Applications, models download on first run). `tools/build-app.sh` installs a development copy in `~/Applications`.
4. Open it and grant **Microphone** and **Accessibility** when asked.

Custom names: edit `~/Library/Application Support/JustSayIt/vocab.txt` (menu → Edit Vocabulary…).
