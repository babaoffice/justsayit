# JustSayIt Improvement Program

Invite-only and opt-in. People who join agree to send their dictation recordings and text to the JustSayIt team. Kenny (the founder) reviews them to improve accuracy.

- The data is for the JustSayIt team only: never sold, never shared, never used for ads.
- Default is off. A person can leave at any time, and leaving deletes their data.

Server code: `beta/cf/src/improve.js` (routes under `/improve/`, public, before the invite gate). Tests: `beta/cf/test/improve*.test.js`. Review tool: `beta/cf/tools/improve-review.mjs`.

## What is collected

Only after a person joins, for each dictation the app chooses to upload:

| Field | Notes |
|---|---|
| `id` | UUID of the history item |
| `date`, `lang`, `mode`, `engine` (`local`, `byok`, `cloud`), `appVersion`, `speechSeconds` | Context for the review |
| `rawText`, `finalText` | What the engine heard, and what was typed. Each at most 20,000 characters |
| `note` (optional) | A note the person wrote |
| `correctText`, `correctLang`, `mistake` (optional) | The person's own correction from the History note: what it really was (at most 20,000 characters), its language (at most 16 characters) and one tag: `wrong_word`, `missed_word`, `extra_word`, `punctuation`, `language`, `ok` or `other`. This is the most useful field for accuracy. It is added later, when the person writes the note |
| `audio` (optional) | The recording, m4a (`audio/mp4`), at most 10 MB |

At join: the invite code used, the join time, an optional device name and the app version. No name, no email, no account. **The IP address is never stored** (the join rate limit keeps only a keyed hash for at most 2 hours). The participant id (`p_` + 16 random letters) is random and is not linked to a licence or payment.

## Where it is kept

Cloudflare R2, bucket `justsayit-improve` (private, no public URL), in Kenny's own Cloudflare account.

```
participants/<id>.json                      code, joinedAt, device, appVersion
items/<id>/<YYYY-MM-DD>/<uuid>.json         the text and context
items/<id>/<YYYY-MM-DD>/<uuid>.m4a          the recording (if any)
```

Small counters (items per day, join tries per hour, "this participant has left") live in the existing `CLOUD_KV` namespace under keys that start with `improve:`. Counters hold no text and no audio.

Logs (Workers Logs) carry event names, counts and participant ids only. Text, audio, tokens, codes and IP addresses are never logged.

## Who can see it

Only Kenny, through the admin key (`IMPROVE_ADMIN_KEY`). The admin routes answer a plain 404 to anyone without it. Kenny downloads items to his own Mac (`~/JustSayIt-Improve/`, outside any git repo) for review. Nothing is committed to git, and the repo is public.

## Retention

- Server: `items/` objects are deleted automatically after 180 days (R2 lifecycle rule, below). `participants/` records stay until the person leaves.
- Kenny's Mac: the review tool deletes local copies of items a person deleted and of everyone who left (run it regularly, or run it with `--no-prune` only when you must). Copies of items older than 170 days are left alone, because they may simply have expired on the server.
- Notes and tags Kenny writes in the review page are his own, kept in the browser (`localStorage`) and in exported JSON. They do not contain the participant's recordings. Exports include the text of tagged items: keep them private, and delete the ones for a participant who left.

## How a person leaves and deletes

In the Mac app: Settings, Improvement Program, Leave. The app calls `POST /improve/leave`, which:

1. marks the participant's token as revoked in KV (no expiry), so nothing new can arrive;
2. deletes every object under `items/<id>/` and `participants/<id>.json`;
3. returns `{"ok":true,"deleted":n}` (n = number of files removed).

A single item can be removed with `DELETE /improve/item?id=<uuid>` (deletes its `.json` and `.m4a`). After leaving, any call with the old token answers 410. To join again the person needs an invite code and gets a new participant id.

If a person asks by email instead, Kenny can do the same by hand: delete `items/<id>/` and `participants/<id>.json` in the R2 dashboard, then run the review tool so his local copy is pruned, then add `improve:revoked:<id>` = `1` to `CLOUD_KV` so the old token stops working.

## API summary

| Route | Auth | Result |
|---|---|---|
| `POST /improve/join` `{code, device?, appVersion?}` | none (invite code, 10 tries per IP per hour) | `{participant, token}`; 403 bad code; 429 |
| `POST /improve/upload` multipart `meta` (+ `audio`) | `Bearer <token>` | `{ok:true}`; 401; 410 left; 413; 429 (1,000 items per participant per day). Sending the same `id` again **updates** the stored item (corrections usually come later); an update does not count towards the daily limit |
| `DELETE /improve/item?id=<uuid>` | token | `{ok:true}` (also when nothing was there) |
| `GET /improve/status` | token | `{joined:true, items:n, since}` |
| `POST /improve/leave` | token | `{ok:true, deleted:n}` |
| `GET /improve/admin/participants`, `/admin/list?participant=&cursor=`, `/admin/file?key=` | `Bearer <IMPROVE_ADMIN_KEY>` | 404 when the key is missing or wrong; `file` only allows keys under `items/` or `participants/` |

