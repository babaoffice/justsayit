// Public pages of the paid unlock (no invite gate): the licence page after payment, and a plain notice page.
// Same look as the invite page in page.js.

const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

const shell = (title, inner, script = "") => `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex,nofollow">
<meta name="referrer" content="no-referrer">
<title>${esc(title)}</title><link rel="icon" href="/favicon.svg">
<style>
*{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;background:linear-gradient(160deg,#0B1530,#0F5BFF);color:#fff}
.card{width:min(520px,92vw);background:rgba(255,255,255,.08);border:1px solid rgba(255,255,255,.18);border-radius:24px;padding:32px;backdrop-filter:blur(12px);text-align:center}
img{width:64px;height:64px}h1{font-size:24px;margin:12px 0 4px}p{margin:0 0 20px;color:#C9D6FF}
textarea{width:100%;height:132px;padding:12px 14px;border-radius:14px;border:0;font:12px/1.45 ui-monospace,SFMono-Regular,Menlo,monospace;margin-bottom:14px;resize:none;color:#0B1530}
.btn{display:block;width:100%;padding:14px;border:0;border-radius:999px;background:#fff;color:#0F5BFF;font-weight:700;font-size:16px;cursor:pointer;text-decoration:none;margin-bottom:10px}
.btn.alt{background:rgba(255,255,255,.14);color:#fff}
small{color:#C9D6FF;display:block;margin-top:8px}</style></head><body>${inner}${script}</body></html>`;

/** The licence, a Copy button and "Open in JustSayIt". `licence` is base64url + "." only, so it is safe in a URL. */
export const licencePage = (licence, paidUntil, product = "byok") => shell("JustSayIt · Your licence", `<main class="card"><img src="/favicon.svg" alt="">
<h1>You're unlocked</h1><p>Thank you. This licence unlocks ${product === "cloud" ? "JustSayIt Cloud (and Cloud API and Your server too)" : "Cloud API and Your server"} in JustSayIt${paidUntil ? `, paid until ${esc(new Date(paidUntil * 1000).toISOString().slice(0, 10))}` : ""}. It renews by itself while your subscription runs, and you can cancel any time in Settings &gt; Licence &gt; Manage.</p>
<textarea id="k" readonly spellcheck="false">${esc(licence)}</textarea>
<button class="btn" id="copy" type="button">Copy licence</button>
<a class="btn alt" href="justsayit://license?key=${esc(licence)}">Open in JustSayIt</a>
<small>No app opened? In JustSayIt, go to Settings &gt; Licence &gt; Enter licence and paste it. Keep the licence text somewhere safe.</small></main>`,
`<script>
const k=document.getElementById("k"),b=document.getElementById("copy");
b.onclick=async()=>{try{await navigator.clipboard.writeText(k.value)}catch{k.select();document.execCommand("copy")}b.textContent="Copied";setTimeout(()=>b.textContent="Copy licence",2000)};
k.onclick=()=>k.select();
</script>`);

/** A short notice with an optional button. */
export const noticePage = (title, text, link) => shell(`JustSayIt · ${title}`, `<main class="card"><img src="/favicon.svg" alt="">
<h1>${esc(title)}</h1><p>${esc(text)}</p>${link ? `<a class="btn" href="${esc(link.href)}">${esc(link.label)}</a>` : ""}</main>`);
