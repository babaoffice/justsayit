//! The state every part of the app shares (settings, the three stores, the engine, the keys) and the operations the
//! window, the tray and the controller call on it. Rust owns all of it; the windows only draw `snapshot()`.

use crate::controller::Msg;
use crate::hotkey::Hotkeys;
use crate::speech::{EngineStatus, Speech};
use jsi_app_logic::dictation_key::{validate_custom, vk_from_dom_code, DictationKey, ModifierKey, ShortcutMods};
use jsi_app_logic::format;
use jsi_app_logic::history::{HistoryRetention, HistoryStore};
use jsi_app_logic::paths;
use jsi_app_logic::settings::Settings;
use jsi_app_logic::state_machine::RecordingStyle;
use jsi_app_logic::stats::StatsStore;
use jsi_app_logic::vocab::{VocabError, VocabularyStore, MAX_WORDS};
use jsi_app_logic::Mode;
use serde::Serialize;
use serde_json::{json, Value};
use std::sync::atomic::{AtomicBool, AtomicU8};
use std::sync::mpsc::Sender;
use std::sync::{Arc, Mutex, MutexGuard};
use tauri::{AppHandle, Emitter};

pub fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|p| p.into_inner())
}

pub struct App {
    pub handle: AppHandle,
    pub settings: Mutex<Settings>,
    pub history: Mutex<HistoryStore>,
    pub stats: Mutex<StatsStore>,
    pub vocab: Mutex<VocabularyStore>,
    pub speech: Arc<dyn Speech>,
    pub tx: Sender<Msg>,
    pub hotkeys: Hotkeys,
    /// Esc is reported by the keyboard hook only while this is true (a dictation runs, or a "Not pasted" card is open).
    pub esc_wanted: Arc<AtomicBool>,
    /// A "Not pasted" card is open (Esc closes it).
    pub card_sticky: AtomicBool,
    /// 0 idle, 1 recording, 2 analysing (the tray icon and status line follow it).
    pub busy: AtomicU8,
    pub quitting: AtomicBool,
    /// Started with `--minimized` (launch at login): the window stays closed until the tray icon is used.
    pub started_minimized: bool,
}

pub fn ok() -> Value {
    json!({ "ok": true })
}

pub fn fail(message: impl Into<String>) -> Value {
    json!({ "ok": false, "message": message.into() })
}

impl App {
    pub fn emit<S: Serialize + Clone>(&self, event: &str, payload: S) {
        let _ = self.handle.emit(event, payload);
    }

    /// Something the window shows has changed: tell every window and refresh the tray.
    pub fn changed(&self) {
        self.emit("state-changed", ());
        crate::tray::refresh(self);
    }

    pub fn style(&self) -> RecordingStyle {
        lock(&self.settings).recording_style
    }

    pub fn key(&self) -> DictationKey {
        lock(&self.settings).key()
    }

    pub fn mode(&self) -> Mode {
        lock(&self.settings).mode
    }

    fn save_settings(&self) {
        lock(&self.settings).save(&paths::settings_file());
    }

    // ---- settings -------------------------------------------------------------------------------------------

    pub fn set_mode(&self, mode: Mode) {
        lock(&self.settings).mode = mode;
        self.save_settings();
        self.speech.prewarm(mode);
        self.changed();
    }

    pub fn set_style(&self, style: RecordingStyle) {
        lock(&self.settings).recording_style = style;
        self.save_settings();
        self.changed();
    }

    pub fn set_show_card(&self, v: bool) {
        lock(&self.settings).show_result_card = v;
        self.save_settings();
        self.changed();
    }

    pub fn set_card_position(&self, v: &str) {
        lock(&self.settings).result_card_position = if v == "bottom" { "bottom".into() } else { "centre".into() };
        self.save_settings();
        self.changed();
    }

    pub fn set_retention(&self, r: HistoryRetention) {
        lock(&self.history).set_retention(r);
        lock(&self.settings).history_retention = r;
        self.save_settings();
        self.changed();
    }

    pub fn welcome_done(&self) {
        lock(&self.settings).welcome_done = true;
        self.save_settings();
        self.changed();
    }

    /// Makes `key` the dictation key now and remembers it.
    pub fn apply_key(&self, key: DictationKey) -> Value {
        match self.hotkeys.apply(key) {
            Ok(()) => {
                lock(&self.settings).dictation_key = key.storage();
                self.save_settings();
                self.changed();
                ok()
            }
            Err(m) => fail(m),
        }
    }

    pub fn select_key(&self, storage: &str) -> Value {
        match DictationKey::from_storage(storage) {
            Some(k) => self.apply_key(k),
            None => fail("That key is not available."),
        }
    }

