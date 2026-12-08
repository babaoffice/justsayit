// A stand-in for the Rust side, used only when the pages run in a plain browser (the screenshots, `npm run preview`).
// It holds sample data in memory, the same made-up data as the Mac app's `--preview-window` (MainWindowPreview).
import type { HeatCell, HistoryItem, Retention, Snapshot, Style, Summary } from "./types";

type Handler = (p: unknown) => void;

const LANG_NAMES: Record<string, string> = { yue: "Cantonese", zh: "Chinese", en: "English", ja: "Japanese", ko: "Korean" };
const MODE_LABEL: Record<string, string> = { spoken: "Spoken", written: "Written", raw: "Raw" };

const KEY_OPTIONS = [
  { storage: "mod:163", name: "Right Ctrl" },
  { storage: "mod:165", name: "Right Alt", note: "On many keyboard layouts this is AltGr (used to type @, \u20AC and more): it would start a dictation every time." },
  { storage: "mod:161", name: "Right Shift" },
  { storage: "mod:20", name: "Caps Lock", note: "While Caps Lock is the dictation key it no longer turns capital letters on or off." },
];

const RETENTIONS = [
  { value: "memoryOnly" as Retention, label: "Don't save (memory only)", rank: 0, days: null },
  { value: "days7" as Retention, label: "7 days", rank: 1, days: 7 },
  { value: "days30" as Retention, label: "30 days", rank: 2, days: 30 },
  { value: "forever" as Retention, label: "Forever (this PC only)", rank: 3, days: null },
];

function dayKey(d: Date): string {
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
}

class Mock {
  private handlers: Record<string, Handler[]> = {};
  private words = ["JustSayIt", "Claude", "Claude Code", "ChatDaddy", "WhatsApp", "Dr.BaBa", "Kenny Lim", "Central", "BabaTerm"];
  private days: { day: string; words: number; secs: number; count: number }[] = [];
  private history: HistoryItem[] = [];
  private s = {
    mode: "spoken" as "spoken" | "written" | "raw",
    style: "tap" as Style,
    key: "mod:163",
    showCard: true,
    cardPos: "centre" as "centre" | "bottom",
    retention: "forever" as Retention,
    login: false,
    welcomeDone: true,
  };
  private status = { phase: "ready", text: "Ready", ready: true, progress: 1, detail: "" };

  constructor() {
    const params = new URLSearchParams(location.search);
    const now = Date.now();
    const items: [string, string, string, number, number][] = [
      ["各位同事早晨，今日 meeting 會喺三點喺 Central 開，記得帶埋 Claude Code 嘅 demo。第一部分係 launch plan，之後再逐步開放俾所有 beta users。", "yue", "spoken", 4, 14],
      ["Please send me the launch checklist before Friday, and let me know if anything is blocked.", "en", "written", 38, 7],
      ["下週一嘅產品 demo 已經準備好。", "zh", "written", 190, 3],
      ["Hi Mei, the client meeting has moved to Friday at three o'clock. Please send me the updated proposal before then, and thanks for covering for me. I will review the pricing slide tonight and share notes in the morning.", "en", "spoken", 300, 21],
      ["ChatDaddy 會先 roll out 俾 beta users。", "yue", "spoken", 24 * 60 + 80, 5],
      ["Remember to book the flights to Tokyo before the price goes up.", "en", "raw", 24 * 60 + 400, 5],
      ["今個星期五之前將自己負責嗰部分嘅 checklist 更新晒。", "yue", "spoken", 3 * 24 * 60, 6],
      ["The invoice was sent on Monday; I will chase it again next week.", "en", "written", 9 * 24 * 60, 6],
    ];
    if (!params.has("empty")) {
      this.history = items.map((it, i) => ({
        id: String(i),
        date: new Date(now - it[3] * 60000).toISOString(),
        text: it[0],
        lang: it[1],
        mode: it[2],
        speechSeconds: it[4],
        langTag: it[1].toUpperCase(),
        langName: LANG_NAMES[it[1]],
        modeLabel: MODE_LABEL[it[2]],
      }));
      for (let offset = 0; offset < 175; offset++) {
        const h = ((Math.imul(offset, 2654435761) ^ 0x9e3779b9) >>> 0) >>> 0;
        const r = ((h >>> 8) % 1000) / 1000;
        if (r <= (offset < 12 ? 0.05 : 0.38)) continue;
        const words = Math.floor(120 + r * r * 2600);
        const d = new Date(now - offset * 86400000);
        this.days.push({ day: dayKey(d), words, secs: words / 2.4, count: 2 + Math.floor(r * 9) });
      }
      this.days.sort((a, b) => a.day.localeCompare(b.day));
    }
    if (params.get("welcome") === "download") {
      this.s.welcomeDone = false;
      this.status = { phase: "downloading", text: "Downloading models… 42%", ready: false, progress: 0.42, detail: "Cleanup model (2.3 GB)" };
    } else if (params.get("welcome") === "ready") {
      this.s.welcomeDone = false;
    }
    if (params.get("card")) this.s.cardPos = "bottom";
  }

