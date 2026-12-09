// JustSayIt Cloud: POST /cloud/dictate. Our server recognises speech (Groq whisper-large-v3) and tidies it (same prompts as
// the app, src/prompts.js), for people with a licence that includes the "cloud" entitlement.
//
//   POST /cloud/dictate
//     Authorization: Bearer <licence>           (checked offline: signature, not expired, entitlement "cloud")
//     multipart/form-data: file (WAV 16 kHz mono, <= 10 MB / 5 min), mode (raw|spoken|written, default spoken),
//                          language (optional ISO code, "yue" = Cantonese), vocab (optional, <= 150 words,
//                          one per line, comma separated, or a JSON array)
//   200 {raw, text, lang, ms, cleaned}
//   400 bad request / 401 no or bad licence / 402 licence expired / 403 licence has no Cloud / 413 too big
//   429 fair use (60 requests a minute, 4 hours of audio a day, per licence) / 502 recognition failed / 503 not configured
//
// Secrets: GROQ_API_KEY (and the existing LICENSE_SIGNING_KEY). KV binding: CLOUD_KV (fair-use counters only).
// Optional vars: CLOUD_ASR_MODEL (default whisper-large-v3), CLOUD_TIDY_MODEL (default qwen/qwen3.8-27b),
// CLOUD_TIDY_FALLBACK_MODEL (default openai/gpt-oss-120b).
// Privacy: audio and text are never stored and never logged here, only counts and milliseconds.
import { loadKeys, verifyLicense } from "./license.js";
import { buildCleanupPrompt, stripModelOutput } from "./prompts.js";

export const MAX_AUDIO_BYTES = 10_000_000;
export const MAX_AUDIO_SECONDS = 300;
export const MAX_VOCAB_WORDS = 150;
export const DAILY_AUDIO_SECONDS = 4 * 3600;
export const REQUESTS_PER_MINUTE = 60;
export const GROQ_BASE = "https://api.groq.com/openai/v1";
const ASR_MODEL = "whisper-large-v3";
const TIDY_MODEL = "qwen/qwen3.8-27b";
const TIDY_FALLBACK = "openai/gpt-oss-120b";
const WHISPER_PROMPT_CHARS = 700;   // Whisper keeps only the last ~220 prompt tokens (same cut as the app)
const MODES = new Set(["raw", "spoken", "written"]);

export const isCloudPath = (path) => path === "/cloud/dictate";

const headers = { "Content-Type": "application/json", "Cache-Control": "no-store", "Referrer-Policy": "no-referrer", "X-Robots-Tag": "noindex, nofollow" };
const json = (obj, status = 200, extra = {}) => new Response(JSON.stringify(obj), { status, headers: { ...headers, ...extra } });
const fail = (status, error, message, extra) => json({ error, message }, status, extra);

// Groq names the detected language in English ("Yue Chinese"); the app wants an ISO code.
const LANG_CODES = {
  chinese: "zh", "yue chinese": "yue", cantonese: "yue", english: "en", japanese: "ja", korean: "ko", french: "fr", german: "de",
  spanish: "es", portuguese: "pt", italian: "it", russian: "ru", arabic: "ar", hindi: "hi", thai: "th", vietnamese: "vi",
  indonesian: "id", malay: "ms", dutch: "nl", turkish: "tr", polish: "pl", swedish: "sv", norwegian: "no", danish: "da",
  finnish: "fi", czech: "cs", greek: "el", hebrew: "he", ukrainian: "uk", romanian: "ro", hungarian: "hu", tamil: "ta",
  urdu: "ur", persian: "fa", bengali: "bn", tagalog: "tl", catalan: "ca", bulgarian: "bg", croatian: "hr", serbian: "sr",
  slovak: "sk", slovenian: "sl", lithuanian: "lt", latvian: "lv", estonian: "et", swahili: "sw", afrikaans: "af",
};
export const languageCode = (name) => {
  const n = String(name || "").trim().toLowerCase();
  if (/^[a-z]{2,3}$/.test(n)) return n;
  return LANG_CODES[n] || "";
};

const scalars = (s) => [...s].length;

// ---- licence

