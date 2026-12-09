#!/usr/bin/env node
// Kenny's review tool for the JustSayIt Improvement Program. Local only.
//
//   apivault run --only IMPROVE_ADMIN_KEY -- node tools/improve-review.mjs [--since 2026-12-01] [--participant p_x]
//
// 1. Downloads items you do not have yet to ~/JustSayIt-Improve/<participant>/<date>/<id>.json (+ .m4a).
// 2. Removes local copies of anything a participant has deleted or left (they were promised deletion). --no-prune skips this.
//    Items people correct later are downloaded again (their .json changed on the server).
// 3. Builds ~/JustSayIt-Improve/review.html: one card per item with audio, raw-vs-final diff, the participant's own correction
//    (correctText) with a final-vs-correct diff, a mistake tag (pre-filled from the participant's own tag) and a note.
//    Tags and notes live in the browser (localStorage); "Export JSON" saves them.
// 4. Also downloads the crash and error reports (src/diag.js) you do not have yet to ~/JustSayIt-Improve/diag/<date>/<kind>-<id>.json
//    and shows them in the page's "Reports" tab (newest first; filters for kind, version and OS; each log opens on a click).
//    Local report copies older than 180 days are removed. --no-reports skips all of this. (`tools/diag-tail.mjs` prints the latest ones.)
//
// Options: --since YYYY-MM-DD, --participant p_..., --no-prune, --no-download, --no-reports, --dir <folder> (default ~/JustSayIt-Improve),
//          --base <url> (or env IMPROVE_BASE; default https://justsayit-beta.justsayit.workers.dev).
// Never writes inside the repo, never prints item text, and the admin key is only sent as a Bearer header.
import { mkdir, writeFile, readFile, readdir, rm, stat } from "node:fs/promises";
import { homedir } from "node:os";
import { join, resolve, sep, dirname } from "node:path";
import { fileURLToPath } from "node:url";

