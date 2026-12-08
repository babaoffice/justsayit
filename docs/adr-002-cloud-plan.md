# ADR 002: Local (free) + Cloud (paid)

Date: 2026-12-08 · Status: proposed — nothing deployed, no prices set

## The two plans

| | **Local — Free** | **Cloud — Paid** |
|---|---|---|
| Where it runs | On the user's Mac | JustSayIt servers |
| Internet | Never (after the first model download) | Needed |
| Account | None | Email sign-in |
| Works on | Apple silicon Mac, ~4 GB disk | Any Mac (incl. Intel / low disk), later iPhone |
| Models | SenseVoice-Small, Whisper turbo, Qwen3-4B | Bigger, more accurate models |
| Extras | — | Vocabulary + settings synced across devices |
| Our cost per user | 0 | GPU / API time per minute spoken |

Plain version: Local is like owning a calculator — buy once (here, free) and use it anywhere. Cloud is like renting a much stronger computer over the internet: better results and it works on any device, but every minute costs us money, so it's paid.

## Architecture

```
            ┌──────────── Mac app / iPhone app ────────────┐
            │  hotkey · mic · overlay · paste               │
            │  Engine setting:  ○ Local   ○ Cloud           │
            └───────┬───────────────────────────┬──────────┘
                    │ Local                     │ Cloud (HTTPS, sign-in token)
                    ▼                           ▼
   127.0.0.1:47821 engine            api.<domain>  (edge: rate limit, auth check)
   SenseVoice · Whisper · Qwen                  │
   (free, offline)                              ▼
                                  transcribe service (stateless)
                                  ├─ speech:  adapter → self-hosted GPU model
                                  │           or a speech API
                                  └─ cleanup: adapter → larger LLM
                                                │
                     ┌──────────────────────────┼─────────────────────┐
                     ▼                          ▼                     ▼
              Auth (sign-in)       Postgres: users, plan,     Stripe: subscription
                                   minutes used, synced       + metered minutes
                                   vocabulary                 → webhook sets plan
```

### Key rules
1. **One contract.** Cloud speaks the same API as the local engine (`/transcribe` → `{raw, text, lang, …}`), plus an `Authorization` header. The app only swaps the base URL, so there are no two code paths.
2. **No audio stored.** Audio is processed in memory and dropped. Text history stays on the device unless the user turns on sync. Only usage counts (minutes) are stored, for billing.
3. **Adapters for models.** Start with hosted speech/LLM APIs (fastest to ship, pay per use). Move to self-hosted GPUs only when volume makes it cheaper. The app never knows which one is behind the API.
4. **Fallback.** If Cloud is unreachable and the local models are installed, the app falls back to Local automatically.
5. **Limits.** Per-user minute quota and rate limit at the edge, checked before any GPU/API spend.

## Phases
- **P0 (app only):** Engine setting Local / Cloud in the app, Cloud greyed out "Coming soon". Homepage shows both plans. ← now
- **P1:** Sign-in + Stripe test mode + hosted transcribe using API adapters, small private beta.
- **P2:** Self-hosted GPU models when monthly API cost passes the GPU cost.
- **P3:** iPhone app (Cloud first; on-device iPhone mode as a separate track).

## Needs Kenny's decision before P1
- Price and free-minute allowance; monthly vs per-minute.
- Domain and company entity for Stripe.
- Which speech/LLM providers are acceptable for privacy (data-retention terms).
- Any deploy, live Stripe, or public sign-up.
