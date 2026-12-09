import test from "node:test";
import assert from "node:assert/strict";
import { handleDiag, parseReport, isDiagPath, MAX_MESSAGE_CHARS, MAX_LOG_BYTES, REPORTS_PER_DAY } from "../src/diag.js";
import { handleImprove, makeToken, newParticipantId, safeAdminKey } from "../src/improve.js";
import worker from "../src/worker.js";
import { KV, R2 } from "./improve-mocks.js";

const NOW = 1_780_000_000;   // 2026-05-28 in UTC
const DAY = new Date(NOW * 1000).toISOString().slice(0, 10);
const base = "https://beta.example.dev";
const ADMIN = "admin-key-for-tests";

const mkEnv = (over = {}) => ({ IMPROVE: new R2(), CLOUD_KV: new KV(), IMPROVE_CODES: "Alpha-1", IMPROVE_SECRET: "s3cret-for-tests", IMPROVE_ADMIN_KEY: ADMIN, ...over });
const call = (req, env, now = NOW) => handleDiag(req, env, new URL(req.url), now);
const report = (over = {}) => ({
  kind: "error", appVersion: "0.5.7", os: "macOS 26.1", model: "Mac14,5", plan: "free",
  message: "speech model failed to load", log: "2026-12-09T08:30:00Z · error · engine · load failed", area: "engine", domain: "EngineError", code: "loadFailed", at: "2026-12-09T08:30:00Z", ...over,
});
const post = (body, { ip = "203.0.113.7", token, raw } = {}) => new Request(`${base}/diag/report`, {
  method: "POST", headers: { "CF-Connecting-IP": ip, ...(token ? { Authorization: `Bearer ${token}` } : {}) }, body: raw ?? JSON.stringify(body),
});
const admin = (path, key = ADMIN) => new Request(`${base}${path}`, { headers: key ? { Authorization: `Bearer ${key}` } : {} });
const stored = (env) => [...env.IMPROVE.m.keys()].filter((k) => k.startsWith("diag/")).sort();
const read = (env, key) => JSON.parse(new TextDecoder().decode(env.IMPROVE.m.get(key).bytes));
const captureLogs = async (fn) => {
  const lines = [];
  const orig = console.log;
  console.log = (...a) => lines.push(a.join(" "));
  try { await fn(); } finally { console.log = orig; }
  return lines;
};

test("a report is stored at diag/<date>/<kind>-<uuid>.json with only the known fields", async () => {
  const env = mkEnv();
  const res = await call(post({ ...report(), sneaky: "extra", rawText: "DICTATED TEXT", app: "Slack", participant: "p_FAKEFAKEFAKEFAKE" }), env);
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { ok: true });
  const [key] = stored(env);
  assert.match(key, new RegExp(`^diag/${DAY}/error-[0-9a-f-]{36}\\.json$`));
  const r = read(env, key);
  assert.equal(r.kind, "error");
  assert.equal(r.message, "speech model failed to load");
  assert.equal(r.appVersion, "0.5.7");
  assert.equal(r.receivedAt, new Date(NOW * 1000).toISOString());
  assert.equal(r.participant, undefined, "a participant in the body is never trusted");
  for (const bad of ["sneaky", "rawText", "app"]) assert.equal(r[bad], undefined, bad);
  assert.ok(!JSON.stringify(r).includes("DICTATED TEXT"));
  assert.equal(env.IMPROVE.m.get(key).httpMetadata.contentType, "application/json");
});

test("all three kinds are accepted; crash and error keep no email, user keeps an optional one", async () => {
  const env = mkEnv();
  for (const kind of ["crash", "error", "user"]) assert.equal((await call(post(report({ kind, email: "kenny@example.com" })), env)).status, 200);
  const rows = stored(env).map((k) => read(env, k));
  assert.equal(rows.find((r) => r.kind === "user").email, "kenny@example.com");
  assert.equal(rows.find((r) => r.kind === "crash").email, undefined);
  assert.equal(rows.find((r) => r.kind === "error").email, undefined);
  assert.equal((await call(post(report({ kind: "user", email: "" })), env)).status, 200);
  assert.equal((await call(post(report({ kind: "user" })), env)).status, 200);
  assert.equal((await call(post(report({ kind: "user", email: "not an email" })), env)).status, 400);
  assert.equal(stored(env).length, 5);
});

