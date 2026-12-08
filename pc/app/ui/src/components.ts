// Pieces shared by the pages: header, keycaps, segmented control, switch, copy button, result row, retention picker.
import { call, reducedMotion } from "./api";
import { duration, fmtNumber, h, icon } from "./ui";
import type { HistoryItem, Page, Retention, Snapshot } from "./types";

export function pageHeader(title: string, subtitle?: string, trailing?: HTMLElement): HTMLElement {
  return h("div", { class: "page-head" }, h("div", null, h("h1", null, title), subtitle ? h("div", { class: "sub" }, subtitle) : null), trailing ?? null);
}

export function keycaps(caps: string[]): HTMLElement {
  return h("div", { class: "keycaps" }, caps.map((c) => h("span", { class: "keycap" }, c)));
}

export function seg<T extends string | boolean>(options: [T, string][], value: T, onChange: (v: T) => void, width?: number): HTMLElement {
  const el = h("div", { class: "seg", role: "radiogroup", style: width ? { width: width + "px" } : undefined });
  for (const [v, label] of options) {
    el.append(h("button", { class: v === value ? "on" : "", role: "radio", "aria-checked": v === value, onclick: () => onChange(v) }, label));
  }
  return el;
}

export function toggle(on: boolean, label: string, onChange: (v: boolean) => void): HTMLElement {
  return h("button", { class: "switch" + (on ? " on" : ""), role: "switch", "aria-checked": on, "aria-label": label, onclick: () => onChange(!on) });
}

/** "Copy" that turns into a green "Copied" tick after the text really reached the clipboard. */
export function copyButton(text: string): HTMLElement {
  let timer: number | undefined;
  const label = h("span", null, "Copy");
  const ico = h("span", { style: { display: "inline-flex" } }, icon("copy"));
  const b = h("button", { class: "pill primary", title: "Copy this text" }, ico, label);
  b.addEventListener("click", async (e) => {
    e.stopPropagation();
    await call("copy_text", { text });
    b.classList.add("done");
    ico.replaceChildren(icon("check"));
    label.textContent = "Copied";
    window.clearTimeout(timer);
    timer = window.setTimeout(() => {
      b.classList.remove("done");
      ico.replaceChildren(icon("copy"));
      label.textContent = "Copy";
    }, 1500);
  });
  return b;
}

const dayFmt = new Intl.DateTimeFormat("en-GB", { weekday: "short", day: "numeric", month: "short" });
const dayYearFmt = new Intl.DateTimeFormat("en-GB", { weekday: "short", day: "numeric", month: "short", year: "numeric" });

function startOfDay(d: Date): number {
  return new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
}

export function dayLabel(d: Date, withYear = false): string {
  const diff = Math.round((startOfDay(new Date()) - startOfDay(d)) / 86400000);
  if (diff === 0) return "Today";
  if (diff === 1) return "Yesterday";
  return (withYear && d.getFullYear() !== new Date().getFullYear() ? dayYearFmt : dayFmt).format(d).replace(",", ",");
}

/** History grouped by calendar day: Today, Yesterday, then the date. `items` newest first. */
export function groupByDay(items: HistoryItem[]): { title: string; items: HistoryItem[] }[] {
  const out: { key: number; title: string; items: HistoryItem[] }[] = [];
  for (const it of items) {
    const d = new Date(it.date);
    const key = startOfDay(d);
    const last = out[out.length - 1];
    if (last && last.key === key) last.items.push(it);
    else out.push({ key, title: dayLabel(d, true), items: [it] });
  }
  return out;
}

