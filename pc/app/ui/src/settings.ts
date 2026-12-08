import { call } from "./api";
import { keycaps, pageHeader, retentionPicker, seg, toggle } from "./components";
import { h, icon } from "./ui";
import type { Result, Snapshot } from "./types";

let recording = false;
let liveMods: string[] = [];
let keyError: string | null = null;
let confirmingReset = false;
let loginNote: string | null = null;
let onKey: ((e: KeyboardEvent) => void) | null = null;
let onKeyUp: ((e: KeyboardEvent) => void) | null = null;

function stopRecording(rerender?: () => void): void {
  if (!recording) return;
  recording = false;
  liveMods = [];
  if (onKey) window.removeEventListener("keydown", onKey, true);
  if (onKeyUp) window.removeEventListener("keyup", onKeyUp, true);
  onKey = onKeyUp = null;
  void call("pause_keys", { paused: false });
  rerender?.();
}

function startRecording(rerender: () => void): void {
  if (recording) return;
  recording = true;
  keyError = null;
  liveMods = [];
  void call("pause_keys", { paused: true }); // no dictation key may fire while a new shortcut is being recorded
  onKey = async (e: KeyboardEvent) => {
    e.preventDefault();
    e.stopPropagation();
    if (e.repeat) return;
    const mods = [e.ctrlKey && "Ctrl", e.altKey && "Alt", e.shiftKey && "Shift", e.metaKey && "Win"].filter(Boolean) as string[];
    const isMod = ["ControlLeft", "ControlRight", "ShiftLeft", "ShiftRight", "AltLeft", "AltRight", "MetaLeft", "MetaRight"].includes(e.code);
    if (isMod) { liveMods = mods; rerender(); return; }
    if (e.code === "Escape" && mods.length === 0) { stopRecording(rerender); return; }
    const r = await call<Result>("record_custom_key", { code: e.code, ctrl: e.ctrlKey, alt: e.altKey, shift: e.shiftKey, win: e.metaKey });
    if (r.ok) { keyError = null; stopRecording(rerender); } else { keyError = r.message ?? "That shortcut can't be used."; rerender(); }
  };
  onKeyUp = () => {};
  window.addEventListener("keydown", onKey, true);
  window.addEventListener("keyup", onKeyUp, true);
  rerender();
}

function card(...children: (Node | null)[]): HTMLElement {
  return h("div", { class: "card set-card" }, ...children);
}

function setRow(title: string, detail: string, control: HTMLElement, warn = false): HTMLElement {
  return h("div", { class: "set-row" }, h("div", { class: "grow" }, h("div", { class: "t" }, title), h("div", { class: "support" + (warn ? " note warn" : "") }, detail)), control);
}

export function leaveSettings(): void {
  stopRecording();
  confirmingReset = false;
}

