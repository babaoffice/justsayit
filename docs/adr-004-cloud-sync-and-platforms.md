# ADR 004: JustSayIt Desktop (US$12 once, lifetime) + Cloud (US$5/month), device sync, Windows / Linux / Android

Date: 2026-12-08 · Status: proposed (plan only, nothing built or deployed) · Extends ADR 002

## 1. Plans

**Pricing decided by Kenny 2026-12-08 (updated same day: US$19 → US$12):** Desktop = one-time US$12, lifetime licence for local use (buy once), **Mac and Windows, up to 2 devices per licence key** (key/activation service to build later, with Cloud P1). Cloud = US$5/month, with an annual plan (US$48/year proposed, to confirm). Stripe comes later; Kenny will provide the keys.

| | **Desktop — US$12 one-time, lifetime** (Local) | **Cloud — US$5/month** (annual US$48 proposed) |
|---|---|---|
| Speech + cleanup | on the device | our servers (falls back to Local when offline, if installed) |
| Platforms | Mac (now); Windows, Linux later | Mac, Windows, Linux, **Android**, iPhone later |
| Weak / old computers | needs Apple silicon or a good GPU | any device |
| Sync | — | vocabulary, settings, modes, snippets; history (end-to-end encrypted, opt-in) |
| **Phone ↔ computer link** | — | speak on the phone, text appears at the computer's cursor (and the reverse: copy on one, paste on the other) |
| Fair use | unlimited | 1,500 min / month included (≈ 3× a heavy user), then slower lane, never cut off mid-sentence |

Plain version: Local is free because your own computer does the work. Cloud costs $5 because our servers do the work for you, keep your settings on every device, and let your phone act as a wireless microphone for your computer.


**Cloud price update (Kenny, 2026-12-08 evening):** Monthly **US$8.99** (70% below Typeless Pro monthly US$30); Yearly **US$69** (≈US$5.75/mo, 52% below Typeless Pro yearly US$144, 36% off our monthly). Chosen by Claude on Kenny's brief ("monthly $8.99 or $10; yearly ~50% under Typeless, monthly 70%+ under"). Revert: yearly US$49 keeps 66% under Typeless and 55% off monthly, but earns ~29% less per yearly user. Competitor prices checked 2026-12-08.

## 2. Architecture

```
 Clients                                   Edge (Cloudflare)                       Workers
 ───────                                   ─────────────────                       ───────
 Mac (Swift)        ─┐                     ┌──────────────────────────┐
 Windows (Tauri)    ─┤  HTTPS + WebSocket  │ API Worker               │  zh / yue ──► SenseVoice pool
 Linux (Tauri)      ─┼────────────────────►│  auth check, quota,      │               (CPU containers, cheap)
 Android (Kotlin)   ─┤   short-lived JWT   │  rate limit, routing     │  other ─────► Whisper turbo
 iPhone (later)     ─┘                     │                          │               (speech API or GPU pool)
        ▲                                  │ Device Room (Durable     │  cleanup ───► small LLM
        │  phone ↔ computer link           │  Object, one per user):  │               (API or GPU pool)
        └──────────────────────────────────┤  live relay between the  │
                                           │  user's online devices   │
                                           └───────────┬──────────────┘
                                                       │
                     ┌─────────────────────────────────┼──────────────────────────┐
                     ▼                                 ▼                          ▼
          Supabase Auth (email, Apple,      Postgres (Supabase):          Billing
          Google sign-in)                   users, devices, entitlements, Stripe (web: Mac/Win/Linux)
                                            usage minutes, synced vocab,  Google Play Billing (Android)
                                            E2E-encrypted history blobs   → one entitlements table
                                                                          (RevenueCat optional)
```

### Rules
1. **Same contract as Local.** `transcribe(audio, mode) → {raw, text, lang, …}`. Clients swap Local ↔ Cloud behind one interface; the rules from JSICore (guard, Traditional Chinese, hallucination filter, prompts) run the same everywhere.
2. **Audio is never stored.** Processed in memory, dropped. Only minutes used are stored (for quota and billing).
3. **History sync is end-to-end encrypted.** The key is made on the user's device and shared between their devices by QR code; the server stores blobs it cannot read. Vocabulary and settings sync in plain form (no personal speech in them).
4. **Phone ↔ computer link.** Both devices join the user's Device Room over WebSocket. Phone: hold the button and speak → text is transcribed in the cloud → pushed to the computer → pasted at its cursor. Works across networks (no same-Wi-Fi needed). Pairing by QR code shown on the computer.
5. **Provider adapters.** Start with speech/LLM APIs (fast to ship, pay per minute). Self-host when it's cheaper: SenseVoice already runs fast on CPU, so Chinese/Cantonese can be self-hosted from day one on cheap CPU containers.
6. **Quota before spend.** The edge checks entitlement and remaining minutes before any paid API call.