// The review page: self-contained, and all item text goes in with textContent, never as HTML. No backticks or dollar-brace inside.
const PAGE = String.raw`<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>JustSayIt Improvement review</title>
<style>
:root{--ink:#14213d;--mut:#5b6785;--line:#dfe4ef;--bg:#f5f7fb;--card:#fff;--blue:#2563eb;--red:#c2410c;--redbg:#ffe4d6;--grn:#166534;--grnbg:#d9f5e1}
*{box-sizing:border-box}body{margin:0;font:15px/1.55 -apple-system,BlinkMacSystemFont,"Segoe UI","PingFang HK",sans-serif;background:var(--bg);color:var(--ink)}
header{position:sticky;top:0;z-index:5;background:rgba(245,247,251,.96);backdrop-filter:blur(8px);border-bottom:1px solid var(--line);padding:12px 20px;display:flex;flex-wrap:wrap;gap:10px 14px;align-items:center}
header h1{font-size:16px;margin:0 8px 0 0}
label{font-size:12px;color:var(--mut);display:flex;flex-direction:column;gap:2px}
select,input,textarea,button{font:inherit;color:inherit}
select,input[type=date],input[type=search]{padding:5px 8px;border:1px solid var(--line);border-radius:8px;background:#fff}
button{padding:7px 12px;border:1px solid var(--line);border-radius:8px;background:#fff;cursor:pointer}
button.p{background:var(--blue);border-color:var(--blue);color:#fff}
#count{margin-left:auto;color:var(--mut);font-size:13px}
main{max-width:980px;margin:18px auto 60px;padding:0 16px;display:grid;gap:14px}
.card{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:14px 16px;display:grid;gap:10px}
.meta{display:flex;flex-wrap:wrap;gap:6px 14px;font-size:12px;color:var(--mut)}
.chip{background:#eef2fb;border-radius:999px;padding:1px 9px}
.cols{display:grid;grid-template-columns:1fr 1fr;gap:12px}
@media(max-width:700px){.cols{grid-template-columns:1fr}}
.col h4{margin:0 0 4px;font-size:12px;text-transform:uppercase;letter-spacing:.06em;color:var(--mut)}
.txt{white-space:pre-wrap;word-break:break-word;border:1px solid var(--line);border-radius:10px;padding:8px 10px;background:#fcfdff;max-height:260px;overflow:auto}
.del{background:var(--redbg);color:var(--red);text-decoration:line-through;border-radius:3px}
.ins{background:var(--grnbg);color:var(--grn);border-radius:3px}
audio{width:100%;height:36px}
.row{display:flex;flex-wrap:wrap;gap:8px;align-items:flex-start}
.row textarea{flex:1;min-width:220px;min-height:38px;padding:6px 8px;border:1px solid var(--line);border-radius:8px;resize:vertical}
.tag.on{background:var(--ink);border-color:var(--ink);color:#fff}
.tag[data-t=OK].on{background:var(--grn);border-color:var(--grn)}
.usernote{font-size:13px;color:var(--mut)}
#empty,.empty{text-align:center;color:var(--mut);padding:60px 0}
[hidden]{display:none!important}
.fl{display:contents}
.tabs{display:flex;gap:4px;background:#e8ecf5;border-radius:10px;padding:3px}
.tabs button{border:0;background:transparent;padding:5px 12px}
.tabs button.on{background:#fff;box-shadow:0 1px 2px rgba(20,33,61,.12);font-weight:600}
.k-crash{background:var(--redbg);color:var(--red)}.k-error{background:#fff1c9;color:#8a5a00}.k-user{background:#e0ecff;color:#1d4ed8}
.msg{white-space:pre-wrap;word-break:break-word}
details summary{cursor:pointer;color:var(--blue);font-size:13px}
pre.log{margin:8px 0 0;max-height:420px;overflow:auto;white-space:pre-wrap;word-break:break-word;font:12px/1.5 ui-monospace,SFMono-Regular,Menlo,monospace;background:#fcfdff;border:1px solid var(--line);border-radius:10px;padding:8px 10px}
</style></head><body>
<header>
  <h1>Improvement review</h1>
  <div class="tabs"><button id="tabItems" class="on">Items</button><button id="tabReports">Reports</button></div>
  <div class="fl" id="itemBar">
    <label>Participant<select id="fp"></select></label>
    <label>From<input type="date" id="fd"></label>
    <label>To<input type="date" id="ft"></label>
    <label>Tag<select id="fg"></select></label>
    <label>Search<input type="search" id="fq" placeholder="text"></label>
    <button id="exp" class="p">Export JSON</button>
    <span id="count"></span>
  </div>
  <div class="fl" id="repBar" hidden>
    <label>Kind<select id="rk"></select></label>
    <label>Version<select id="rv"></select></label>
    <label>macOS<select id="ro"></select></label>
    <label>Search<input type="search" id="rq" placeholder="message or log"></label>
    <span id="rcount" style="margin-left:auto;color:var(--mut);font-size:13px"></span>
  </div>
</header>
<main id="list"></main>
<main id="rlist" hidden></main>
<script>
var DATA=/*DATA*/null;
var TAGS=["wrong word","missed word","extra word","punctuation","language","OK","other"];
var MISTAKE={wrong_word:"wrong word",missed_word:"missed word",extra_word:"extra word",punctuation:"punctuation",language:"language",ok:"OK",other:"other"};
var LS="jsi-improve-review-v1";
var store={};try{store=JSON.parse(localStorage.getItem(LS)||"{}")}catch(e){}
function save(){try{localStorage.setItem(LS,JSON.stringify(store))}catch(e){}}
function el(t,c,x){var e=document.createElement(t);if(c)e.className=c;if(x!=null)e.textContent=x;return e}
var items=DATA.items,LIMIT=150,shown=LIMIT;

// token diff: latin words, runs of spaces, or single characters (so Chinese is compared per character)
function tok(s){return s.match(/[A-Za-z0-9_'À-ɏ]+|\s+|[\s\S]/g)||[]}
function diff(a,b){
  var A=tok(a),B=tok(b),pre=0;
  while(pre<A.length&&pre<B.length&&A[pre]===B[pre])pre++;
  var suf=0;
  while(suf<A.length-pre&&suf<B.length-pre&&A[A.length-1-suf]===B[B.length-1-suf])suf++;
  var a2=A.slice(pre,A.length-suf),b2=B.slice(pre,B.length-suf),ops=[];
  function push(k,v){var l=ops[ops.length-1];if(l&&l[0]===k)l[1]+=v;else ops.push([k,v])}
  for(var i=0;i<pre;i++)push("=",A[i]);
  if(a2.length*b2.length>4000000){push("-",a2.join(""));push("+",b2.join(""))}
  else{
    var n=a2.length,m=b2.length,L=[],x,y;
    for(x=0;x<=n;x++){L.push(new Uint16Array(m+1))}
    for(x=n-1;x>=0;x--)for(y=m-1;y>=0;y--)L[x][y]=a2[x]===b2[y]?L[x+1][y+1]+1:Math.max(L[x+1][y],L[x][y+1]);
    x=0;y=0;
    while(x<n&&y<m){
      if(a2[x]===b2[y]){push("=",a2[x]);x++;y++}
      else if(L[x+1][y]>=L[x][y+1]){push("-",a2[x]);x++}
      else{push("+",b2[y]);y++}
    }
    while(x<n){push("-",a2[x++])}
    while(y<m){push("+",b2[y++])}
  }
  for(var j=suf;j>0;j--)push("=",A[A.length-j]);
  return ops;
}
function box(ops,keep,cls){var d=el("div","txt");ops.forEach(function(o){if(o[0]==="=")d.appendChild(document.createTextNode(o[1]));else if(o[0]===keep){d.appendChild(el("span",cls,o[1]))}});return d}

function card(it){
  var st=store[it.id]||(store[it.id]={tag:"",note:""});
  var pre=MISTAKE[it.mistake];   // the participant's own tag fills in until the reviewer picks or clears one
  if(pre&&!st.tag&&!st.touched)st.tag=pre;
  var c=el("div","card");
  var m=el("div","meta");
  [it.participant,(it.date||"").replace("T"," ").slice(0,16),it.lang||"-",it.mode||"-",it.engine,"v"+(it.appVersion||"?"),(it.speechSeconds||0).toFixed(1)+"s"].forEach(function(t,i){m.appendChild(el("span",i>=2&&i<=4?"chip":"",t))});
  if(it.correctLang)m.appendChild(el("span","chip","correct: "+it.correctLang));
  c.appendChild(m);
  if(it.audio){var a=el("audio");a.controls=true;a.preload="none";a.src=it.audio.split("/").map(encodeURIComponent).join("/");c.appendChild(a)}
  else c.appendChild(el("div","usernote","No audio for this item."));
  var ops=diff(it.rawText||"",it.finalText||""),cols=el("div","cols"),l=el("div","col"),r=el("div","col");
  l.appendChild(el("h4",null,"Raw (what the engine heard)"));l.appendChild(box(ops,"-","del"));
  r.appendChild(el("h4",null,"Final (what was typed)"));r.appendChild(box(ops,"+","ins"));
  cols.appendChild(l);cols.appendChild(r);c.appendChild(cols);
  if(it.correctText){
    var cops=diff(it.finalText||"",it.correctText),ccols=el("div","cols"),fl=el("div","col"),cr=el("div","col");
    fl.appendChild(el("h4",null,"Final vs correct (what was typed)"));fl.appendChild(box(cops,"-","del"));
    cr.appendChild(el("h4",null,"Correct (what it really was)"));cr.appendChild(box(cops,"+","ins"));
    ccols.appendChild(fl);ccols.appendChild(cr);c.appendChild(ccols);
  }
  if(it.note)c.appendChild(el("div","usernote","Participant note: "+it.note));
  var row=el("div","row");
  TAGS.forEach(function(t){
    var b=el("button","tag"+(st.tag===t?" on":""),t);b.dataset.t=t;
    b.onclick=function(){st.tag=st.tag===t?"":t;st.touched=true;save();Array.prototype.forEach.call(row.querySelectorAll(".tag"),function(x){x.classList.toggle("on",x.dataset.t===st.tag)});if(fg.value)apply(true)};
    row.appendChild(b)});
  var ta=el("textarea");ta.placeholder="Notes";ta.value=st.note||"";
  ta.oninput=function(){st.note=ta.value;save()};
  row.appendChild(ta);c.appendChild(row);
  return c;
}

var fp=document.getElementById("fp"),fd=document.getElementById("fd"),ft=document.getElementById("ft"),fg=document.getElementById("fg"),fq=document.getElementById("fq"),list=document.getElementById("list"),count=document.getElementById("count");
function fill(sel,vals){vals.forEach(function(v){var o=el("option",null,v[1]);o.value=v[0];sel.appendChild(o)})}
var people=[];items.forEach(function(i){if(people.indexOf(i.participant)<0)people.push(i.participant)});
fill(fp,[["","All"]].concat(people.map(function(p){return[p,p]})));
fill(fg,[["","All"],["_none","Untagged"]].concat(TAGS.map(function(t){return[t,t]})));
function matches(it){
  if(fp.value&&it.participant!==fp.value)return false;
  var d=(it.day||"");if(fd.value&&d<fd.value)return false;if(ft.value&&d>ft.value)return false;
  var t=(store[it.id]||{}).tag||"";
  if(fg.value==="_none"){if(t!=="")return false}else if(fg.value&&t!==fg.value)return false;
  var q=fq.value.trim().toLowerCase();
  if(q&&((it.rawText||"")+" "+(it.finalText||"")+" "+(it.correctText||"")+" "+((store[it.id]||{}).note||"")).toLowerCase().indexOf(q)<0)return false;
  return true;
}
function apply(keep){
  if(!keep)shown=LIMIT;
  var f=items.filter(matches);list.textContent="";
  f.slice(0,shown).forEach(function(i){list.appendChild(card(i))});
  if(f.length>shown){var b=el("button",null,"Show more ("+(f.length-shown)+" left)");b.onclick=function(){shown+=LIMIT;apply(true)};list.appendChild(b)}
  if(!f.length){var e=el("div",null,items.length?"Nothing matches these filters.":"No items yet. Run the tool to download some.");e.id="empty";list.appendChild(e)}
  count.textContent=f.length+" of "+items.length+" items";
}
[fp,fd,ft,fg].forEach(function(e){e.onchange=function(){apply()}});fq.oninput=function(){apply()};
document.getElementById("exp").onclick=function(){
  var out=items.filter(function(i){var s=store[i.id];return s&&(s.tag||s.note)}).map(function(i){var s=store[i.id];return{id:i.id,participant:i.participant,date:i.date,lang:i.lang,mode:i.mode,engine:i.engine,tag:s.tag,note:s.note,rawText:i.rawText,finalText:i.finalText,correctText:i.correctText,correctLang:i.correctLang,mistake:i.mistake}});
  var a=el("a");a.href=URL.createObjectURL(new Blob([JSON.stringify(out,null,2)],{type:"application/json"}));a.download="improve-review-"+new Date().toISOString().slice(0,10)+".json";document.body.appendChild(a);a.click();a.remove();
};
apply();

// ---- Reports tab: crash and error reports, newest first
var reports=DATA.reports||[],RLIMIT=100,rshown=RLIMIT;
var rk=document.getElementById("rk"),rv=document.getElementById("rv"),ro=document.getElementById("ro"),rq=document.getElementById("rq"),rlist=document.getElementById("rlist"),rcount=document.getElementById("rcount");
function uniq(f){var o=[];reports.forEach(function(r){var v=f(r);if(v&&o.indexOf(v)<0)o.push(v)});return o.sort()}
fill(rk,[["","All"],["crash","crash"],["error","error"],["user","user"]]);
fill(rv,[["","All"]].concat(uniq(function(r){return r.appVersion}).reverse().map(function(v){return[v,v]})));
fill(ro,[["","All"]].concat(uniq(function(r){return r.os}).map(function(v){return[v,v]})));
function rmatches(r){
  if(rk.value&&r.kind!==rk.value)return false;
  if(rv.value&&r.appVersion!==rv.value)return false;
  if(ro.value&&r.os!==ro.value)return false;
  var q=rq.value.trim().toLowerCase();
  if(q&&((r.message||"")+" "+(r.log||"")+" "+(r.domain||"")+" "+(r.code||"")).toLowerCase().indexOf(q)<0)return false;
  return true;
}
function rcard(r){
  var c=el("div","card"),m=el("div","meta");
  m.appendChild(el("span","chip k-"+r.kind,r.kind));
  [(r.at||r.receivedAt||"").replace("T"," ").slice(0,16),"v"+(r.appVersion||"?"),r.os,r.model,r.plan,r.area,r.participant||"not a participant"].forEach(function(t){if(t)m.appendChild(el("span",null,t))});
  c.appendChild(m);
  c.appendChild(el("div","msg",r.message||"(no message)"));
  if(r.domain||r.code)c.appendChild(el("div","usernote","Error: "+[r.domain,r.code].filter(Boolean).join(" ")));
  if(r.email)c.appendChild(el("div","usernote","Email given: "+r.email));
  var lines=(r.log||"").split("\n").filter(Boolean).length;
  if(lines){
    var d=el("details"),pre=null;d.appendChild(el("summary",null,"Log ("+lines+" lines)"));
    d.addEventListener("toggle",function(){if(d.open&&!pre){pre=el("pre","log");pre.textContent=r.log;d.appendChild(pre)}});
    c.appendChild(d);
  }
  return c;
}
function rapply(keep){
  if(!keep)rshown=RLIMIT;
  var f=reports.filter(rmatches);rlist.textContent="";
  f.slice(0,rshown).forEach(function(r){rlist.appendChild(rcard(r))});
  if(f.length>rshown){var b=el("button",null,"Show more ("+(f.length-rshown)+" left)");b.onclick=function(){rshown+=RLIMIT;rapply(true)};rlist.appendChild(b)}
  if(!f.length)rlist.appendChild(el("div","empty",reports.length?"Nothing matches these filters.":"No reports yet."));
  rcount.textContent=f.length+" of "+reports.length+" reports";
}
[rk,rv,ro].forEach(function(e){e.onchange=function(){rapply()}});rq.oninput=function(){rapply()};
var tabI=document.getElementById("tabItems"),tabR=document.getElementById("tabReports");
function tab(name){
  var r=name==="reports";
  tabI.classList.toggle("on",!r);tabR.classList.toggle("on",r);
  document.getElementById("itemBar").hidden=r;document.getElementById("list").hidden=r;
  document.getElementById("repBar").hidden=!r;rlist.hidden=!r;
  if(r)rapply();
  try{history.replaceState(null,"",r?"#reports":"#items")}catch(e){}
}
tabI.onclick=function(){tab("items")};tabR.onclick=function(){tab("reports")};
tabR.textContent="Reports ("+reports.length+")";
if(location.hash==="#reports")tab("reports");
</script></body></html>
`;

