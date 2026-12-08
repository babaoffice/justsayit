import { call } from "./api";
import { gotoPage, keycaps, resultRow, statNumber } from "./components";
import { duration, h, icon } from "./ui";
import type { HeatCell, Snapshot } from "./types";

function statCard(ico: string, label: string, id: string, value: number, decimals: number, unit: string, help?: string): HTMLElement {
  return h(
    "div",
    { class: "card lift stat", title: help ?? "" },
    h("div", { class: "stat-label" }, icon(ico), label, help ? h("span", { class: "q" }, icon("help")) : null),
    h("div", { class: "stat-value" }, statNumber(id, value, decimals), h("span", null, unit)),
  );
}

function miniStat(label: string, id: string, value: number, flame = false): HTMLElement {
  return h(
    "div",
    { class: "mini" },
    h("div", { class: "l" }, label),
    h("div", { class: "v" }, statNumber(id, value, 0), h("span", null, value === 1 ? "day" : "days"), flame ? icon("flame") : null),
  );
}

const monthFmt = new Intl.DateTimeFormat("en-GB", { month: "short" });
const tipFmt = new Intl.DateTimeFormat("en-GB", { weekday: "short", day: "numeric", month: "short", year: "numeric" });

function heatmap(cols: HeatCell[][], width: number): HTMLElement {
  // As many weeks as fit (10 to 26), cells 11 to 16 px, 3 px gaps, like the Mac view.
  const gap = 3, labelW = 30, minCell = 11, maxCell = 16;
  const weeks = Math.max(10, Math.min(26, Math.floor((width - labelW + gap) / (minCell + gap))));
  const cell = Math.min(maxCell, Math.max(minCell, Math.floor((width - labelW + gap) / weeks - gap)));
  const use = cols.slice(cols.length - weeks);
  const grid = h("div", { class: "heat-grid" });
  const labels = h("div", { class: "heat-rowlabels", style: { width: labelW - gap + "px" } }, h("div", { style: { height: "13px" } }));
  ["Mon", "", "Wed", "", "Fri", "", ""].forEach((t) => labels.append(h("span", { style: { height: cell + "px" } }, t)));
  grid.append(labels);
  let prevMonth = -1;
  const monthAt: (string | null)[] = use.map((col) => {
    const d = new Date(col[0].date + "T00:00:00");
    const m = d.getMonth();
    const out = m !== prevMonth ? monthFmt.format(d) : null;
    prevMonth = m;
    return out;
  });
  if (monthAt[0] && monthAt[1]) monthAt[0] = null; // the partial first column: never two names colliding
  use.forEach((col, c) => {
    const el = h("div", { class: "heat-col" }, h("div", { class: "heat-m", style: { width: cell + "px" } }, monthAt[c]));
    col.forEach((cellData, r) => {
      const tip = `${tipFmt.format(new Date(cellData.date + "T00:00:00"))}: ${cellData.words === 0 ? "nothing dictated" : cellData.words.toLocaleString("en-US") + " words"}`;
      el.append(h("div", { class: `cell l${cellData.level}` + (cellData.isFuture ? " future" : ""), title: tip, style: { width: cell + "px", height: cell + "px", animationDelay: `${c * 14 + r * 4}ms` } }));
    });
    grid.append(el);
  });
  const legend = h("div", { class: "legend" }, "Less", [0, 1, 2, 3, 4].map((l) => h("i", { class: "l" + l })), "More");
  return h("div", { class: "heat" }, grid, legend);
}

function welcome(snap: Snapshot, rerender: () => void): HTMLElement {
  const st = snap.status;
  const downloading = st.phase === "downloading" || st.phase === "checking";
  const bar = h("div", { class: "progress" + (st.phase === "checking" ? " indeterminate" : "") }, h("i", { style: { width: Math.round(st.progress * 100) + "%" } }));
  const modelStep = st.ready || st.phase === "loading"
    ? h("div", { class: "ok-badge" }, icon("check"), st.ready ? "Models ready" : "Models downloaded, loading")
    : h("div", null, h("div", { class: "support", "data-welcome-text": "1" }, st.text), bar, st.detail ? h("div", { class: "support muted", style: { marginTop: "4px" } }, st.detail) : null);
  return h(
    "div",
    { class: "card welcome" },
    h("h2", null, "Welcome to JustSayIt"),
    h("div", { class: "sub" }, "Tap a key, speak, tap again: the cleaned text is pasted where your cursor is. Everything runs on this PC, offline."),
    h(
      "div",
      { class: "steps" },
      h("div", { class: "step" }, h("span", { class: "n" }, "1"), h("b", null, "Download the models"), h("div", { class: "support", style: { marginBottom: "8px" } }, "About 3.3 GB, once. After that nothing leaves this PC."), st.phase === "error" ? h("div", { class: "note warn support" }, st.text) : modelStep),
      h(
        "div",
        { class: "step" },
        h("span", { class: "n" }, "2"),
        h("b", null, "Allow the microphone"),
        h("div", { class: "support", style: { marginBottom: "8px" } }, "JustSayIt listens only while it records, and never saves audio. If nothing is heard, switch on “Let desktop apps access your microphone”."),
        h("button", { class: "pill primary", onclick: () => call("open_mic_settings") }, icon("mic"), "Microphone settings"),
      ),
      h("div", { class: "step" }, h("span", { class: "n" }, "3"), h("b", null, "Say it"), h("div", { class: "support", style: { marginBottom: "8px" } }, snap.key.hint), keycaps(snap.key.caps)),
    ),
    h(
      "div",
      { class: "welcome-actions" },
      h("button", { class: "pill filled", disabled: !st.ready, onclick: async () => { await call("welcome_done"); rerender(); } }, "Got it"),
      st.phase === "error" ? h("button", { class: "pill primary", onclick: () => call("retry_models") }, icon("download"), "Try the download again") : null,
      downloading ? h("span", { class: "support muted" }, "You can close this window: the download goes on in the tray.") : null,
    ),
  );
}

