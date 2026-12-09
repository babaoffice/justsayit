import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { handleCloud, parseVocab, whisperPrompt, wavSeconds, languageCode, DAILY_AUDIO_SECONDS, REQUESTS_PER_MINUTE, MAX_VOCAB_WORDS } from "../src/cloud.js";
import { importSigningKey, signLicense } from "../src/license.js";
import worker from "../src/worker.js";

const fx = JSON.parse(readFileSync(new URL("./fixtures/licence-fixture.json", import.meta.url), "utf8"));
const NOW = 1_780_000_000;   // before the fixture licence's expiry
const base = "https://beta.example.dev";
const U = new URL(`${base}/cloud/dictate`);
const key = await importSigningKey(fx.testPrivateKeyPkcs8);
const lic = (over = {}) => signLicense(key, { id: "lic_cloudtest01", entitlements: ["cloud", "byok"], issued: NOW - 1000, expires: NOW + 86400 * 30, ...over });

const wav = (seconds, rate = 16000) => {
  const n = Math.round(seconds * rate) * 2;
  const b = Buffer.alloc(44 + n);
  b.write("RIFF", 0); b.writeUInt32LE(36 + n, 4); b.write("WAVE", 8); b.write("fmt ", 12); b.writeUInt32LE(16, 16);
  b.writeUInt16LE(1, 20); b.writeUInt16LE(1, 22); b.writeUInt32LE(rate, 24); b.writeUInt32LE(rate * 2, 28); b.writeUInt16LE(2, 32); b.writeUInt16LE(16, 34);
  b.write("data", 36); b.writeUInt32LE(n, 40);
  return b;
};

class KV {
  constructor() { this.m = new Map(); this.puts = []; }
  async get(k) { return this.m.get(k) ?? null; }
  async put(k, v, o) { this.m.set(k, v); this.puts.push({ k, v, o }); }
}

const send = (licence, fields = {}, { file = wav(2), method = "POST", headers = {} } = {}) => {
  const fd = new FormData();
  if (file) fd.set("file", new Blob([file], { type: "audio/wav" }), "audio.wav");
  for (const [k, v] of Object.entries(fields)) fd.set(k, v);
  return new Request(U, { method, headers: { ...(licence ? { Authorization: `Bearer ${licence}` } : {}), ...headers }, body: method === "POST" ? fd : undefined });
};

/** A mock Groq: speech + chat. `asr` and `chat` can be changed per test; every call is recorded. */
const groq = (o = {}) => {
  const calls = [];
  const fn = async (url, init = {}) => {
    const u = String(url);
    calls.push({ url: u, init });
    if (u.endsWith("/audio/transcriptions")) {
      const r = (o.asr || (() => ({ body: { text: "呃 我想問下 聽日落唔落雨", language: "Yue Chinese", duration: 2 } })))(init);
      return new Response(JSON.stringify(r.body), { status: r.status ?? 200 });
    }
    if (u.endsWith("/chat/completions")) {
      const r = (o.chat || (() => ({ body: { choices: [{ message: { content: "我想問下，聽日落唔落雨？" } }] } })))(JSON.parse(init.body), calls.filter((c) => c.url.endsWith("/chat/completions")).length);
      return new Response(JSON.stringify(r.body), { status: r.status ?? 200 });
    }
    throw new Error("unexpected " + u);
  };
  fn.calls = calls;
  fn.asrCalls = () => calls.filter((c) => c.url.endsWith("/audio/transcriptions"));
  fn.chatCalls = () => calls.filter((c) => c.url.endsWith("/chat/completions"));
  return fn;
};
const mkEnv = () => ({ GROQ_API_KEY: "gsk_test_secret", LICENSE_SIGNING_KEY: fx.testPrivateKeyPkcs8, CLOUD_KV: new KV() });
const run = (req, env, f) => handleCloud(req, env, U, f, NOW);
const captureLogs = async (fn) => {
  const logs = [];
  const orig = console.log;
  console.log = (...a) => logs.push(a.join(" "));
  try { return { out: await fn(), logs }; } finally { console.log = orig; }
};

