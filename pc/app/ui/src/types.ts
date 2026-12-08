// The shapes the Rust side sends (serde, camelCase). `get_snapshot` returns everything the window shows.

export type Mode = "spoken" | "written" | "raw";
export type Style = "tap" | "hold" | "both";
export type Retention = "memoryOnly" | "days7" | "days30" | "forever";
export type Page = "home" | "history" | "dictionary" | "settings";

export interface HistoryItem {
  id: string;
  date: string; // ISO 8601
  text: string;
  lang?: string;
  mode: string;
  speechSeconds: number;
  langTag: string;
  langName?: string;
  modeLabel: string;
}

export interface Summary {
  totalWords: number;
  totalSpeechSeconds: number;
  averageWpm: number;
  timeSavedSeconds: number;
  activeDays: number;
  currentStreak: number;
  longestStreak: number;
}

export interface HeatCell {
  date: string; // yyyy-mm-dd
  words: number;
  level: number;
  isFuture: boolean;
}

export interface KeyOption {
  storage: string;
  name: string;
  note?: string;
}

export interface Status {
  /** checking | downloading | loading | ready | error */
  phase: string;
  text: string;
  ready: boolean;
  /** 0..1 while downloading */
  progress: number;
  detail: string;
}

export interface Snapshot {
  version: string;
  status: Status;
  settings: {
    mode: Mode;
    recordingStyle: Style;
    showResultCard: boolean;
    resultCardPosition: "centre" | "bottom";
    historyRetention: Retention;
    welcomeDone: boolean;
  };
  launchAtLogin: boolean;
  key: { storage: string; name: string; custom: boolean; caps: string[]; hint: string };
  keyOptions: KeyOption[];
  customNote: string;
  styles: { value: Style; title: string; detail: string }[];
  retentions: { value: Retention; label: string; rank: number; days: number | null }[];
  stats: { summary: Summary; heat: HeatCell[][] };
  history: HistoryItem[];
  /** how many results a switch to each shorter retention would delete, keyed by retention */
  deleteCounts: Record<string, number>;
  vocab: { words: string[]; max: number };
  dataDir: string;
}

export interface Result {
  ok: boolean;
  message?: string;
}

// events from Rust to the overlay / card windows
export interface OverlayEvent {
  phase: "recording" | "analysing" | "success" | "notice" | "cancelled" | "error" | "hidden";
  handsFree?: boolean;
  text?: string;
  hint?: string;
}
export interface BarsEvent {
  bars: number[];
  level: number;
  elapsed: number;
}
export interface CardEvent {
  text: string;
  langTag: string;
  langName?: string;
  modeLabel: string;
  sticky: boolean;
  reason?: string;
  autoHideMs: number;
}