  on(name: string, cb: Handler): void {
    (this.handlers[name] ??= []).push(cb);
  }
  emit(name: string, payload?: unknown): void {
    (this.handlers[name] ?? []).forEach((h) => h(payload));
  }

  private summary(): Summary {
    const d = this.days;
    const totalWords = d.reduce((a, x) => a + x.words, 0);
    const totalSpeech = d.reduce((a, x) => a + x.secs, 0);
    const active = d.filter((x) => x.count > 0).map((x) => x.day).sort();
    const toDate = (k: string) => new Date(k + "T00:00:00");
    let longest = 0, run = 0, last = 0;
    let prev: Date | null = null;
    for (const k of active) {
      const dt = toDate(k);
      if (prev && Math.round((dt.getTime() - prev.getTime()) / 86400000) === 1) run++; else run = 1;
      longest = Math.max(longest, run);
      last = run;
      prev = dt;
    }
    const today = new Date(); today.setHours(0, 0, 0, 0);
    const gap = prev ? Math.round((today.getTime() - prev.getTime()) / 86400000) : 99;
    return {
      totalWords,
      totalSpeechSeconds: totalSpeech,
      averageWpm: totalSpeech >= 1 ? totalWords / (totalSpeech / 60) : 0,
      timeSavedSeconds: Math.max(0, (totalWords / 40) * 60 - totalSpeech),
      activeDays: active.length,
      currentStreak: gap <= 1 ? last : 0,
      longestStreak: longest,
    };
  }

  private heat(weeks: number): HeatCell[][] {
    const today = new Date(); today.setHours(0, 0, 0, 0);
    const monday = new Date(today); monday.setDate(today.getDate() - ((today.getDay() + 6) % 7));
    const first = new Date(monday); first.setDate(monday.getDate() - (weeks - 1) * 7);
    const byDay = new Map(this.days.map((x) => [x.day, x.words]));
    const vals = this.days.map((x) => x.words).filter((w) => w > 0).sort((a, b) => a - b);
    const at = (p: number) => (vals.length ? vals[Math.floor((vals.length - 1) * p)] : 1);
    const t = [at(0.25), at(0.5), at(0.75)];
    const out: HeatCell[][] = [];
    for (let w = 0; w < weeks; w++) {
      const col: HeatCell[] = [];
      for (let d = 0; d < 7; d++) {
        const date = new Date(first); date.setDate(first.getDate() + w * 7 + d);
        const words = byDay.get(dayKey(date)) ?? 0;
        const level = words <= 0 ? 0 : 1 + (words > t[0] ? 1 : 0) + (words > t[1] ? 1 : 0) + (words > t[2] ? 1 : 0);
        col.push({ date: dayKey(date), words, level, isFuture: date > today });
      }
      out.push(col);
    }
    return out;
  }