    pub fn record_custom_key(&self, code: &str, ctrl: bool, alt: bool, shift: bool, win: bool) -> Value {
        let Some(vk) = vk_from_dom_code(code) else { return fail("JustSayIt does not know that key. Try another.") };
        let mods = ShortcutMods::new(ctrl, alt, shift, win);
        if let Some(why) = validate_custom(vk, mods) {
            return fail(why);
        }
        self.apply_key(DictationKey::Custom { vk, mods })
    }

    // ---- data -----------------------------------------------------------------------------------------------

    pub fn history_delete(&self, id: &str) {
        lock(&self.history).delete(id);
        self.changed();
    }

    pub fn history_clear(&self) {
        lock(&self.history).clear_all();
        self.changed();
    }

    pub fn stats_reset(&self) {
        lock(&self.stats).reset();
        self.changed();
    }

    pub fn vocab_result(&self, r: Result<(), VocabError>) -> Value {
        match r {
            Ok(()) => {
                self.changed();
                ok()
            }
            Err(VocabError::Empty) => json!({ "ok": false }),
            Err(VocabError::Message(m)) => fail(m),
        }
    }

    // ---- what the window draws --------------------------------------------------------------------------------

    pub fn engine_status(&self) -> EngineStatus {
        self.speech.status()
    }

    pub fn snapshot(&self) -> Value {
        lock(&self.vocab).reload(); // the file may have been edited in Notepad
        let s = lock(&self.settings).clone();
        let key = s.key();
        let today = chrono::Local::now().date_naive();
        let (summary, heat) = {
            let st = lock(&self.stats);
            (st.summary(today), st.heat_columns(26, today))
        };
        let (history, delete_counts) = {
            let h = lock(&self.history);
            let items: Vec<Value> = h
                .items
                .iter()
                .map(|i| {
                    let mut v = serde_json::to_value(i).unwrap_or(Value::Null);
                    if let Some(o) = v.as_object_mut() {
                        o.insert("langTag".into(), json!(format::language_tag(i.lang.as_deref())));
                        if let Some(n) = format::language_name(i.lang.as_deref()) {
                            o.insert("langName".into(), json!(n));
                        }
                        o.insert("modeLabel".into(), json!(format::mode_label(&i.mode)));
                    }
                    v
                })
                .collect();
            let counts = json!({
                "memoryOnly": h.items.len(),
                "days7": h.results_older_than(HistoryRetention::Days7),
                "days30": h.results_older_than(HistoryRetention::Days30),
                "forever": 0,
            });
            (items, counts)
        };
        let vocab = lock(&self.vocab).words.clone();
        let key_options: Vec<Value> = ModifierKey::ALL
            .iter()
            .map(|m| json!({ "storage": DictationKey::Modifier(*m).storage(), "name": m.name(), "note": m.note() }))
            .collect();
        let styles: Vec<Value> = [RecordingStyle::Tap, RecordingStyle::Hold, RecordingStyle::Both]
            .iter()
            .map(|st| json!({ "value": serde_json::to_value(st).unwrap_or(Value::Null), "title": st.title(), "detail": st.detail() }))
            .collect();
        let retentions: Vec<Value> = HistoryRetention::ALL
            .iter()
            .map(|r| json!({ "value": serde_json::to_value(r).unwrap_or(Value::Null), "label": r.label(), "rank": r.rank(), "days": r.days() }))
            .collect();
        json!({
            "version": env!("CARGO_PKG_VERSION"),
            "status": self.engine_status(),
            "settings": {
                "mode": s.mode,
                "recordingStyle": s.recording_style,
                "showResultCard": s.show_result_card,
                "resultCardPosition": s.result_card_position,
                "historyRetention": s.history_retention,
                "welcomeDone": s.welcome_done,
            },
            "launchAtLogin": crate::autostart::is_enabled(),
            "key": { "storage": key.storage(), "name": key.symbol(), "custom": key.is_custom(), "caps": key.keycaps(), "hint": key.help_line(s.recording_style) },
            "keyOptions": key_options,
            "customNote": "Needs Ctrl, Alt or Win plus a key, for example Ctrl+Alt+Space. Windows gives the keys to JustSayIt only, so the app in front does not see them.",
            "styles": styles,
            "retentions": retentions,
            "stats": { "summary": summary, "heat": heat },
            "history": history,
            "deleteCounts": delete_counts,
            "vocab": { "words": vocab, "max": MAX_WORDS },
            "dataDir": paths::support_directory().display().to_string(),
        })
    }
}
