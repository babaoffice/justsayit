import { call } from "./api";
import { groupByDay, pageHeader, resultRow, retentionPicker } from "./components";
import { h, icon } from "./ui";
import type { Snapshot } from "./types";

let query = "";
let confirmingClear = false;

export function renderHistory(snap: Snapshot, rerender: () => void): HTMLElement {
  const q = query.trim().toLowerCase();
  const items = q ? snap.history.filter((i) => i.text.toLowerCase().includes(q)) : snap.history;

  const search = h("div", { class: "search" }, icon("search"));
  const input = h("input", { type: "text", placeholder: "Search your results", value: query, "data-fk": "history-search", "aria-label": "Search your results" }) as HTMLInputElement;
  input.addEventListener("input", () => { query = input.value; rerender(); });
  search.append(input);
  if (query) search.append(h("button", { class: "clear", "aria-label": "Clear search", onclick: () => { query = ""; rerender(); } }, icon("xcircle")));

  const clear = confirmingClear
    ? h("div", { class: "confirm" }, h("span", { class: "support semibold" }, `Delete all ${snap.history.length} results?`), h("button", { class: "pill", onclick: () => { confirmingClear = false; rerender(); } }, "Cancel"), h("button", { class: "pill filled danger", onclick: async () => { confirmingClear = false; await call("history_clear"); } }, "Delete all"))
    : h("button", { class: "pill danger", disabled: snap.history.length === 0, onclick: () => { confirmingClear = true; rerender(); } }, icon("trash"), "Clear all");

  let content: HTMLElement;
  if (items.length === 0) {
    const mem = snap.settings.historyRetention === "memoryOnly";
    content = h("div", { class: "center-empty" }, icon(query ? "search" : "history"), h("b", null, query ? "No match" : "No results yet"), h("span", { class: "support" }, query ? "Try another word." : mem ? "History is set to memory only." : "Your dictations are listed here, newest first."));
  } else {
    const footer = (
      { memoryOnly: "History is not saved: results stay in memory until you quit JustSayIt.", forever: "Kept on this PC until you delete them." } as Record<string, string>
    )[snap.settings.historyRetention] ?? `Results older than ${snap.retentions.find((r) => r.value === snap.settings.historyRetention)?.days} days are removed automatically.`;
    content = h(
      "div",
      { class: "days" },
      groupByDay(items).map((g) =>
        h(
          "div",
          { class: "day" },
          h("div", { class: "day-title" }, g.title),
          h("div", { class: "card flush" }, g.items.flatMap((it, i) => [i > 0 ? h("hr", { class: "hair inset" }) : null, resultRow(it, { hoverActions: true, onDelete: () => call("history_delete", { id: it.id }) })])),
        ),
      ),
      h("div", { class: "support muted" }, footer),
    );
  }

  return h(
    "div",
    { class: "wrap" },
    pageHeader("History", "Saved on this PC only. Never synced or uploaded.", retentionPicker(snap, rerender)),
    h("div", { class: "toolbar" }, search, h("div", { class: "grow" }), clear),
    content,
  );
}