export function renderHome(snap: Snapshot, rerender: () => void): HTMLElement {
  const s = snap.stats.summary;
  const saved = duration(s.timeSavedSeconds);
  const spoken = duration(s.totalSpeechSeconds);
  const modes: [string, string, string][] = [
    ["spoken", "Spoken", "Natural, keeps the way you talk."],
    ["written", "Written", "書面語: tidy, complete sentences."],
    ["raw", "Raw", "Exactly what was heard, no cleanup."],
  ];
  const modeHint = h("div", { class: "support mode-hint" }, modes.find((m) => m[0] === snap.settings.mode)?.[2]);
  const modeSeg = h("div", { class: "seg" }, modes.map((m) => h("button", { class: m[0] === snap.settings.mode ? "on" : "", onclick: () => call("set_mode", { mode: m[0] }) }, m[1])));

  const activity = h(
    "div",
    { class: "card activity" },
    h("div", { class: "activity-head" }, h("h2", null, "Activity"), h("span", { class: "support muted" }, "Last 26 weeks")),
    h("div", { class: "minis" }, miniStat("Active days", "active", s.activeDays), miniStat("Current streak", "streak", s.currentStreak, s.currentStreak > 0), miniStat("Longest streak", "longest", s.longestStreak)),
    h("div", { class: "heat-host" }),
  );
  const host = activity.querySelector(".heat-host") as HTMLElement;
  const draw = () => {
    const w = host.clientWidth || 440;
    host.replaceChildren(heatmap(snap.stats.heat, w));
  };
  // The host has a width only once it is in the page.
  requestAnimationFrame(draw);
  new ResizeObserver(() => { if (host.clientWidth) draw(); }).observe(host);

  const latest = snap.history.slice(0, 5);
  const latestBox = latest.length
    ? h("div", { class: "card flush" }, latest.flatMap((it, i) => [i > 0 ? h("hr", { class: "hair inset" }) : null, resultRow(it, { showDate: true })]))
    : h("div", { class: "card empty" }, icon("bubble"), h("b", null, "Nothing yet"), h("span", { class: "support" }, "Press your dictation key and talk. Your last results show up here."));

  return h(
    "div",
    { class: "wrap" },
    h("div", { class: "page-head" }, h("div", null, h("h1", null, "Say it. Skip the typing."), h("div", { class: "sub" }, "Press your dictation key, talk, and the text appears. Everything stays on this PC."))),
    snap.settings.welcomeDone ? null : welcome(snap, rerender),
    h(
      "div",
      { class: "stats" },
      statCard("words", "Words dictated", "words", s.totalWords, 0, "words"),
      statCard("bolt", "Time saved", "saved", saved.value, saved.decimals, saved.unit, "Time saved = words ÷ 40 wpm (average typing speed) − the time you spent speaking."),
      statCard("gauge", "Average speed", "wpm", Math.round(s.averageWpm), 0, "wpm"),
      statCard("wave", "Dictation time", "speech", spoken.value, spoken.decimals, spoken.unit),
    ),
    h(
      "div",
      { class: "split" },
      activity,
      h(
        "div",
        { class: "side-col" },
        h(
          "div",
          { class: "card lift" },
          h("div", { class: "card-title", style: { marginBottom: "12px" } }, h("h2", null, "Shortcuts"), h("button", { class: "icon-btn", style: { background: "none", width: "24px", height: "24px" }, title: "Change the dictation key in Settings", "aria-label": "Settings", onclick: () => gotoPage("settings") }, icon("sliders"))),
          h("div", { class: "shortcut-row" }, keycaps(snap.key.caps), h("span", { class: "support" }, snap.key.hint)),
          h("hr", { class: "hair", style: { margin: "12px 0" } }),
          h("div", { class: "shortcut-row" }, keycaps(["Esc"]), h("span", { class: "support" }, "Cancel without pasting")),
        ),
        h("div", { class: "card" }, h("h2", { style: { marginBottom: "10px" } }, "Mode"), modeSeg, modeHint),
      ),
    ),
    h("div", null, h("div", { class: "latest-head" }, h("h2", null, "Latest"), h("button", { class: "link", onclick: () => gotoPage("history") }, "See all in History", icon("arrow"))), latestBox),
  );
}

