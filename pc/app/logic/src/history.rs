//! The results of past dictations, newest first. Port of `HistoryStore.swift`.
//!
//! - Saved to `%APPDATA%\JustSayIt\history.json` (`{"version":1,"items":[...]}`, atomic writes) on this PC only: never
//!   synced, never uploaded, and the text is never written to a log. The item format is the Mac one (id, ISO-8601 date
//!   without fractions, text, lang, mode, speechSeconds).
//! - `retention` decides how long: `MemoryOnly` keeps results until the app quits and deletes the file; 7 / 30 days
//!   prune older results on launch and on every add; `Forever` is the default.

use chrono::{DateTime, Duration, SecondsFormat, Utc};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

use crate::private_files::{self, ReadResult};

mod iso8601 {
    use super::*;
    use serde::{Deserializer, Serializer};

    pub fn serialize<S: Serializer>(d: &DateTime<Utc>, s: S) -> Result<S::Ok, S::Error> {
        // Swift's `.iso8601` strategy writes and reads whole seconds only: "2026-12-08T07:00:00Z".
        s.serialize_str(&d.to_rfc3339_opts(SecondsFormat::Secs, true))
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<DateTime<Utc>, D::Error> {
        let s = String::deserialize(d)?;
        DateTime::parse_from_rfc3339(&s).map(|d| d.with_timezone(&Utc)).map_err(serde::de::Error::custom)
    }
}

/// One dictation result in the history.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct HistoryItem {
    pub id: String,
    #[serde(with = "iso8601")]
    pub date: DateTime<Utc>,
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lang: Option<String>,
    pub mode: String,
    #[serde(rename = "speechSeconds")]
    pub speech_seconds: f64,
}

/// How long results are kept (the raw names are the Mac ones).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum HistoryRetention {
    MemoryOnly,
    Days7,
    Days30,
    #[default]
    Forever,
}

impl HistoryRetention {
    pub const ALL: [HistoryRetention; 4] = [Self::MemoryOnly, Self::Days7, Self::Days30, Self::Forever];

    pub fn label(self) -> &'static str {
        match self {
            Self::MemoryOnly => "Don't save (memory only)",
            Self::Days7 => "7 days",
            Self::Days30 => "30 days",
            Self::Forever => "Forever (this PC only)",
        }
    }

    /// Shortest first: a switch to a lower rank can delete results.
    pub fn rank(self) -> u8 {
        match self {
            Self::MemoryOnly => 0,
            Self::Days7 => 1,
            Self::Days30 => 2,
            Self::Forever => 3,
        }
    }

    /// None = no age limit.
    pub fn days(self) -> Option<i64> {
        match self {
            Self::Days7 => Some(7),
            Self::Days30 => Some(30),
            _ => None,
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "memoryOnly" => Some(Self::MemoryOnly),
            "days7" => Some(Self::Days7),
            "days30" => Some(Self::Days30),
            "forever" => Some(Self::Forever),
            _ => None,
        }
    }
}

#[derive(Serialize, Deserialize)]
struct FileFormat {
    version: u32,
    items: Vec<HistoryItem>,
}

/// Files read from disk larger than this are not trusted (a real history is far smaller).
pub const MAX_FILE_BYTES: u64 = 20 << 20;

pub struct HistoryStore {
    /// Newest first.
    pub items: Vec<HistoryItem>,
    retention: HistoryRetention,
    /// None = nothing is ever written (previews and checks).
    path: Option<PathBuf>,
    now: fn() -> DateTime<Utc>,
}

impl HistoryStore {
    pub fn new(path: Option<PathBuf>, retention: HistoryRetention) -> Self {
        Self::with_clock(path, retention, Utc::now)
    }

    pub fn with_clock(path: Option<PathBuf>, retention: HistoryRetention, now: fn() -> DateTime<Utc>) -> Self {
        let mut s = Self { items: vec![], retention, path, now };
        s.load();
        s
    }

    pub fn in_memory(retention: HistoryRetention, items: Vec<HistoryItem>, now: fn() -> DateTime<Utc>) -> Self {
        let mut s = Self { items, retention, path: None, now };
        s.items.sort_by(|a, b| b.date.cmp(&a.date));
        s
    }

    pub fn retention(&self) -> HistoryRetention {
        self.retention
    }

    /// Changing the retention: memory-only deletes the saved copy; a shorter period drops what is now too old.
    pub fn set_retention(&mut self, r: HistoryRetention) {
        if r == self.retention {
            return;
        }
        self.retention = r;
        if r == HistoryRetention::MemoryOnly {
            self.delete_file();
        } else {
            self.prune();
            self.save();
        }
    }

