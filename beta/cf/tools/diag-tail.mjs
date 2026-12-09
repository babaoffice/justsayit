#!/usr/bin/env node
// Prints the latest JustSayIt crash and error reports (src/diag.js) in the terminal. Read only: it downloads nothing to disk.
//
//   apivault run --only IMPROVE_ADMIN_KEY -- node tools/diag-tail.mjs [N] [--kind crash|error|user] [--since 2026-12-01] [--log [LINES]] [--json]
//   IMPROVE_ADMIN_KEY="$(cat ~/.config/justsayit/improve-admin.key)" node tools/diag-tail.mjs 5      # same thing without apivault
//
// N (default 10) is how many of the newest reports to print. --since defaults to 14 days ago. --log adds the last LINES (default 30)
// lines of each report's log. --json prints the full reports as JSON instead. --base <url> (or env IMPROVE_BASE) picks the server.
// The admin key is only sent as a Bearer header and is never printed. Text from a report is shown with control characters removed.
const args = process.argv.slice(2);
const opt = (name) => { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : undefined; };
const flag = (name) => args.includes(name);
const KEY = process.env.IMPROVE_ADMIN_KEY;
const BASE = (opt("--base") || process.env.IMPROVE_BASE || "https://justsayit-beta.justsayit.workers.dev").replace(/\/+$/, "");
const n = Math.max(1, Math.min(500, Number(args.find((a, i) => /^\d+$/.test(a) && args[i - 1] !== "--log" && args[i - 1] !== "--since")) || 10));
const kind = opt("--kind");
const since = opt("--since") || new Date(Date.now() - 14 * 86400_000).toISOString().slice(0, 10);
const logLines = flag("--log") ? Math.max(1, Number(/^\d+$/.test(args[args.indexOf("--log") + 1] || "") ? args[args.indexOf("--log") + 1] : 30)) : 0;

if (!KEY) { console.error("IMPROVE_ADMIN_KEY is not set. Run it as: apivault run --only IMPROVE_ADMIN_KEY -- node tools/diag-tail.mjs"); process.exit(1); }
if (kind && !["crash", "error", "user"].includes(kind)) { console.error("--kind must be crash, error or user"); process.exit(1); }
if (!/^\d{4}-\d{2}-\d{2}$/.test(since)) { console.error("--since must look like 2026-12-01"); process.exit(1); }

const api = async (path) => {
  const res = await fetch(BASE + path, { headers: { Authorization: `Bearer ${KEY}` } });
  if (res.status === 404) throw new Error(`${path.split("?")[0]}: 404 (wrong admin key, or the reports endpoint is not deployed yet)`);
  if (!res.ok) throw new Error(`${path.split("?")[0]}: HTTP ${res.status}`);
  return res;
};
const clean = (s) => String(s ?? "").replace(/[\u0000-\u0008\u000b-\u001f\u007f-\u009f]/g, "");

try {
  const listed = [];
  for (let cursor = null, first = true; first || cursor; first = false) {
    const q = new URLSearchParams({ since });
    if (kind) q.set("kind", kind);
    if (cursor) q.set("cursor", cursor);
    const page = await (await api(`/improve/admin/diag?${q}`)).json();
    listed.push(...page.reports);
    cursor = page.cursor;
  }
  // keys are diag/<date>/<kind>-<uuid>.json; the upload time orders reports inside a day
  listed.sort((a, b) => String(b.uploaded).localeCompare(String(a.uploaded)) || b.key.localeCompare(a.key));
  const latest = listed.slice(0, n);
  const reports = [];
  for (const o of latest) reports.push({ key: o.key, ...(await (await api(`/improve/admin/file?key=${encodeURIComponent(o.key)}`)).json()) });

  if (flag("--json")) {
    console.log(JSON.stringify(reports, null, 2));
  } else {
    console.log(`${reports.length} of ${listed.length} reports since ${since}${kind ? ` (${kind})` : ""}\n`);
    for (const r of reports) {
      const when = clean(r.at || r.receivedAt).replace("T", " ").slice(0, 16);
      console.log(`${when}  ${clean(r.kind).padEnd(5)}  v${clean(r.appVersion)}  ${clean(r.os)}  ${clean(r.model)}  ${clean(r.plan)}${r.area ? "  " + clean(r.area) : ""}${r.participant ? "  " + clean(r.participant) : ""}`);
      console.log(`  ${clean(r.message).split("\n").join("\n  ")}`);
      if (r.domain || r.code) console.log(`  error: ${clean([r.domain, r.code].filter(Boolean).join(" "))}`);
      if (r.email) console.log(`  email: ${clean(r.email)}`);
      if (logLines && r.log) console.log(clean(r.log).split("\n").filter(Boolean).slice(-logLines).map((l) => "    | " + l).join("\n"));
      console.log("");
    }
  }
} catch (e) {
  console.error(clean(e.message));
  process.exit(1);
}
