# JustSayIt for iPhone (first version)

Voice typing for Cantonese, Mandarin and English on iPhone: an app plus a keyboard ("JustSayIt Keyboard").
iOS 17+, SwiftUI app, UIKit keyboard extension. The Mac app is untouched; the iPhone app reuses its code:

| Reused from the Mac app | How |
|---|---|
| `app/Packages/JSICore` (text rules, prompts, `CloudClient`, WAV encoder, model manifest + downloader) | Local Swift package. Two small changes made it build for iOS: `.iOS(.v17)` in its `Package.swift`, and `JSIPaths.supportDirectory` uses the app sandbox on iOS (`homeDirectoryForCurrentUser` does not exist there). The Mac build is unchanged. |
| `app/Sources/JSIEngine/SherpaBackend.swift` (Silero VAD + SenseVoice over the sherpa-onnx C API) | Compiled into the iOS target as it is (`project.yml`). |
| Model files and hashes (`models.json`) | Same pinned URLs and SHA-256 as the Mac (VAD 2 MB, SenseVoice 239 MB + tokens). |
| Theme (colours, logo mark) | Ported to `Shared/Theme.swift`. |

## What it does

- **Cloud API is the default.** The user's own key for OpenAI, Groq or any OpenAI-compatible server (speech), and optional cloud tidy-up (OpenAI, Groq, Gemini, DeepSeek, OpenRouter, Qwen, GLM, Doubao, custom). Keys live in the iOS Keychain only.
- **On-device is optional.** Settings > "On-device model" downloads SenseVoice (240 MB, SHA-256 checked, progress screen). Then "On this iPhone" works offline, and "Use on-device if the cloud fails" is a fallback. A 2 MB VAD file is fetched quietly so silence is cut before any upload.
- **Languages**: primary + secondary (Cantonese / Mandarin / English), set on first run.
- **Home**: big mic, live level meter, result text, Copy, Share, auto-copy setting, history (last 50, on the phone only).
- **Keyboard** (full QWERTY + mic), see below.

## The keyboard

A real English keyboard: QWERTY, shift (double-tap = caps lock), 123 and #+= pages, space (drag for cursor), return (label follows `returnKeyType`), delete with hold-to-repeat that speeds up, key popups, input click, haptics (with Full Access), dark mode, portrait and landscape, auto-capitalisation, double space = ". ", 3-slot suggestion strip (`UITextChecker` + the user's `UILexicon`), autocorrect on space (Backspace right after puts back what you typed). The globe key appears only when iOS asks for it (`needsInputModeSwitchKey`); on Face ID iPhones the system draws the globe under the keyboard. Chinese typing is not included: switch to the system Chinese keyboards.

Dictation uses a **session** (like Wispr Flow):

```
keyboard mic (no session)  -- justsayit://dictate -->  app opens, starts AVAudioSession .playAndRecord,
                                                         keeps the mic open in the background (UIBackgroundModes: audio)
                                                         -> "swipe back" screen
keyboard mic (session live) -- Darwin "start" -->  app records   -- App Group state.json: level, phase (10 x s)
keyboard mic again          -- Darwin "stop"  -->  app transcribes -> App Group latest.json + Darwin "result"
keyboard                                           inserts the text with textDocumentProxy.insertText
```