const args = process.argv.slice(2);
const opt = (name) => { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : undefined; };
const flag = (name) => args.includes(name);
const KEY = process.env.IMPROVE_ADMIN_KEY;
const BASE = (opt("--base") || process.env.IMPROVE_BASE || "https://justsayit-beta.justsayit.workers.dev").replace(/\/+$/, "");
const DIR = resolve((opt("--dir") || join(homedir(), "JustSayIt-Improve")).replace(/^~(?=$|\/)/, homedir()));
const since = opt("--since");
const only = opt("--participant");
const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), "..", "..", "..");

if (!KEY) { console.error("IMPROVE_ADMIN_KEY is not set. Run it as: apivault run --only IMPROVE_ADMIN_KEY -- node tools/improve-review.mjs"); process.exit(1); }
if (DIR === repoRoot || DIR.startsWith(repoRoot + sep)) { console.error(`Refusing to write inside the repo (${DIR}). Use a folder outside it.`); process.exit(1); }
if (since && !/^\d{4}-\d{2}-\d{2}$/.test(since)) { console.error("--since must look like 2026-12-01"); process.exit(1); }
if (only && !/^p_[A-Z2-7]{16}$/.test(only)) { console.error("--participant must look like p_ABCDEFGHIJKLMNOP"); process.exit(1); }