    pub fn add(&mut self, text: &str, lang: Option<&str>, mode: &str, speech_seconds: f64, date: DateTime<Utc>) {
        let clean = text.trim();
        if clean.is_empty() {
            return;
        }
        self.items.push(HistoryItem {
            id: uuid::Uuid::new_v4().hyphenated().to_string().to_uppercase(),
            date,
            text: clean.to_string(),
            lang: lang.filter(|l| !l.is_empty()).map(String::from),
            mode: mode.to_string(),
            speech_seconds,
        });
        self.items.sort_by(|a, b| b.date.cmp(&a.date));
        self.prune();
        self.save();
    }

    pub fn latest(&self, n: usize) -> &[HistoryItem] {
        &self.items[..n.min(self.items.len())]
    }

    pub fn delete(&mut self, id: &str) {
        self.items.retain(|i| i.id != id);
        self.save();
    }

    pub fn clear_all(&mut self) {
        self.items.clear();
        self.save();
        if let Some(p) = &self.path {
            private_files::remove_leftovers(p);
        }
    }

    /// How many results a switch to `r` would delete (older than its limit; for memory-only, the saved copy on disk goes
    /// and nothing is dropped from memory, so this is 0 there: ask the item count for that).
    pub fn results_older_than(&self, r: HistoryRetention) -> usize {
        let Some(days) = r.days() else { return 0 };
        let cutoff = (self.now)() - Duration::days(days);
        self.items.iter().filter(|i| i.date < cutoff).count()
    }

    /// Applies the retention now: drops results that have become too old and saves when anything was dropped.
    /// Called when the window opens and every hour.
    pub fn prune_expired(&mut self) {
        if self.prune() {
            self.save();
        }
    }

    /// Drops results older than the retention allows. Returns true when something was dropped.
    fn prune(&mut self) -> bool {
        let Some(days) = self.retention.days() else { return false };
        let cutoff = (self.now)() - Duration::days(days);
        let before = self.items.len();
        self.items.retain(|i| i.date >= cutoff);
        self.items.len() != before
    }

    fn load(&mut self) {
        let Some(path) = self.path.clone() else { return };
        if self.retention == HistoryRetention::MemoryOnly {
            self.delete_file();
            return;
        }
        let data = match private_files::read_capped(&path, MAX_FILE_BYTES) {
            ReadResult::Missing => return,
            ReadResult::TooLarge => {
                private_files::move_aside_unreadable(&path);
                return;
            }
            ReadResult::Data(d) => d,
        };
        let Ok(file) = serde_json::from_slice::<FileFormat>(&data) else {
            private_files::move_aside_unreadable(&path); // keep it aside, never overwrite it with an empty list
            return;
        };
        let mut all = file.items;
        all.append(&mut self.items);
        all.sort_by(|a, b| b.date.cmp(&a.date));
        self.items = all;
        if self.prune() {
            self.save();
        }
    }

    fn save(&self) {
        let Some(path) = &self.path else { return };
        if self.retention == HistoryRetention::MemoryOnly {
            return;
        }
        if let Ok(json) = serde_json::to_string(&FileFormat { version: 1, items: self.items.clone() }) {
            let _ = private_files::write_private(&json, path);
        }
    }

