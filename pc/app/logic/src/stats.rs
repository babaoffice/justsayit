//! Daily totals of what was dictated: how many words, how long it took to say them, how many dictations. Port of
//! `StatsStore.swift` (`StatsMath` + the store). Saved to `stats.json` (`{"version":1,"days":[...]}`), numbers only,
//! never any text, and kept separately from the history, so clearing or limiting the history does not reset the stats.

use chrono::{Datelike, Duration, NaiveDate};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

use crate::private_files::{self, ReadResult};

/// What one day added up to. No text, ever.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct DayStat {
    /// "2026-12-08", in the user's calendar.
    pub day: String,
    pub words: i64,
    #[serde(rename = "speechSeconds")]
    pub speech_seconds: f64,
    pub count: i64,
}

/// One square of the activity heatmap.
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HeatCell {
    pub date: String,
    pub words: i64,
    /// 0 (no dictation) ... 4
    pub level: u8,
    pub is_future: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StatsSummary {
    pub total_words: i64,
    pub total_speech_seconds: f64,
    pub average_wpm: f64,
    /// words / 40 wpm typing speed, minus the time spent speaking (never below 0).
    pub time_saved_seconds: f64,
    pub active_days: usize,
    pub current_streak: usize,
    pub longest_streak: usize,
}

/// How fast a person types on average; the "time saved" formula divides the words by this.
pub const TYPING_WPM: f64 = 40.0;

pub fn day_key(d: NaiveDate) -> String {
    format!("{:04}-{:02}-{:02}", d.year(), d.month(), d.day())
}

pub fn date_from_key(key: &str) -> Option<NaiveDate> {
    let p: Vec<i32> = key.split('-').filter_map(|s| s.parse().ok()).collect();
    if p.len() != 3 {
        return None;
    }
    NaiveDate::from_ymd_opt(p[0], p[1] as u32, p[2] as u32)
}

pub fn summary(days: &[DayStat], today: NaiveDate) -> StatsSummary {
    let mut s = StatsSummary::default();
    for d in days {
        s.total_words += d.words;
        s.total_speech_seconds += d.speech_seconds;
    }
    if s.total_speech_seconds >= 1.0 {
        s.average_wpm = s.total_words as f64 / (s.total_speech_seconds / 60.0);
    }
    s.time_saved_seconds = (s.total_words as f64 / TYPING_WPM * 60.0 - s.total_speech_seconds).max(0.0);
    let mut active: Vec<NaiveDate> = days.iter().filter(|d| d.count > 0).filter_map(|d| date_from_key(&d.day)).collect();
    active.sort();
    active.dedup();
    s.active_days = active.len();
    let (current, longest) = streaks(&active, today);
    s.current_streak = current;
    s.longest_streak = longest;
    s
}

/// `active` is sorted and has one date per active day. The current streak counts back from today, or from yesterday
/// when today has no dictation yet (the streak is not lost until a whole day passes).
pub fn streaks(active: &[NaiveDate], today: NaiveDate) -> (usize, usize) {
    let mut longest = 0;
    let mut run = 0;
    let mut previous: Option<NaiveDate> = None;
    let mut last_run = 0;
    for &d in active {
        if previous.map(|p| p + Duration::days(1) == d).unwrap_or(false) {
            run += 1;
        } else {
            run = 1;
        }
        longest = longest.max(run);
        last_run = run;
        previous = Some(d);
    }
    let Some(last) = previous else { return (0, 0) };
    let current = if last == today || last == today - Duration::days(1) { last_run } else { 0 };
    (current, longest)
}

/// Heatmap levels from the percentiles of the days that have words, so one huge day does not wash the rest out.
pub fn thresholds(days: &[DayStat]) -> [i64; 3] {
    let mut v: Vec<i64> = days.iter().map(|d| d.words).filter(|w| *w > 0).collect();
    v.sort();
    if v.is_empty() {
        return [1, 2, 3];
    }
    let at = |p: f64| v[((v.len() - 1) as f64 * p) as usize];
    [at(0.25), at(0.5), at(0.75)]
}

pub fn level(words: i64, t: [i64; 3]) -> u8 {
    if words <= 0 {
        return 0;
    }
    1 + (words > t[0]) as u8 + (words > t[1]) as u8 + (words > t[2]) as u8
}

/// `weeks` columns of 7 cells, Monday first, the last column holding today (cells after today are `is_future`).
pub fn heat_columns(days: &[DayStat], weeks: usize, today: NaiveDate) -> Vec<Vec<HeatCell>> {
    use std::collections::HashMap;
    let mut by_day: HashMap<&str, i64> = HashMap::new();
    for d in days {
        *by_day.entry(d.day.as_str()).or_insert(0) += d.words;
    }
    let this_week = today - Duration::days(today.weekday().num_days_from_monday() as i64);
    let first = this_week - Duration::weeks(weeks as i64 - 1);
    let th = thresholds(days);
    (0..weeks)
        .map(|w| {
            (0..7)
                .map(|d| {
                    let date = first + Duration::days((w * 7 + d) as i64);
                    let key = day_key(date);
                    let words = by_day.get(key.as_str()).copied().unwrap_or(0);
                    HeatCell { date: key, words, level: level(words, th), is_future: date > today }
                })
                .collect()
        })
        .collect()
}

#[derive(Serialize, Deserialize)]
struct FileFormat {
    version: u32,
    days: Vec<DayStat>,
}

/// The daily totals, in memory and (when `path` is set) in `stats.json`.
pub struct StatsStore {
    pub days: Vec<DayStat>,
    path: Option<PathBuf>,
}

impl StatsStore {
    pub const MAX_FILE_BYTES: u64 = 5 << 20;

    /// `path` None keeps everything in memory (previews and checks).
    pub fn new(path: Option<PathBuf>) -> Self {
        let mut s = Self { days: vec![], path };
        s.load();
        s
    }

    pub fn in_memory(days: Vec<DayStat>) -> Self {
        Self { days, path: None }
    }

    pub fn record(&mut self, words: usize, speech_seconds: f64, date: NaiveDate) {
        if words == 0 && speech_seconds <= 0.0 {
            return;
        }
        let key = day_key(date);
        if let Some(d) = self.days.iter_mut().find(|d| d.day == key) {
            d.words += words as i64;
            d.speech_seconds += speech_seconds.max(0.0);
            d.count += 1;
        } else {
            self.days.push(DayStat { day: key, words: words as i64, speech_seconds: speech_seconds.max(0.0), count: 1 });
            self.days.sort_by(|a, b| a.day.cmp(&b.day));
        }
        self.save();
    }

    /// Forgets every total (the Settings page asks first).
    pub fn reset(&mut self) {
        self.days.clear();
        self.save();
    }

    pub fn summary(&self, today: NaiveDate) -> StatsSummary {
        summary(&self.days, today)
    }

    pub fn heat_columns(&self, weeks: usize, today: NaiveDate) -> Vec<Vec<HeatCell>> {
        heat_columns(&self.days, weeks, today)
    }

    fn load(&mut self) {
        let Some(path) = self.path.clone() else { return };
        let data = match private_files::read_capped(&path, Self::MAX_FILE_BYTES) {
            ReadResult::Missing => return,
            ReadResult::TooLarge => {
                private_files::move_aside_unreadable(&path);
                return;
            }
            ReadResult::Data(d) => d,
        };
        match serde_json::from_slice::<FileFormat>(&data) {
            Ok(f) => {
                self.days = f.days;
                self.days.sort_by(|a, b| a.day.cmp(&b.day));
            }
            // Unreadable: keep it aside instead of letting the next save overwrite it with an empty list.
            Err(_) => private_files::move_aside_unreadable(&path),
        }
    }

    fn save(&self) {
        let Some(path) = &self.path else { return };
        if let Ok(json) = serde_json::to_string(&FileFormat { version: 1, days: self.days.clone() }) {
            let _ = private_files::write_private(&json, path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn today() -> NaiveDate {
        NaiveDate::from_ymd_opt(2026, 12, 8).unwrap() // a Tuesday
    }
    fn day(offset: i64, words: i64, speech: f64) -> DayStat {
        DayStat { day: day_key(today() - Duration::days(offset)), words, speech_seconds: speech, count: 1 }
    }
    fn d100(offset: i64) -> DayStat {
        day(offset, 100, 30.0)
    }

    #[test]
    fn streaks_today_yesterday_and_gaps() {
        let a: Vec<DayStat> = [0, 1, 2, 5, 6, 7, 8, 9].iter().map(|o| d100(*o)).collect();
        let s = summary(&a, today());
        assert_eq!((s.current_streak, s.longest_streak, s.active_days), (3, 5, 8));
        let s = summary(&[d100(1), d100(2)], today());
        assert_eq!(s.current_streak, 2, "the streak survives a day without dictation yet");
        let s = summary(&[d100(3), d100(4)], today());
        assert_eq!((s.current_streak, s.longest_streak), (0, 2), "lost after a missed day");
        assert_eq!(summary(&[], today()), StatsSummary::default());
    }

    #[test]
    fn time_saved_and_speed() {
        let s = summary(&[DayStat { day: "2026-12-08".into(), words: 400, speech_seconds: 60.0, count: 1 }], today());
        assert!((s.time_saved_seconds - 540.0).abs() < 1e-9, "400 words in 60 s saves 540 s");
        assert!((s.average_wpm - 400.0).abs() < 1e-9);
        let s = summary(&[DayStat { day: "2026-12-08".into(), words: 10, speech_seconds: 60.0, count: 1 }], today());
        assert_eq!(s.time_saved_seconds, 0.0, "never below 0");
    }

    #[test]
    fn heatmap_shape() {
        let a: Vec<DayStat> = [0, 1, 2, 5, 6, 7, 8, 9].iter().map(|o| d100(*o)).collect();
        let cols = heat_columns(&a, 26, today());
        assert!(cols.len() == 26 && cols.iter().all(|c| c.len() == 7));
        assert_eq!(cols.iter().flatten().filter(|c| c.level > 0).count(), 8);
        // Monday first: the last column is this week, Tuesday is its second cell, Wednesday on is the future
        let last = cols.last().unwrap();
        assert_eq!(last[1].date, "2026-12-08");
        assert!(!last[1].is_future && last[2].is_future && !last[0].is_future);
        assert_eq!(level(0, [1, 2, 3]), 0);
        assert_eq!(level(9, [1, 2, 3]), 4);
    }

    #[test]
    fn thresholds_use_percentiles() {
        let days: Vec<DayStat> = [10, 20, 30, 40, 5000].iter().enumerate().map(|(i, w)| day(i as i64, *w, 10.0)).collect();
        let t = thresholds(&days);
        assert_eq!(t, [20, 30, 40]);
        assert_eq!(level(5000, t), 4);
        assert_eq!(level(10, t), 1);
    }

    #[test]
    fn record_adds_up_per_day() {
        let mut st = StatsStore::in_memory(vec![]);
        st.record(50, 20.0, today());
        st.record(30, 10.0, today());
        assert!(st.days.len() == 1 && st.days[0].words == 80 && st.days[0].count == 2);
        st.record(0, 0.0, today());
        assert_eq!(st.days[0].count, 2, "nothing to record");
    }

    #[test]
    fn disk_roundtrip_and_format() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("stats.json");
        let mut st = StatsStore::new(Some(f.clone()));
        st.record(12, 3.5, today());
        let text = fs::read_to_string(&f).unwrap();
        assert_eq!(text, r#"{"version":1,"days":[{"day":"2026-12-08","words":12,"speechSeconds":3.5,"count":1}]}"#, "same format as the Mac file");
        let again = StatsStore::new(Some(f));
        assert_eq!(again.days, st.days);
        st.reset();
        assert!(StatsStore::new(Some(d.path().join("stats.json"))).days.is_empty());
    }

    #[test]
    fn corrupt_file_is_kept_aside_twice() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("stats.json");
        for round in 0..2 {
            fs::write(&f, format!("nope {round}")).unwrap();
            let _ = StatsStore::new(Some(f.clone()));
        }
        let names: Vec<String> = fs::read_dir(d.path()).unwrap().flatten().map(|e| e.file_name().to_string_lossy().into()).collect();
        assert_eq!(names.iter().filter(|n| n.starts_with("stats.unreadable")).count(), 2);
        assert!(!names.contains(&"stats.json".to_string()));
    }

    #[test]
    fn reads_a_mac_file() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("stats.json");
        fs::write(&f, r#"{"version":1,"days":[{"count":2,"day":"2026-12-07","speechSeconds":41.25,"words":96}]}"#).unwrap();
        let st = StatsStore::new(Some(f));
        assert_eq!(st.days[0].words, 96);
    }
}