## 3. Cost per user (estimate, prices to re-check before launch)

Anchor: a real heavy user (the founder's own dictation history, Mar–Dec 2026) ≈ **8.6 h ≈ 515 min of speech a month**, ~1,250 dictations a month, ~25 s each.

| Item | Heavy user (515 min) | Typical user (~100 min) |
|---|---|---|
| Speech, Whisper turbo via a low-cost API (≈ $0.04 per audio hour*) | $0.34 | $0.07 |
| Speech, Chinese on self-hosted SenseVoice (CPU) | ~$0.05 | ~$0.01 |
| Cleanup, small LLM (~600k tokens/month at ~$0.10–0.20 per 1M*) | $0.06–0.12 | ~$0.02 |
| Relay, database, auth | ~$0.05 | ~$0.03 |
| Payment fee (Stripe 2.9% + $0.30 on $5) | $0.45 | $0.45 |

Desktop US$12 one-time: Stripe fee ≈ $0.65, our cost ≈ $0 per use (runs on the user's computer), so ≈ $11.35 net per sale; v1 updates included.
| **Total cost** | **≈ $0.95–1.0** | **≈ $0.55** |
| **Gross margin on $5** | **≈ 80%** | **≈ 89%** |

\* Provider list prices from memory (2025); confirm current prices before choosing. Risks: a premium speech API (≈ $0.006/min) would make a heavy user cost ≈ $3.5, so premium models must be an option, not the default. On Android, Google Play takes 15% of subscriptions ($0.75), so margin there is ≈ 70–75%. An annual plan ($48) cuts the per-payment fee to ≈ $0.15/month.

## 4. Platforms

| Platform | App shell | Speech + cleanup (Local) | Hard parts |
|---|---|---|---|
| **Mac** | Swift (v0.3, now) | sherpa-onnx + whisper.cpp + llama.cpp, Metal | — |
| **Windows** | Tauri (Rust core + web UI) | same C/C++ libraries; CUDA / Vulkan / CPU | Weak PCs can't run the 4B cleanup model fast → Cloud plan or a smaller model; code signing certificate |
| **Linux** | Tauri (same code as Windows) | same; CUDA / Vulkan / CPU | Wayland blocks global hotkeys and fake key presses: needs the GlobalShortcuts portal and a typing helper (wtype/ydotool); X11 is easy |
| **Android** | Kotlin app + keyboard (IME) | sherpa-onnx has official Android builds (SenseVoice runs on phones); cleanup on phone is limited → mostly Cloud | Keyboard + mic permission flow; Play Billing |
| iPhone (later) | Swift, reuses the Mac code | SenseVoice on device; cleanup via Apple's on-device model or Cloud | Custom keyboards can't record → hop to the app |

Shared across all: the same model files, prompts and rules. Windows/Linux get a Rust port of JSICore (~1k lines, test cases reused); Android uses Kotlin or the same Rust core through JNI.

## 5. Phases

| Phase | What | Needs Kenny |
|---|---|---|
| P0 | Mac v0.3 (Swift) shipped; homepage shows Local free + Cloud $5 "coming soon" + waitlist | — |
| P1 | Cloud backend: sign-in, Stripe test mode, transcribe API (APIs + SenseVoice CPU pool), vocab/settings sync, Mac "Cloud" switch | provider choice, OK to deploy, Stripe account / entity |
| P2 | Android app (Kotlin): Cloud dictation + phone → computer link via Device Room | Play developer account |
| P3 | Windows + Linux (Tauri), Local + Cloud | code-signing certificate (Windows) |
| P4 | E2E history sync, iPhone app, self-hosted GPU when API spend > GPU cost | — |

## 6. Decisions for Kenny
1. ~~Price~~ decided: Desktop US$12 once (lifetime), Cloud US$5/month + annual. Still open: annual price ($48?), free trial?, does buying Desktop include Cloud trial?
2. Fair-use cap: 1,500 min/month OK?
3. Speech/LLM providers allowed (data-retention terms matter for privacy claims).
4. Order after Mac: Android first (your ask) → then Windows/Linux?
5. Company entity + Stripe account to bill under; domain.