const api = async (path) => {
  const res = await fetch(BASE + path, { headers: { Authorization: `Bearer ${KEY}` } });
  if (res.status === 404) throw new Error(`${path.split("?")[0]}: 404 (wrong admin key, or the program is not deployed yet)`);
  if (!res.ok) throw new Error(`${path.split("?")[0]}: HTTP ${res.status}`);
  return res;
};
const exists = (p) => stat(p).then(() => true, () => false);
const parseKey = (o) => { const m = /^items\/(p_[A-Z2-7]{16})\/(\d{4}-\d{2}-\d{2})\/([0-9a-f-]{36})\.(json|m4a)$/.exec(o.key); return m && { participant: m[1], date: m[2], id: m[3], ext: m[4], key: o.key, size: o.size, uploaded: Date.parse(o.uploaded) || 0 }; };

// ---- 1. what the server has
const participants = (await (await api("/improve/admin/participants")).json()).participants;
const serverIds = new Set(participants.map((p) => p.id));
const remote = [];
for (let cursor = null, first = true; first || cursor; first = false) {
  const q = new URLSearchParams();
  if (only) q.set("participant", only);
  if (cursor) q.set("cursor", cursor);
  const page = await (await api(`/improve/admin/list?${q}`)).json();
  for (const o of page.items) { const k = parseKey(o); if (k) remote.push(k); }
  cursor = page.cursor;
}
console.log(`Server: ${participants.length} participants, ${remote.filter((k) => k.ext === "json").length} items${only ? ` for ${only}` : ""}.`);