test("a Cloud licence gets {raw, text, lang, ms}: Groq whisper-large-v3 then the cleanup model", async () => {
  const env = mkEnv(), f = groq();
  const res = await run(send(await lic(), { mode: "spoken", language: "yue", vocab: "ChatDaddy\nZorbex" }), env, f);
  assert.equal(res.status, 200);
  const body = await res.json();
  assert.deepEqual(Object.keys(body).sort(), ["cleaned", "lang", "ms", "raw", "text"]);
  assert.equal(body.raw, "呃 我想問下 聽日落唔落雨");
  assert.equal(body.text, "我想問下，聽日落唔落雨？");
  assert.equal(body.lang, "yue");
  assert.equal(body.cleaned, true);
  assert.equal(typeof body.ms, "number");
  assert.equal(res.headers.get("Cache-Control"), "no-store");
  // speech call
  const [asr] = f.asrCalls();
  assert.equal(asr.url, "https://api.groq.com/openai/v1/audio/transcriptions");
  assert.equal(asr.init.headers.Authorization, "Bearer gsk_test_secret");
  assert.equal(asr.init.body.get("model"), "whisper-large-v3");
  assert.equal(asr.init.body.get("language"), "yue");
  assert.equal(asr.init.body.get("prompt"), "ChatDaddy, Zorbex");
  assert.equal(asr.init.body.get("response_format"), "verbose_json");
  assert.ok(asr.init.body.get("file").size > 44);
  // cleanup call: the app's prompt for Cantonese, the transcript wrapped in <<< >>>
  const [chat] = f.chatCalls();
  const sent = JSON.parse(chat.init.body);
  assert.equal(sent.model, "qwen/qwen3.8-27b");
  assert.equal(sent.messages[0].role, "system");
  assert.ok(sent.messages[0].content.includes("Cantonese stays Cantonese"));
  assert.ok(sent.messages[0].content.includes("Spell these names exactly: ChatDaddy, Zorbex"));
  assert.equal(sent.messages[1].content, "<<<呃 我想問下 聽日落唔落雨>>>");
});

test("raw mode skips the cleanup call; written mode uses the written prompt; the language is detected when not given", async () => {
  const env = mkEnv(), f = groq({ asr: () => ({ body: { text: "um hello there my friend", language: "English", duration: 2 } }) });
  let body = await (await run(send(await lic(), { mode: "raw" }), env, f)).json();
  assert.equal(body.text, body.raw);
  assert.equal(body.cleaned, false);
  assert.equal(body.lang, "en");
  assert.equal(f.chatCalls().length, 0);
  assert.equal(f.asrCalls()[0].init.body.get("language"), null);
  assert.equal(f.asrCalls()[0].init.body.get("prompt"), null);
  body = await (await run(send(await lic(), { mode: "written" }), env, f)).json();
  assert.equal(body.cleaned, true);
  assert.ok(JSON.parse(f.chatCalls()[0].init.body).messages[0].content.startsWith("You are a dictation editor"));
});

test("a reply with <think> blocks or <<< >>> is stripped; a failing first model falls back to the second, then to the raw text", async () => {
  let env = mkEnv();
  let f = groq({ chat: () => ({ body: { choices: [{ message: { content: "<think>hmm</think><<<Tidy text.>>>" } }] } }) });
  assert.equal((await (await run(send(await lic(), { mode: "spoken" }), env, f)).json()).text, "Tidy text.");
  env = mkEnv();
  f = groq({ chat: (b, n) => (n === 1 ? { status: 500, body: { error: {} } } : { body: { choices: [{ message: { content: "From the fallback." } }] } }) });
  const body = await (await run(send(await lic(), {}), env, f)).json();
  assert.equal(body.text, "From the fallback.");
  assert.deepEqual(f.chatCalls().map((c) => JSON.parse(c.init.body).model), ["qwen/qwen3.8-27b", "openai/gpt-oss-120b"]);
  env = mkEnv();
  f = groq({ chat: () => ({ status: 503, body: {} }) });
  const dead = await (await run(send(await lic(), {}), env, f)).json();
  assert.equal(dead.text, dead.raw);
  assert.equal(dead.cleaned, false);
});

test("very short text (under 6 characters) and empty recognition get no cleanup call", async () => {
  const env = mkEnv();
  let f = groq({ asr: () => ({ body: { text: "ok", language: "English", duration: 1 } }) });
  assert.equal((await (await run(send(await lic(), {}), env, f)).json()).text, "ok");
  assert.equal(f.chatCalls().length, 0);
  f = groq({ asr: () => ({ body: { text: "[BLANK_AUDIO]", language: "English", duration: 1 } }) });
  const body = await (await run(send(await lic(), {}), env, f)).json();
  assert.equal(body.raw, "");
  assert.equal(f.chatCalls().length, 0);
});

// ---- auth