export function renderSettings(snap: Snapshot, rerender: () => void): HTMLElement {
  const s = snap.settings;
  const radio = (on: boolean, onClick: () => void, ...kids: (Node | null)[]) => h("button", { class: "radio" + (on ? " on" : ""), role: "radio", "aria-checked": on, onclick: onClick }, h("span", { class: "r" }, ...[]), ...kids);

  const keyList = h(
    "div",
    { class: "radios", role: "radiogroup", "aria-label": "Dictation key" },
    snap.keyOptions.flatMap((k) => [
      radio(!snap.key.custom && snap.key.storage === k.storage, async () => { stopRecording(); keyError = null; await call("select_key", { storage: k.storage }); }, h("span", { class: "rt" }, k.name), keycaps([k.name])),
      k.note && !snap.key.custom && snap.key.storage === k.storage ? h("div", { class: "support note indent" }, k.note) : null,
    ]),
    radio(snap.key.custom || recording, () => { if (!recording) startRecording(rerender); }, h("span", { class: "rt" }, "Custom shortcut"),
      h(
        "span",
        { class: "shortcut-recorder" },
        recording
          ? h("span", { class: "recording-box" }, liveMods.length ? liveMods.join("+") + "+…" : "Press a shortcut…")
          : snap.key.custom ? keycaps(snap.key.caps) : null,
        recording
          ? h("span", { class: "pill", role: "button", onclick: (e: Event) => { e.stopPropagation(); stopRecording(rerender); } }, "Stop")
          : h("span", { class: "pill", role: "button" }, snap.key.custom ? "Change…" : "Record…"),
      ),
    ),
    h("div", { class: "support indent muted" }, snap.customNote),
    keyError ? h("div", { class: "err indent", style: { marginTop: "4px" } }, icon("warn"), keyError) : null,
  );

  const styles = h(
    "div",
    { class: "radios", role: "radiogroup", "aria-label": "Recording style" },
    snap.styles.map((st) => radio(s.recordingStyle === st.value, () => call("set_style", { style: st.value }), h("span", { class: "rt" }, h("span", null, st.title + (st.value === "tap" ? " (default)" : "")), h("span", { class: "support" }, st.detail)))),
  );

  const keyCard = card(
    h("div", null, h("div", { class: "set-title" }, "Dictation key"), h("div", { class: "support" }, "Pick the key. How it starts and ends a recording is set under “Recording style” below. Esc cancels."), keyList),
    h("div", { class: "row" }, h("button", { class: "pill", disabled: snap.key.storage === "mod:163" && !recording, onclick: async () => { stopRecording(); keyError = null; await call("select_key", { storage: "mod:163" }); } }, "Reset to Right Ctrl"), h("div", { class: "grow" }), h("span", { class: "support" }, snap.key.hint)),
    h("hr", { class: "hair" }),
    h("div", null, h("div", { class: "set-title" }, "Recording style"), h("div", { class: "support" }, "What the key does. Tap mode lets you type or switch windows while it records."), styles),
  );

  const cardCard = card(
    setRow("After pasting, show the result", "A small card with the text and Copy, gone after a few seconds. If a paste can't land, the card always stays until you close it.", seg<boolean>([[true, "Briefly"], [false, "Never"]], s.showResultCard, (v) => call("set_show_card", { value: v }), 170)),
    h("hr", { class: "hair" }),
    setRow("Result card position", "The centre of the screen, or just above the bottom edge.", seg<string>([["centre", "Centre"], ["bottom", "Bottom"]], s.resultCardPosition, (v) => call("set_card_position", { value: v }), 170)),
    h("hr", { class: "hair" }),
    setRow("Launch at login", loginNote ?? "Start JustSayIt in the tray when you sign in to Windows.", toggle(snap.launchAtLogin, "Launch at login", async (v) => { const r = await call<Result>("set_login", { value: v }); loginNote = r.ok ? null : r.message ?? "Couldn't change this."; rerender(); }), loginNote !== null),
  );

  const histCard = card(
    h("div", { class: "set-row" }, h("div", { class: "grow" }, h("div", { class: "t" }, "Keep history"), h("div", { class: "support" }, "Results are saved on this PC only, never synced or uploaded. Audio is never saved."), s.historyRetention === "memoryOnly" ? h("div", { class: "support" }, "Daily word counts are still kept for Home.") : null), retentionPicker(snap, rerender)),
  );

  const dataCard = card(
    setRow("Your data", "History, statistics and the dictionary live in one private folder.", h("button", { class: "pill primary", onclick: () => call("open_data_folder") }, icon("folder"), "Open data folder")),
    h("hr", { class: "hair" }),
    setRow(
      "Reset statistics",
      "Sets the totals, streaks and activity map back to zero. History is not touched.",
      confirmingReset
        ? h("div", { class: "row", style: { gap: "8px" } }, h("button", { class: "pill", onclick: () => { confirmingReset = false; rerender(); } }, "Cancel"), h("button", { class: "pill filled danger", onclick: async () => { confirmingReset = false; await call("stats_reset"); } }, "Reset"))
        : h("button", { class: "pill danger", onclick: () => { confirmingReset = true; rerender(); } }, "Reset…"),
    ),
  );

  return h("div", { class: "wrap narrow" }, pageHeader("Settings", "Keys, result card and your data."), keyCard, cardCard, histCard, dataCard);
}
