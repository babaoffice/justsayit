import { call } from "./api";
import { pageHeader } from "./components";
import { h, icon } from "./ui";
import type { Result, Snapshot } from "./types";

let newWord = "";
let search = "";
let editing: string | null = null;
let draft = "";
let message: string | null = null;

export function renderDictionary(snap: Snapshot, rerender: () => void): HTMLElement {
  const words = snap.vocab.words;
  const q = search.trim().toLowerCase();
  const shown = q ? words.filter((w) => w.toLowerCase().includes(q)) : words;

  const add = async () => {
    const r = await call<Result>("vocab_add", { word: newWord });
    message = r.ok ? null : r.message ?? null;
    if (r.ok) { newWord = ""; search = ""; }
    rerender();
  };

  const addInput = h("input", { type: "text", placeholder: "Add a word or phrase", value: newWord, "data-fk": "dict-add", "aria-label": "Add a word or phrase" }) as HTMLInputElement;
  addInput.addEventListener("input", () => { newWord = addInput.value; addBtn.toggleAttribute("disabled", !newWord.trim()); });
  addInput.addEventListener("keydown", (e) => { if (e.key === "Enter") void add(); });
  const addBtn = h("button", { class: "pill filled", disabled: !newWord.trim(), onclick: add }, "Add");
  const searchBox = h("div", { class: "search", style: { width: "220px" } }, icon("search"));
  const searchInput = h("input", { type: "text", placeholder: "Search", value: search, "data-fk": "dict-search", "aria-label": "Search words" }) as HTMLInputElement;
  searchInput.addEventListener("input", () => { search = searchInput.value; rerender(); });
  searchBox.append(searchInput);

  const commit = async (old: string) => {
    if (draft.trim() === old) { editing = null; message = null; rerender(); return; }
    const r = await call<Result>("vocab_rename", { old, word: draft });
    message = r.ok ? null : r.message ?? null;
    if (r.ok) editing = null;
    rerender();
  };

  let list: HTMLElement;
  if (shown.length === 0) {
    list = h("div", { class: "center-empty" }, icon("book"), h("b", null, words.length === 0 ? "No words yet" : "No match"));
  } else {
    list = h(
      "div",
      { class: "card flush dict-list", style: { overflowY: "auto", flex: "0 1 auto" } },
      shown.flatMap((w, i) => {
        const row =
          editing === w
            ? h(
                "div",
                { class: "word" },
                (() => {
                  const inp = h("input", { class: "field", type: "text", value: draft, "data-fk": "dict-edit", "aria-label": "Edit word" }) as HTMLInputElement;
                  inp.addEventListener("input", () => { draft = inp.value; });
                  inp.addEventListener("keydown", (e) => { if (e.key === "Enter") void commit(w); if (e.key === "Escape") { editing = null; rerender(); } });
                  return inp;
                })(),
                h("button", { class: "pill filled", onclick: () => commit(w) }, "Save"),
                h("button", { class: "pill", onclick: () => { editing = null; message = null; rerender(); } }, "Cancel"),
              )
            : h(
                "div",
                { class: "word", ondblclick: () => { editing = w; draft = w; rerender(); } },
                h("span", { class: "w" }, w),
                h(
                  "div",
                  { class: "acts" },
                  h("button", { class: "icon-btn", title: "Edit", "aria-label": "Edit " + w, onclick: () => { editing = w; draft = w; rerender(); } }, icon("pencil")),
                  h("button", { class: "icon-btn danger", title: "Delete", "aria-label": "Delete " + w, onclick: () => call("vocab_delete", { word: w }) }, icon("trash")),
                ),
              );
        return [i > 0 ? h("hr", { class: "hair inset" }) : null, row];
      }),
    );
  }

  return h(
    "div",
    { class: "wrap" },
    pageHeader("Dictionary", "Names and words JustSayIt should always spell exactly like this."),
    h("div", { class: "add-row" }, h("div", { class: "add-field" }, icon("plus"), addInput), addBtn, searchBox),
    list,
    h(
      "div",
      { class: "dict-foot" },
      message ? h("span", { class: "err" }, icon("warn"), message) : h("span", { class: "support muted" }, `${words.length} of ${snap.vocab.max} entries`),
      h("button", { class: "link", onclick: () => call("vocab_open") }, "Open in Notepad"),
    ),
  );
}
