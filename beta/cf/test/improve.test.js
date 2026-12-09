import test from "node:test";
import assert from "node:assert/strict";
import { handleImprove, safeAdminKey, MAX_AUDIO_BYTES, MAX_TEXT_CHARS, ITEMS_PER_DAY, JOINS_PER_HOUR } from "../src/improve.js";
import worker from "../src/worker.js";
import { KV, R2 } from "./improve-mocks.js";

const NOW = 1_780_000_000;
const base = "https://beta.example.dev";
const UUID = (n) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;

const mkEnv = (over = {}) => ({
  IMPROVE: new R2(), CLOUD_KV: new KV(), IMPROVE_CODES: "Alpha-1, beta-2", IMPROVE_SECRET: "s3cret-for-tests", IMPROVE_ADMIN_KEY: "admin-key-for-tests", ...over,
});
const call = (req, env, now = NOW) => handleImprove(req, env, new URL(req.url), now);
const joinReq = (body, ip = "203.0.113.7") => new Request(`${base}/improve/join`, { method: "POST", headers: { "CF-Connecting-IP": ip }, body: typeof body === "string" ? body : JSON.stringify(body) });
const doJoin = async (env, code = "Alpha-1", extra = {}) => {
  const res = await call(joinReq({ code, device: "Kenny's Mac", appVersion: "0.5.7", ...extra }), env);
  assert.equal(res.status, 200);
  return res.json();
};
const meta = (n = 1, over = {}) => ({
  id: UUID(n), date: "2026-12-09T08:30:00Z", lang: "yue", mode: "spoken", rawText: "呃 我想問下", finalText: "我想問下。", engine: "local", appVersion: "0.5.7", speechSeconds: 3.2, ...over,
});
const m4a = (bytes = 100) => new Blob([new Uint8Array(bytes).fill(7)], { type: "audio/mp4" });
const uploadReq = (token, m, audio, { raw } = {}) => {
  const fd = new FormData();
  fd.set("meta", raw ?? JSON.stringify(m));
  if (audio) fd.set("audio", audio, "a.m4a");
  return new Request(`${base}/improve/upload`, { method: "POST", headers: token ? { Authorization: `Bearer ${token}` } : {}, body: fd });
};
const authed = (path, token, method = "GET") => new Request(`${base}${path}`, { method, headers: token ? { Authorization: `Bearer ${token}` } : {} });
const captureLogs = async (fn) => {
  const lines = [];
  const orig = console.log;
  console.log = (...a) => lines.push(a.join(" "));
  try { await fn(); } finally { console.log = orig; }
  return lines;
};

// ---- join

test("join: a good code gets a participant and a token, and the record has no IP", async () => {
  const env = mkEnv();
  const { participant, token } = await doJoin(env);
  assert.match(participant, /^p_[A-Z2-7]{16}$/);
  assert.ok(token.length > 20);
  const rec = JSON.parse(new TextDecoder().decode(env.IMPROVE.m.get(`participants/${participant}.json`).bytes));
  assert.equal(rec.device, "Kenny's Mac");
  assert.equal(rec.appVersion, "0.5.7");
  assert.equal(rec.code, "alpha-1");
  assert.ok(rec.joinedAt);
  assert.ok(!JSON.stringify(rec).includes("203.0.113.7"));
});

test("join: the code works in any case, with spaces, and a second code works too; the same code gives different people", async () => {
  const env = mkEnv();
  const a = await doJoin(env, "  ALPHA-1 ");
  const b = await doJoin(env, "beta-2");
  const c = await doJoin(env, "alpha-1");
  assert.equal(new Set([a.participant, b.participant, c.participant]).size, 3);
});

test("join: a bad code is 403 and nothing is stored", async () => {
  const env = mkEnv();
  const res = await call(joinReq({ code: "nope" }), env);
  assert.equal(res.status, 403);
  assert.equal(env.IMPROVE.keys().length, 0);
  assert.equal((await call(joinReq({}), env)).status, 403);
  assert.equal((await call(joinReq("not json"), env)).status, 400);
});

