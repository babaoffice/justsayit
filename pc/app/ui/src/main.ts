// The main window: sidebar + four pages. State lives in Rust; this file asks for a snapshot and draws it.
import { call, listen, reducedMotion } from "./api";
import { renderDictionary } from "./dictionary";
import { renderHistory } from "./history";
import { renderHome } from "./home";
import { leaveSettings, renderSettings } from "./settings";
import type { Page, Snapshot, Status } from "./types";
import { h, icon, logoSvg } from "./ui";

const PAGES: { id: Page; title: string; icon: string }[] = [
  { id: "home", title: "Home", icon: "home" },
  { id: "history", title: "History", icon: "history" },
  { id: "dictionary", title: "Dictionary", icon: "book" },
  { id: "settings", title: "Settings", icon: "gear" },
];

const params = new URLSearchParams(location.search);
if (params.get("theme")) document.documentElement.dataset.theme = params.get("theme")!;

let snap: Snapshot | null = null;
let page: Page = (PAGES.find((p) => p.id === params.get("page"))?.id ?? "home") as Page;
let pageEl: HTMLElement | null = null;
let freshPage = true;
let lastReady: boolean | null = null;

const app = document.getElementById("app")!;
const sidebar = h("nav", { class: "sidebar", "aria-label": "Pages" });
const main = h("main", { class: "main" });
app.append(sidebar, main);

function renderSidebar(): void {
  if (!snap) return;
  const logo = logoSvg(32);
  if (lastReady === false && snap.status.ready && !reducedMotion()) {
    logo.classList.add("blink");
    setTimeout(() => logo.classList.remove("blink"), 500);
  }
  lastReady = snap.status.ready;
  const st = snap.status;
  const cls = st.ready ? "ready" : st.phase === "error" ? "error" : "busy";
  sidebar.replaceChildren(
    h("div", { class: "brand" }, logo, "JustSayIt"),
    h(
      "div",
      { class: "nav" },
      PAGES.map((p) => h("button", { class: "nav-item" + (p.id === page ? " on" : ""), "aria-current": p.id === page ? "page" : null, onclick: () => go(p.id) }, icon(p.icon), p.title)),
    ),
    h("div", { class: "side-spacer" }),
    h("div", { class: "side-foot" }, h("div", { class: "status " + cls }, h("span", { class: "dot" }), h("span", { id: "status-text" }, st.text || "Starting…")), h("div", { class: "version" }, "Version " + snap.version)),
  );
}

function renderPage(): void {
  if (!snap) return;
  const rerender = () => draw(false);
  let el: HTMLElement;
  switch (page) {
    case "home": el = renderHome(snap, () => void refresh()); break;
    case "history": el = renderHistory(snap, rerender); break;
    case "dictionary": el = renderDictionary(snap, rerender); break;
    default: el = renderSettings(snap, rerender);
  }
  const wrapper = h("div", { class: "page" + (freshPage ? "" : " still") }, el);
  main.replaceChildren(wrapper);
  pageEl = wrapper;
}

/** Saves the focused field (by `data-fk`), draws, and puts the focus and caret back. */
function draw(newPage: boolean): void {
  const active = document.activeElement as HTMLInputElement | null;
  const fk = active?.dataset?.fk;
  const sel = fk && typeof active?.selectionStart === "number" ? [active.selectionStart, active.selectionEnd ?? active.selectionStart] : null;
  const scroll = pageEl?.scrollTop ?? 0;
  freshPage = newPage;
  renderSidebar();
  renderPage();
  if (!newPage && pageEl) pageEl.scrollTop = scroll;
  if (fk) {
    const again = document.querySelector<HTMLInputElement>(`[data-fk="${fk}"]`);
    if (again) {
      again.focus();
      if (sel) again.setSelectionRange(sel[0], sel[1]);
    }
  }
}

function go(p: Page): void {
  if (p === page) return;
  if (page === "settings") leaveSettings();
  page = p;
  if (snap) draw(true);
}

async function refresh(): Promise<void> {
  snap = await call<Snapshot>("get_snapshot");
  draw(false);
}

function applyStatus(st: Status): void {
  if (!snap) return;
  const before = snap.status;
  snap.status = st;
  if (before.phase !== st.phase || before.ready !== st.ready) {
    // phase change: the welcome card and the sidebar dot change shape
    draw(false);
    return;
  }
  const t = document.getElementById("status-text");
  if (t) t.textContent = st.text;
  const wt = document.querySelector<HTMLElement>("[data-welcome-text]");
  if (wt) wt.textContent = st.text;
  const bar = document.querySelector<HTMLElement>(".welcome .progress i");
  if (bar) bar.style.width = Math.round(st.progress * 100) + "%";
}

window.addEventListener("jsi-goto", (e) => go((e as CustomEvent<Page>).detail));
listen<void>("state-changed", () => void refresh());
listen<Status>("status-changed", applyStatus);
listen<Page>("open-page", (p) => go(p));
document.addEventListener("keydown", (e) => {
  if (e.ctrlKey && /^[1-4]$/.test(e.key)) go(PAGES[Number(e.key) - 1].id);
});

void refresh().then(() => {
  // page=…&theme=… in the URL (screenshots) opens that page; the window also re-reads on focus so a vocab.txt edited in Notepad shows.
  window.addEventListener("focus", () => void refresh());
});
