// JustSayIt beta on Cloudflare Workers: the site and the Mac DMG, behind an invite code unless the PUBLIC var is "1".
// Secrets: INVITE_CODES (comma separated), COOKIE_SECRET, UPDATE_KEY (the key in the app's feed URL). Var: DMG_NAME.
// Paid unlock (src/pay.js, public routes): STRIPE_SECRET_KEY, STRIPE_PRICE_BYOK, STRIPE_PRICE_CLOUD_YEAR, STRIPE_PRICE_CLOUD_MONTH,
// STRIPE_WEBHOOK_SECRET, LICENSE_SIGNING_KEY. JustSayIt Cloud (src/cloud.js, POST /cloud/dictate): GROQ_API_KEY + the CLOUD_KV namespace.
// Improvement Program (src/improve.js, /improve/*, invite only): IMPROVE_CODES, IMPROVE_SECRET, IMPROVE_ADMIN_KEY + the IMPROVE R2 bucket.
// Crash and error reports (src/diag.js, POST /diag/report, public on purpose; GET /improve/admin/diag for the review tool): same IMPROVE bucket, secret and admin key.
import { gatePage, BETA_SNIPPET } from "./page.js";
import { handlePay, isPayPath } from "./pay.js";
import { handleCloud, isCloudPath } from "./cloud.js";
import { handleImprove, isImprovePath } from "./improve.js";
import { handleDiag, isDiagPath } from "./diag.js";

const COOKIE = "jsi_invite";
const MAX_AGE = 60 * 60 * 24 * 30;
const enc = new TextEncoder();
const esc = (s) => s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const codes = (env) => new Set((env.INVITE_CODES || "").split(",").map((c) => c.trim().toLowerCase()).filter(Boolean));

async function hmac(env, msg) {
  const key = await crypto.subtle.importKey("raw", enc.encode(env.COOKIE_SECRET), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return [...new Uint8Array(await crypto.subtle.sign("HMAC", key, enc.encode(msg)))].map((b) => b.toString(16).padStart(2, "0")).join("");
}
async function sign(env, code) {
  const exp = Math.floor(Date.now() / 1000) + MAX_AGE;
  return `${code}|${exp}|${await hmac(env, `${code}|${exp}`)}`;
}
async function authed(req, env) {
  const m = (req.headers.get("Cookie") || "").match(new RegExp(`(?:^|;\\s*)${COOKIE}=([^;]+)`));
  if (!m) return null;
  const [code, exp, tag] = decodeURIComponent(m[1]).split("|");
  if (!tag || Number(exp) < Date.now() / 1000 || !codes(env).has(code)) return null;
  const good = await hmac(env, `${code}|${exp}`);
  return good.length === tag.length && crypto.subtle.timingSafeEqual
    ? (crypto.subtle.timingSafeEqual(enc.encode(good), enc.encode(tag)) ? code : null)
    : good === tag ? code : null;
}
const html = (body, status = 200, extra = {}) =>
  new Response(body, { status, headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store", "X-Robots-Tag": "noindex, nofollow", ...extra } });

// ---- in-app updates (Sparkle). The app cannot show an invite page, so its feed URL carries ?k=<UPDATE_KEY>
// (a valid invite cookie also works, for checking by hand in a browser). A wrong or missing key gets a plain 404.
// build.sh copies beta/updates/* to public/_updates/. The key is never logged.
const sha256 = async (s) => new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(s)));
async function updateKeyOk(env, k) {
  if (!env.UPDATE_KEY || !k) return false;
  const [a, b] = await Promise.all([sha256(k), sha256(env.UPDATE_KEY)]);   // equal length, compared in constant time
  return crypto.subtle.timingSafeEqual(a, b);
}
const notFound = () => new Response("Not found", { status: 404, headers: { "Cache-Control": "no-store", "X-Robots-Tag": "noindex, nofollow" } });
const UPDATE_FILE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,100}$/;
async function handleUpdates(req, env, url, ip) {
  if (req.method !== "GET" && req.method !== "HEAD") return notFound();
  const file = url.pathname.slice("/updates/".length);
  if (!UPDATE_FILE.test(file)) return notFound();
  const k = url.searchParams.get("k") || "";
  const viaKey = await updateKeyOk(env, k);
  const viaCookie = !viaKey && (await authed(req, env)) !== null;
  if (!viaKey && !viaCookie) return notFound();
  const via = viaKey ? "key" : "cookie";
  const ua = (req.headers.get("User-Agent") || "").slice(0, 120);
  const asset = await env.ASSETS.fetch(new Request(new URL(`/_updates/${file}`, url), { method: "GET" }));
  if (!asset.ok) return notFound();
  const headers = { "X-Robots-Tag": "noindex, nofollow" };
  if (file === "appcast.xml") {
    console.log(JSON.stringify({ event: "update_check", via, ip, ua }));
    // every enclosure URL carries the same ?k= so the download passes the same gate
    const kq = viaKey ? `${encodeURIComponent(k)}` : "";
    const xml = (await asset.text()).replace(/(<enclosure\b[^>]*?\burl=")([^"]*)(")/g, (m, a, u, c) =>
      kq ? `${a}${u}${u.includes("?") ? "&amp;" : "?"}k=${kq}${c}` : m);
    return new Response(req.method === "HEAD" ? null : xml, { headers: { ...headers, "Content-Type": "application/xml; charset=utf-8", "Cache-Control": "no-store" } });
  }
  console.log(JSON.stringify({ event: "update_download", via, file, ip, ua }));
  const type = file.endsWith(".zip") ? "application/zip" : file.endsWith(".xml") ? "application/xml" : file.endsWith(".html") ? "text/html; charset=utf-8" : "application/octet-stream";
  return new Response(req.method === "HEAD" ? null : asset.body, { headers: { ...headers, "Content-Type": type, "Cache-Control": "no-store", ...(asset.headers.get("Content-Length") ? { "Content-Length": asset.headers.get("Content-Length") } : {}) } });
}

