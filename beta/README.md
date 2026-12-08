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