// ---- 2. download what is new
await mkdir(DIR, { recursive: true });
let downloaded = 0, updated = 0;
if (!flag("--no-download")) {
  for (const k of remote) {
    if (since && k.date < since) continue;
    const file = join(DIR, k.participant, k.date, `${k.id}.${k.ext}`);
    let isUpdate = false;
    if (await exists(file)) {
      // audio never changes; a .json changes when the participant adds or edits a correction later
      if (k.ext !== "json") continue;
      const local = await stat(file);
      if (local.size === k.size && !(k.uploaded > local.mtimeMs)) continue;
      isUpdate = true;
    }
    const res = await api(`/improve/admin/file?key=${encodeURIComponent(k.key)}`);
    await mkdir(dirname(file), { recursive: true });
    await writeFile(file, Buffer.from(await res.arrayBuffer()));
    if (k.ext === "json") { if (isUpdate) updated++; else downloaded++; }
  }
}
console.log(`Downloaded ${downloaded} new items to ${DIR}${updated ? ` (${updated} updated with later corrections)` : ""}`);

// ---- 3. keep our promise: what people deleted or left is deleted here too
if (!flag("--no-prune")) {
  const remoteKeys = new Set(remote.map((k) => k.key));
  const cutoff = new Date(Date.now() - 170 * 86400_000).toISOString().slice(0, 10);   // older items may just have expired (180-day retention)
  let removedItems = 0, removedPeople = 0;
  for (const p of await readdir(DIR, { withFileTypes: true })) {
    if (!p.isDirectory() || !/^p_[A-Z2-7]{16}$/.test(p.name)) continue;
    if (!serverIds.has(p.name)) { await rm(join(DIR, p.name), { recursive: true, force: true }); removedPeople++; continue; }
    if (only && p.name !== only) continue;
    for (const d of await readdir(join(DIR, p.name))) {
      if (d < cutoff) continue;
      for (const f of await readdir(join(DIR, p.name, d))) {
        const m = /^([0-9a-f-]{36})\.(json|m4a)$/.exec(f);
        if (m && !remoteKeys.has(`items/${p.name}/${d}/${f}`)) { await rm(join(DIR, p.name, d, f)); if (m[2] === "json") removedItems++; }
      }
    }
  }
  if (removedItems || removedPeople) console.log(`Removed local copies of ${removedItems} deleted items and ${removedPeople} participants who left.`);
}

