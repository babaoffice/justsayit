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

- **Hold** the dictation key (default Right Option) for 0.3 s or more, speak, release: confirm. **Tap** it (under 0.3 s): hands-free
  recording ("Tap ⌥ to finish · Esc to cancel"); tap again to confirm. **Esc** while recording or analysing cancels (nothing is
  pasted, "Cancelled" shows). Using a single modifier key with another key cancels quietly (so ⌥-shortcuts still work).
  Max recording 5 minutes; the overlay shows the elapsed time.
- The overlay's bars are the real microphone level (RMS / peak of every 20 ms, about 30 updates a second); silence is a flat line.
  After recording: "Analysing…" (shimmer over the last waveform), then a green tick, or "No speech heard".
- The dictation key can be changed in Settings (window): Right/Left Option, Right Command, Right Control, Right Shift, Fn / Globe,
  or a custom shortcut such as ⌃⌥Space (registered with Carbon `RegisterEventHotKey`: the app in front never sees it, no Input
  Monitoring needed). ⌘Q/W/C/V/X/Z/Space/Tab and keys without ⌘/⌥/⌃ are refused. The choice applies at once.
- After a result the text is pasted at the cursor as before, and a card appears in the centre of the screen (the screen with the
  mouse) with the text, Copy (⌘C), language + mode and a close ×. Long text is collapsed with "Show more". It never takes focus,
  hides after about 6 s unless the mouse is over it, Esc closes it. Menu "Show result card" turns it off.
- Opening the app again (Finder, Launchpad) or "Open JustSayIt…" shows the window (Home, History, Dictionary, Settings).
- Menu bar icon: the top item is the last result (click = copy it all), then the status, the dictation key hint, Open JustSayIt…,
  Mode (Spoken / Written / Raw), Edit Vocabulary…, Show result card, Recent (last 10, click = copy), Launch at Login, About, Quit.
- Silence pastes nothing and shows "No speech heard" for a moment.
- Hidden checks: `JustSayIt --selftest-ui` (state machine, dictation keys, level meter; no UI or microphone) and
  `JustSayIt --preview-ui [--preview-state=NAME] [--preview-appearance=dark|light] [--preview-snap=DIR]` (every overlay state, the
  card and the windows with fake data; starts no hotkey, engine or recorder and writes no file).
- Privacy: no transcript is logged unless `JUSTSAYIT_DEBUG=1`; the text is pasted through a transient/concealed pasteboard item
  and the old clipboard is restored; history and daily counts are kept on this Mac only, as Settings says. The Esc listener runs only while recording, analysing or while the result card shows, and reads only the key code. There is no log file and no network use except the model download.

## Debug

```sh
.build/package/JustSayIt.app/Contents/MacOS/JustSayIt --selftest some.wav [spoken|written|raw]
```

Runs a 16 kHz mono WAV through the in-process engine (VAD, language, ASR, cleanup) and prints the JSON result. Needs the models
already downloaded. `JUSTSAYIT_SELFTEST_MODELS` points at another models folder, `JUSTSAYIT_SELFTEST_REPEAT=n` runs the clip n
times (warm-up timings on stderr), `JUSTSAYIT_TIMING=1` prints a timing line per stage, `JUSTSAYIT_DEBUG=1` also prints transcripts.
Run it from inside the built `.app` (not only from `.build`) to prove the embedded frameworks load.