test("join: 10 attempts an hour per IP, bad or good; another IP and the next hour are fine", async () => {
  const env = mkEnv();
  for (let i = 0; i < JOINS_PER_HOUR; i++) assert.equal((await call(joinReq({ code: "x" }), env)).status, 403);
  const limited = await call(joinReq({ code: "Alpha-1" }), env);
  assert.equal(limited.status, 429);
  assert.ok(Number(limited.headers.get("Retry-After")) > 0);
  assert.equal((await call(joinReq({ code: "Alpha-1" }, "198.51.100.9"), env)).status, 200);
  assert.equal((await call(joinReq({ code: "Alpha-1" }), env, NOW + 3600)).status, 200);
  for (const k of env.CLOUD_KV.m.keys()) assert.ok(!k.includes("203.0.113.7"), "the IP is not in the KV key");
});

test("join: not configured -> 503; no codes set never lets anyone in", async () => {
  assert.equal((await call(joinReq({ code: "x" }), mkEnv({ IMPROVE_SECRET: undefined }))).status, 503);
  assert.equal((await call(joinReq({ code: "" }), mkEnv({ IMPROVE_CODES: "" }))).status, 503);
  assert.equal((await call(joinReq({ code: "" }), mkEnv({ IMPROVE_CODES: " , " }))).status, 403);
});

test("routing: wrong method 405, unknown path 404, and the Worker routes /improve/ before the invite gate", async () => {
  const env = mkEnv();
  assert.equal((await call(new Request(`${base}/improve/join`), env)).status, 405);
  assert.equal((await call(new Request(`${base}/improve/nothing`), env)).status, 404);
  const res = await worker.fetch(joinReq({ code: "Alpha-1" }, "203.0.113.50").clone(), env);
  assert.equal(res.status, 200);
  assert.ok((await res.json()).token);
});

// ---- upload

test("upload: stores meta and audio under items/<participant>/<date>/<id>", async () => {
  const env = mkEnv();
  const { participant, token } = await doJoin(env);
  const res = await call(uploadReq(token, meta(1, { note: "wrong word" }), m4a(500)), env);
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { ok: true });
  assert.deepEqual(env.IMPROVE.keys().filter((k) => k.startsWith("items/")), [`items/${participant}/2026-12-09/${UUID(1)}.json`, `items/${participant}/2026-12-09/${UUID(1)}.m4a`].sort());
  const stored = JSON.parse(new TextDecoder().decode(env.IMPROVE.m.get(`items/${participant}/2026-12-09/${UUID(1)}.json`).bytes));
  assert.equal(stored.rawText, "呃 我想問下");
  assert.equal(stored.finalText, "我想問下。");
  assert.equal(stored.engine, "local");
  assert.equal(stored.note, "wrong word");
  assert.equal(stored.participant, participant);
  assert.equal(stored.hasAudio, true);
  assert.equal(env.IMPROVE.m.get(`items/${participant}/2026-12-09/${UUID(1)}.m4a`).bytes.length, 500);
  assert.equal(env.IMPROVE.m.get(`items/${participant}/2026-12-09/${UUID(1)}.m4a`).httpMetadata.contentType, "audio/mp4");
});

test("upload: audio is optional (text only)", async () => {
  const env = mkEnv();
  const { participant, token } = await doJoin(env);
  assert.equal((await call(uploadReq(token, meta(2)), env)).status, 200);
  assert.deepEqual(env.IMPROVE.keys().filter((k) => k.startsWith("items/")), [`items/${participant}/2026-12-09/${UUID(2)}.json`]);
});

test("upload: no, garbled or forged token -> 401", async () => {
  const env = mkEnv();
  const { participant, token } = await doJoin(env);
  assert.equal((await call(uploadReq(null, meta()), env)).status, 401);
  assert.equal((await call(uploadReq("garbage", meta()), env)).status, 401);
  assert.equal((await call(uploadReq(`${participant}.${"0".repeat(64)}`, meta()), env)).status, 401);
  const other = "p_AAAAAAAAAAAAAAAA";
  assert.equal((await call(uploadReq(`${other}.${token.split(".")[1]}`, meta()), env)).status, 401, "a token cannot be moved to another participant");
  const wrongSecret = await call(uploadReq(token, meta()), mkEnv({ IMPROVE_SECRET: "other" }));
  assert.equal(wrongSecret.status, 401);
  assert.equal(env.IMPROVE.keys().filter((k) => k.startsWith("items/")).length, 0);
});

const readItem = (env, participant, n) => JSON.parse(new TextDecoder().decode(env.IMPROVE.m.get(`items/${participant}/2026-12-09/${UUID(n)}.json`).bytes));

