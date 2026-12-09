# Crash and error reports

JustSayIt keeps a small diagnostic log on the Mac and can send the team a crash or error report, so problems are seen without anyone having to describe them. Nothing here ever contains what a person dictated.

## Rules (hard)

A report never contains dictated text, audio, API keys, licence keys, file paths with the user's name (the home folder is replaced by `~`), or which app the user typed into. Those fields do not exist in the report, and a redactor (`DiagRedactor`, `app/Packages/JSICore/Sources/JSICore/Diagnostics.swift`) removes home paths, keys, licences, tokens, e-mail addresses, other web addresses and IP addresses from every log line when it is written and again when it is read back.

## What a report holds

| Field | Meaning |
|---|---|
| `kind` | `crash`, `error` or `user` (written by the person) |
| `appVersion`, `os`, `model`, `plan` | for example `0.5.7`, `macOS 26.1`, `Mac14,5` (the hardware id, never the computer's name), `free` / `byok` / `cloud` |
| `message` | at most 2,000 characters. Crash: the exception, signal and top frames. Error: a short sentence. User: what the person wrote |
| `area`, `domain`, `code` | the part of the app and the error's type and code, for example `cloud`, `JSICore.CloudError`, `http-429` |
| `at` | when it happened (ISO 8601) |
| `log` | the last 200 lines of the app's own diagnostic log, at most 200 KB |
| `email` | only on a report the person wrote, and only if they typed one |

If the Mac is in the Improvement Program, the report is sent with its Improvement Program token, and the server stores the participant id with it. Nothing else identifies a person. The IP address is never stored (see the rate limit below).

## The diagnostic log

`~/Library/Application Support/JustSayIt/diagnostics.log` (mode 0600, folder 0700), about 1 MB at most: two files of half that, `diagnostics.log` and `diagnostics.log.1`; when the newer one fills it replaces the older one. One line per event: `ISO time · level · area · message`. Areas: app, engine, model download, cloud, update, licence, improve, hotkey, permissions. The same lines go to `os.Logger` (subsystem `com.kennylim.justsayit`), so Console shows them. The log holds events and error types and codes, never content. Settings › Help & reports › Show log reveals the file in Finder.

## When something is sent

1. **Automatic reports** (Settings › Help & reports › "Send crash and error reports automatically").
   - **On by default for Improvement Program members** (the join sheet says so in one bullet). **Off for everyone else.** The person's own choice always wins; a member who turns it off stays off, and leaving the program returns to off.
   - What is queued: every error-level log line (`DiagnosticsLog.error`), a crash reported by macOS through MetricKit (`MXCrashDiagnostic`, delivered on the next launch), and an "unclean exit" error when the last run did not end with a normal quit (the app writes `exit-state.json` at launch and flips it at quit; a crash, force quit or power cut leaves it unflipped, so this also covers crashes MetricKit does not deliver).
   - At most **10 a day**, and the same error signature (`area|domain|code`) is reported once a day. The queue is kept in `diag-queue.json` (0600) and survives a restart. A failed send is retried with back-off (30 s doubling to 1 h, 8 tries, then dropped; reports older than 3 days are dropped). A report the server will never take (4xx) is dropped.
   - Sending happens in the background, **never during a dictation**, and a failure never shows any UI. Turning the setting off drops what was waiting.
   - Being offline or timing out (cloud, updates) is only logged, not reported.
2. **Report a problem…** (Settings card, Help menu, menu-bar menu). Always available, manual. The sheet has "What happened?", an optional e-mail address and an expandable "What will be sent" that shows the exact JSON (it is the request body, byte for byte, plus the Improvement Program id when the Mac is a member). It says "Sent, thank you." or an honest error.

## Server

`beta/cf/src/diag.js`, routed in `worker.js` before the invite gate and before the improve router.

- `POST /diag/report`: JSON body as above. Optional `Authorization: Bearer <improve token>`, verified the same way as `improve.js` (a wrong or revoked token is ignored; the report is still kept). Only the listed fields are stored; unknown fields are dropped.
- Stored in the `IMPROVE` R2 bucket at `diag/<YYYY-MM-DD>/<kind>-<uuid>.json`.
- Limits: `message` 2,000 characters, `log` 200 KB, whole body about 240 KB. Rate limit **30 per IP per day**, counted in `CLOUD_KV` under `diag:ip:<keyed hash>:<date>` (HMAC of the IP with `IMPROVE_SECRET`, expires in 2 days; the IP is never stored). Malformed requests count too.
- The body is never logged. Log lines are `diag_report` with the kind (and participant id), `diag_limited`.
- `GET /improve/admin/diag?since=YYYY-MM-DD&kind=&cursor=`: `Authorization: Bearer <IMPROVE_ADMIN_KEY>` (plain 404 otherwise). A page may hold fewer than requested (filters run per page), so follow `cursor`. Reports are read with the existing `/improve/admin/file?key=diag/...` (the key guard now allows the `diag/` prefix).

## Retention

180 days, by an R2 lifecycle rule on `diag/` (see the go-live steps). The review tool deletes its local copies older than 180 days. A report made while in the program carries the participant id and gets an index entry at `diag-index/<participant>/<day>/<kind>-<uuid>` (180-day rule too). **Leaving the program deletes those reports and their index entries**, along with `items/` and the participant record.

## How Kenny reads them

Never print the admin key.

```sh
cd beta/cf
# with API Vault
apivault run --only IMPROVE_ADMIN_KEY -- node tools/diag-tail.mjs 10 --log          # the latest 10, with the last 30 log lines each
apivault run --only IMPROVE_ADMIN_KEY -- node tools/diag-tail.mjs --kind crash --since 2026-12-01
apivault run --only IMPROVE_ADMIN_KEY -- node tools/improve-review.mjs                # downloads new reports too; open ~/JustSayIt-Improve/review.html, tab "Reports"

# or with the key file, piped into the environment variable (it is not echoed)
IMPROVE_ADMIN_KEY="$(cat ~/.config/justsayit/improve-admin.key)" node tools/diag-tail.mjs 10
IMPROVE_ADMIN_KEY="$(cat ~/.config/justsayit/improve-admin.key)" node tools/improve-review.mjs
```

`diag-tail.mjs [N] [--kind crash|error|user] [--since DATE] [--log [LINES]] [--json]` prints the newest N reports and removes control characters from report text. The Reports tab of `review.html` lists reports newest first with Kind, Version and macOS filters, a search box, and each log opens on a click. `improve-review.mjs --no-reports` skips reports. Reports are saved to `~/JustSayIt-Improve/diag/<date>/`, outside the repo.

## Go-live steps (nothing is deployed yet)

1. Check the lifecycle rule exists: `npx wrangler r2 bucket lifecycle list justsayit-improve`. It should show an expiry of 180 days for the prefix `diag/`. If it does not, add it: `npx wrangler r2 bucket lifecycle add justsayit-improve expire-diag-180d diag/ --expire-days 180`. The same for `diag-index/` (`expire-diag-index-180d`). Both are set (2026-12-09).
2. The secrets and bindings are the Improvement Program's (`IMPROVE`, `CLOUD_KV`, `IMPROVE_SECRET`, `IMPROVE_ADMIN_KEY`); nothing new to create. Without `IMPROVE_SECRET` the endpoint answers 503.
3. `cd beta/cf && npm test && ./build.sh && npx wrangler deploy` (with Kenny's OK).
4. Smoke test: `curl -s -X POST https://justsayit-beta.justsayit.workers.dev/diag/report -d '{"kind":"user","appVersion":"test","os":"test","model":"test","plan":"free","message":"smoke test","log":""}'` answers `{"ok":true}`; then `apivault run --only IMPROVE_ADMIN_KEY -- node tools/diag-tail.mjs 1` shows it. Delete the test object from R2 afterwards if wanted.
5. Ship the app (a release with Kenny's OK). Until a build with this feature is out, nothing sends reports. An older Worker without `/diag/report` just makes the new app's reports fail quietly and retry.
6. The first launch of a build with this feature has no "previous run" mark, so it cannot report a false unclean exit.

## Checks

`swift build -c release`, `.build/release/JustSayIt --check-stores` and `--selftest-ui` run `DiagChecks.swift`: redaction, the log file (mode, rotation, symlink, tail), error naming, the report fields, the setting (off / on for members / the person's choice), the queue (10 a day, one per signature, retry, persistence, never while busy), the exit mark and the crash summary, all against a mocked session, isolated `UserDefaults` suites and temporary folders. Worker tests: `cd beta/cf && npm test` (`test/diag.test.js`, `test/diag-review.test.js`).
