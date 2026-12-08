# JustSayIt (Mac menu bar app)

Hold **Right Option**, speak (Cantonese / Mandarin / English and many more languages, mixed is fine), release. The cleaned text is pasted
where your cursor is. Everything runs offline inside the app itself (no Python, no local server): Silero VAD and SenseVoice
(sherpa-onnx), Whisper (whisper.cpp) and the cleanup model (llama.cpp). Design: `../docs/adr-003-swift-native.md`.

## Build the DMG and install

Needs Apple silicon, macOS 14+ and Apple's Command Line Tools. Three steps:

```sh
cd ~/projects/justsayit/app
tools/fetch-vendor.sh    # once: sherpa-onnx, whisper.cpp, llama.cpp -> Vendor/ (pinned SHA-256, safe to re-run)
tools/build-app.sh       # swift build + bundle + sign; installs a copy in ~/Applications (--no-install: build only)
tools/build-dmg.sh       # -> ~/projects/justsayit/dist/JustSayIt-0.3.0-arm64.dmg and .sha256 (app about 47 MB, DMG about 15 MB)
```

Install: open the DMG, drag **JustSayIt** onto **Applications**, eject the DMG, open JustSayIt. On first run the app downloads
its models itself (about 3.3 GB (3.1 GiB), needs internet once; the menu shows "Checking models…", then "Downloading models… 42%", then
"Ready – cleanup loading" and "Ready"). If you hold Option before it is ready, the overlay shows the same status. After that it works offline.

The DMG and the app are signed ad hoc (no Developer ID). On another Mac, the first launch needs right-click > Open,
or System Settings > Privacy & Security > Open Anyway.

How it is built:

- `swift build -c release` makes the `JustSayIt` executable (it links `JSIEngine`, which links sherpa-onnx statically and
  `whisper.framework` / `llama.framework` dynamically, plus `Packages/JSICore`).
- `tools/build-app.sh` copies the executable, the two frameworks (thinned from x86_64+arm64 to arm64 with `lipo`, into
  `Contents/Frameworks`; the executable has the rpath `@executable_path/../Frameworks`) and JSICore's resource bundle
  (prompts, `models.json`) into `.build/package/JustSayIt.app`. It ad-hoc signs the frameworks first, then the app with
  the hardened runtime and the designated requirement pinned to `com.kennylim.justsayit`, then checks the signatures,
  that every Mach-O is arm64 only, and the rpath.
- Entitlements (`tools/JustSayIt.entitlements`): Microphone, and `disable-library-validation`. The second one is needed
  because an ad-hoc signature has no Team ID, so macOS refuses to load even our own embedded frameworks without it
  (tested: "different Team IDs"). Drop it when everything is signed with one Developer ID.
- `tools/selftest.sh [binary]` runs the app's `--selftest` on a generated Cantonese clip in spoken and raw mode.
- `dist/` is gitignored.

## ## Permissions (grant once)

System Settings > Privacy & Security:

- **Microphone**: asked on first launch.
- **Accessibility**: needed to press Cmd-V for you (and to see the Right Option key globally).
- **Input Monitoring**: asked on first launch; allow it if the hotkey does nothing.

The app is signed ad hoc with its designated requirement pinned to `com.kennylim.justsayit`, so rebuilding should
not reset these. If a permission looks stuck, remove JustSayIt from the list and add it again.
Without Accessibility the text is still left on the clipboard (paste it yourself).

## Using it

- Holds shorter than 0.3 s are ignored. Using Right Option with another key cancels (so Option shortcuts still work).
- Max recording 5 minutes.
- Menu bar waveform icon: status ("Checking models…", "Downloading models… 42%", the model error, "Ready – cleanup loading", "Ready"),
  Mode (Spoken / Written / Raw), Edit Vocabulary (opens `~/Library/Application Support/JustSayIt/vocab.txt`), Recent (flag for the
  detected language, click = copy), Clear Recent, Launch at Login, About JustSayIt 0.3.0, Quit.
- Silence pastes nothing and shows "No speech heard" for a moment.
- Privacy: no transcript is logged unless `JUSTSAYIT_DEBUG=1`; the text is pasted through a transient/concealed pasteboard item
  and the old clipboard is restored; Recent lives in memory only. There is no log file and no network use except the model download.

## Debug

```sh
.build/package/JustSayIt.app/Contents/MacOS/JustSayIt --selftest some.wav [spoken|written|raw]
```

Runs a 16 kHz mono WAV through the in-process engine (VAD, language, ASR, cleanup) and prints the JSON result. Needs the models
already downloaded. `JUSTSAYIT_SELFTEST_MODELS` points at another models folder, `JUSTSAYIT_SELFTEST_REPEAT=n` runs the clip n
times (warm-up timings on stderr), `JUSTSAYIT_TIMING=1` prints a timing line per stage, `JUSTSAYIT_DEBUG=1` also prints transcripts.
Run it from inside the built `.app` (not only from `.build`) to prove the embedded frameworks load.
