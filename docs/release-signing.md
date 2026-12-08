# Release signing, Gatekeeper and notarization

Status 2026-12-08: no Apple Developer ID yet. The DMG is signed ad hoc (hardened runtime on). Scripts: `app/tools/build-app.sh`, `build-dmg.sh`, `make-local-cert.sh`, `release.sh` (in-app updates), entitlements in `app/tools/JustSayIt.entitlements`.

## What a user sees with the ad-hoc DMG
The download is quarantined by the browser, and the app is not notarized, so Gatekeeper blocks the first launch ("JustSayIt cannot be opened because Apple cannot check it for malicious software").
- macOS 14: right-click the app, Open, Open.
- macOS 15 and later: that shortcut is gone. Double-click once (it is blocked), then System Settings > Privacy & Security, scroll to "JustSayIt was blocked", click Open Anyway, enter the password. One time only.
- Terminal fallback: `xattr -dr com.apple.quarantine /Applications/JustSayIt.app`.
- Check the download first: `shasum -a 256 -c JustSayIt-<version>-arm64.dmg.sha256` (the `.sha256` file is published beside the DMG; the ad-hoc signature itself proves nothing about who built it).
- Then macOS asks for Microphone, Accessibility (paste) and Input Monitoring (the Right Option key). Ad-hoc builds are a new identity for macOS on every update, so these three are asked again after each update.

## Your own Mac: stable permissions without a Developer ID
`app/tools/make-local-cert.sh` (once) creates a self-signed certificate "JustSayIt Local Signing" in the login keychain. `build-app.sh` then signs with it by itself and pins the app's identity to bundle ID + that certificate. Permissions survive rebuilds, and another ad-hoc program cannot inherit them by copying the bundle ID. This does not remove the Gatekeeper warning on other Macs, and it does not give a Team ID (library validation still needs the entitlement below).

## The two signing facts that matter
1. `com.apple.security.cs.disable-library-validation` is on only because ad-hoc and self-signed code has no Team ID: macOS refuses to load `whisper.framework` / `llama.framework` into a hardened process unless both share a Team ID (tested with a self-signed certificate: same error). With a Developer ID the app and both frameworks carry one Team ID, `build-app.sh` drops that entitlement by itself, and library validation protects the app again.
2. Never add `allow-dyld-environment-variables`, `allow-unsigned-executable-memory`, `allow-jit` or `get-task-allow`. Metal does not need them. `build-app.sh` fails the build if the entitlements are anything but Microphone (+ the library-validation one without a Team ID).

## With a Developer ID (US$99/year): signed and notarized
1. Join the Apple Developer Program. In Xcode (Settings > Accounts > Manage Certificates) or on developer.apple.com create a "Developer ID Application" certificate. Check: `security find-identity -v -p codesigning` shows `Developer ID Application: <Name> (<TEAMID>)`.
2. Once, store notary credentials (an app-specific password from appleid.apple.com, or an App Store Connect API key):
   `xcrun notarytool store-credentials justsayit --apple-id <id> --team-id <TEAMID> --password <app-specific-password>`
3. Build, sign, notarize, staple in one go:
   `SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" NOTARY_PROFILE=justsayit app/tools/build-dmg.sh`
   What it does: frameworks signed first, then the app, both with `--options runtime --timestamp`; then the DMG is signed, `xcrun notarytool submit <dmg> --keychain-profile justsayit --wait`, `xcrun stapler staple <dmg>`.
4. Verify:
   - `codesign --verify --deep --strict --verbose=2 app/.build/package/JustSayIt.app`
   - `codesign -d --entitlements - app/.build/package/JustSayIt.app` shows only `audio-input`
   - `xcrun stapler validate dist/JustSayIt-<version>-arm64.dmg`
   - `spctl -a -t open --context context:primary-signature -vv dist/JustSayIt-<version>-arm64.dmg` says "accepted, source=Notarized Developer ID"
   - `app/.build/package/JustSayIt.app/Contents/MacOS/JustSayIt --selftest <wav> written` still returns `cleaned: true`. If dyld says "different Team IDs", something in the bundle was not signed with the same identity.
5. If notarization is rejected: `xcrun notarytool log <submission-id> --keychain-profile justsayit` names the file (usually an unsigned or non-hardened Mach-O or a missing timestamp).

The notarization steps were written from Apple's documentation and have not been run (no account yet). Test with the first real certificate before publishing.

## Supply chain notes
`app/tools/fetch-vendor.sh` pins every download (archives and `c-api.h`) and a digest of the unpacked files that get linked; `build-app.sh` runs `fetch-vendor.sh --verify` first, so a changed `Vendor/` stops the build. To update a library: change its URL and SHA in the script, run it, paste the digest it prints, run it again.

## In-app updates (Sparkle) and why the identity matters
Beta builds update themselves (Sparkle 2, feed on the beta Worker, see `beta/README.md`). Two keys make that safe and keep permissions across updates:
- the EdDSA key (`~/.config/justsayit/sparkle_ed25519`, public half in `app/tools/sparkle-public-key.txt` and in every app's Info.plist) signs each zip; an update that does not verify is rejected;
- the "JustSayIt Local Signing" certificate gives every build the same designated requirement (`identifier "com.kennylim.justsayit" and certificate leaf = H"<sha1>"`), so Microphone / Accessibility / Input Monitoring survive an update. Check: `codesign -d -r- JustSayIt.app`. A build made without the certificate falls back to ad hoc, and then testers are asked again.
Back up both. `app/tools/release.sh <version> "<notes>"` makes a release (nothing is deployed or pushed).