The session closes by itself after 5 minutes without dictation (Settings > Keyboard: 1, 5, 15, 30, 60 min). One dictation is at most 5 minutes. The keyboard needs **Full Access** (it reads the app's result from the App Group); it has no networking code and never reads what you type. iOS shows its orange mic dot while the session is open.

## Build and run in the simulator

```sh
brew install xcodegen                 # once
cd ios
tools/fetch-vendor.sh                 # sherpa-onnx 1.13.4 iOS (static) + onnxruntime, SHA-256 pinned, into Vendor/ (not committed)
xcodegen generate                     # writes JustSayIt.xcodeproj (not committed)
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project JustSayIt.xcodeproj -scheme JustSayIt -sdk iphonesimulator \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath build build
xcrun simctl boot "iPhone 17"; xcrun simctl install booted build/Build/Products/Debug-iphonesimulator/JustSayIt.app
xcrun simctl launch booted com.kennylim.justsayit.ios
```

Or open `JustSayIt.xcodeproj` in Xcode and press Run.

Add the keyboard in the simulator with `tools/simulator-add-keyboard.sh` (then restart the simulator), or on a phone in Settings > General > Keyboard > Keyboards. In debug builds on the simulator the keyboard acts as if Full Access were on.

### Tests

```sh
tools/fetch-testdata.sh                         # the five SenseVoice sample WAVs (zh, en, yue, ja, ko), pinned
xcodebuild ... -scheme JustSayIt test -only-testing:JustSayItTests        # text rules + SenseVoice on the WAVs (downloads the model if missing)
xcodebuild ... -scheme JustSayIt test -only-testing:JustSayItUITests      # drives the real keyboard, saves screenshots to /tmp/jsi-shots
```

Debug-only launch arguments: `-onboarded YES`, `-recognitionMode onDevice|cloudAPI`, `-JSIDebugScreen onboarding|settings|download|handoff`, `-JSIDebugWav /path/file.wav -JSIDebugLangs yue,en` (run a WAV through on-device recognition), `-JSIDebugSession YES`, `-JSIDark YES`.

## TestFlight

What you need (once):

1. An **Apple Developer Program** membership (paid). Note the **Team ID** (developer.apple.com > Membership).
2. In App Store Connect, **create the app record**: platform iOS, bundle ID `com.kennylim.justsayit.ios`. The IDs below must exist (Xcode creates them for you with `-allowProvisioningUpdates` and an Admin or App Manager key):
   - `com.kennylim.justsayit.ios` (app; capabilities: App Groups)
   - `com.kennylim.justsayit.ios.keyboard` (keyboard extension; App Groups)
   - App Group `group.com.kennylim.justsayit`
   All three names are placeholders: change them in `project.yml` (`APP_BUNDLE_ID`, `KEYBOARD_BUNDLE_ID`, `APP_GROUP`) and in `Shared/AppGroup.swift` (`AppGroup.id`) and `tools/simulator-add-keyboard.sh`.
3. An **App Store Connect API key** (Users and Access > Integrations > App Store Connect API), role **Admin** (App Manager can upload, but only Admin can create the certificates and profiles that `-allowProvisioningUpdates` needs). Download `AuthKey_<KEYID>.p8` once; note the Key ID and the Issuer ID.
4. For the store review later: a privacy policy URL, and the keyboard needs "Full Access" explained (the text is in `Settings > Keyboard`).

Then:

```sh
ASC_KEY_ID=ABC123DEFG ASC_ISSUER_ID=69a6de7e-xxxx-xxxx-xxxx-xxxxxxxxxxxx \
ASC_KEY_PATH=~/keys/AuthKey_ABC123DEFG.p8 TEAM_ID=XXXXXXXXXX tools/testflight.sh
```

`tools/testflight.sh --dry-run` prints every command without signing or uploading. It runs XcodeGen, fetches the libraries, archives with automatic signing, and uploads with `xcodebuild -exportArchive` (`destination = upload`, Apple's current way). `UPLOAD_MODE=altool` exports an .ipa and uses `xcrun altool --upload-app` instead. (`notarytool` is for Mac apps outside the Mac App Store; iOS does not use it.) The build number is a timestamp, so every upload is new. In TestFlight, add testers; the first build of a new app needs a short "Test Information" form.

## Pinned library

`tools/fetch-vendor.sh` pins sherpa-onnx **v1.13.4** (iOS "no-tts" archive, SHA-256 `dcc5f174...`, and a digest of the unpacked libraries). v1.13.4 is the newest sherpa-onnx release that ships an iOS build (v1.13.5 to v2.0.3, which the Mac app uses, have none). When a newer iOS build appears, change the three lines at the top of the script.

## Layout

```
App/          SwiftUI app: AppModel (dictation flow, session), Settings (+ Keychain), Home, Onboarding, Settings, model download
App/Engine/   SpeechPipeline: VAD -> cloud or SenseVoice -> JSICore text rules -> cloud tidy-up
App/Audio/    AudioCapture (engine kept open for the session, a "capture" keeps the audio)
Keyboard/     keyboard extension (UIKit): layout, keys, suggestions, dictation control
Shared/       App Group files + Darwin notifications, Theme (both targets)
Tests/ UITests/  unit tests (text rules, SenseVoice on WAVs) and keyboard UI tests
tools/        fetch-vendor, fetch-testdata, testflight, make-icon, simulator-add-keyboard
docs/screenshots/  simulator screenshots
```
