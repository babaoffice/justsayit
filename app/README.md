# JustSayIt (Mac menu bar app)

Hold **Right Option**, speak (Cantonese / Mandarin / English, mixed is fine), release. The cleaned text is pasted
where your cursor is. Everything runs offline through the engine in `../engine`.

## Build and install

```sh
~/projects/justsayit/app/tools/build-app.sh      # builds release, signs, installs ~/Applications/JustSayIt.app
open ~/Applications/JustSayIt.app
```

Only Apple's Command Line Tools are needed. The script quits a running JustSayIt before replacing it.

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
- Menu bar waveform icon: status, Mode (Spoken / Written / Raw), Edit Vocabulary (opens
  `~/Library/Application Support/JustSayIt/vocab.txt`), Recent (click = copy), Open Engine Log, Launch at Login, Quit.
- On launch the app starts the engine itself if `http://127.0.0.1:47821/health` doesn't answer, and stops it on quit.
  Engine log: `~/Library/Logs/JustSayIt/engine.log`.

## Debug

```sh
~/Applications/JustSayIt.app/Contents/MacOS/JustSayIt --selftest some.wav [spoken|written|raw]
```

Posts a 16 kHz mono WAV to the engine and prints the JSON result. `JUSTSAYIT_PORT` changes the engine port.