// ---- 3b. crash and error reports (diag/): new ones are downloaded, local copies older than 180 days are removed
const DIAG_KEY = /^diag\/(\d{4}-\d{2}-\d{2})\/(crash|error|user)-([0-9a-f-]{36})\.json$/;
const DIAG_DIR = join(DIR, "diag");
let reportsNew = 0;
if (!flag("--no-reports")) {
  try {
    const remoteReports = [];
    for (let cursor = null, first = true; first || cursor; first = false) {
      const q = new URLSearchParams();
      if (since) q.set("since", since);
      if (cursor) q.set("cursor", cursor);
      const page = await (await api(`/improve/admin/diag?${q}`)).json();
      for (const o of page.reports) { const m = DIAG_KEY.exec(o.key); if (m) remoteReports.push({ key: o.key, date: m[1], file: `${m[2]}-${m[3]}.json` }); }
      cursor = page.cursor;
    }
    if (!flag("--no-download")) {
      for (const k of remoteReports) {
        const file = join(DIAG_DIR, k.date, k.file);
        if (await exists(file)) continue;
        const res = await api(`/improve/admin/file?key=${encodeURIComponent(k.key)}`);
        await mkdir(dirname(file), { recursive: true });
        await writeFile(file, Buffer.from(await res.arrayBuffer()));
        reportsNew++;
      }
    }
    console.log(`Reports: ${remoteReports.length} on the server, ${reportsNew} new downloaded.`);
  } catch (e) {
    console.log(`Reports skipped: ${e.message}`);
  }
  const reportCutoff = new Date(Date.now() - 180 * 86400_000).toISOString().slice(0, 10);
  if (await exists(DIAG_DIR)) {
    for (const d of await readdir(DIAG_DIR)) if (/^\d{4}-\d{2}-\d{2}$/.test(d) && d < reportCutoff) await rm(join(DIAG_DIR, d), { recursive: true, force: true });
  }
}

