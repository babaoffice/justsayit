# JustSayIt (Mac menu bar app)

Hold **Right Option**, speak (Cantonese / Mandarin / English and many more languages, mixed is fine), release. The cleaned text is pasted
where your cursor is. Everything runs offline through the engine in `../engine`.

## Build the DMG and install

The app is self-contained: Python 3.12 and the engine's packages sit inside `JustSayIt.app/Contents/Resources/python`,
`server.py` and the prompts in `Contents/Resources/engine`. Nothing else is needed on the Mac (Apple silicon, macOS 14+).

```sh
~/projects/justsayit/app/tools/build-dmg.sh      # -> ~/projects/justsayit/dist/JustSayIt-0.2.0-arm64.dmg (about 205 MB)
```

Install: open the DMG, drag **JustSayIt** onto **Applications**, eject the DMG, open JustSayIt. On first run the
engine downloads its models itself (about 4 GB, needs internet once; the menu shows "Downloading models… 42%").
If you hold Option before it is ready, the overlay shows the same status. After that it works offline.

The DMG and the app are signed ad hoc (no Developer ID). On another Mac, the first launch needs right-click > Open,
or System Settings > Privacy & Security > Open Anyway.

How it is built:

- `tools/build-app.sh` builds the Swift app, copies `engine/server.py` + `engine/prompts/`, adds the bundled Python
  (`tools/bundle-python.sh`), signs, and by default installs a copy in `~/Applications` (development).
  `--no-install` only builds; `--no-engine` makes a small app that runs the engine from the source folder with uv
  (this Mac only, the old way).
- `tools/bundle-python.sh` copies uv's python-build-standalone 3.12, installs the locked dependencies from
  `engine/uv.lock`, removes `torch`/`sympy`/`networkx` (listed by mlx-whisper but only its model-convert tool uses
  them, about 600 MB; `JUSTSAYIT_BUNDLE_TORCH=1` keeps them), strips caches/tests/Tk, checks the imports, and
  ad-hoc signs every Mach-O file. The result is cached in `.build/pybundle` and rebuilt when `uv.lock`, `pyproject.toml`
  or the script changes.
- The app starts `python3 server.py` from the bundle with `PYTHONNOUSERSITE=1 PYTHONDONTWRITEBYTECODE=1`. The uv
  launch from the source folder is only a fallback when the bundle has no Python.
- `dist/` is gitignored.

## Permissions (grant once)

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
- Menu bar waveform icon: status (also "Downloading models… 42%" or the model error), Mode (Spoken / Written / Raw), Edit Vocabulary (opens
  `~/Library/Application Support/JustSayIt/vocab.txt`), Recent (flag for the detected language, click = copy), Open Engine Log, Launch at Login, Quit.
- On launch the app starts the engine itself if `http://127.0.0.1:47821/health` doesn't answer, and stops it on quit.
  Engine log: `~/Library/Logs/JustSayIt/engine.log`.

## Debug

```sh
/Applications/JustSayIt.app/Contents/MacOS/JustSayIt --selftest some.wav [spoken|written|raw]
```

Posts a 16 kHz mono WAV to the engine and prints the JSON result. `JUSTSAYIT_PORT` changes the engine port.
