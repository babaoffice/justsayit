# JustSayIt

Offline voice typing for Mac. Hold Right Option (⌥), speak (Cantonese, Mandarin, English, or all three in one sentence, plus 97 other languages), release, and clean text is pasted where your cursor is. Everything runs on the Mac, in one app process (no Python, no local server), so it works in airplane mode.

```
hold ⌥ ─► mic (16 kHz) ─► Silero VAD (skip silence)
                         ├► language check (whisper.cpp)
                         ├► SenseVoice-Small (Chinese / Cantonese) or Whisper large-v3-turbo (other languages)
                         └► Qwen3-4B via llama.cpp (fix words, punctuation, fillers)
       ◄─ paste at cursor ◄───────┘
```

| Folder | What |
|---|---|
| `app/` | The Swift app: menu bar UI, hotkey, recording, overlay, paste (`Sources/JustSayIt`), the speech engine (`Sources/JSIEngine`: sherpa-onnx, whisper.cpp, llama.cpp), model download and text rules (`Packages/JSICore`) |
| `engine/` | The old v0.2 Python engine. Not used by v0.3; kept for reference until v0.3 is accepted |
| `site/` | Public homepage (static HTML) |
| `docs/` | Architecture decisions (`adr-003-swift-native.md` is the current design) |

## Build (Apple silicon, macOS 14+, Command Line Tools)

```sh
cd app
tools/fetch-vendor.sh     # once: downloads sherpa-onnx, whisper.cpp, llama.cpp (SHA-256 checked) into app/Vendor
tools/build-app.sh        # builds, embeds the two frameworks, signs, installs a dev copy in ~/Applications
tools/build-dmg.sh        # -> dist/JustSayIt-0.3.0-arm64.dmg (+ .sha256); the app is about 47 MB, the DMG about 15 MB
```

First run: the app downloads its models (about 3.3 GB (3.1 GiB), HTTPS, SHA-256 checked) to
`~/Library/Application Support/JustSayIt/models`. The menu shows "Downloading models… 42%", then "Ready". After that it needs no internet.
Open the app and grant **Microphone**, **Accessibility** and **Input Monitoring** when asked.

Custom names: edit `~/Library/Application Support/JustSayIt/vocab.txt` (menu → Edit Vocabulary…).