let keyCache = { secret: null, keys: null };
async function publicKey(env) {
  if (keyCache.secret !== env.LICENSE_SIGNING_KEY) keyCache = { secret: env.LICENSE_SIGNING_KEY, keys: await loadKeys(env.LICENSE_SIGNING_KEY) };
  return keyCache.keys.pub;
}

/** Returns { payload } or { response }. */
async function authorise(req, env, now) {
  const m = /^Bearer\s+(\S+)\s*$/i.exec(req.headers.get("Authorization") || "");
  if (!m) return { response: fail(401, "licence_required", "Add your JustSayIt Cloud licence in Settings > Licence.") };
  if (m[1].length > 4096) return { response: fail(401, "licence_invalid", "That licence isn't valid.") };
  const payload = await verifyLicense(await publicKey(env), m[1]);
  if (!payload) return { response: fail(401, "licence_invalid", "That licence isn't valid.") };
  if (payload.expires != null && now >= payload.expires) return { response: fail(402, "licence_expired", "Your licence has expired. Renew it in Settings > Licence.") };
  if (!Array.isArray(payload.entitlements) || !payload.entitlements.includes("cloud")) {
    return { response: fail(403, "cloud_not_included", "Your licence doesn't include JustSayIt Cloud. You can add it in Settings > Licence.") };
  }
  return { payload };
}

// ---- fair use (Workers KV: counters only, no audio or text; eventually consistent, so a limit can be passed by a few requests)

const dayKey = (id, now) => `day:${id}:${new Date(now * 1000).toISOString().slice(0, 10)}`;
const minuteKey = (id, now) => `min:${id}:${Math.floor(now / 60)}`;
const num = (v) => { const n = Number(v); return Number.isFinite(n) && n > 0 ? n : 0; };

async function checkLimits(env, id, now) {
  const [day, minute] = await Promise.all([env.CLOUD_KV.get(dayKey(id, now)), env.CLOUD_KV.get(minuteKey(id, now))]);
  if (num(day) >= DAILY_AUDIO_SECONDS) {
    const retry = 86400 - (now % 86400);
    return fail(429, "daily_limit", "You've used today's JustSayIt Cloud fair-use allowance (4 hours of speech). It resets at 00:00 UTC. Dictation on this Mac still works.", { "Retry-After": String(retry) });
  }
  if (num(minute) >= REQUESTS_PER_MINUTE) {
    return fail(429, "rate_limit", "That's a lot of dictations in a minute. Please wait a moment and try again.", { "Retry-After": String(60 - (now % 60)) });
  }
  await env.CLOUD_KV.put(minuteKey(id, now), String(num(minute) + 1), { expirationTtl: 120 });
  return null;
}
async function addAudio(env, id, now, seconds) {
  const k = dayKey(id, now);
  const used = num(await env.CLOUD_KV.get(k));
  await env.CLOUD_KV.put(k, String(Math.round((used + seconds) * 10) / 10), { expirationTtl: 2 * 86400 });
}

// ---- input

/** Seconds of audio from a 16-bit PCM WAV header, or null when it does not look like a WAV. */
export function wavSeconds(bytes) {
  const b = new Uint8Array(bytes);
  if (b.length < 44) return null;
  const tag = (o) => String.fromCharCode(b[o], b[o + 1], b[o + 2], b[o + 3]);
  if (tag(0) !== "RIFF" || tag(8) !== "WAVE") return null;
  const dv = new DataView(b.buffer, b.byteOffset, b.byteLength);
  let pos = 12, rate = 0, ch = 0, bits = 0;
  while (pos + 8 <= b.length) {
    const id = tag(pos);
    let size = dv.getUint32(pos + 4, true);
    const body = pos + 8;
    if (body + size > b.length) size = b.length - body;
    if (id === "fmt " && size >= 16) { ch = dv.getUint16(body + 2, true); rate = dv.getUint32(body + 4, true); bits = dv.getUint16(body + 14, true); }
    else if (id === "data") return rate > 0 && ch > 0 && bits > 0 ? size / (rate * ch * (bits / 8)) : null;
    pos = body + size + (size & 1);
  }
  return null;
}

