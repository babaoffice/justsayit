// The result card: the dictated text, a Copy button, language and mode. It never takes focus (the window is
// WS_EX_NOACTIVATE); Rust places and sizes the window, this page draws the card and tells Rust its height.
import { call, listen } from "./api";
import type { CardEvent } from "./types";
import { h, icon } from "./ui";

const params = new URLSearchParams(location.search);
if (params.get("theme")) document.documentElement.dataset.theme = params.get("theme")!;
if (params.get("bg")) document.body.style.background = params.get("bg") === "dark" ? "#1c2230" : "#cdd6e6"; // preview only: a fake desktop behind the transparent window

const root = document.getElementById("card")!;
let hideTimer: number | undefined;
let hovering = false;
let idleSince = 0;
let expanded = false;
let current: CardEvent | null = null;
let ticker: number | undefined;

function close(): void {
  window.clearInterval(ticker);
  root.classList.add("out");
  window.setTimeout(() => void call("card_hide"), 260);
}

function reportHeight(): void {
  const r = root.getBoundingClientRect();
  void call("card_resize", { height: Math.ceil(r.height) + 48 });
}

function draw(e: CardEvent): void {
  current = e;
  const sticky = e.sticky;
  root.className = "card-win" + (sticky ? " sticky" : "");
  const body = h("div", { class: "body" }, e.text);
  const more = h("button", { class: "more" }, h("span", null, "Show more"), icon("chevron"));
  let copyTimer: number | undefined;
  const copyLabel = h("span", null, "Copy");
  const copyIcon = h("span", { style: { display: "inline-flex" } }, icon("copy"));
  const copy = h("button", { class: "copy" }, copyIcon, copyLabel);
  copy.addEventListener("click", async () => {
    await call("copy_text", { text: e.text });
    copy.classList.add("done");
    copyIcon.replaceChildren(icon("check"));
    copyLabel.textContent = "Copied";
    idleSince = performance.now();
    window.clearTimeout(copyTimer);
    copyTimer = window.setTimeout(() => { copy.classList.remove("done"); copyIcon.replaceChildren(icon("copy")); copyLabel.textContent = "Copy"; }, 1400);
  });
  more.addEventListener("click", () => {
    expanded = !expanded;
    body.className = "body " + (expanded ? "expanded" : "collapsed");
    more.classList.toggle("open", expanded);
    (more.firstChild as HTMLElement).textContent = expanded ? "Show less" : "Show more";
    idleSince = performance.now();
    reportHeight();
  });
  expanded = false;
  root.replaceChildren(
    h("div", { class: "head" }, h("span", { class: "tag" }, e.langTag), h("span", { class: "meta" }, [e.langName, e.modeLabel].filter(Boolean).join(" · ")), h("span", { class: "spacer" }), h("button", { class: "x", title: "Close", "aria-label": "Close", onclick: close }, icon("x"))),
    h("div", { class: "warn" }, icon("warn"), "Not pasted: copy it"),
    body,
    more,
    h("div", { class: "foot" }, copy, h("span", { class: "spacer" }), h("span", { class: "foot-note" }, sticky ? e.reason ?? "" : "Pasted")),
  );
  // Long text: collapsed to about three lines with a fade and "Show more".
  requestAnimationFrame(() => {
    if (body.scrollHeight > 78 + 4) {
      body.classList.add("collapsed");
      more.classList.add("show");
    }
    reportHeight();
    requestAnimationFrame(() => root.classList.add("in"));
  });

  window.clearInterval(ticker);
  idleSince = performance.now();
  if (!sticky) {
    ticker = window.setInterval(() => {
      if (hovering) idleSince = performance.now();
      if (performance.now() - idleSince >= e.autoHideMs) close();
    }, 250);
  }
}

root.addEventListener("mouseenter", () => { hovering = true; });
root.addEventListener("mouseleave", () => { hovering = false; idleSince = performance.now(); });

listen<CardEvent>("card-show", (e) => { window.clearTimeout(hideTimer); draw(e); });
listen<void>("card-hide-anim", () => { if (current) close(); });

// Preview in a browser: ?kind=pasted|sticky&long=1
const kind = params.get("kind");
if (kind) {
  const long = "Hi Mei, the client meeting has moved to Friday at three o'clock. Please send me the updated proposal before then, and thanks for covering for me. I will review the pricing slide tonight and share notes in the morning, then we can talk it over.";
  draw({ text: params.get("long") ? long : "Please send me the launch checklist before Friday.", langTag: "EN", langName: "English", modeLabel: "Written", sticky: kind === "sticky", reason: "No text box is selected", autoHideMs: 4_000_000 });
}
