export const gatePage = (err) => `<!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex,nofollow">
<title>JustSayIt · Private beta</title><link rel="icon" href="/favicon.svg">
<style>
*{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;font:16px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;background:linear-gradient(160deg,#0B1530,#0F5BFF);color:#fff}
.card{width:min(380px,92vw);background:rgba(255,255,255,.08);border:1px solid rgba(255,255,255,.18);border-radius:24px;padding:32px;backdrop-filter:blur(12px);text-align:center}
img{width:64px;height:64px}h1{font-size:24px;margin:12px 0 4px}p{margin:0 0 20px;color:#C9D6FF}
input{width:100%;padding:14px 16px;border-radius:14px;border:0;font-size:16px;margin-bottom:12px}
button{width:100%;padding:14px;border:0;border-radius:999px;background:#fff;color:#0F5BFF;font-weight:700;font-size:16px;cursor:pointer}
.err{color:#FFB4A8;margin:-4px 0 12px}</style></head><body>
<form class="card" method="post" action="/invite"><img src="/favicon.svg" alt="">
<h1>JustSayIt private beta</h1><p>Enter your invite code to continue.</p>${err}
<input name="code" placeholder="Invite code" autocomplete="off" autocapitalize="off" autofocus required>
<button>Continue</button></form></body></html>`;
export const BETA_SNIPPET = `
<style>
.jsi-beta{position:fixed;left:50%;bottom:16px;transform:translateX(-50%);z-index:9999;display:flex;gap:12px;align-items:center;white-space:nowrap;
background:#101827;color:#fff;padding:8px 8px 8px 18px;border-radius:999px;box-shadow:0 12px 40px rgba(0,0,0,.3);font:500 14px/1.3 -apple-system,sans-serif;max-width:94vw}
.jsi-beta .long{display:inline}@media(max-width:600px){.jsi-beta .long{display:none}}
.jsi-beta a{background:#0F5BFF;color:#fff;text-decoration:none;padding:9px 16px;border-radius:999px;font-weight:700;white-space:nowrap}
.jsi-toast{position:fixed;left:50%;top:20px;transform:translateX(-50%);z-index:10000;background:#101827;color:#fff;padding:12px 18px;border-radius:14px;font:500 14px -apple-system,sans-serif;display:none;max-width:92vw}
.jsi-beta a svg,.btn svg.ic{flex:none}.jsi-beta a{display:inline-flex;align-items:center;gap:8px}.jsi-beta a svg{width:16px;height:16px;fill:currentColor}
@media(max-width:420px){.nav .btn .jsi-b{display:none}}
</style>
<div class="jsi-beta"><span>Beta<span class="long"> · free during beta</span></span><a href="/download"><svg aria-hidden="true"><use href="#b-apple"/></svg>Mac</a><a href="/download/windows"><svg aria-hidden="true"><use href="#b-windows"/></svg>Windows</a></div>
<div class="jsi-toast" id="jsiToast">JustSayIt Cloud isn't open yet. The app is free on Mac and Windows; your own key is US$12 a year.</div>
<script>
(function(){
  var t=document.getElementById('jsiToast');
  function toast(){t.style.display='block';clearTimeout(toast.h);toast.h=setTimeout(function(){t.style.display='none'},3500)}
  var win=/Windows/i.test(navigator.userAgent);
  document.querySelectorAll('a.btn[href="#buy"]').forEach(function(a){a.href=win?'/download/windows':'/download';
    a.innerHTML='<svg class="ic" aria-hidden="true"><use href="'+(win?'#b-windows':'#b-apple')+'"/></svg><span>Download for '+(win?'Windows':'Mac')+'<span class="jsi-b"> (beta)</span></span>';
  });
  document.querySelectorAll('a.btn[href="#byok"]').forEach(function(a){a.href='/buy/byok'});
  var cloudOpen=document.documentElement.getAttribute('data-cloud')==='1';
  function bill(){var m=document.querySelector('[data-bill="m"][aria-pressed="true"]');return m?'monthly':'yearly'}
  document.querySelectorAll('a.btn[href="#cloud"],a.cloud-link[href="#cloud"]').forEach(function(a){a.addEventListener('click',function(e){
    e.preventDefault(); if(cloudOpen){location.href='/buy/cloud?plan='+bill()} else toast();
  })});
  if(cloudOpen){document.querySelectorAll('.plan .badge,.chip').forEach(function(b){if(/coming soon/i.test(b.textContent))b.remove()})}
})();
</script>
`;