test("auth: no licence 401, garbage 401, forged signature 401, expired 402, BYOK-only 403; Groq is never called", async () => {
  const env = mkEnv(), f = groq();
  const good = await lic();
  const [payload, sig] = good.split(".");
  const evil = Buffer.from(JSON.stringify({ ...JSON.parse(Buffer.from(payload, "base64url")), expires: NOW + 10 ** 9 })).toString("base64url");
  assert.equal((await run(send(null), env, f)).status, 401);
  assert.equal((await run(send("garbage"), env, f)).status, 401);
  assert.equal((await run(send(`${evil}.${sig}`), env, f)).status, 401);
  assert.equal((await run(send(await lic({ expires: NOW - 1 })), env, f)).status, 402);
  const byok = await run(send(await lic({ entitlements: ["byok"] })), env, f);
  assert.equal(byok.status, 403);
  assert.equal((await byok.json()).error, "cloud_not_included");
  assert.equal((await run(send(fx.licence), env, f)).status, 403, "the fixture licence is BYOK only");
  assert.equal(f.calls.length, 0);
  assert.equal(env.CLOUD_KV.puts.length, 0, "a refused request counts nothing");
});

test("a licence without expiry (comp licence) with cloud is accepted", async () => {
  const env = mkEnv(), f = groq();
  const comp = await signLicense(key, { id: "comp-x", entitlements: ["cloud", "byok"], issued: NOW });
  assert.equal((await run(send(comp), env, f)).status, 200);
});

test("not configured (no Groq key, no KV, no signing key) answers 503 and calls nothing; only POST is allowed", async () => {
  const f = groq();
  for (const drop of ["GROQ_API_KEY", "CLOUD_KV", "LICENSE_SIGNING_KEY"]) {
    const env = mkEnv();
    delete env[drop];
    assert.equal((await run(send(await lic()), env, f)).status, 503, drop);
  }
  assert.equal(f.calls.length, 0);
  assert.equal((await run(new Request(U), mkEnv(), f)).status, 405);
});

test("the route is public (no invite cookie) and reached through the worker", async () => {
  const env = mkEnv(), f = groq();
  const res = await worker.fetch(send(null), env);   // no licence: the Worker answers 401 itself, not the invite page
  assert.equal(res.status, 401);
  assert.ok(!(await res.text()).includes("Invite code"));
  assert.equal((await worker.fetch(new Request(U), {})).status, 405);
  assert.equal(f.calls.length, 0);
});

// ---- input checks

test("input: missing file, not a WAV, too long (over 5 min), too big, bad mode, bad language are refused before Groq", async () => {
  const env = mkEnv(), f = groq(), l = await lic();
  assert.equal((await run(send(l, {}, { file: null }), env, f)).status, 400);
  assert.equal((await run(send(l, {}, { file: Buffer.from("not a wav file at all, just text ".repeat(4)) }), env, f)).status, 400);
  assert.equal((await run(send(l, {}, { file: wav(301) }), env, f)).status, 413);
  assert.equal((await run(send(l, {}, { file: Buffer.alloc(10_000_001) }), env, f)).status, 413);
  assert.equal((await run(send(l, { mode: "shout" }), env, f)).status, 400);
  assert.equal((await run(send(l, { language: "../x" }), env, f)).status, 400);
  assert.equal((await run(new Request(U, { method: "POST", headers: { Authorization: `Bearer ${l}`, "Content-Type": "text/plain" }, body: "x" }), env, f)).status, 400);
  assert.equal(f.calls.length, 0);
  assert.equal((await run(send(l, { language: "auto" }), env, f)).status, 200);
  assert.equal(f.asrCalls()[0].init.body.get("language"), null, "auto = let Whisper detect");
  assert.equal((await run(send(l, {}, { file: wav(299) }), env, f)).status, 200, "just under 5 minutes is fine");
});

test("vocab: newline, comma or JSON list, at most 150 words; the Whisper prompt stays within ~700 characters", () => {
  assert.deepEqual(parseVocab("A\nB, C\n\n  D  "), ["A", "B", "C", "D"]);
  assert.deepEqual(parseVocab('["A","B", 3, "C"]'), ["A", "B", "C"]);
  assert.deepEqual(parseVocab(null), []);
  assert.equal(parseVocab(Array.from({ length: 400 }, (_, i) => `w${i}`).join("\n")).length, MAX_VOCAB_WORDS);
  assert.equal(parseVocab("x".repeat(61)).length, 0, "an over-long entry is dropped");
  const p = whisperPrompt(Array.from({ length: 150 }, (_, i) => `word${i}`));
  assert.ok(p.length <= 700 && p.startsWith("word0, word1"));
});

test("helpers: WAV length from the header, Groq language names to codes", () => {
  assert.ok(Math.abs(wavSeconds(wav(2.5)) - 2.5) < 0.001);
  assert.equal(wavSeconds(Buffer.from("nope")), null);
  assert.equal(languageCode("Yue Chinese"), "yue");
  assert.equal(languageCode("Chinese"), "zh");
  assert.equal(languageCode("English"), "en");
  assert.equal(languageCode("fr"), "fr");
  assert.equal(languageCode("Klingon"), "");
});