const gate = (err = "") => html(gatePage(err ? `<p class="err">${esc(err)}</p>` : ""));

export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    const ip = req.headers.get("CF-Connecting-IP") || "";
    const path = url.pathname;
    if (path === "/robots.txt") return new Response("User-agent: *\nDisallow: /\n");
    if (path === "/favicon.svg" || path === "/apple-touch-icon.png") return env.ASSETS.fetch(req);
    if (path === "/news.json") {   // the release news (site/news.json): public on purpose, before the invite gate, so the Mac app and the site can always read it
      const res = await env.ASSETS.fetch(req);
      const out = new Response(res.body, res);
      out.headers.set("Content-Type", "application/json; charset=utf-8");
      out.headers.set("Cache-Control", "public, max-age=300");
      out.headers.set("X-Robots-Tag", "noindex, nofollow");
      return out;
    }

    if (path.startsWith("/updates/")) return handleUpdates(req, env, url, ip);
    if (path.startsWith("/_updates/")) return notFound();   // only reachable through /updates/ (key check)
    if (isPayPath(path)) return handlePay(req, env, url);   // buy / licence / webhook: public on purpose, before the invite gate
    if (isCloudPath(path)) return handleCloud(req, env, url);   // JustSayIt Cloud: its own licence check, no invite cookie
    if (isDiagPath(path)) return handleDiag(req, env, url);   // crash and error reports: public, before the invite gate (must come before /improve/*)
    if (isImprovePath(path)) return handleImprove(req, env, url);   // Improvement Program: its own invite code + token, no invite cookie

    if (path === "/invite" && req.method === "POST") {
      const form = await req.formData().catch(() => null);
      const code = String(form?.get("code") || "").trim().toLowerCase().slice(0, 100);
      if (!codes(env).has(code)) {
        console.log(JSON.stringify({ event: "bad_invite", ip }));
        return gate("That code isn't valid.");
      }
      console.log(JSON.stringify({ event: "invite", code, ip }));
      return new Response(null, { status: 303, headers: {
        Location: "/",
        "Set-Cookie": `${COOKIE}=${encodeURIComponent(await sign(env, code))}; Max-Age=${MAX_AGE}; Path=/; HttpOnly; Secure; SameSite=Lax`,
      } });
    }

    // PUBLIC=1 (wrangler var): no invite needed; a signed invite cookie still records which code a visitor used.
    const code = (await authed(req, env)) || (env.PUBLIC === "1" ? "public" : null);
    if (!code) return gate();

    if (path === "/download") {
      console.log(JSON.stringify({ event: "download", code, ip }));
      const file = await env.ASSETS.fetch(new Request(new URL(`/_files/${env.DMG_NAME}`, url)));
      if (!file.ok) return new Response("Not found", { status: 404 });
      return new Response(file.body, { headers: {
        "Content-Type": "application/x-apple-diskimage",
        "Content-Disposition": `attachment; filename="${env.DMG_NAME}"`,
        "X-Robots-Tag": "noindex, nofollow",
      } });
    }
    if (path === "/download/windows" && env.WIN_NAME) {
      console.log(JSON.stringify({ event: "download_windows", code, ip }));
      const file = await env.ASSETS.fetch(new Request(new URL(`/_files/${env.WIN_NAME}`, url)));
      if (!file.ok) return new Response("Not found", { status: 404 });
      return new Response(file.body, { headers: {
        "Content-Type": "application/vnd.microsoft.portable-executable",
        "Content-Disposition": `attachment; filename="${env.WIN_NAME}"`,
        "X-Robots-Tag": "noindex, nofollow",
      } });
    }
    if (path.startsWith("/_files/")) return new Response("Not found", { status: 404 });

    if (path === "/" || path === "/index.html") {
      const page = await (await env.ASSETS.fetch(new Request(new URL("/index.html", url)))).text();
      return html(page.replace("<head>", '<head><meta name="robots" content="noindex,nofollow">').replace("<html", env.CLOUD_OPEN === "1" ? '<html data-cloud="1"' : "<html").replace("</body>", BETA_SNIPPET + "</body>"));
    }
    const res = await env.ASSETS.fetch(req);
    const out = new Response(res.body, res);
    out.headers.set("X-Robots-Tag", "noindex, nofollow");
    return out;
  },
};