test("upload: the same id again updates the stored JSON, and the daily counter only counts new items", async () => {
  const env = mkEnv();
  const { participant, token } = await doJoin(env);
  assert.equal((await call(uploadReq(token, meta(3, { finalText: "first" }), m4a()), env, NOW)).status, 200);
  assert.equal((await call(uploadReq(token, meta(3, { finalText: "second" }), m4a()), env, NOW + 60)).status, 200);
  const stored = readItem(env, participant, 3);
  assert.equal(stored.finalText, "second");
  assert.equal(stored.receivedAt, new Date(NOW * 1000).toISOString(), "receivedAt stays the first time");
  assert.equal(stored.updatedAt, new Date((NOW + 60) * 1000).toISOString());
  assert.equal(env.CLOUD_KV.m.get([...env.CLOUD_KV.m.keys()].find((k) => k.startsWith("improve:day:"))), "1");
});

test("upload: a correction can arrive later as a text-only update; the audio and its flag are kept", async () => {
  const env = mkEnv();
  const { participant, token } = await doJoin(env);
  assert.equal((await call(uploadReq(token, meta(4), m4a(321)), env)).status, 200);
  assert.equal(readItem(env, participant, 4).correctText, undefined);
  const upd = meta(4, { correctText: "我想問下。", correctLang: "yue", mistake: "missed_word", note: "added" });
  assert.equal((await call(uploadReq(token, upd), env)).status, 200);
  const stored = readItem(env, participant, 4);
  assert.equal(stored.correctText, "我想問下。");
  assert.equal(stored.correctLang, "yue");
  assert.equal(stored.mistake, "missed_word");
  assert.equal(stored.note, "added");
  assert.equal(stored.hasAudio, true);
  assert.equal(env.IMPROVE.m.get(`items/${participant}/2026-12-09/${UUID(4)}.m4a`).bytes.length, 321);
  // an update that carries audio replaces it; a later text-only update with the fields removed clears them
  assert.equal((await call(uploadReq(token, upd, m4a(77)), env)).status, 200);
  assert.equal(env.IMPROVE.m.get(`items/${participant}/2026-12-09/${UUID(4)}.m4a`).bytes.length, 77);
  assert.equal((await call(uploadReq(token, meta(4)), env)).status, 200);
  const cleared = readItem(env, participant, 4);
  assert.equal(cleared.correctText, undefined);
  assert.equal(cleared.mistake, undefined);
  assert.equal(cleared.hasAudio, true);
});

test("upload: an update may leave out rawText, engine and appVersion: the stored ones are kept; a new item may not", async () => {
  const env = mkEnv();
  const { participant, token } = await doJoin(env);
  assert.equal((await call(uploadReq(token, meta(60, { rawText: "the raw", engine: "cloud", appVersion: "0.5.1" }), m4a()), env)).status, 200);
  const upd = meta(60, { correctText: "fixed" });
  delete upd.rawText; delete upd.engine; delete upd.appVersion;
  assert.equal((await call(uploadReq(token, upd), env)).status, 200);
  const stored = readItem(env, participant, 60);
  assert.equal(stored.rawText, "the raw");
  assert.equal(stored.engine, "cloud");
  assert.equal(stored.appVersion, "0.5.1");
  assert.equal(stored.correctText, "fixed");
  assert.equal(stored.hasAudio, true);
  const fresh = meta(61); delete fresh.rawText;
  assert.equal((await call(uploadReq(token, fresh), env)).status, 400, "no stored item to take rawText from");
  const fresh2 = meta(62); delete fresh2.engine;
  assert.equal((await call(uploadReq(token, fresh2), env)).status, 400);
  assert.equal((await call(uploadReq(token, meta(60, { engine: "magic" })), env)).status, 400);
  assert.equal((await call(uploadReq(token, meta(63, { rawText: 5 })), env)).status, 400);
  const fresh3 = meta(64); delete fresh3.appVersion;
  assert.equal((await call(uploadReq(token, fresh3), env)).status, 200, "appVersion stays optional for a new item");
  assert.equal(readItem(env, participant, 64).appVersion, "");
});

