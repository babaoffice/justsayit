// JustSayIt crash and error reports. The Mac app sends one small JSON report when it crashed or hit an error (automatic reports
// are on for Improvement Program members and off for everyone else), or when a person presses "Report a problem...".
// Full description: docs/diagnostics.md.
//
//   POST /diag/report                {kind, appVersion, os, model, plan, message, log, area?, domain?, code?, at?, email?}  -> {ok:true}
//        Optional `Authorization: Bearer <improve token>` ties the report to an Improvement Program participant
//        (verified exactly like src/improve.js; a bad or revoked token is simply ignored, the report is still kept).
//   GET  /improve/admin/diag?since=YYYY-MM-DD&cursor=&kind=   Authorization: Bearer <IMPROVE_ADMIN_KEY>  -> {reports:[{key,size,uploaded}], cursor}
//        A wrong or missing admin key gets a plain 404. The report itself is read with the existing /improve/admin/file?key=diag/...
//
// Stored in the IMPROVE R2 bucket at diag/<YYYY-MM-DD>/<kind>-<uuid>.json (180-day lifecycle rule on diag/).
// Rate limit: 30 reports per IP per day, counted in KV (CLOUD_KV, keys "diag:...") under a keyed hash of the IP; the IP itself is
// never stored. The report body is never logged (the log line holds the event name, the kind and a participant id only).
//
// Privacy rules the app already follows and this Worker keeps: no dictated text, no audio, no keys, nothing about which app was
// in use. This file stores only the fields listed below, so an unexpected extra field from a client is dropped, not kept.
import { secretEquals, verifyToken, isRevoked, hmacHex } from "./improve.js";

export const MAX_MESSAGE_CHARS = 2000;
export const MAX_LOG_BYTES = 200_000;
export const REPORTS_PER_DAY = 30;
const MAX_BODY_BYTES = MAX_LOG_BYTES + 40_000;   // log + message + the small fields + JSON escaping headroom
const KINDS = new Set(["crash", "error", "user"]);
const PLANS = new Set(["free", "byok", "cloud"]);
const LIST_PAGE = 1000;
const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;
const EMAIL_RE = /^[^\s@<>"',;]{1,64}@[^\s@<>"',;]{1,190}\.[^\s@<>"',;]{2,24}$/;

const enc = new TextEncoder();
export const isDiagPath = (path) => path === "/diag/report" || path === "/improve/admin/diag";

const headers = { "Content-Type": "application/json", "Cache-Control": "no-store", "Referrer-Policy": "no-referrer", "X-Robots-Tag": "noindex, nofollow" };
const json = (obj, status = 200, extra = {}) => new Response(JSON.stringify(obj), { status, headers: { ...headers, ...extra } });
const fail = (status, error, message, extra) => json({ error, message }, status, extra);
const notFound = () => new Response("Not found", { status: 404, headers: { "Cache-Control": "no-store", "X-Robots-Tag": "noindex, nofollow" } });
const logEvent = (event, fields = {}) => console.log(JSON.stringify({ event: `diag_${event}`, ...fields }));

const num = (v) => { const n = Number(v); return Number.isFinite(n) && n > 0 ? n : 0; };
const today = (now) => new Date(now * 1000).toISOString().slice(0, 10);
const text = (v, max) => (typeof v === "string" ? v.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/g, "").trim().slice(0, max) : "");
const scalars = (s) => [...s].length;

function configured(env) { return !!(env.IMPROVE && env.CLOUD_KV && env.IMPROVE_SECRET); }

/** The report as it is stored: only these fields, each checked. Returns {report} or {error: [status, code, message]}. */
export function parseReport(body) {
  if (!body || typeof body !== "object" || Array.isArray(body)) return { error: [400, "bad_request", "Send a JSON object."] };
  if (!KINDS.has(body.kind)) return { error: [400, "bad_request", "kind must be crash, error or user."] };
  if (!PLANS.has(body.plan)) return { error: [400, "bad_request", "plan must be free, byok or cloud."] };
  for (const f of ["appVersion", "os", "model"]) {
    if (typeof body[f] !== "string" || !body[f].trim()) return { error: [400, "bad_request", `${f} is required.`] };
  }
  if (typeof body.message !== "string") return { error: [400, "bad_request", "message must be text."] };
  if (scalars(body.message) > MAX_MESSAGE_CHARS) return { error: [413, "too_big", `message is longer than ${MAX_MESSAGE_CHARS} characters.`] };
  const log = body.log == null ? "" : body.log;
  if (typeof log !== "string") return { error: [400, "bad_request", "log must be text."] };
  if (enc.encode(log).length > MAX_LOG_BYTES) return { error: [413, "too_big", "log is bigger than 200 KB."] };
  let email;
  if (body.kind === "user" && body.email != null && body.email !== "") {
    email = typeof body.email === "string" ? body.email.trim() : "";
    if (!EMAIL_RE.test(email)) return { error: [400, "bad_request", "That email address doesn't look right."] };
  }
  let at = typeof body.at === "string" ? body.at.trim() : "";
  if (!at || Number.isNaN(Date.parse(at))) at = "";
  return {
    report: {
      kind: body.kind,
      appVersion: text(body.appVersion, 40), os: text(body.os, 80), model: text(body.model, 40), plan: body.plan,
      area: text(body.area, 40), domain: text(body.domain, 120), code: text(body.code, 80),
      at: at.slice(0, 40), message: body.message, log,
      ...(email ? { email: email.slice(0, 254) } : {}),
    },
  };
}