// ---- fair use

test("fair use: the 61st request in a minute gets 429 with a friendly message and Retry-After", async () => {
  const env = mkEnv(), f = groq(), l = await lic();
  for (let i = 0; i < REQUESTS_PER_MINUTE; i++) assert.equal((await run(send(l, { mode: "raw" }), env, f)).status, 200, `request ${i + 1}`);
  const res = await run(send(l, { mode: "raw" }), env, f);
  assert.equal(res.status, 429);
  const body = await res.json();
  assert.equal(body.error, "rate_limit");
  assert.match(body.message, /wait a moment/i);
  assert.ok(Number(res.headers.get("Retry-After")) > 0);
  assert.equal(f.asrCalls().length, REQUESTS_PER_MINUTE, "the refused request never reached Groq");
  // another licence is not affected, and the next minute starts fresh
  assert.equal((await run(send(await lic({ id: "lic_other000001" }), { mode: "raw" }), env, f)).status, 200);
  assert.equal((await handleCloud(send(l, { mode: "raw" }), env, U, f, NOW + 60)).status, 200);
});

test("fair use: after 4 hours of audio in a day the next request gets 429; the counter is per licence and per UTC day", async () => {
  const env = mkEnv(), l = await lic();
  const f = groq({ asr: () => ({ body: { text: "hello hello hello", language: "English", duration: 290 } }) });
  const per = 290;
  const n = Math.ceil(DAILY_AUDIO_SECONDS / per);
  for (let i = 0; i < n; i++) {
    const res = await handleCloud(send(l, { mode: "raw" }, { file: wav(1) }), env, U, f, NOW + i);   // spread over seconds: no per-minute limit hit
    assert.equal(res.status, 200, `request ${i + 1}`);
    env.CLOUD_KV.m.delete(`min:lic_cloudtest01:${Math.floor((NOW + i) / 60)}`);
  }
  const res = await run(send(l, { mode: "raw" }), env, f);
  assert.equal(res.status, 429);
  const body = await res.json();
  assert.equal(body.error, "daily_limit");
  assert.match(body.message, /4 hours/);
  assert.ok(Number(res.headers.get("Retry-After")) > 0);
  assert.equal((await run(send(await lic({ id: "lic_other000002" }), { mode: "raw" }), env, f)).status, 200);
  assert.equal((await handleCloud(send(l, { mode: "raw" }), env, U, f, NOW + 86400)).status, 200, "a new UTC day starts fresh");
  const put = env.CLOUD_KV.puts.find((p) => p.k.startsWith("day:"));
  assert.ok(put.o.expirationTtl >= 86400, "counters expire by themselves");
});

// ---- failures and privacy

test("Groq down or busy: 503 with a friendly message and the Groq error body is never passed on; a bad request to Groq is 502", async () => {
  const env = mkEnv(), l = await lic();
  let res = await run(send(l), env, groq({ asr: () => ({ status: 429, body: { error: { message: "secret detail gsk_test_secret" } } }) }));
  assert.equal(res.status, 503);
  let text = await res.text();
  assert.ok(!text.includes("gsk_test_secret") && !text.includes("secret detail"));
  assert.equal(res.headers.get("Retry-After"), "5");
  res = await run(send(l), env, groq({ asr: () => ({ status: 400, body: { error: { message: "bad audio" } } }) }));
  assert.equal(res.status, 502);
  text = await res.text();
  assert.ok(!text.includes("bad audio"));
});

test("logs carry counts and milliseconds only: never the audio, the transcript or the tidied text", async () => {
  const env = mkEnv(), l = await lic();
  const f = groq({ asr: () => ({ body: { text: "SECRETWORDS about my private plans", language: "English", duration: 3 } }), chat: () => ({ body: { choices: [{ message: { content: "TIDIEDSECRET private plans." } }] } }) });
  const { out, logs } = await captureLogs(() => run(send(l, { vocab: "PRIVATEVOCAB" }), env, f));
  assert.equal(out.status, 200);
  const all = logs.join("\n");
  assert.ok(logs.some((x) => x.includes("cloud_dictate") && x.includes('"ok":true') && x.includes("asr_ms") && x.includes("chars_in")));
  for (const s of ["SECRETWORDS", "TIDIEDSECRET", "PRIVATEVOCAB", "private plans", l.slice(0, 40)]) assert.ok(!all.includes(s), `log leaks ${s}`);
  const { logs: errLogs } = await captureLogs(() => run(send(l), env, groq({ asr: () => ({ status: 500, body: { error: { message: "echo SECRETWORDS" } } }) })));
  assert.ok(!errLogs.join("\n").includes("SECRETWORDS"));
});