/** vocab: JSON array, or one word or phrase per line / comma separated. At most 150 words, 60 characters each. */
export function parseVocab(v) {
  if (v == null) return [];
  let list;
  const text = String(v).trim();
  if (text.startsWith("[")) {
    try { list = JSON.parse(text); } catch { list = null; }
  }
  if (!Array.isArray(list)) list = text.split(/[\n,]/);
  return list.filter((w) => typeof w === "string").map((w) => w.replace(/\s+/g, " ").trim()).filter((w) => w && [...w].length <= 60).slice(0, MAX_VOCAB_WORDS);
}

/** The Whisper initial prompt: the vocabulary words, as many as fit in about 700 characters (the app's rule). */
export function whisperPrompt(vocab) {
  const words = [];
  let chars = 0;
  for (const w of vocab) {
    chars += [...w].length + 2;
    if (chars > WHISPER_PROMPT_CHARS) break;
    words.push(w);
  }
  return words.join(", ");
}

// ---- Groq

async function groqTranscribe(env, fetchFn, file, { language, prompt }) {
  const fd = new FormData();
  fd.set("model", env.CLOUD_ASR_MODEL || ASR_MODEL);
  fd.set("response_format", "verbose_json");
  fd.set("temperature", "0");
  if (language) fd.set("language", language);
  if (prompt) fd.set("prompt", prompt);
  fd.set("file", file, "audio.wav");
  const res = await fetchFn(`${GROQ_BASE}/audio/transcriptions`, {
    method: "POST", headers: { Authorization: `Bearer ${env.GROQ_API_KEY}` }, body: fd, signal: AbortSignal.timeout(30_000),
  });
  const body = await res.json().catch(() => null);
  if (!res.ok) {
    console.log(JSON.stringify({ event: "groq_error", stage: "asr", status: res.status, type: body?.error?.type, code: body?.error?.code }));
    const e = new Error("asr failed");
    e.status = res.status;
    throw e;
  }
  return { text: typeof body?.text === "string" ? body.text : "", language: body?.language, duration: Number(body?.duration) || 0 };
}

async function groqChat(env, fetchFn, model, system, user, maxTokens) {
  const body = { model, temperature: 0.2, messages: [{ role: "system", content: system }, { role: "user", content: user }] };
  if (model.startsWith("openai/gpt-oss")) { body.reasoning_effort = "low"; body.max_completion_tokens = maxTokens + 1024; }
  else if (model.startsWith("qwen/")) { body.reasoning_effort = "none"; body.max_completion_tokens = maxTokens; }
  else body.max_completion_tokens = maxTokens;
  const res = await fetchFn(`${GROQ_BASE}/chat/completions`, {
    method: "POST", headers: { Authorization: `Bearer ${env.GROQ_API_KEY}`, "Content-Type": "application/json" }, body: JSON.stringify(body), signal: AbortSignal.timeout(15_000),
  });
  const out = await res.json().catch(() => null);
  if (!res.ok) {
    console.log(JSON.stringify({ event: "groq_error", stage: "tidy", model, status: res.status, type: out?.error?.type, code: out?.error?.code }));
    throw new Error("tidy failed");
  }
  const content = out?.choices?.[0]?.message?.content;
  if (typeof content !== "string") throw new Error("tidy: no content");
  return content;
}

/** Whisper's stock output for non-speech ("[BLANK_AUDIO]", "(music)") counts as empty. */
const dropNonSpeechTags = (t) => {
  const s = t.trim();
  return /^[[(*♪][^\])]*[\])*♪]?$/.test(s) ? "" : s;
};

/** Tidy-up with the app's prompts. Returns the cleaned text, or null (both models failed, or the reply was empty). */
async function tidy(env, fetchFn, { mode, lang, vocab, raw }) {
  const p = buildCleanupPrompt({ mode, lang, vocab, text: raw });
  const maxTokens = Math.max(64, scalars(raw) * 3);
  for (const model of [env.CLOUD_TIDY_MODEL || TIDY_MODEL, env.CLOUD_TIDY_FALLBACK_MODEL || TIDY_FALLBACK]) {
    try {
      const out = stripModelOutput(await groqChat(env, fetchFn, model, p.system, p.user, maxTokens));
      if (out) return out;
    } catch { /* try the next model */ }
  }
  return null;
}

// ---- the route

