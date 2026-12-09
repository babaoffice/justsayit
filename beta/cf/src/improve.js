// JustSayIt Improvement Program (invite only, opt in). People who join send us their recordings and text so we can
// improve accuracy. Default is off; leaving deletes everything. Full description: docs/improvement-program.md.
//
//   POST   /improve/join          {code, device?, appVersion?}  -> {participant, token}   (403 bad code, 429 too many tries)
//   POST   /improve/upload        Bearer; multipart: meta (JSON) + optional audio (m4a, <= 10 MB)   -> {ok:true}
//                                 meta may carry the user's correction: correctText, correctLang, mistake. Uploading the same id
//                                 again updates the stored JSON (the audio is kept when the update has none).
//   DELETE /improve/item?id=<uuid> Bearer                        -> {ok:true}
//   GET    /improve/status        Bearer                        -> {joined, items, since}
//   POST   /improve/leave         Bearer                        -> {ok:true, deleted:n}
//   GET    /improve/admin/participants | /improve/admin/list?participant=&cursor= | /improve/admin/file?key=
//          Authorization: Bearer <IMPROVE_ADMIN_KEY>; a missing or wrong key gets a plain 404.
//
// Secrets: IMPROVE_CODES (comma separated, each multi-use), IMPROVE_SECRET (signs participant tokens), IMPROVE_ADMIN_KEY.
// Bindings: IMPROVE (R2 bucket justsayit-improve, private), CLOUD_KV (counters and revocations, keys start with "improve:").
// Privacy: no IP address is stored (the join rate limit keeps only a keyed hash for one hour). Text and audio are never
// logged; the log lines carry event names, counts and participant ids only.

export const MAX_AUDIO_BYTES = 10_000_000;
export const MAX_TEXT_CHARS = 20_000;
export const MAX_META_BYTES = 200_000;
export const ITEMS_PER_DAY = 1000;
export const JOINS_PER_HOUR = 10;
const MAX_BODY_BYTES = MAX_AUDIO_BYTES + MAX_META_BYTES + 100_000;   // audio + meta + multipart framing
const ENGINES = new Set(["local", "byok", "cloud"]);
export const MISTAKES = new Set(["wrong_word", "missed_word", "extra_word", "punctuation", "language", "ok", "other"]);
const MAX_LANG_CHARS = 16;
const PARTICIPANT_RE = /^p_[A-Z2-7]{16}$/;
const UUID_RE = /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/;
const DATE_RE = /^(\d{4}-\d{2}-\d{2})/;
const LIST_PAGE = 1000;

const enc = new TextEncoder();
export const isImprovePath = (path) => path.startsWith("/improve/");

const headers = { "Content-Type": "application/json", "Cache-Control": "no-store", "Referrer-Policy": "no-referrer", "X-Robots-Tag": "noindex, nofollow" };
const json = (obj, status = 200, extra = {}) => new Response(JSON.stringify(obj), { status, headers: { ...headers, ...extra } });
const fail = (status, error, message, extra) => json({ error, message }, status, extra);
const notFound = () => new Response("Not found", { status: 404, headers: { "Cache-Control": "no-store", "X-Robots-Tag": "noindex, nofollow" } });
const log = (event, fields = {}) => console.log(JSON.stringify({ event: `improve_${event}`, ...fields }));

// ---- crypto helpers

