# ADR 004: JustSayIt Desktop (US$12 once, lifetime) + Cloud (US$5/month), device sync, Windows / Linux / Android

> **Prices below are superseded by the "2026-12-09 pricing decision (Kenny)" section at the end of this file.** Kept as history.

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

## 7. 2026-12-09 pricing decision (Kenny)

Kenny replaced all earlier prices (sections 1 and 6 above, and the 2026-12-08 evening update). The marketing site (`site/index.html`) was updated the same day.

### The three tiers
| Tier | Price | What it is |
|---|---|---|
| **Local** | **Free** | Recognition and tidy-up run on the user's computer, Mac or Windows, **no device limit**. Requirements line: "Uses about 2 GB of memory and 3 GB of disk for the models" (measured: peak footprint 1.9 GB, models 3.1 GB). |
| **Bring your own key (BYOK)** | **US$1 a month, billed yearly (US$12/year), auto-renewing** (changed from one-time on 2026-12-09; offline-checked signed licence with an end date, renewed quietly, see beta/README.md) | Unlocks Cloud API mode (own OpenAI / Groq / Gemini / DeepSeek / OpenRouter / Qwen / GLM / Doubao / Ollama / any OpenAI-compatible key) and "Your server" mode, for recognition and tidy-up. The user pays the provider directly; JustSayIt never sees usage or audio. |
| **JustSayIt Cloud** | **US$5 a month, billed yearly (US$60/year)** | Unlimited use, every device including phones, nothing to set up, bigger models (and nicer formatting such as lists and paragraphs, mentioned as a Cloud benefit). |

No more "Desktop licence", "2 devices" limit, "pay once" for the desktop app, or "yearly Cloud includes Desktop" (the PROPOSAL marker is gone).

### Monthly option (Claude's choice, reversible)
Cloud is also offered **monthly at US$8.99/month**. The site keeps its Yearly/Monthly switch, default Yearly. This is Claude's choice, not Kenny's number: it keeps the monthly price from the 2026-12-08 update, and it is what the "Save 44%" claim is computed from. Yearly saving vs monthly = 1 - 60 / (8.99 x 12 = 107.88) = 44.4%, shown as "Save 44%".

### Fair use
Only in the FAQ, not on the price cards: "Unlimited for normal use. Automated bulk transcription isn't included." This replaces the old 1,500 min/month cap idea in public wording; any real technical limit is still a backend decision.

### Competitor comparison (sources checked 2026-12-08)
Typeless Pro US$30/mo or US$144/yr. Wispr Flow Pro US$15/mo or US$144/yr.

| Ours | vs | Result |
|---|---|---|
| Yearly US$60 | US$144/yr (Typeless or Wispr Flow) | 1 - 60/144 = **58% less** |
| Monthly US$8.99 | Typeless US$30/mo | 1 - 8.99/30 = **70% less** |
| Monthly US$8.99 | Wispr Flow US$15/mo | 1 - 8.99/15 = **40% less** |

Site angle: "Free on your computer. Cloud for US$5 a month." Source footnote kept. Re-check competitor prices before launch.

### Margin note
Cloud yearly: Stripe fee about US$2.04 on US$60 (2.9% + US$0.30), about US$0.17 a month; per-user compute estimate in section 3 still applies (about US$0.55 to US$1 a month), so margin is roughly 80% at US$5/month equivalent before any Google Play cut. BYOK US$1: Stripe fee about US$0.33, net about US$0.67, no running cost to us.

### Old prices (for reverting)
- Desktop: **US$12 one time**, lifetime licence, up to 2 devices per key, v1 updates included.
- Cloud monthly: **US$8.99**. Cloud yearly: **US$69** (about US$5.75 a month, "Save 36%", 52% below Typeless/Wispr yearly US$144). Yearly Cloud was proposed to include the Desktop licence free (unconfirmed PROPOSAL).
- Earlier: Cloud US$5/month with US$48/year proposed; Desktop US$19 before 2026-12-08.

### How to revert
- **Site:** `git revert` the commit "Site + ADR: new pricing (free local, BYOK US$1, Cloud US$5/mo yearly)" in `~/projects/justsayit`; that restores the old site and this ADR text.
- **Only drop the monthly option:** remove the `data-bill="m"` button in the Cloud card of `site/index.html` and the monthly branch in `setBill()`; keep the yearly numbers. Change the saving label if the monthly price goes away (the 44% depends on US$8.99).
- **Change a price:** edit US$5 / US$60 / US$8.99 in the Cloud card, the "Local or Cloud?" card, the compare table, the FAQ, the bottom CTA and `setBill()`; recompute 44% and the competitor percentages with the formulas above.
- **Open question for Kenny:** whether the monthly US$8.99 stays, and whether the 2 GB / 3 GB requirement line is final for Windows.