// ---- 4. build review.html from everything we hold
const items = [];
for (const p of await readdir(DIR, { withFileTypes: true })) {
  if (!p.isDirectory() || !/^p_[A-Z2-7]{16}$/.test(p.name)) continue;
  for (const d of await readdir(join(DIR, p.name))) {
    for (const f of await readdir(join(DIR, p.name, d))) {
      if (!f.endsWith(".json")) continue;
      try {
        const it = JSON.parse(await readFile(join(DIR, p.name, d, f), "utf8"));
        const audio = it.hasAudio && (await exists(join(DIR, p.name, d, f.replace(/\.json$/, ".m4a"))));
        items.push({ ...it, participant: p.name, day: d, audio: audio ? `${p.name}/${d}/${f.replace(/\.json$/, ".m4a")}` : null });
      } catch { /* skip a damaged file */ }
    }
  }
}
items.sort((a, b) => String(b.date).localeCompare(String(a.date)));
const reports = [];
if (!flag("--no-reports") && (await exists(DIAG_DIR))) {
  for (const d of await readdir(DIAG_DIR)) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(d)) continue;
    for (const f of await readdir(join(DIAG_DIR, d))) {
      if (!/^(crash|error|user)-[0-9a-f-]{36}\.json$/.test(f)) continue;
      try { reports.push(JSON.parse(await readFile(join(DIAG_DIR, d, f), "utf8"))); } catch { /* skip a damaged file */ }
    }
  }
  reports.sort((a, b) => String(b.receivedAt || b.at).localeCompare(String(a.receivedAt || a.at)));
}
const data = JSON.stringify({ items, reports, built: new Date().toISOString() }).replace(/</g, "\\u003c").replace(/\u2028/g, "\\u2028").replace(/\u2029/g, "\\u2029");
await writeFile(join(DIR, "review.html"), PAGE.replace("/*DATA*/null", () => data));
console.log(`Review page: ${join(DIR, "review.html")} (${items.length} items, ${reports.length} reports). Open it in your browser.`);