  private snapshot(): Snapshot {
    const key = KEY_OPTIONS.find((k) => k.storage === this.s.key) ?? KEY_OPTIONS[0];
    const hints: Record<Style, string> = {
      tap: `Tap ${key.name} to start, tap again to finish \u00b7 Esc cancels`,
      hold: `Hold ${key.name} to talk \u00b7 Esc cancels`,
      both: `Hold ${key.name} or tap ${key.name} \u00b7 Esc cancels`,
    };
    const cutoff = (days: number) => Date.now() - days * 86400000;
    const deleteCounts: Record<string, number> = {
      memoryOnly: this.history.length,
      days7: this.history.filter((i) => Date.parse(i.date) < cutoff(7)).length,
      days30: this.history.filter((i) => Date.parse(i.date) < cutoff(30)).length,
      forever: 0,
    };
    return {
      version: "0.1.0",
      status: this.status,
      settings: { mode: this.s.mode, recordingStyle: this.s.style, showResultCard: this.s.showCard, resultCardPosition: this.s.cardPos, historyRetention: this.s.retention, welcomeDone: this.s.welcomeDone },
      launchAtLogin: this.s.login,
      key: { storage: key.storage, name: key.name, custom: false, caps: [key.name], hint: hints[this.s.style] },
      keyOptions: KEY_OPTIONS,
      customNote: "Needs Ctrl, Alt or Win plus a key, for example Ctrl+Alt+Space. Windows gives the keys to JustSayIt only, so the app in front does not see them.",
      styles: [
        { value: "tap", title: "Tap to start, tap to finish", detail: "Tap the key to start, tap it again to finish." },
        { value: "hold", title: "Hold to talk", detail: "Hold the key while you talk, let go to finish." },
        { value: "both", title: "Both", detail: "Hold it to talk, or tap it once to start and again to finish." },
      ],
      retentions: RETENTIONS,
      stats: { summary: this.summary(), heat: this.heat(26) },
      history: this.history.slice().sort((a, b) => b.date.localeCompare(a.date)),
      deleteCounts,
      vocab: { words: this.words, max: 150 },
      dataDir: "C:\\Users\\you\\AppData\\Roaming\\JustSayIt",
    };
  }

  async call(cmd: string, a: Record<string, unknown> = {}): Promise<unknown> {
    const changed = () => this.emit("state-changed");
    switch (cmd) {
      case "get_snapshot": return this.snapshot();
      case "set_mode": this.s.mode = a.mode as typeof this.s.mode; changed(); return null;
      case "select_key": this.s.key = a.storage as string; changed(); return { ok: true };
      case "record_custom_key": return { ok: false, message: "Preview only." };
      case "pause_keys": return null;
      case "set_style": this.s.style = a.style as Style; changed(); return null;
      case "set_show_card": this.s.showCard = a.value as boolean; changed(); return null;
      case "set_card_position": this.s.cardPos = a.value as "centre" | "bottom"; changed(); return null;
      case "set_login": this.s.login = a.value as boolean; changed(); return { ok: true };
      case "set_retention": {
        this.s.retention = a.value as Retention;
        const days = RETENTIONS.find((r) => r.value === this.s.retention)?.days;
        if (days) this.history = this.history.filter((i) => Date.parse(i.date) >= Date.now() - days * 86400000);
        changed(); return null;
      }
      case "history_delete": this.history = this.history.filter((i) => i.id !== a.id); changed(); return null;
      case "history_clear": this.history = []; changed(); return null;
      case "stats_reset": this.days = []; changed(); return null;
      case "vocab_add": {
        const w = String(a.word ?? "").trim();
        if (!w) return { ok: false };
        if (this.words.some((x) => x.toLowerCase() === w.toLowerCase())) return { ok: false, message: `\u201C${w}\u201D is already in the list.` };
        this.words.push(w); changed(); return { ok: true };
      }
      case "vocab_rename": {
        const i = this.words.indexOf(a.old as string);
        const w = String(a.word ?? "").trim();
        if (i < 0 || !w) return { ok: false };
        this.words[i] = w; changed(); return { ok: true };
      }
      case "vocab_delete": this.words = this.words.filter((x) => x !== a.word); changed(); return null;
      case "copy_text": try { await navigator.clipboard.writeText(String(a.text)); } catch { /* no clipboard in a headless page */ } return null;
      case "welcome_done": this.s.welcomeDone = true; changed(); return null;
      default: return null;
    }
  }
}

export const mock = new Mock();