/** Constant-time equality of two strings (the length is not secret). */
function same(a, b) {
  const x = enc.encode(String(a)), y = enc.encode(String(b));
  if (x.length !== y.length) return false;
  let d = 0;
  for (let i = 0; i < x.length; i++) d |= x[i] ^ y[i];
  return d === 0;
}
const hex = (buf) => [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
export async function sha256hex(s) { return hex(await crypto.subtle.digest("SHA-256", enc.encode(s))); }
/** Equal-length digests of both sides, so the compare time does not depend on how much of the secret matched. */
export async function secretEquals(given, secret) {
  if (!secret || !given) return false;
  return same(await sha256hex(given), await sha256hex(secret));
}
export async function hmacHex(secret, msg) {
  const key = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return hex(await crypto.subtle.sign("HMAC", key, enc.encode(msg)));
}

const B32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
export function newParticipantId() {
  const b = crypto.getRandomValues(new Uint8Array(16));
  return "p_" + [...b].map((x) => B32[x & 31]).join("");   // 32 divides 256, so every letter is equally likely
}
/** token = "<participant>.<hmac>"; the Worker verifies it without any lookup. */
export async function makeToken(env, id) { return `${id}.${await hmacHex(env.IMPROVE_SECRET, `improve-token|${id}`)}`; }
export async function verifyToken(env, token) {
  const i = token.indexOf(".");
  if (i < 0) return null;
  const id = token.slice(0, i);
  if (!PARTICIPANT_RE.test(id)) return null;
  return same(await makeToken(env, id), token) ? id : null;
}

// ---- KV (counters and revocations)

const num = (v) => { const n = Number(v); return Number.isFinite(n) && n > 0 ? n : 0; };
const revokedKey = (id) => `improve:revoked:${id}`;
const dayKey = (id, now) => `improve:day:${id}:${new Date(now * 1000).toISOString().slice(0, 10)}`;
export const isRevoked = async (env, id) => (await env.CLOUD_KV.get(revokedKey(id))) != null;

// ---- request helpers

function configured(env) {
  return !!(env.IMPROVE && env.CLOUD_KV && env.IMPROVE_SECRET);
}
async function readJson(req, max = 4096) {
  const declared = Number(req.headers.get("Content-Length") || 0);
  if (declared > max) return null;
  const text = await req.text().catch(() => null);
  if (text == null || text.length > max) return null;
  try { const v = JSON.parse(text); return v && typeof v === "object" && !Array.isArray(v) ? v : null; } catch { return null; }
}
const short = (v, n) => (typeof v === "string" ? v.trim().slice(0, n) : "");
const scalars = (s) => [...s].length;

/** Returns { id } or { response }. Checks the token, then whether the participant has left. */
async function authorise(req, env, { allowRevoked = false } = {}) {
  const m = /^Bearer\s+(\S+)\s*$/i.exec(req.headers.get("Authorization") || "");
  if (!m || m[1].length > 200) return { response: fail(401, "token_invalid", "Not signed in to the Improvement Program.") };
  const id = await verifyToken(env, m[1]);
  if (!id) return { response: fail(401, "token_invalid", "Not signed in to the Improvement Program.") };
  if (!allowRevoked && (await isRevoked(env, id))) return { response: fail(410, "left", "You have left the Improvement Program.") };
  return { id };
}

async function listAll(env, prefix) {
  const out = [];
  let cursor;
  do {
    const page = await env.IMPROVE.list({ prefix, cursor, limit: LIST_PAGE });
    out.push(...page.objects);
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
  return out;
}
async function deleteKeys(env, keys) {
  for (let i = 0; i < keys.length; i += 1000) await env.IMPROVE.delete(keys.slice(i, i + 1000));
}

// ---- join

async function join(req, env, now) {
  if (!env.IMPROVE_CODES) return fail(503, "not_configured", "The Improvement Program is not open yet.");
  const ip = req.headers.get("CF-Connecting-IP") || "unknown";
  const hour = Math.floor(now / 3600);
  const rl = `improve:join:${(await hmacHex(env.IMPROVE_SECRET, `ip|${ip}`)).slice(0, 32)}:${hour}`;   // keyed hash, gone within 2 hours
  const tries = num(await env.CLOUD_KV.get(rl));
  if (tries >= JOINS_PER_HOUR) {
    log("join_limited");
    return fail(429, "rate_limit", "Too many tries. Please wait an hour and try again.", { "Retry-After": String(3600 - (now % 3600)) });
  }
  await env.CLOUD_KV.put(rl, String(tries + 1), { expirationTtl: 7200 });

  const body = await readJson(req);
  if (!body) return fail(400, "bad_request", "Send JSON with your invite code.");
  const given = short(body.code, 100).toLowerCase();
  let ok = false;
  for (const c of env.IMPROVE_CODES.split(",").map((c) => c.trim().toLowerCase()).filter(Boolean)) {
    if (await secretEquals(given, c)) ok = true;   // no early exit: every valid code is checked
  }
  if (!ok) {
    log("join_bad_code");
    return fail(403, "bad_code", "That invite code isn't valid.");
  }
  const id = newParticipantId();
  await env.IMPROVE.put(`participants/${id}.json`, JSON.stringify({
    id, code: given, joinedAt: new Date(now * 1000).toISOString(), device: short(body.device, 80), appVersion: short(body.appVersion, 40),
  }), { httpMetadata: { contentType: "application/json" } });
  log("join", { participant: id });
  return json({ participant: id, token: await makeToken(env, id) });
}

// ---- upload

function parseMeta(raw) {
  let m;
  try { m = JSON.parse(raw); } catch { return { error: [400, "bad_meta", "meta is not valid JSON."] }; }
  if (!m || typeof m !== "object" || Array.isArray(m)) return { error: [400, "bad_meta", "meta must be a JSON object."] };
  if (typeof m.id !== "string" || !UUID_RE.test(m.id)) return { error: [400, "bad_meta", "meta.id must be a UUID."] };
  const date = typeof m.date === "string" ? m.date : "";
  const day = DATE_RE.exec(date)?.[1];
  if (!day || Number.isNaN(Date.parse(date)) || new Date(day).toISOString().slice(0, 10) !== day) return { error: [400, "bad_meta", "meta.date must be an ISO date."] };
  // rawText and engine may be left out of an update of a stored item (the app no longer knows them): the stored ones are kept.
  if (typeof m.finalText !== "string") return { error: [400, "bad_meta", "meta.finalText must be text."] };
  if (m.rawText != null && typeof m.rawText !== "string") return { error: [400, "bad_meta", "meta.rawText must be text."] };
  if (m.note != null && typeof m.note !== "string") return { error: [400, "bad_meta", "meta.note must be text."] };
  if (m.correctText != null && typeof m.correctText !== "string") return { error: [400, "bad_meta", "meta.correctText must be text."] };
  if (m.correctLang != null && typeof m.correctLang !== "string") return { error: [400, "bad_meta", "meta.correctLang must be text."] };
  if (m.correctLang != null && scalars(m.correctLang.trim()) > MAX_LANG_CHARS) return { error: [400, "bad_meta", `meta.correctLang is longer than ${MAX_LANG_CHARS} characters.`] };
  if (m.mistake != null && !MISTAKES.has(m.mistake)) return { error: [400, "bad_meta", "meta.mistake is not one of the known tags."] };
  for (const f of ["rawText", "finalText", "note", "correctText"]) {
    if (m[f] != null && scalars(m[f]) > MAX_TEXT_CHARS) return { error: [413, "too_big", `meta.${f} is longer than ${MAX_TEXT_CHARS} characters.`] };
  }
  if (m.engine != null && !ENGINES.has(m.engine)) return { error: [400, "bad_meta", "meta.engine must be local, byok or cloud."] };
  const seconds = Number(m.speechSeconds);
  return {
    day,
    item: {
      id: m.id.toLowerCase(), date, lang: short(m.lang, 20), mode: short(m.mode, 20), engine: m.engine ?? undefined, appVersion: typeof m.appVersion === "string" ? short(m.appVersion, 40) : undefined,
      speechSeconds: Number.isFinite(seconds) && seconds >= 0 ? Math.min(seconds, 36000) : 0,
      rawText: m.rawText ?? undefined, finalText: m.finalText, ...(m.note ? { note: m.note } : {}),
      ...(m.correctText ? { correctText: m.correctText } : {}), ...(m.correctLang?.trim() ? { correctLang: m.correctLang.trim() } : {}),
      ...(m.mistake ? { mistake: m.mistake } : {}),
    },
  };
}

async function upload(req, env, now) {
  const auth = await authorise(req, env);
  if (auth.response) return auth.response;
  const declared = Number(req.headers.get("Content-Length") || 0);
  if (declared > MAX_BODY_BYTES) return fail(413, "too_big", "That upload is too big.");
  let form;
  try { form = await req.formData(); } catch { return fail(400, "bad_request", "Send multipart form data with meta and optional audio."); }

  const metaField = form.get("meta");
  const raw = typeof metaField === "string" ? metaField : metaField && typeof metaField.text === "function" ? await metaField.text() : null;
  if (raw == null) return fail(400, "bad_request", "meta is missing.");
  if (enc.encode(raw).length > MAX_META_BYTES) return fail(413, "too_big", "meta is too big.");
  const parsed = parseMeta(raw);
  if (parsed.error) return fail(...parsed.error);
  const audio = form.get("audio");
  const hasAudio = audio != null && typeof audio !== "string" && audio.size > 0;
  if (hasAudio && audio.size > MAX_AUDIO_BYTES) return fail(413, "too_big", "That recording is bigger than 10 MB.");

  const { day, item } = parsed;
  const base = `items/${auth.id}/${day}/${item.id}`;
  // The same id again is an update (corrections usually come later): the stored JSON is replaced, the audio is kept
  // when this upload has none, rawText / engine / appVersion may be left out to keep the stored ones, and an update does not count towards the daily limit.
  const prior = await env.IMPROVE.get(`${base}.json`);
  const before = prior ? await prior.json().catch(() => null) : null;
  if (prior && !before) return fail(500, "stored_item_unreadable", "That item could not be updated.");   // never overwrite what we cannot read

  for (const f of ["rawText", "engine", "appVersion"]) {
    if (item[f] !== undefined) continue;
    if (before) item[f] = before[f];
    else if (f === "appVersion") item[f] = "";
    else return fail(400, "bad_meta", `meta.${f} is missing.`);
  }

  const dk = dayKey(auth.id, now);
  const used = num(await env.CLOUD_KV.get(dk));
  if (!before && used >= ITEMS_PER_DAY) {
    return fail(429, "daily_limit", "Too many items today. Try again tomorrow.", { "Retry-After": String(86400 - (now % 86400)) });
  }
  if (hasAudio) {
    await env.IMPROVE.put(`${base}.m4a`, await audio.arrayBuffer(), { httpMetadata: { contentType: "audio/mp4" } });
  }
  const keepAudio = hasAudio || before?.hasAudio === true;
  // the .json goes last, so its presence means the item is complete
  await env.IMPROVE.put(`${base}.json`, JSON.stringify({
    ...item, participant: auth.id, receivedAt: before?.receivedAt || new Date(now * 1000).toISOString(),
    ...(before ? { updatedAt: new Date(now * 1000).toISOString() } : {}), hasAudio: keepAudio,
  }), { httpMetadata: { contentType: "application/json" } });
  if (!before) await env.CLOUD_KV.put(dk, String(used + 1), { expirationTtl: 2 * 86400 });
  log(before ? "update" : "upload", { participant: auth.id, audio: hasAudio });
  return json({ ok: true });
}

// ---- the participant's own controls

async function deleteItem(req, env, url) {
  const auth = await authorise(req, env);
  if (auth.response) return auth.response;
  const id = (url.searchParams.get("id") || "").toLowerCase();
  if (!UUID_RE.test(id)) return fail(400, "bad_request", "id must be a UUID.");
  const found = (await listAll(env, `items/${auth.id}/`)).map((o) => o.key).filter((k) => k.endsWith(`/${id}.json`) || k.endsWith(`/${id}.m4a`));
  if (found.length) await deleteKeys(env, found);
  log("item_delete", { participant: auth.id, deleted: found.length });
  return json({ ok: true });
}

async function status(req, env) {
  const auth = await authorise(req, env);
  if (auth.response) return auth.response;
  const [rec, objects] = await Promise.all([env.IMPROVE.get(`participants/${auth.id}.json`), listAll(env, `items/${auth.id}/`)]);
  const since = rec ? (await rec.json().catch(() => null))?.joinedAt ?? null : null;
  return json({ joined: true, items: objects.filter((o) => o.key.endsWith(".json")).length, since });
}

async function leave(req, env, now) {
  const auth = await authorise(req, env, { allowRevoked: true });
  if (auth.response) return auth.response;
  await env.CLOUD_KV.put(revokedKey(auth.id), String(now));   // first, so nothing new can arrive while we delete; no expiry
  const keys = (await listAll(env, `items/${auth.id}/`)).map((o) => o.key);
  await deleteKeys(env, keys);
  // their crash and error reports (src/diag.js keeps an index entry per member report)
  const idx = (await listAll(env, `diag-index/${auth.id}/`)).map((o) => o.key);
  const reports = idx.map((k) => `diag/${k.slice(`diag-index/${auth.id}/`.length)}.json`);
  await deleteKeys(env, [...reports, ...idx]);
  await env.IMPROVE.delete(`participants/${auth.id}.json`);
  log("leave", { participant: auth.id, deleted: keys.length, reports: reports.length });
  return json({ ok: true, deleted: keys.length });
}

// ---- admin (Kenny's review tool)

/** Only keys under items/, participants/ or diag/ (crash and error reports, src/diag.js), nothing that climbs out. */
export function safeAdminKey(key) {
  if (typeof key !== "string" || key.length === 0 || key.length > 300) return false;
  if (!(key.startsWith("items/") || key.startsWith("participants/") || key.startsWith("diag/"))) return false;
  if (key.includes("..") || key.includes("\\") || key.includes("//") || /[\u0000-\u001f]/.test(key)) return false;
  return true;
}

async function admin(req, env, url, sub) {
  const m = /^Bearer\s+(\S+)\s*$/i.exec(req.headers.get("Authorization") || "");
  if (!m || !(await secretEquals(m[1], env.IMPROVE_ADMIN_KEY))) return notFound();
  if (req.method !== "GET") return notFound();

  if (sub === "participants") {
    const objects = await listAll(env, "participants/");
    const participants = [];
    for (const o of objects) {
      const rec = await env.IMPROVE.get(o.key);
      const v = rec ? await rec.json().catch(() => null) : null;
      if (v) participants.push({ id: v.id, code: v.code, joinedAt: v.joinedAt, device: v.device, appVersion: v.appVersion });
    }
    return json({ participants });
  }
  if (sub === "list") {
    const p = url.searchParams.get("participant") || "";
    if (p && !PARTICIPANT_RE.test(p)) return fail(400, "bad_request", "Bad participant id.");
    const cursor = url.searchParams.get("cursor") || undefined;
    const page = await env.IMPROVE.list({ prefix: p ? `items/${p}/` : "items/", cursor, limit: LIST_PAGE });
    return json({
      items: page.objects.map((o) => ({ key: o.key, size: o.size, uploaded: o.uploaded instanceof Date ? o.uploaded.toISOString() : o.uploaded })),
      cursor: page.truncated ? page.cursor : null,
    });
  }
  if (sub === "file") {
    const key = url.searchParams.get("key") || "";
    if (!safeAdminKey(key)) return fail(400, "bad_request", "That key is not allowed.");
    const obj = await env.IMPROVE.get(key);
    if (!obj) return notFound();
    const type = obj.httpMetadata?.contentType || (key.endsWith(".m4a") ? "audio/mp4" : "application/json");
    return new Response(obj.body, { headers: { "Content-Type": type, "Cache-Control": "no-store", "X-Robots-Tag": "noindex, nofollow", ...(obj.size != null ? { "Content-Length": String(obj.size) } : {}) } });
  }
  return notFound();
}

// ---- entry

export async function handleImprove(req, env, url, now = Math.floor(Date.now() / 1000)) {
  const path = url.pathname.replace(/\/+$/, "");
  const sub = path.slice("/improve/".length);
  if (sub.startsWith("admin/")) {
    if (!env.IMPROVE) return notFound();
    return admin(req, env, url, sub.slice("admin/".length));
  }
  const route = { join: "POST", upload: "POST", item: "DELETE", status: "GET", leave: "POST" }[sub];
  if (!route) return notFound();
  if (req.method !== route) return fail(405, "method_not_allowed", `Use ${route}.`, { Allow: route });
  if (!configured(env)) return fail(503, "not_configured", "The Improvement Program is not open yet.");
  if (sub === "join") return join(req, env, now);
  if (sub === "upload") return upload(req, env, now);
  if (sub === "item") return deleteItem(req, env, url);
  if (sub === "status") return status(req, env);
  return leave(req, env, now);
}
