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