/** One dictation result: time, language, mode and the text (two lines, opens on click), with Copy. */
export function resultRow(item: HistoryItem, o: { showDate?: boolean; onDelete?: () => void; hoverActions?: boolean } = {}): HTMLElement {
  const d = new Date(item.date);
  const time = d.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
  const text = h("div", { class: "text" }, item.text);
  const chev = h("span", { class: "chev" }, icon("chevron"));
  chev.style.display = "none";
  const row = h(
    "div",
    { class: "result" + (o.hoverActions ? " hover-acts" : "") },
    h("div", { class: "when" }, h("b", null, time), o.showDate ? h("span", null, dayLabel(d)) : null),
    h(
      "div",
      { class: "mid" },
      h("div", { class: "tags" }, h("span", { class: "tag", title: item.langName ?? "Language not detected" }, item.langTag), h("span", { class: "tag mode" }, item.modeLabel), item.langName ? h("span", { class: "support muted" }, item.langName) : null),
      text,
    ),
    h(
      "div",
      { class: "acts" },
      chev,
      copyButton(item.text),
      o.onDelete ? h("button", { class: "icon-btn danger", title: "Delete this result", "aria-label": "Delete this result", onclick: (e: Event) => { e.stopPropagation(); o.onDelete!(); } }, icon("trash")) : null,
    ),
  );
  row.addEventListener("click", () => {
    if (!row.classList.contains("clickable")) return;
    row.classList.toggle("open");
  });
  // After it is in the page: a result longer than two lines gets the chevron and opens on click.
  requestAnimationFrame(() => {
    if (text.scrollHeight > text.clientHeight + 1) {
      row.classList.add("clickable");
      chev.style.display = "";
    }
  });
  return row;
}

let pendingRetention: Retention | null = null;

/** The "Keep results" menu. A switch to a shorter period that would delete results first asks, inline. */
export function retentionPicker(snap: Snapshot, rerender: () => void): HTMLElement {
  const cur = snap.retentions.find((r) => r.value === snap.settings.historyRetention)!;
  const sel = h("select", { class: "select", "aria-label": "Keep results" }, snap.retentions.map((r) => h("option", { value: r.value, selected: r.value === cur.value }, r.label))) as HTMLSelectElement;
  sel.addEventListener("change", async () => {
    const r = snap.retentions.find((x) => x.value === sel.value)!;
    const count = snap.deleteCounts[r.value] ?? 0;
    if (r.rank < cur.rank && count > 0) {
      pendingRetention = r.value;
      sel.value = cur.value;
      rerender();
    } else {
      pendingRetention = null;
      await call("set_retention", { value: r.value });
    }
  });
  const box = h("div", { class: "retention" }, sel);
  if (pendingRetention && pendingRetention !== cur.value) {
    const r = snap.retentions.find((x) => x.value === pendingRetention)!;
    const n = snap.deleteCounts[r.value] ?? 0;
    const s = n === 1 ? "result" : "results";
    const msg = r.value === "memoryOnly" ? `This deletes the saved copy of ${n} ${s}` : `This deletes ${n} ${s} older than ${r.days} days`;
    box.append(
      h(
        "div",
        { class: "confirm", style: { flexDirection: "column", alignItems: "flex-end", gap: "6px" } },
        h("span", { class: "support semibold" }, msg),
        h(
          "div",
          { class: "row", style: { gap: "8px" } },
          h("button", { class: "pill", onclick: () => { pendingRetention = null; rerender(); } }, "Cancel"),
          h("button", { class: "pill filled danger", onclick: async () => { const v = pendingRetention!; pendingRetention = null; await call("set_retention", { value: v }); } }, "Delete"),
        ),
      ),
    );
  }
  return box;
}

/** A number that rolls into place (skipped with reduced motion). `from` is what the card showed before. */
export function countUp(el: HTMLElement, from: number, to: number, decimals = 0): void {
  if (reducedMotion() || from === to) {
    el.textContent = fmtNumber(to, decimals);
    return;
  }
  const t0 = performance.now() + 120;
  const dur = 600;
  const step = (now: number) => {
    const p = Math.min(1, Math.max(0, (now - t0) / dur));
    const e = 1 - Math.pow(1 - p, 3);
    el.textContent = fmtNumber(from + (to - from) * e, decimals);
    if (p < 1) requestAnimationFrame(step);
  };
  el.textContent = fmtNumber(from, decimals);
  requestAnimationFrame(step);
}

export const shown: Record<string, number> = {};

export function statNumber(id: string, value: number, decimals: number, big = true): HTMLElement {
  const el = h(big ? "b" : "b", { "data-stat": id });
  const from = shown[id] ?? 0;
  shown[id] = value;
  countUp(el, from, value, decimals);
  return el;
}

export function gotoPage(p: Page): void {
  window.dispatchEvent(new CustomEvent("jsi-goto", { detail: p }));
}

export { duration };