/** `fetchFn` and `nowSeconds` are for tests. */
export async function handleCloud(req, env, url, fetchFn = fetch, nowSeconds = Math.floor(Date.now() / 1000)) {
  if (req.method !== "POST") return new Response("Method not allowed", { status: 405, headers: { Allow: "POST" } });
  if (!env.GROQ_API_KEY || !env.LICENSE_SIGNING_KEY || !env.CLOUD_KV) {
    console.log(JSON.stringify({ event: "cloud_not_configured" }));
    return fail(503, "not_configured", "JustSayIt Cloud isn't switched on yet. Dictation on this Mac still works.");
  }
  const t0 = Date.now();
  const auth = await authorise(req, env, nowSeconds);
  if (auth.response) return auth.response;
  const id = String(auth.payload.id || "").slice(0, 64);

  const declared = Number(req.headers.get("Content-Length") || 0);
  if (declared > MAX_AUDIO_BYTES + 100_000) return fail(413, "too_big", "That recording is too long. JustSayIt Cloud takes up to 5 minutes at a time.");

  const limited = await checkLimits(env, id, nowSeconds);
  if (limited) return limited;

  let form;
  try { form = await req.formData(); } catch { return fail(400, "bad_request", "Send the recording as multipart form data."); }
  const file = form.get("file");
  if (!file || typeof file === "string" || typeof file.arrayBuffer !== "function") return fail(400, "bad_request", "The recording (file) is missing.");
  if (file.size > MAX_AUDIO_BYTES) return fail(413, "too_big", "That recording is too long. JustSayIt Cloud takes up to 5 minutes at a time.");
  if (file.size < 45) return fail(400, "bad_request", "The recording is empty.");
  const bytes = await file.arrayBuffer();
  const seconds = wavSeconds(bytes);
  if (seconds == null) return fail(400, "bad_audio", "The recording must be a WAV file (16 kHz, mono).");
  if (seconds > MAX_AUDIO_SECONDS) return fail(413, "too_long", "That recording is too long. JustSayIt Cloud takes up to 5 minutes at a time.");

  const mode = String(form.get("mode") || "spoken").toLowerCase();
  if (!MODES.has(mode)) return fail(400, "bad_request", "mode must be raw, spoken or written.");
  const langField = String(form.get("language") || "").trim().toLowerCase();
  if (langField && langField !== "auto" && !/^[a-z]{2,3}$/.test(langField)) return fail(400, "bad_request", "language must be an ISO code such as en, zh or yue.");
  const language = langField === "auto" ? "" : langField;
  const vocab = parseVocab(form.get("vocab"));

  let asr;
  const tAsr = Date.now();
  try {
    asr = await groqTranscribe(env, fetchFn, new Blob([bytes], { type: "audio/wav" }), { language, prompt: whisperPrompt(vocab) });
  } catch (e) {
    console.log(JSON.stringify({ event: "cloud_dictate", id, ok: false, stage: "asr", status: e.status || 0, bytes: file.size, ms: Date.now() - t0 }));
    return e.status === 429 || e.status >= 500 || !e.status
      ? fail(503, "busy", "JustSayIt Cloud is busy right now. Please try again in a moment.", { "Retry-After": "5" })
      : fail(502, "recognition_failed", "JustSayIt Cloud couldn't recognise that recording.");
  }
  const asrMs = Date.now() - tAsr;
  const lang = languageCode(asr.language) || languageCode(language);
  const raw = dropNonSpeechTags(asr.text);
  await addAudio(env, id, nowSeconds, asr.duration || seconds);

  let text = raw, cleaned = false, tidyMs = 0;
  if (mode !== "raw" && scalars(raw) >= 6) {   // same floor as the app: very short text is not worth a cleanup call
    const tTidy = Date.now();
    const out = await tidy(env, fetchFn, { mode, lang, vocab, raw });
    tidyMs = Date.now() - tTidy;
    if (out != null) { text = out; cleaned = true; }
  }
  const ms = Date.now() - t0;
  console.log(JSON.stringify({ event: "cloud_dictate", id, ok: true, mode, lang, bytes: file.size, audio_s: Math.round(seconds * 10) / 10, vocab: vocab.length, chars_in: scalars(raw), chars_out: scalars(text), cleaned, asr_ms: asrMs, tidy_ms: tidyMs, ms }));
  return json({ raw, text, lang, ms, cleaned });
}
