# ADR 005: JustSayIt for Windows (and later Linux)

Date: 2026-12-08 · Status: accepted (Kenny: "can build for Windows as well?") · Extends ADR 003 / 004

## Decision
One Rust codebase in `pc/`, shell in **Tauri 2**, the same models, prompts and rules as the Mac app.

```
pc/
  core/     jsi-core    Rust port of JSICore: text rules (Hans→Hant + 係 fix + 回覆), guard, routing,
                        hallucination filter, prompts (reads app/Packages/JSICore/.../prompts/*.txt and
                        models.json — one source of truth), vocabulary, pinned model downloader (SHA-256).
                        Unit tests mirror the 93 Swift tests.
  engine/   jsi-engine  sherpa-onnx (VAD + SenseVoice), whisper.cpp, llama.cpp via Rust crates.
                        GPU: Vulkan (any GPU) / CUDA (NVIDIA) / CPU fallback. Same pipeline as SpeechEngine.swift.
                        CLI `jsi-selftest <wav> <mode>` prints the same JSON as the Mac `--selftest`.
  app/      Tauri app   tray icon, global key hook, overlay pill + result card + main window (HTML/CSS,
                        Theo palette, same pages as Mac), paste via SendInput Ctrl+V, history/stats JSON
                        under %APPDATA%\JustSayIt (user-only ACL).
.github/workflows/windows.yml   builds the unsigned installer (NSIS .exe) on windows-latest.
```

## Windows-specific choices (revertible)
| Topic | Choice | Why |
|---|---|---|
| Default key | **Right Ctrl, tap to start / tap to finish** | Right Alt is AltGr on many keyboard layouts (typing @, € …) |
| Key hook | `SetWindowsHookEx(WH_KEYBOARD_LL)` | sees modifier-only taps; no admin rights |
| Paste | clipboard + `SendInput` Ctrl+V, restore clipboard; password fields skipped via UI Automation `IsPassword` | same rules as Mac |
| Elevated apps | can't paste into apps running as admin (Windows blocks it) → "Not pasted" card | Windows UIPI rule |
| Cleanup model | Qwen3-4B Q4 with GPU (Vulkan/CUDA); **Qwen3-1.7B** on CPU-only PCs | 4B on CPU ≈ 3–5 s per sentence |
| Installer | NSIS per-user install, no admin | unsigned until we buy a code-signing certificate (SmartScreen warning) |

## Needs before release
- A Windows PC (or Windows 11 ARM in Parallels/UTM on the Mac) to test hotkey, paste and GPU.
- Code-signing certificate (~US$100–300/yr, or Azure Trusted Signing ~US$10/month) to remove the SmartScreen warning.
- Price (decided 2026-12-08): same US$12 one-time licence covers Mac and Windows, max 2 devices, enforced by a licence key + activation service (to build later).

## Revert
Everything lives in `pc/` and one workflow file; deleting them removes the Windows build without touching the Mac app.
