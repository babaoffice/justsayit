# JustSayIt private beta (Cloudflare)

Live: https://justsayit-beta.justsayit.workers.dev — invite-gated site + Mac DMG. Kenny's own Cloudflare account.

- Deploy: `cd beta/cf && npm ci && ./build.sh && set -a && . ~/.config/justsayit/cloudflare.env && set +a && npx wrangler deploy`
- Configure `INVITE_CODES` (comma-separated, case-insensitive) and `COOKIE_SECRET` as Worker secrets with `wrangler secret put`.
- The site is `../site` (single source). The DMG is `../dist/<DMG_NAME>`; bump `DMG_NAME` in `cf/wrangler.jsonc` per release.
- `src/page.js`: invite page + the beta bar/relabel script injected into the site. Cloud and Windows are shown as previews.
- Logs: Cloudflare → Workers → justsayit-beta → Logs (`invite`, `bad_invite`, `download` events).

History: this folder replaced the separate repo kennylimkamho/justsayit-beta (renamed to justsayit-beta-pending-delete on 2026-12-08). A Render copy (justsayit-beta.onrender.com) still runs from that old repo until Kenny deletes it.