test("upload: an update to a text-only item stays text-only; updates do not use up the daily limit", async () => {
  const env = mkEnv();
  const { participant, token } = await doJoin(env);
  const dk = `improve:day:${participant}:${new Date(NOW * 1000).toISOString().slice(0, 10)}`;
  env.CLOUD_KV.m.set(dk, String(ITEMS_PER_DAY - 1));
  assert.equal((await call(uploadReq(token, meta(5)), env)).status, 200);
  assert.equal((await call(uploadReq(token, meta(6)), env)).status, 429);
  assert.equal((await call(uploadReq(token, meta(5, { correctText: "x" })), env)).status, 200, "an update still works at the limit");
  assert.equal(readItem(env, participant, 5).hasAudio, false);
  assert.equal(env.CLOUD_KV.m.get(dk), String(ITEMS_PER_DAY));
});

test("upload: correction fields are stored when valid, trimmed, and dropped when empty", async () => {
  const env = mkEnv();
  const { participant, token } = await doJoin(env);
  assert.equal((await call(uploadReq(token, meta(7, { correctText: "x".repeat(MAX_TEXT_CHARS), correctLang: " zh-Hant ", mistake: "ok" })), env)).status, 200);
  const a = readItem(env, participant, 7);
  assert.equal(a.correctText.length, MAX_TEXT_CHARS);
  assert.equal(a.correctLang, "zh-Hant");
  assert.equal(a.mistake, "ok");
  assert.equal((await call(uploadReq(token, meta(8, { correctText: "", correctLang: "  " })), env)).status, 200);
  const b = readItem(env, participant, 8);
  assert.ok(!("correctText" in b) && !("correctLang" in b) && !("mistake" in b));
  for (const mistake of ["wrong_word", "missed_word", "extra_word", "punctuation", "language", "ok", "other"]) {
    assert.equal((await call(uploadReq(token, meta(9, { mistake })), env)).status, 200, mistake);
  }
});

test("upload: bad correction fields -> 400 or 413, and nothing is stored", async () => {
  const env = mkEnv();
  const { token } = await doJoin(env);
  for (const over of [{ correctText: 5 }, { correctLang: 5 }, { correctLang: "x".repeat(17) }, { mistake: "typo" }, { mistake: 3 }, { mistake: "" }]) {
    assert.equal((await call(uploadReq(token, meta(50, over)), env)).status, 400, JSON.stringify(over));
  }
  assert.equal((await call(uploadReq(token, meta(51, { correctText: "x".repeat(MAX_TEXT_CHARS + 1) })), env)).status, 413);
  assert.equal((await call(uploadReq(token, meta(52, { correctText: "字".repeat(MAX_TEXT_CHARS + 1) })), env)).status, 413);
  assert.equal((await call(uploadReq(token, meta(53, { correctLang: "x".repeat(16) })), env)).status, 200);
  assert.equal(env.IMPROVE.keys().filter((k) => k.startsWith("items/")).length, 1);
});

test("upload: 1,000 items a day per participant, then 429; another participant is unaffected", async () => {
  const env = mkEnv();
  const a = await doJoin(env);
  const b = await doJoin(env);
  const dk = `improve:day:${a.participant}:${new Date(NOW * 1000).toISOString().slice(0, 10)}`;
  env.CLOUD_KV.m.set(dk, String(ITEMS_PER_DAY - 1));
  assert.equal((await call(uploadReq(a.token, meta(10)), env)).status, 200);
  const res = await call(uploadReq(a.token, meta(11)), env);
  assert.equal(res.status, 429);
  assert.ok(res.headers.get("Retry-After"));
  assert.equal((await call(uploadReq(a.token, meta(10)), env)).status, 200, "a retry of a stored item still succeeds");
  assert.equal((await call(uploadReq(b.token, meta(12)), env)).status, 200);
  assert.equal((await call(uploadReq(a.token, meta(11)), env, NOW + 86400)).status, 200, "next day");
});

