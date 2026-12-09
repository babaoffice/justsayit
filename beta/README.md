# JustSayIt private beta (Cloudflare)

Live: https://justsayit-beta.justsayit.workers.dev — invite-gated site + Mac DMG. Kenny's own Cloudflare account.

- Deploy: `cd beta/cf && npm ci && ./build.sh && set -a && . ~/.config/justsayit/cloudflare.env && set +a && npx wrangler deploy`
- Configure `INVITE_CODES` (comma-separated, case-insensitive) and `COOKIE_SECRET` as Worker secrets with `wrangler secret put`.
- The site is `../site` (single source). The DMG is `../dist/<DMG_NAME>`; bump `DMG_NAME` in `cf/wrangler.jsonc` per release.
- `src/page.js`: invite page + the beta bar/relabel script injected into the site. Cloud and Windows are shown as previews.
- Logs: Cloudflare → Workers → justsayit-beta → Logs (`invite`, `bad_invite`, `download` events).

History: this folder replaced the separate repo kennylimkamho/justsayit-beta (renamed to justsayit-beta-pending-delete on 2026-12-08). A Render copy (justsayit-beta.onrender.com) still runs from that old repo until Kenny deletes it.

## In-app updates (Sparkle)
- The app checks `/updates/appcast.xml?k=<UPDATE_KEY>` once a day. The key is the Worker secret `UPDATE_KEY` (`npx wrangler secret put UPDATE_KEY`; the same value is in `~/.config/justsayit/update.key`, which `app/tools/build-app.sh` writes into the app's feed URL). A wrong or missing key gets a 404; a valid invite cookie also works. Events: `update_check`, `update_download` (the key is never logged).
- Release: `app/tools/release.sh <version> "<notes>"` builds, signs and zips the app, adds the newest item to `updates/appcast.xml` (committed) and puts the zip in `updates/` (git-ignored) and the DMG in `../dist/`. Then `cf/build.sh` + `wrangler deploy` from this Mac.
- The EdDSA private key (`~/.config/justsayit/sparkle_ed25519`) and the "JustSayIt Local Signing" certificate (`app/tools/make-local-cert.sh`) are the app's update identity: back both up. Lose the EdDSA key and no installed copy accepts an update again.

## Paid unlock: "Your key" (US$1 a month, billed yearly = US$12, auto-renewing)
Unlocks Cloud API and Your server (recognition and tidy-up) in the app. Local mode is free. Beta builds are unlocked outright (`JSI_BETA_UNLOCK=1`, the default in `app/tools/build-app.sh`; `JSI_BETA_UNLOCK=0` builds the paywall version).

**Licence** = `base64url(JSON payload) + "." + base64url(Ed25519 signature)`, checked offline by the app (`app/Packages/JSICore/Sources/JSICore/License.swift`). Payload: `v, id, email?, entitlements ["byok"], issued, expires, customer, subscription, checkout`. `expires` = end of the paid period + 14 days of grace; past it the app is locked and dictation runs locally. Keys: the private key is `~/.config/justsayit/license_ed25519` (made by `app/tools/make-license-key.sh`, never committed; it is NOT the Sparkle key) and the public key is `app/tools/license-public-key.txt` (embedded in `LicenseKey.swift`; a test keeps them equal). Lose the private key and every licence sold stops verifying: back it up. Rotating it means releasing a new app and re-issuing licences.

**Routes** (public, before the invite gate, `src/pay.js`):
- `GET /buy/byok` creates a Stripe Checkout Session (subscription, the Price in `STRIPE_PRICE_BYOK`) and 303-redirects to it.
- `GET /license/success?session_id=` checks the session is paid, for the BYOK price, with a live subscription, then shows the licence (Copy, and `justsayit://license?key=` Open in JustSayIt). Same session and period gives the same licence.
- `POST /license/refresh` (body = the app's licence): if the Stripe subscription is still active it answers `{"licence": …}` with a later `expires`; 402 `past_due`, 410 `canceled`. The app calls it quietly (once a day at most) when the licence is within 30 days of its end. Offline is fine until `expires`.
- `GET /billing/portal?licence=` opens the Stripe customer portal (cancel, card, invoices) for the licence's customer. The app's Settings > Licence > Manage uses it.
- `POST /stripe/webhook` verifies the Stripe signature (5 minute tolerance) and logs `checkout.session.completed`, `invoice.paid`, `customer.subscription.deleted` (ids only). It changes nothing yet.

**Worker secrets** (`npx wrangler secret put NAME`; never in code or `wrangler.jsonc`):
`STRIPE_SECRET_KEY`, `STRIPE_PRICE_BYOK` (the yearly Price id), `STRIPE_WEBHOOK_SECRET` (whsec_…), `LICENSE_SIGNING_KEY` (the exact text of `~/.config/justsayit/license_ed25519`, one line). Optional: `STRIPE_PORTAL_CONFIG` (a billing-portal configuration id, bpc_…).

**Set up Stripe once:** `CONFIRM_LIVE=yes beta/cf/stripe-setup.sh` (`DRY_RUN=1` shows the plan). It creates the product, the yearly price, the webhook and a portal configuration in the account of `STRIPE_SECRET_KEY` (from `~/.config/justsayit/stripe.env`), writes the ids to `~/.config/justsayit/stripe-setup-output.env` and prints the `wrangler secret put` commands. It is live: nothing has run it yet.

**Tests:** `cd beta/cf && npm test` (Worker; node's own runner, no dependencies) and `cd app/Packages/JSICore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter LicenseTests`. `test/fixtures/licence-fixture.json` is a licence signed in JS with a throwaway test key; the Swift test verifies the same text, so the two languages are proven to agree. Re-make it only when the format changes.

## Paid: JustSayIt Cloud (US$5 a month billed yearly = US$60, or US$8.99 monthly)
Our server recognises and tidies the speech for paying users, so there is no key or model to set up. Mac, iPhone and the Worker share one licence format. Nothing here is deployed or live yet.

**What it is.** `POST /cloud/dictate` (`cf/src/cloud.js`, public, before the invite gate). Multipart: `file` (WAV 16 kHz mono, at most 5 min and 10 MB), `mode` (`raw`, `spoken` or `written`, default `spoken`), `language` (optional), `vocab` (newline-separated, 150 words at most). Header `Authorization: Bearer <licence>`. Answer: `{raw, text, lang, ms, cleaned}`. Recognition: Groq `whisper-large-v3` (`verbose_json`). Tidy-up: Groq `qwen/qwen3.8-27b` (no reasoning), with `openai/gpt-oss-120b` as the fallback, using the same prompts as the apps (`cf/src/prompts.generated.js`, made from the Swift package by `node tools/sync-prompts.mjs`; a test fails if they drift). Overrides: Worker vars `CLOUD_ASR_MODEL`, `CLOUD_TIDY_MODEL`, `CLOUD_TIDY_FALLBACK_MODEL`.
- Status codes: 401 no or bad licence, 402 expired, 403 licence has no `cloud`, 413 too big, 429 fair-use limit, 502/503 Groq failed or the Worker is not configured. The apps show the reason and fall back to local recognition.
- A Cloud licence has `entitlements ["cloud","byok"]` (Cloud includes Your key). Same format, signing key and 14 grace days as the licence above; the Worker checks the signature itself on every request.
- Fair use (Workers KV, binding `CLOUD_KV`): 60 requests a minute and 4 hours of audio per UTC day, per licence id. The counters are not atomic and are eventually consistent, so this stops runaway use, not exact metering.
- Logs: counts and milliseconds only, never audio or text.
- Data: Groq keeps nothing for inference by default, but may log inputs and outputs for up to 30 days for reliability and abuse monitoring (speech-to-text included). Turn on Zero Data Retention in the Groq console (Data Controls) before launch. Groq's page does not say whether customer data trains models: read their terms.

**Buying.** `GET /buy/cloud?plan=yearly|monthly` (default yearly) makes a Checkout Session for `STRIPE_PRICE_CLOUD_YEAR` or `STRIPE_PRICE_CLOUD_MONTH`. `/license/success`, `/license/refresh` and `/billing/portal` work for both products and issue `["cloud","byok"]` for a Cloud subscription. The webhook and the portal configuration from `stripe-setup.sh` cover Cloud too.

**Worker secrets to add** (`npx wrangler secret put NAME`): `GROQ_API_KEY`, `STRIPE_PRICE_CLOUD_YEAR`, `STRIPE_PRICE_CLOUD_MONTH`. The Stripe and `LICENSE_SIGNING_KEY` secrets above are needed as well.

**Go live, in this order**
1. Groq: create a key for this Worker and enable Zero Data Retention. Keep the key in API Vault (`GROQ_API_KEY`).
2. KV: `cd beta/cf && npx wrangler kv namespace create CLOUD_KV`, then paste the printed id over `REPLACE_WITH_CLOUD_KV_NAMESPACE_ID` in `wrangler.jsonc`. Cloud requests answer 503 without it.
3. Stripe: run `stripe-setup.sh` first if it has not run yet. Then `CONFIRM_LIVE=yes beta/cf/stripe-setup-cloud.sh` (`DRY_RUN=1` shows the plan). It makes the product "JustSayIt Cloud", the 6000-cent yearly and 899-cent monthly prices, and writes the ids to `~/.config/justsayit/stripe-setup-cloud-output.env`.
4. Secrets: `npx wrangler secret put STRIPE_PRICE_CLOUD_YEAR`, the same for `STRIPE_PRICE_CLOUD_MONTH` and `GROQ_API_KEY`.
5. Tests: `cd beta/cf && npm test`, and `cd app/Packages/JSICore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`.
6. Deploy the Worker (`npx wrangler deploy`). Then one purchase (Stripe test mode first if you can), and `/cloud/dictate` with that licence and a short synthetic WAV.
7. Release the Mac app (`release.sh`) and the iPhone app after the Worker is live: older builds do not know the Cloud plan.

**Apps.** Mac: Models page with three plans (Local, Your key, JustSayIt Cloud). iPhone: Settings > Speech to text > JustSayIt Cloud, and Settings > Licence (paste a licence, buy, or open `justsayit://license?key=`); it becomes the default mode when a Cloud licence is saved. Both fall back to on-device recognition on any cloud failure when a local model is installed.

**Cloud tests:** `cf/test/cloud.test.js`, `cloud-prompts.test.js`, `pay-cloud.test.js` (a fake Groq and a fake KV, no network) and `CloudDictateTests.swift` in JSICore.

## Improvement Program (invite only, opt in)

`POST /improve/join|upload|leave`, `DELETE /improve/item`, `GET /improve/status` and the admin routes (`cf/src/improve.js`, public, before the invite gate). Participants send recordings and text to a private R2 bucket (`justsayit-improve`, binding `IMPROVE`); Kenny reviews them with `cf/tools/improve-review.mjs`. Secrets: `IMPROVE_CODES`, `IMPROVE_SECRET`, `IMPROVE_ADMIN_KEY`. Everything (data, retention, go-live, invites) is in `docs/improvement-program.md`. Tests: `cf/test/improve.test.js`, `improve-review.test.js`.