async function readBody(req) {
  const declared = Number(req.headers.get("Content-Length") || 0);
  if (declared > MAX_BODY_BYTES) return { tooBig: true };
  const raw = await req.text().catch(() => null);
  if (raw == null) return { bad: true };
  if (enc.encode(raw).length > MAX_BODY_BYTES) return { tooBig: true };
  try { return { value: JSON.parse(raw) }; } catch { return { bad: true }; }
}

async function receive(req, env, now) {
  if (!configured(env)) return fail(503, "not_configured", "Reports are not open yet.");
  const ip = req.headers.get("CF-Connecting-IP") || "unknown";
  const day = today(now);
  const rl = `diag:ip:${(await hmacHex(env.IMPROVE_SECRET, `diag-ip|${ip}`)).slice(0, 32)}:${day}`;   // keyed hash, gone within 2 days
  const used = num(await env.CLOUD_KV.get(rl));
  if (used >= REPORTS_PER_DAY) {
    logEvent("limited");
    return fail(429, "rate_limit", "Too many reports today. Try again tomorrow.", { "Retry-After": String(86400 - (now % 86400)) });
  }
  await env.CLOUD_KV.put(rl, String(used + 1), { expirationTtl: 2 * 86400 });

  const body = await readBody(req);
  if (body.tooBig) return fail(413, "too_big", "That report is too big.");
  if (body.bad) return fail(400, "bad_request", "Send JSON.");
  const parsed = parseReport(body.value);
  if (parsed.error) return fail(...parsed.error);

  let participant = "";
  const m = /^Bearer\s+(\S+)\s*$/i.exec(req.headers.get("Authorization") || "");
  if (m && m[1].length <= 200) {
    const id = await verifyToken(env, m[1]);
    if (id && !(await isRevoked(env, id))) participant = id;   // someone who left is no longer tied to anything new
  }
  const id = crypto.randomUUID();
  const key = `diag/${day}/${parsed.report.kind}-${id}.json`;
  await env.IMPROVE.put(key, JSON.stringify({
    id, receivedAt: new Date(now * 1000).toISOString(), ...parsed.report, ...(participant ? { participant } : {}),
  }), { httpMetadata: { contentType: "application/json" } });
  // A member's report gets an index entry, so leaving the Improvement Program deletes it too (improve.js leave).
  if (participant) await env.IMPROVE.put(`diag-index/${participant}/${day}/${parsed.report.kind}-${id}`, "");
  logEvent("report", { kind: parsed.report.kind, ...(participant ? { participant } : {}) });
  return json({ ok: true });
}

async function adminList(req, env, url) {
  const m = /^Bearer\s+(\S+)\s*$/i.exec(req.headers.get("Authorization") || "");
  if (!m || !(await secretEquals(m[1], env.IMPROVE_ADMIN_KEY))) return notFound();
  if (req.method !== "GET" || !env.IMPROVE) return notFound();
  const since = url.searchParams.get("since") || "";
  if (since && !DATE_RE.test(since)) return fail(400, "bad_request", "since must look like 2026-12-01.");
  const kind = url.searchParams.get("kind") || "";
  if (kind && !KINDS.has(kind)) return fail(400, "bad_request", "kind must be crash, error or user.");
  const cursor = url.searchParams.get("cursor") || undefined;
  const page = await env.IMPROVE.list({ prefix: "diag/", cursor, limit: LIST_PAGE, ...(since && !cursor ? { startAfter: `diag/${since}` } : {}) });
  const reports = page.objects
    .filter((o) => (!since || o.key.slice(5, 15) >= since) && (!kind || o.key.slice(16).startsWith(`${kind}-`)))
    .map((o) => ({ key: o.key, size: o.size, uploaded: o.uploaded instanceof Date ? o.uploaded.toISOString() : o.uploaded }));
  return json({ reports, cursor: page.truncated ? page.cursor : null });
}

export async function handleDiag(req, env, url, now = Math.floor(Date.now() / 1000)) {
  if (url.pathname === "/improve/admin/diag") return adminList(req, env, url);
  if (req.method !== "POST") return fail(405, "method_not_allowed", "Use POST.", { Allow: "POST" });
  return receive(req, env, now);
}