test("upload: text over 20,000 characters, or audio over 10 MB -> 413", async () => {
  const env = mkEnv();
  const { token } = await doJoin(env);
  assert.equal((await call(uploadReq(token, meta(20, { rawText: "a".repeat(MAX_TEXT_CHARS) })), env)).status, 200);
  assert.equal((await call(uploadReq(token, meta(21, { rawText: "a".repeat(MAX_TEXT_CHARS + 1) })), env)).status, 413);
  assert.equal((await call(uploadReq(token, meta(22, { finalText: "字".repeat(MAX_TEXT_CHARS + 1) })), env)).status, 413);
  assert.equal((await call(uploadReq(token, meta(23, { note: "n".repeat(MAX_TEXT_CHARS + 1) })), env)).status, 413);
  assert.equal((await call(uploadReq(token, meta(24), m4a(MAX_AUDIO_BYTES + 1)), env)).status, 413);
  assert.equal((await call(uploadReq(token, meta(25), m4a(MAX_AUDIO_BYTES)), env)).status, 200);
  const huge = uploadReq(token, meta(26));
  const big = new Request(huge, { headers: { ...Object.fromEntries(huge.headers), "Content-Length": String(50_000_000) } });
  assert.equal((await call(big, env)).status, 413);
  const stored = env.IMPROVE.keys().filter((k) => k.endsWith(`${UUID(21)}.json`) || k.endsWith(`${UUID(24)}.m4a`));
  assert.equal(stored.length, 0, "nothing from rejected uploads");
});

test("upload: bad meta -> 400", async () => {
  const env = mkEnv();
  const { token } = await doJoin(env);
  for (const m of [meta(30, { id: "not-a-uuid" }), meta(31, { date: "yesterday" }), meta(32, { date: "2026-02-31T00:00:00Z" }), meta(33, { engine: "magic" }), meta(34, { rawText: 5 }), meta(35, { finalText: undefined })]) {
    assert.equal((await call(uploadReq(token, m), env)).status, 400, JSON.stringify(m).slice(0, 80));
  }
  assert.equal((await call(uploadReq(token, null, null, { raw: "{nope" }), env)).status, 400);
  assert.equal((await call(new Request(`${base}/improve/upload`, { method: "POST", headers: { Authorization: `Bearer ${token}` }, body: new FormData() }), env)).status, 400);
  assert.equal(env.IMPROVE.keys().filter((k) => k.startsWith("items/")).length, 0);
});

test("upload: path tricks in the id cannot escape the participant's folder", async () => {
  const env = mkEnv();
  const { token } = await doJoin(env);
  assert.equal((await call(uploadReq(token, meta(40, { id: "../../participants/x" })), env)).status, 400);
  assert.equal((await call(uploadReq(token, meta(41, { date: "../2026-12-09" })), env)).status, 400);
});

// ---- status, item delete, leave

test("status: item count and joined date", async () => {
  const env = mkEnv();
  const { token } = await doJoin(env);
  await call(uploadReq(token, meta(50), m4a()), env);
  await call(uploadReq(token, meta(51)), env);
  const res = await call(authed("/improve/status", token), env);
  assert.equal(res.status, 200);
  const body = await res.json();
  assert.equal(body.joined, true);
  assert.equal(body.items, 2);
  assert.equal(body.since, new Date(NOW * 1000).toISOString());
  assert.equal((await call(authed("/improve/status", "bad"), env)).status, 401);
});

test("item delete: removes the .json and .m4a, keeps the others, 200 when nothing is there", async () => {
  const env = mkEnv();
  const { participant, token } = await doJoin(env);
  await call(uploadReq(token, meta(60), m4a()), env);
  await call(uploadReq(token, meta(61, { date: "2026-12-08T10:00:00Z" }), m4a()), env);
  const res = await call(authed(`/improve/item?id=${UUID(60)}`, token, "DELETE"), env);
  assert.equal(res.status, 200);
  assert.deepEqual(env.IMPROVE.keys().filter((k) => k.startsWith("items/")), [`items/${participant}/2026-12-08/${UUID(61)}.json`, `items/${participant}/2026-12-08/${UUID(61)}.m4a`].sort());
  assert.equal((await call(authed(`/improve/item?id=${UUID(60)}`, token, "DELETE"), env)).status, 200);
  assert.equal((await call(authed(`/improve/item?id=${UUID(99)}`, token, "DELETE"), env)).status, 200);
  assert.equal((await call(authed(`/improve/item?id=bad`, token, "DELETE"), env)).status, 400);
  assert.equal((await call(authed(`/improve/item?id=${UUID(61)}`, null, "DELETE"), env)).status, 401);
});

test("item delete: cannot touch another participant's item", async () => {
  const env = mkEnv();
  const a = await doJoin(env);
  const b = await doJoin(env);
  await call(uploadReq(a.token, meta(70), m4a()), env);
  await call(authed(`/improve/item?id=${UUID(70)}`, b.token, "DELETE"), env);
  assert.equal(env.IMPROVE.keys().filter((k) => k.startsWith(`items/${a.participant}/`)).length, 2);
});

