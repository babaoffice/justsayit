import test from "node:test";
import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { mkdtemp, readFile, readdir, access, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { handleImprove } from "../src/improve.js";
import { KV, R2 } from "./improve-mocks.js";

const tool = new URL("../tools/improve-review.mjs", import.meta.url).pathname;
const ADMIN = "review-admin-key";
const env = { IMPROVE: new R2(2), CLOUD_KV: new KV(), IMPROVE_CODES: "code1", IMPROVE_SECRET: "secret", IMPROVE_ADMIN_KEY: ADMIN };
const ago = (d) => new Date(Date.now() - d * 86400_000).toISOString();   // the tool prunes by the real clock
const day = (d) => ago(d).slice(0, 10);
const uuid = (n) => `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`;

// the real Worker handler behind a local HTTP server
const server = http.createServer(async (req, res) => {
  const chunks = [];
  for await (const c of req) chunks.push(c);
  const r = new Request(`http://127.0.0.1:${server.address().port}${req.url}`, { method: req.method, headers: req.headers, body: ["GET", "HEAD"].includes(req.method) ? undefined : Buffer.concat(chunks) });
  const out = await handleImprove(r, env, new URL(r.url), 1_780_000_000);
  res.writeHead(out.status, Object.fromEntries(out.headers));
  res.end(Buffer.from(await out.arrayBuffer()));
});
await new Promise((ok) => server.listen(0, "127.0.0.1", ok));
test.after(() => server.close());

const post = (path, init) => fetch(`http://127.0.0.1:${server.address().port}${path}`, init);
async function joinNew() {
  return (await post("/improve/join", { method: "POST", body: JSON.stringify({ code: "code1" }) })).json();
}
async function upload(token, n, over = {}, audio = true) {
  const fd = new FormData();
  fd.set("meta", JSON.stringify({ id: uuid(n), date: ago(4), lang: "en", mode: "written", rawText: `raw <b>${n}</b> teh cat`, finalText: `final ${n} the cat`, engine: "cloud", appVersion: "0.5.7", speechSeconds: 2, ...over }));
  if (audio) fd.set("audio", new Blob([new Uint8Array(30).fill(1)], { type: "audio/mp4" }), "a.m4a");
  const r = await post("/improve/upload", { method: "POST", headers: { Authorization: `Bearer ${token}` }, body: fd });
  assert.equal(r.status, 200);
}
const run = (args, key = ADMIN) => new Promise((ok) => {
  const p = spawn(process.execPath, [tool, ...args, "--base", `http://127.0.0.1:${server.address().port}`], { env: { ...process.env, ...(key ? { IMPROVE_ADMIN_KEY: key } : { IMPROVE_ADMIN_KEY: "" }) } });
  let out = "", err = "";
  p.stdout.on("data", (d) => (out += d)); p.stderr.on("data", (d) => (err += d));
  p.on("close", (code) => ok({ code, out, err }));
});
const has = (p) => access(p).then(() => true, () => false);

test("review tool: downloads, builds review.html, prunes what people deleted or left", async () => {
  const dir = await mkdtemp(join(tmpdir(), "jsi-review-"));
  try {
    const a = await joinNew(), b = await joinNew();
    await upload(a.token, 1);
    await upload(a.token, 2, { date: ago(2) });
    await upload(a.token, 3, {}, false);
    await upload(b.token, 4);

    const r = await run(["--dir", dir]);
    assert.equal(r.code, 0, r.err);
    assert.match(r.out, /Downloaded 4 new items/);
    assert.ok(await has(join(dir, a.participant, day(4), `${uuid(1)}.m4a`)));
    assert.ok(await has(join(dir, a.participant, day(2), `${uuid(2)}.json`)));
    const html = await readFile(join(dir, "review.html"), "utf8");
    for (const needle of ["Export JSON", "localStorage", "wrong word", "missed word", "punctuation", "language", "OK", 'el("audio")']) assert.ok(html.includes(needle), needle);
    assert.ok(html.includes(uuid(4)));
    assert.ok(!html.includes("<b>1</b>"), "item text is embedded as escaped data, not as markup");
    assert.ok(html.includes("\\u003cb>1\\u003c/b>"));
    const data = JSON.parse(html.match(/var DATA=(\{.*\});\nvar TAGS/s)[1]);
    assert.equal(data.items.length, 4);
    assert.equal(data.items.find((i) => i.id === uuid(3)).audio, null);
    assert.equal(data.items.find((i) => i.id === uuid(1)).audio, `${a.participant}/${day(4)}/${uuid(1)}.m4a`);

    // a second run downloads nothing new; --since and --participant narrow what is fetched
    assert.match((await run(["--dir", dir])).out, /Downloaded 0 new items/);

    // one item deleted by the participant, the other participant leaves: both disappear locally
    await post(`/improve/item?id=${uuid(1)}`, { method: "DELETE", headers: { Authorization: `Bearer ${a.token}` } });
    await post("/improve/leave", { method: "POST", headers: { Authorization: `Bearer ${b.token}` } });
    const r2 = await run(["--dir", dir]);
    assert.match(r2.out, /Removed local copies of 1 deleted items and 1 participants/);
    assert.equal(await has(join(dir, a.participant, day(4), `${uuid(1)}.json`)), false);
    assert.equal(await has(join(dir, a.participant, day(4), `${uuid(1)}.m4a`)), false);
    assert.equal(await has(join(dir, b.participant)), false);
    assert.equal(await has(join(dir, a.participant, day(2), `${uuid(2)}.json`)), true);
    assert.equal(JSON.parse((await readFile(join(dir, "review.html"), "utf8")).match(/var DATA=(\{.*\});\nvar TAGS/s)[1]).items.length, 2);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test("review tool: --since only fetches newer days; --no-prune keeps local copies", async () => {
  const dir = await mkdtemp(join(tmpdir(), "jsi-review-"));
  try {
    const p = await joinNew();
    await upload(p.token, 10, { date: ago(30) });
    await upload(p.token, 11, { date: ago(3) });
    const r = await run(["--dir", dir, "--since", day(10), "--participant", p.participant]);
    assert.match(r.out, /Downloaded 1 new items/);
    assert.deepEqual(await readdir(join(dir, p.participant)), [day(3)]);
    await post(`/improve/item?id=${uuid(11)}`, { method: "DELETE", headers: { Authorization: `Bearer ${p.token}` } });
    await run(["--dir", dir, "--no-prune"]);
    assert.ok(await has(join(dir, p.participant, day(3), `${uuid(11)}.json`)));
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test("review tool: needs the admin key, refuses a wrong key, refuses to write inside the repo", async () => {
  const dir = await mkdtemp(join(tmpdir(), "jsi-review-"));
  try {
    const noKey = await run(["--dir", dir], null);
    assert.equal(noKey.code, 1);
    assert.match(noKey.err, /IMPROVE_ADMIN_KEY/);
    const wrong = await run(["--dir", dir], "wrong-key");
    assert.equal(wrong.code, 1);
    assert.ok(!wrong.err.includes("wrong-key"));
    const inRepo = await run(["--dir", new URL("../tools/out", import.meta.url).pathname]);
    assert.equal(inRepo.code, 1);
    assert.match(inRepo.err, /inside the repo/);
    assert.equal((await readdir(dir)).length, 0);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test("review tool: shows the correction beside raw/final, pre-fills the tag, and re-downloads items corrected later", async () => {
  const dir = await mkdtemp(join(tmpdir(), "jsi-review-"));
  try {
    const p = await joinNew();
    await upload(p.token, 20);
    const first = await run(["--dir", dir, "--participant", p.participant]);
    assert.match(first.out, /Downloaded 1 new items/);
    const file = join(dir, p.participant, day(4), `${uuid(20)}.json`);
    assert.equal(JSON.parse(await readFile(file, "utf8")).correctText, undefined);

    // the correction arrives later as a text-only update
    await upload(p.token, 21, { correctText: "final 21 the cat!", correctLang: "en", mistake: "extra_word" }, false);
    await upload(p.token, 20, { correctText: "final 20 the cat.", correctLang: "en", mistake: "punctuation" }, false);
    const second = await run(["--dir", dir, "--participant", p.participant]);
    assert.match(second.out, /Downloaded 1 new items.*\(1 updated with later corrections\)/);
    assert.equal(JSON.parse(await readFile(file, "utf8")).correctText, "final 20 the cat.");
    assert.ok(await has(join(dir, p.participant, day(4), `${uuid(20)}.m4a`)), "the audio is still there");
    assert.match((await run(["--dir", dir, "--participant", p.participant])).out, /Downloaded 0 new items to [^(]*$/m, "nothing changed, nothing re-fetched");

    const html = await readFile(join(dir, "review.html"), "utf8");
    for (const needle of ["Correct (what it really was)", "Final vs correct", "extra word", "MISTAKE", "it.correctText", "st.touched"]) assert.ok(html.includes(needle), needle);
    const data = JSON.parse(html.match(/var DATA=(\{.*\});\nvar TAGS/s)[1]);
    const item = data.items.find((i) => i.id === uuid(20));
    assert.equal(item.correctText, "final 20 the cat.");
    assert.equal(item.mistake, "punctuation");
    assert.equal(item.hasAudio, true);
  } finally { await rm(dir, { recursive: true, force: true }); }
});