The token is `<participant>.<HMAC-SHA256(IMPROVE_SECRET, "improve-token|<participant>")>`, so the Worker verifies it without a lookup. Changing `IMPROVE_SECRET` signs everybody out of the programme (their uploads get 401).

## Admin: reviewing

```sh
cd beta/cf
apivault run --only IMPROVE_ADMIN_KEY -- node tools/improve-review.mjs [--since 2026-12-01] [--participant p_XXXXXXXXXXXXXXXX]
open ~/JustSayIt-Improve/review.html
```

- Downloads only items you do not have yet to `~/JustSayIt-Improve/<participant>/<date>/`; an item whose `.json` changed on the server (a later correction) is fetched again.
- Builds `review.html`: one card per item with an audio player, a raw-versus-final diff, language, mode, engine and date, the participant's correction (`correctText`) next to raw and final with a final-versus-correct word diff, a notes box and a mistake tag (wrong word, missed word, extra word, punctuation, language, OK, other) that starts as the participant's own tag. Filter by participant, date, tag or text. Tags and notes are saved in the browser; **Export JSON** saves them to a file.
- Options: `--no-prune`, `--no-download`, `--dir <folder>` (never inside the repo; the tool refuses), `--base <url>` (default `https://justsayit-beta.justsayit.workers.dev`).
- `JustSayIt-Improve/` is also in `.gitignore`.

## Go live (nothing is deployed yet)

R2 must be enabled on the Cloudflare account first. On 2026-12-09 `wrangler r2 bucket create` answered `Please enable R2 through the Cloudflare Dashboard. [code: 10042]`: open the Cloudflare dashboard, R2 Object Storage, and enable it (it needs a payment method; the free tier covers 10 GB).

```sh
cd beta/cf
set -a && . ~/.config/justsayit/cloudflare.env && set +a

# 1. the private bucket (the binding is already in wrangler.jsonc)
npx wrangler r2 bucket create justsayit-improve

# 2. retention: delete items/ objects after 180 days (participants/ is not touched)
npx wrangler r2 bucket lifecycle add justsayit-improve expire-items-180d items/ --expire-days 180
npx wrangler r2 bucket lifecycle list justsayit-improve     # check it

# 3. secrets (each command asks for the value; store the same values in API Vault)
npx wrangler secret put IMPROVE_CODES        # e.g. "friend-ana-7f3k,friend-ben-q92x" (comma separated, each code multi-use)
openssl rand -base64 32 | npx wrangler secret put IMPROVE_SECRET
npx wrangler secret put IMPROVE_ADMIN_KEY   # paste a long random key; first add the same key to API Vault (Cmd+N) as IMPROVE_ADMIN_KEY

# 4. deploy
npm ci && ./build.sh && npx wrangler deploy
```

Until `IMPROVE_CODES` is set, `/improve/join` answers 503 and nobody can join. Quick check after deploy:

```sh
curl -s -X POST https://justsayit-beta.justsayit.workers.dev/improve/join -d '{"code":"wrong"}'     # 403 bad_code
apivault run --only IMPROVE_ADMIN_KEY -- node tools/improve-review.mjs                                # 0 participants, builds review.html
```

## Invites

Each code in `IMPROVE_CODES` can be used by many people. To invite someone:

1. Pick a code that is hard to guess (for example `jsi-` plus 8 random letters). To add one, set `IMPROVE_CODES` again with the full list (`wrangler secret put` replaces the value). Secrets apply at once, no redeploy needed.
2. Send either the link `justsayit://improve?code=<CODE>` (opens the app and fills the code in) or just the code (type it in Settings, Improvement Program). Tell them in one line what is collected, that it is for the team only, and that they can leave at any time to delete it.
3. To stop a code, remove it from `IMPROVE_CODES`. People who already joined keep their access until they leave; to cut someone off, revoke their token (add `improve:revoked:<id>` to `CLOUD_KV`) and delete their data. To close the programme for everyone, change `IMPROVE_SECRET`.

`admin/participants` shows which code each participant joined with, so you can see who came from which invite.

## Limits and notes

- 1,000 items per participant per day (KV counter, eventually consistent, so it can be passed by a few items). 10 join tries per IP per hour.
- Text fields at most 20,000 characters, audio at most 10 MB, the whole request about 10.3 MB.
- Uploading the same item id again replaces the stored JSON (`receivedAt` stays, `updatedAt` is added). The audio is kept when the update has none, and replaced when it has one. A retry of the same upload is therefore harmless. To remove a correction the app sends the item again without the fields. An update is allowed even when the day's limit is used up. An update may leave out `rawText`, `engine` and `appVersion` (the app no longer has them once an item is sent); the stored values are kept. A new item must carry `rawText` and `engine`.
- The Worker does not check that `audio` really is m4a; it stores what it is sent (bounded by the size limit).
- The site's FAQ ("Is my voice stored in the cloud?") carries one line about the programme.