test("leave: deletes every item (across pages) and the participant record, revokes the token, others untouched", async () => {
  const env = mkEnv({ IMPROVE: new R2(3) });
  const a = await doJoin(env);
  const b = await doJoin(env);
  for (let i = 0; i < 5; i++) await call(uploadReq(a.token, meta(80 + i, { date: `2026-12-0${i + 1}T10:00:00Z` }), m4a()), env);
  await call(uploadReq(b.token, meta(90), m4a()), env);
  const res = await call(authed("/improve/leave", a.token, "POST"), env);
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { ok: true, deleted: 10 });
  assert.equal(env.IMPROVE.keys().filter((k) => k.includes(a.participant)).length, 0);
  assert.equal(env.IMPROVE.keys().filter((k) => k.includes(b.participant)).length, 3, "b keeps the record and the item");
  assert.ok(env.CLOUD_KV.m.has(`improve:revoked:${a.participant}`));
  // the revoked token is dead everywhere
  assert.equal((await call(uploadReq(a.token, meta(95)), env)).status, 410);
  assert.equal((await call(authed("/improve/status", a.token), env)).status, 410);
  assert.equal((await call(authed(`/improve/item?id=${UUID(80)}`, a.token, "DELETE"), env)).status, 410);
  assert.equal(env.IMPROVE.keys().filter((k) => k.includes(a.participant)).length, 0, "nothing came back");
  // leaving twice is harmless
  assert.deepEqual(await (await call(authed("/improve/leave", a.token, "POST"), env)).json(), { ok: true, deleted: 0 });
  assert.equal((await call(authed("/improve/leave", "bad", "POST"), env)).status, 401);
});

test("the revocation has no expiry", async () => {
  const puts = [];
  const env = mkEnv();
  const kv = env.CLOUD_KV;
  kv.put = async (k, v, o) => { puts.push({ k, o }); kv.m.set(k, v); };
  const { participant, token } = await doJoin(env);
  await call(authed("/improve/leave", token, "POST"), env);
  const p = puts.find((x) => x.k === `improve:revoked:${participant}`);
  assert.ok(p);
  assert.equal(p.o?.expirationTtl, undefined);
});

// ---- admin

const admin = (path, key = "admin-key-for-tests") => new Request(`${base}${path}`, { headers: key === null ? {} : { Authorization: `Bearer ${key}` } });

test("admin: wrong, missing or unset key -> plain 404 on every admin route", async () => {
  const env = mkEnv();
  for (const p of ["/improve/admin/participants", "/improve/admin/list", "/improve/admin/file?key=items/x.json"]) {
    for (const key of [null, "wrong", "", "admin-key-for-test", "ADMIN-KEY-FOR-TESTS"]) {
      const r = await call(admin(p, key), env);
      assert.equal(r.status, 404, `${p} with ${JSON.stringify(key)}`);
    }
    assert.equal((await call(admin(p, "x"), mkEnv({ IMPROVE_ADMIN_KEY: undefined }))).status, 404);
    assert.equal((await call(admin(p, ""), mkEnv({ IMPROVE_ADMIN_KEY: "" }))).status, 404);
  }
  // a participant token is not an admin key
  const { token } = await doJoin(env);
  assert.equal((await call(admin("/improve/admin/participants", token), env)).status, 404);
});

