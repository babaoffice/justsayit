import test from "node:test";
import assert from "node:assert/strict";
import http from "node:http";
import { spawn } from "node:child_process";
import { mkdtemp, readFile, readdir, access, rm, mkdir, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { handleImprove, isImprovePath } from "../src/improve.js";
import { handleDiag, isDiagPath } from "../src/diag.js";
import { KV, R2 } from "./improve-mocks.js";

const review = new URL("../tools/improve-review.mjs", import.meta.url).pathname;
const tail = new URL("../tools/diag-tail.mjs", import.meta.url).pathname;
const ADMIN = "diag-review-admin-key";
const env = { IMPROVE: new R2(2), CLOUD_KV: new KV(), IMPROVE_CODES: "code1", IMPROVE_SECRET: "secret", IMPROVE_ADMIN_KEY: ADMIN };
const NOW = Math.floor(Date.now() / 1000);

// the real handlers behind a local HTTP server (the same routing order as src/worker.js)
const server = http.createServer(async (req, res) => {
  const chunks = [];
  for await (const c of req) chunks.push(c);
  const r = new Request(`http://127.0.0.1:${server.address().port}${req.url}`, { method: req.method, headers: req.headers, body: ["GET", "HEAD"].includes(req.method) ? undefined : Buffer.concat(chunks) });
  const url = new URL(r.url);
  const out = isDiagPath(url.pathname) ? await handleDiag(r, env, url, NOW) : isImprovePath(url.pathname) ? await handleImprove(r, env, url, NOW) : new Response("no", { status: 404 });
  res.writeHead(out.status, Object.fromEntries(out.headers));
  res.end(Buffer.from(await out.arrayBuffer()));
});
await new Promise((ok) => server.listen(0, "127.0.0.1", ok));
test.after(() => server.close());

const send = (over = {}) => fetch(`http://127.0.0.1:${server.address().port}/diag/report`, {
  method: "POST", headers: { "CF-Connecting-IP": "198.51.100." + (1 + Math.floor(Math.random() * 200)) },
  body: JSON.stringify({ kind: "error", appVersion: "0.5.7", os: "macOS 26.1", model: "Mac14,5", plan: "free", message: "m", log: "l", ...over }),
});
const run = (script, args, key = ADMIN) => new Promise((ok) => {
  const p = spawn(process.execPath, [script, ...args, "--base", `http://127.0.0.1:${server.address().port}`], { env: { ...process.env, IMPROVE_ADMIN_KEY: key ?? "" } });
  let out = "", err = "";
  p.stdout.on("data", (d) => (out += d)); p.stderr.on("data", (d) => (err += d));
  p.on("close", (code) => ok({ code, out, err }));
});
const has = (p) => access(p).then(() => true, () => false);

test("review tool: downloads reports, shows them in the Reports tab data (escaped), prunes old local copies, --no-reports skips", async () => {
  const dir = await mkdtemp(join(tmpdir(), "jsi-diagreview-"));
  try {
    assert.equal((await send({ kind: "crash", message: "crash <img src=x onerror=alert(1)>", log: "line1\nline2 </script><script>alert(2)</script>", appVersion: "0.5.8", os: "macOS 26.2" })).status, 200);
    assert.equal((await send({ kind: "error", message: "model download failed", area: "model-download", domain: "ModelError", code: "httpStatus" })).status, 200);
    assert.equal((await send({ kind: "user", message: "it pasted twice", email: "me@example.com" })).status, 200);

    const r = await run(review, ["--dir", dir]);
    assert.equal(r.code, 0, r.err);
    assert.match(r.out, /Reports: 3 on the server, 3 new downloaded/);
    assert.match(r.out, /\(0 items, 3 reports\)/);
    const days = await readdir(join(dir, "diag"));
    assert.equal(days.length, 1);
    assert.equal((await readdir(join(dir, "diag", days[0]))).length, 3);

    const html = await readFile(join(dir, "review.html"), "utf8");
    for (const needle of ["Reports", "tabReports", "No reports yet.", "Show more", 'el("details")']) assert.ok(html.includes(needle), needle);
    assert.ok(!html.includes("<img src=x"), "report text is embedded as escaped data, not as markup");
    assert.ok(!html.includes("</script><script>alert(2)"), "a log cannot close the script tag");
    const data = JSON.parse(html.match(/var DATA=(\{.*\});\nvar TAGS/s)[1]);
    assert.equal(data.reports.length, 3);
    assert.deepEqual(new Set(data.reports.map((x) => x.kind)), new Set(["crash", "error", "user"]));
    assert.equal(data.reports.find((x) => x.kind === "crash").log.split("\n").length, 2);
    assert.equal(data.reports.find((x) => x.kind === "user").email, "me@example.com");

    // a second run downloads nothing new
    assert.match((await run(review, ["--dir", dir])).out, /3 on the server, 0 new downloaded/);

    // local copies older than 180 days are removed; the rest stay
    const old = join(dir, "diag", "2025-01-01");
    await mkdir(old, { recursive: true });
    await writeFile(join(old, "error-00000000-0000-4000-8000-000000000001.json"), JSON.stringify({ kind: "error", message: "ancient" }));
    const r2 = await run(review, ["--dir", dir]);
    assert.equal(await has(old), false);
    assert.equal(JSON.parse((await readFile(join(dir, "review.html"), "utf8")).match(/var DATA=(\{.*\});\nvar TAGS/s)[1]).reports.length, 3);
    assert.match(r2.out, /3 reports/);

    // --no-reports: nothing fetched, no reports in the page
    const dir2 = await mkdtemp(join(tmpdir(), "jsi-diagreview-"));
    try {
      const r3 = await run(review, ["--dir", dir2, "--no-reports"]);
      assert.equal(r3.code, 0, r3.err);
      assert.equal(await has(join(dir2, "diag")), false);
      assert.equal(JSON.parse((await readFile(join(dir2, "review.html"), "utf8")).match(/var DATA=(\{.*\});\nvar TAGS/s)[1]).reports.length, 0);
    } finally { await rm(dir2, { recursive: true, force: true }); }
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test("review tool: a server without the reports endpoint still gives the items page", async () => {
  const dir = await mkdtemp(join(tmpdir(), "jsi-diagreview-"));
  try {
    const old = http.createServer(async (req, res) => {
      const r = new Request(`http://127.0.0.1${req.url}`, { method: req.method, headers: req.headers });
      const url = new URL(r.url);
      const out = await handleImprove(r, env, url, NOW);   // the improve handler alone answers 404 for /improve/admin/diag
      res.writeHead(out.status, Object.fromEntries(out.headers));
      res.end(Buffer.from(await out.arrayBuffer()));
    });
    await new Promise((ok) => old.listen(0, "127.0.0.1", ok));
    try {
      const p = await new Promise((ok) => {
        const c = spawn(process.execPath, [review, "--dir", dir, "--base", `http://127.0.0.1:${old.address().port}`], { env: { ...process.env, IMPROVE_ADMIN_KEY: ADMIN } });
        let out = "", err = "";
        c.stdout.on("data", (d) => (out += d)); c.stderr.on("data", (d) => (err += d));
        c.on("close", (code) => ok({ code, out, err }));
      });
      assert.equal(p.code, 0, p.err);
      assert.match(p.out, /Reports skipped/);
      assert.ok(await has(join(dir, "review.html")));
    } finally { old.close(); }
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test("diag-tail: prints the newest N reports, filters by kind, --log and --json, never prints the key or control characters", async () => {
  await send({ kind: "crash", message: "CRASH-ONE\u001b[31mred", log: "a\nb\nc\nd" });
  const r = await run(tail, ["2"]);
  assert.equal(r.code, 0, r.err);
  assert.match(r.out, /^2 of \d+ reports since \d{4}-\d{2}-\d{2}/);
  assert.ok(!r.out.includes(ADMIN));
  assert.ok(!r.out.includes("\u001b"), "escape characters from a report are removed");
  assert.equal((r.out.match(/^\d{4}-\d{2}-\d{2} \d{2}:\d{2}  /gm) || []).length, 2);

  const crash = await run(tail, ["--kind", "crash", "--log", "2"]);
  assert.match(crash.out, /CRASH-ONE/);
  assert.match(crash.out, /\| c\n\s+\| d/);
  assert.ok(!crash.out.includes("| a"));

  const j = JSON.parse((await run(tail, ["1", "--json"])).out);
  assert.equal(j.length, 1);
  assert.match(j[0].key, /^diag\//);

  assert.equal((await run(tail, [], null)).code, 1);
  const wrong = await run(tail, [], "wrong-key");
  assert.equal(wrong.code, 1);
  assert.ok(!wrong.err.includes("wrong-key"));
  assert.equal((await run(tail, ["--kind", "weird"])).code, 1);
  assert.equal((await run(tail, ["--since", "yesterday"])).code, 1);
});