test("validation: kind, plan, required fields, sizes", async () => {
  const env = mkEnv();
  for (const bad of [report({ kind: "other" }), report({ plan: "gold" }), report({ appVersion: "" }), report({ os: undefined }), report({ model: 5 }), report({ message: 5 }), report({ log: 5 }), [], "x"]) {
    const r = await call(post(bad), env);
    assert.equal(r.status, 400, JSON.stringify(bad).slice(0, 60));
  }
  assert.equal((await call(post(null, { raw: "{not json" }), env)).status, 400);
  assert.equal((await call(post(report({ message: "x".repeat(MAX_MESSAGE_CHARS + 1) })), env)).status, 413);
  assert.equal((await call(post(report({ message: "x".repeat(MAX_MESSAGE_CHARS) })), env)).status, 200);
  assert.equal((await call(post(report({ log: "x".repeat(MAX_LOG_BYTES + 1) })), env)).status, 413);
  assert.equal((await call(post(report({ log: "x".repeat(MAX_LOG_BYTES) })), env)).status, 200);
  assert.equal((await call(post(report({ log: "é".repeat(MAX_LOG_BYTES / 2 + 1) })), env)).status, 413, "the log limit counts bytes");
  assert.equal((await call(post(report({ log: "x".repeat(2_000_000) })), env)).status, 413);
  assert.equal(stored(env).length, 2);
  assert.equal(parseReport(report({ message: "😀".repeat(MAX_MESSAGE_CHARS) })).report.message.length, MAX_MESSAGE_CHARS * 2);   // counted in characters, not UTF-16 units
});

test("only POST; a Worker that is not set up answers 503", async () => {
  const env = mkEnv();
  const get = await call(new Request(`${base}/diag/report`), env);
  assert.equal(get.status, 405);
  assert.equal(get.headers.get("Allow"), "POST");
  assert.equal((await call(post(report()), { ...env, IMPROVE: undefined })).status, 503);
  assert.equal((await call(post(report()), { ...env, IMPROVE_SECRET: "" })).status, 503);
});

test("a good Bearer token adds the participant; a bad, foreign or revoked one is ignored but the report is kept", async () => {
  const env = mkEnv();
  const id = newParticipantId();
  const token = await makeToken(env, id);
  await call(post(report(), { token }), env);
  await call(post(report(), { token: token.slice(0, -2) + "00" }), env);
  await call(post(report(), { token: "garbage" }), env);
  await call(post(report(), { token: await makeToken({ IMPROVE_SECRET: "another" }, id) }), env);
  await env.CLOUD_KV.put(`improve:revoked:${id}`, "1");
  await call(post(report(), { token }), env);
  const rows = stored(env).map((k) => read(env, k));
  assert.equal(rows.length, 5);
  assert.equal(rows.filter((r) => r.participant === id).length, 1);
});

test("rate limit: 30 per IP per day, per day, other IPs unaffected, no IP stored", async () => {
  const env = mkEnv();
  for (let i = 0; i < REPORTS_PER_DAY; i++) assert.equal((await call(post(report()), env)).status, 200);
  const over = await call(post(report()), env);
  assert.equal(over.status, 429);
  assert.ok(Number(over.headers.get("Retry-After")) > 0);
  assert.equal((await call(post(report(), { ip: "198.51.100.9" }), env)).status, 200);
  assert.equal((await call(post(report()), env, NOW + 86400)).status, 200);   // next day
  assert.equal(stored(env).length, REPORTS_PER_DAY + 2);
  for (const k of env.CLOUD_KV.m.keys()) {
    assert.match(k, /^diag:ip:[0-9a-f]{32}:\d{4}-\d{2}-\d{2}$/);
    assert.ok(!k.includes("203.0.113"));
  }
  for (const k of stored(env)) assert.ok(!JSON.stringify(read(env, k)).includes("203.0.113"));
  // malformed requests count too, so a flood of junk cannot be free
  const env2 = mkEnv();
  for (let i = 0; i < REPORTS_PER_DAY; i++) await call(post(null, { raw: "nope" }), env2);
  assert.equal((await call(post(report()), env2)).status, 429);
});

test("the body is never logged: log lines hold the event, kind and participant only", async () => {
  const env = mkEnv();
  const id = newParticipantId();
  const token = await makeToken(env, id);
  const lines = await captureLogs(async () => {
    await call(post(report({ message: "TOP-SECRET-MESSAGE", log: "TOP-SECRET-LOG", kind: "user", email: "secret@example.com" }), { token }), env);
    await call(post(report({ message: "TOP-SECRET-BAD" , plan: "bad" })), env);
    await call(post(null, { raw: "TOP-SECRET-RAW {" }), env);
    await call(admin("/improve/admin/diag"), env);
  });
  const all = lines.join("\n");
  for (const bad of ["TOP-SECRET", "secret@example.com", token, "203.0.113", ADMIN]) assert.ok(!all.includes(bad), `log leaks ${bad}`);
  assert.ok(lines.length >= 1);
  assert.ok(lines.every((l) => JSON.parse(l).event.startsWith("diag_")));
});

// ---- admin