test("admin: participants, list (with cursor and participant filter) and file", async () => {
  const env = mkEnv({ IMPROVE: new R2(2) });
  const a = await doJoin(env, "alpha-1", { device: "Mac A" });
  const b = await doJoin(env, "beta-2", { device: "Mac B" });
  for (let i = 0; i < 3; i++) await call(uploadReq(a.token, meta(100 + i), m4a(20 + i)), env);
  await call(uploadReq(b.token, meta(110), m4a()), env);

  const ps = await (await call(admin("/improve/admin/participants"), env)).json();
  assert.deepEqual(ps.participants.map((p) => p.device).sort(), ["Mac A", "Mac B"]);
  assert.ok(ps.participants.every((p) => p.id && p.joinedAt && p.code));

  let cursor = null, keys = [], pages = 0;
  do {
    const r = await (await call(admin(`/improve/admin/list?participant=${a.participant}${cursor ? `&cursor=${cursor}` : ""}`), env)).json();
    keys.push(...r.items.map((i) => i.key));
    assert.ok(r.items.every((i) => i.size > 0 && i.uploaded));
    cursor = r.cursor;
    pages++;
  } while (cursor);
  assert.equal(keys.length, 6);
  assert.ok(pages >= 3);
  assert.ok(keys.every((k) => k.startsWith(`items/${a.participant}/`)));
  const all = await (await call(admin("/improve/admin/list"), env)).json();
  assert.equal(all.items.length, 2);
  assert.ok(all.items.every((i) => i.key.startsWith("items/")));
  assert.equal((await call(admin("/improve/admin/list?participant=../x"), env)).status, 400);

  const audioKey = keys.find((k) => k.endsWith(`${UUID(100)}.m4a`));
  const file = await call(admin(`/improve/admin/file?key=${encodeURIComponent(audioKey)}`), env);
  assert.equal(file.status, 200);
  assert.equal(file.headers.get("Content-Type"), "audio/mp4");
  assert.equal((await file.arrayBuffer()).byteLength, 20);
  const jsonKey = keys.find((k) => k.endsWith(`${UUID(100)}.json`));
  assert.equal((await (await call(admin(`/improve/admin/file?key=${encodeURIComponent(jsonKey)}`), env)).json()).finalText, "我想問下。");
  const rec = await call(admin(`/improve/admin/file?key=participants/${a.participant}.json`), env);
  assert.equal(rec.status, 200);
  assert.equal((await call(admin(`/improve/admin/file?key=items/${a.participant}/2026-12-09/${UUID(999)}.json`), env)).status, 404);
});

test("admin: file keys are limited to items/ and participants/, with no ..", async () => {
  const env = mkEnv();
  env.IMPROVE.m.set("secrets/other.txt", { bytes: new Uint8Array([1]), uploaded: new Date() });
  for (const key of ["secrets/other.txt", "", "items", "/items/x", "items/../secrets/other.txt", "participants/../secrets/other.txt", "items/a/../../secrets/other.txt", "items\\x", "items//x", "ITEMS/x", "items/%2e%2e/x"]) {
    const r = await call(admin(`/improve/admin/file?key=${encodeURIComponent(key)}`), env);
    assert.ok([400, 404].includes(r.status), `${key} -> ${r.status}`);
    assert.notEqual(r.status, 200);
  }
  assert.equal(safeAdminKey("items/p_X/2026-12-09/a.json"), true);
  assert.equal(safeAdminKey("participants/p_X.json"), true);
  assert.equal(safeAdminKey("items/../x"), false);
  assert.equal(safeAdminKey("other/x"), false);
  assert.equal(safeAdminKey("items/x\u0000"), false);
});

test("admin: read only", async () => {
  const env = mkEnv();
  const r = await call(new Request(`${base}/improve/admin/participants`, { method: "DELETE", headers: { Authorization: "Bearer admin-key-for-tests" } }), env);
  assert.equal(r.status, 404);
});

// ---- logging

test("logs carry event names, counts and participant ids only: never text, audio, tokens or IPs", async () => {
  const env = mkEnv();
  let creds;
  const lines = await captureLogs(async () => {
    creds = await doJoin(env, "Alpha-1", { device: "SECRET-DEVICE" });
    await call(uploadReq(creds.token, meta(120, { rawText: "TOP-SECRET-RAW", finalText: "TOP-SECRET-FINAL", note: "TOP-SECRET-NOTE", correctText: "TOP-SECRET-CORRECT" }), m4a()), env);
    await call(uploadReq(creds.token, meta(120, { correctText: "TOP-SECRET-CORRECT-2", mistake: "other" })), env);
    await call(joinReq({ code: "bad-code-xyz" }, "203.0.113.99"), env);
    await call(authed("/improve/status", creds.token), env);
    await call(authed(`/improve/item?id=${UUID(120)}`, creds.token, "DELETE"), env);
    await call(admin("/improve/admin/participants"), env);
    await call(authed("/improve/leave", creds.token, "POST"), env);
  });
  const all = lines.join("\n");
  assert.ok(lines.length >= 4);
  for (const bad of ["TOP-SECRET", "SECRET-DEVICE", creds.token, "203.0.113", "bad-code-xyz", "alpha-1", "admin-key-for-tests"]) assert.ok(!all.includes(bad), `log leaks ${bad}`);
  assert.ok(all.includes(creds.participant));
  assert.ok(lines.every((l) => JSON.parse(l).event.startsWith("improve_")));
});