    /// Memory-only: the file, and anything it left behind, goes.
    fn delete_file(&self) {
        let Some(path) = &self.path else { return };
        let _ = std::fs::remove_file(path);
        private_files::remove_leftovers(path);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::TimeZone;
    use std::fs;

    fn now() -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 12, 8, 7, 0, 0).unwrap()
    }
    fn ago(days: i64) -> DateTime<Utc> {
        now() - Duration::days(days)
    }

    #[test]
    fn seven_days_prunes_on_add() {
        let mut h = HistoryStore::in_memory(HistoryRetention::Days7, vec![], now);
        h.add("recent", Some("en"), "spoken", 2.0, ago(0));
        h.add("old", Some("en"), "spoken", 2.0, ago(9));
        assert_eq!(h.items.iter().map(|i| i.text.as_str()).collect::<Vec<_>>(), ["recent"]);
        h.set_retention(HistoryRetention::Forever);
        h.add("old", Some("en"), "spoken", 2.0, ago(9));
        assert!(h.items.len() == 2 && h.items[0].text == "recent", "newest first, forever keeps old");
        let id = h.items[0].id.clone();
        h.delete(&id);
        assert_eq!(h.items.len(), 1);
        h.clear_all();
        assert!(h.latest(5).is_empty());
    }

    #[test]
    fn results_older_than() {
        let mut h = HistoryStore::in_memory(HistoryRetention::Forever, vec![], now);
        h.add("a", None, "spoken", 1.0, ago(1));
        h.add("b", None, "spoken", 1.0, ago(10));
        h.add("c", None, "spoken", 1.0, ago(40));
        assert_eq!(h.results_older_than(HistoryRetention::Days7), 2);
        assert_eq!(h.results_older_than(HistoryRetention::Days30), 1);
        assert_eq!(h.results_older_than(HistoryRetention::Forever), 0);
        assert_eq!(h.results_older_than(HistoryRetention::MemoryOnly), 0);
        assert!(HistoryRetention::Days7.rank() < HistoryRetention::Forever.rank());
    }

    #[test]
    fn empty_text_is_not_saved() {
        let mut h = HistoryStore::in_memory(HistoryRetention::Forever, vec![], now);
        h.add("  \n ", None, "spoken", 1.0, ago(0));
        assert!(h.items.is_empty());
    }

    #[test]
    fn file_format_matches_the_mac_app() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("history.json");
        let mut h = HistoryStore::with_clock(Some(f.clone()), HistoryRetention::Forever, now);
        h.add("private words", Some("en"), "spoken", 1.5, now());
        h.add("no language", None, "raw", 0.5, now() - Duration::minutes(1));
        let v: serde_json::Value = serde_json::from_str(&fs::read_to_string(&f).unwrap()).unwrap();
        assert_eq!(v["version"], 1);
        let first = &v["items"][0];
        assert_eq!(first["date"], "2026-12-08T07:00:00Z", "whole seconds with a Z, like Swift's .iso8601");
        assert_eq!(first["speechSeconds"], 1.5);
        assert_eq!(first["lang"], "en");
        assert!(v["items"][1].get("lang").is_none(), "a missing language is left out, as Swift does");
        let id = first["id"].as_str().unwrap();
        assert_eq!(id.len(), 36);
        assert_eq!(id, id.to_uppercase(), "UUIDs are upper-case like Swift's");
        let again = HistoryStore::with_clock(Some(f), HistoryRetention::Forever, now);
        assert_eq!(again.items, h.items);
    }

    #[test]
    fn reads_a_mac_file_with_fractional_seconds() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("history.json");
        fs::write(&f, r#"{"version":1,"items":[{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","date":"2026-12-07T10:00:00.250Z","text":"hello","mode":"spoken","speechSeconds":2}]}"#).unwrap();
        let h = HistoryStore::with_clock(Some(f), HistoryRetention::Forever, now);
        assert_eq!(h.items.len(), 1);
        assert_eq!(h.items[0].lang, None);
    }

    #[test]
    fn memory_only_deletes_the_file_and_leftovers() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("history.json");
        let mut h = HistoryStore::with_clock(Some(f.clone()), HistoryRetention::Forever, now);
        h.add("x", None, "spoken", 1.0, now());
        assert!(f.exists());
        h.set_retention(HistoryRetention::MemoryOnly);
        assert!(!f.exists(), "the saved copy goes");
        h.add("y", None, "spoken", 1.0, now());
        assert!(!f.exists(), "memory only never writes");
        assert_eq!(h.items.len(), 2, "results stay in memory until the app quits");
        let reopened = HistoryStore::with_clock(Some(f), HistoryRetention::MemoryOnly, now);
        assert!(reopened.items.is_empty());
    }

    #[test]
    fn unreadable_and_leftovers() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("history.json");
        for round in 0..2 {
            fs::write(&f, format!("{{broken {round}")).unwrap();
            let _ = HistoryStore::with_clock(Some(f.clone()), HistoryRetention::Forever, now);
        }
        let list = |d: &std::path::Path| -> Vec<String> { fs::read_dir(d).unwrap().flatten().map(|e| e.file_name().to_string_lossy().into()).collect() };
        assert_eq!(list(d.path()).iter().filter(|n| n.starts_with("history.unreadable")).count(), 2, "a second unreadable file does not replace the first");
        fs::write(d.path().join(".history.json.abc123.tmp"), "x").unwrap();
        let mut h = HistoryStore::with_clock(Some(f), HistoryRetention::Forever, now);
        h.clear_all();
        let after = list(d.path());
        assert!(!after.iter().any(|n| n.starts_with("history.unreadable") || n.ends_with(".tmp")), "clear all removes leftovers: {after:?}");
    }

    #[test]
    fn load_prunes_old_results() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("history.json");
        {
            let mut h = HistoryStore::with_clock(Some(f.clone()), HistoryRetention::Forever, now);
            h.add("old", None, "spoken", 1.0, ago(20));
            h.add("new", None, "spoken", 1.0, ago(1));
        }
        let h = HistoryStore::with_clock(Some(f), HistoryRetention::Days7, now);
        assert_eq!(h.items.len(), 1);
        assert_eq!(h.items[0].text, "new");
    }
}