test("admin list: needs the admin key (plain 404 otherwise), lists newest keys, filters by since and kind, paginates", async () => {
  const env = mkEnv({ IMPROVE: new R2(2) });
  for (const [day, kind] of [["2026-12-01", "crash"], ["2026-12-02", "error"], ["2026-12-05", "user"], ["2026-12-09", "error"], ["2026-12-09", "crash"]]) {
    env.IMPROVE.m.set(`diag/${day}/${kind}-${crypto.randomUUID()}.json`, { bytes: new Uint8Array(10), uploaded: new Date(NOW * 1000) });
  }
  env.IMPROVE.m.set("items/p_X/2026-12-09/a.json", { bytes: new Uint8Array(1), uploaded: new Date() });
  for (const key of [null, "wrong", ADMIN + "x"]) {
    const r = await call(admin("/improve/admin/diag", key), env);
    assert.equal(r.status, 404);
    assert.equal(await r.text(), "Not found");
  }
  assert.equal((await call(new Request(`${base}/improve/admin/diag`, { method: "POST", headers: { Authorization: `Bearer ${ADMIN}` } }), env)).status, 404);

  // a page can hold fewer than asked (the filters run per page), so a reader always follows the cursor
  const listAll = async (query = "") => {
    const out = [];
    let cursor = "";
    for (let n = 0; n < 20; n++) {
      const r = await call(admin(`/improve/admin/diag?${query}${cursor ? `&cursor=${cursor}` : ""}`), env);
      assert.equal(r.status, 200);
      const page = await r.json();
      assert.ok(page.reports.length <= 2);
      out.push(...page.reports);
      if (!page.cursor) return out;
      cursor = page.cursor;
    }
    assert.fail("cursor never ended");
  };
  const all = await listAll();
  assert.equal(all.length, 5);
  assert.ok(all.every((x) => x.key.startsWith("diag/") && x.size === 10 && x.uploaded));
  assert.deepEqual((await listAll("since=2026-12-05")).map((x) => x.key.slice(5, 15)), ["2026-12-05", "2026-12-09", "2026-12-09"]);
  const crashes = await listAll("kind=crash");
  assert.equal(crashes.length, 2);
  assert.ok(crashes.every((x) => x.key.includes("/crash-")));
  assert.equal((await call(admin("/improve/admin/diag?since=yesterday"), env)).status, 400);
  assert.equal((await call(admin("/improve/admin/diag?kind=weird"), env)).status, 400);
});

test("admin file: the existing endpoint serves diag/ keys, and still refuses everything else", async () => {
  const env = mkEnv();
  await call(post(report({ message: "hello" })), env);
  const [key] = stored(env);
  assert.equal(safeAdminKey(key), true);
  assert.equal(safeAdminKey("diag/../items/x"), false);
  assert.equal(safeAdminKey("diag//x"), false);
  assert.equal(safeAdminKey("DIAG/x"), false);
  const r = await handleImprove(admin(`/improve/admin/file?key=${encodeURIComponent(key)}`), env, new URL(`${base}/improve/admin/file?key=${encodeURIComponent(key)}`), NOW);
  assert.equal(r.status, 200);
  assert.equal((await r.json()).message, "hello");
  const bad = await handleImprove(admin(`/improve/admin/file?key=${encodeURIComponent("diag/../secrets/x")}`), env, new URL(`${base}/improve/admin/file?key=${encodeURIComponent("diag/../secrets/x")}`), NOW);
  assert.equal(bad.status, 400);
});

// ---- routing in the real Worker

test("the Worker routes /diag/report before the invite gate and /improve/admin/diag before the improve router", async () => {
  const env = { ...mkEnv(), COOKIE_SECRET: "c", INVITE_CODES: "x", ASSETS: { fetch: async () => new Response("asset") } };
  assert.ok(isDiagPath("/diag/report") && isDiagPath("/improve/admin/diag"));
  assert.ok(!isDiagPath("/diag/other") && !isDiagPath("/improve/admin/list"));
  const res = await worker.fetch(post(report()), env);
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { ok: true });
  assert.equal(stored(env).length, 1);
  const list = await worker.fetch(admin("/improve/admin/diag"), env);
  assert.equal(list.status, 200);
  assert.equal((await list.json()).reports.length, 1);
  assert.equal((await worker.fetch(admin("/improve/admin/diag", "nope"), env)).status, 404);
  assert.equal((await worker.fetch(admin("/improve/admin/participants"), env)).status, 200);   // the improve admin routes still work
});

test("leaving the Improvement Program deletes that member's reports and their index, nothing else", async () => {
  const env = mkEnv();
  const a = newParticipantId(), b = newParticipantId();
  const ta = await makeToken(env, a), tb = await makeToken(env, b);
  await call(post(report(), { token: ta }), env);
  await call(post(report({ kind: "crash" }), { token: ta }), env);
  await call(post(report(), { token: tb }), env);
  await call(post(report()), env);
  assert.equal(stored(env).length, 4);
  const res = await handleImprove(new Request(`${base}/improve/leave`, { method: "POST", headers: { Authorization: `Bearer ${ta}` } }), env, new URL(`${base}/improve/leave`), NOW);
  assert.equal(res.status, 200);
  const left = stored(env).map((k) => read(env, k));
  assert.equal(left.length, 2);
  assert.ok(left.every((r) => r.participant !== a));
  assert.equal(left.filter((r) => r.participant === b).length, 1);
  const idx = [...env.IMPROVE.m.keys()].filter((k) => k.startsWith("diag-index/"));
  assert.deepEqual(idx.map((k) => k.split("/")[1]), [b]);
});
