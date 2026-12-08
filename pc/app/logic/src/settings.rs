//! The app's own settings, in `%APPDATA%\JustSayIt\settings.json` (the Mac app keeps the same values in UserDefaults
//! under the same names: `mode`, `dictationKey`, `recordingStyle`, `showResultCard`, `resultCardPosition`,
//! `historyRetention`). Unknown or missing fields fall back to the defaults, so an older or newer file still loads.

use serde::{Deserialize, Serialize};
use std::path::PathBuf;

use crate::dictation_key::DictationKey;
use crate::history::HistoryRetention;
use crate::private_files::{self, ReadResult};
use crate::state_machine::RecordingStyle;
use crate::Mode;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    pub version: u32,
    pub mode: Mode,
    /// "mod:163" or "custom:32:3" (see `DictationKey::storage`).
    pub dictation_key: String,
    pub recording_style: RecordingStyle,
    pub show_result_card: bool,
    /// "centre" (default) or "bottom".
    pub result_card_position: String,
    pub history_retention: HistoryRetention,
    /// The first-run welcome (microphone note, model download) has been seen and closed.
    pub welcome_done: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            version: 1,
            mode: Mode::Spoken,
            dictation_key: DictationKey::default().storage(),
            recording_style: RecordingStyle::Tap,
            show_result_card: true,
            result_card_position: "centre".into(),
            history_retention: HistoryRetention::Forever,
            welcome_done: false,
        }
    }
}

impl Settings {
    pub fn key(&self) -> DictationKey {
        DictationKey::from_storage(&self.dictation_key).unwrap_or_default()
    }

    pub fn card_at_bottom(&self) -> bool {
        self.result_card_position == "bottom"
    }

    pub fn load(path: &PathBuf) -> Self {
        match private_files::read_capped(path, 1 << 20) {
            ReadResult::Data(d) => match serde_json::from_slice::<Settings>(&d) {
                Ok(mut s) => {
                    if s.result_card_position != "bottom" {
                        s.result_card_position = "centre".into();
                    }
                    s
                }
                Err(_) => {
                    private_files::move_aside_unreadable(path);
                    Self::default()
                }
            },
            ReadResult::TooLarge => {
                private_files::move_aside_unreadable(path);
                Self::default()
            }
            ReadResult::Missing => Self::default(),
        }
    }

    pub fn save(&self, path: &PathBuf) {
        if let Ok(json) = serde_json::to_string_pretty(self) {
            let _ = private_files::write_private(&json, path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_match_the_mac_app() {
        let s = Settings::default();
        assert_eq!(s.recording_style, RecordingStyle::Tap);
        assert_eq!(s.mode, Mode::Spoken);
        assert!(s.show_result_card);
        assert_eq!(s.history_retention, HistoryRetention::Forever);
        assert_eq!(s.key(), DictationKey::default());
        assert!(!s.card_at_bottom());
    }

    #[test]
    fn roundtrip_and_partial_files() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("settings.json");
        let mut s = Settings::default();
        s.mode = Mode::Written;
        s.recording_style = RecordingStyle::Both;
        s.history_retention = HistoryRetention::Days30;
        s.result_card_position = "bottom".into();
        s.save(&f);
        assert_eq!(Settings::load(&f), s);
        std::fs::write(&f, r#"{"mode":"raw","somethingNew":1}"#).unwrap();
        let p = Settings::load(&f);
        assert_eq!(p.mode, Mode::Raw);
        assert_eq!(p.recording_style, RecordingStyle::Tap, "missing fields use the defaults");
    }

    #[test]
    fn broken_file_is_kept_aside() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("settings.json");
        std::fs::write(&f, "not json").unwrap();
        assert_eq!(Settings::load(&f), Settings::default());
        assert!(!f.exists());
        assert!(d.path().join("settings.unreadable.json").exists());
    }

    #[test]
    fn a_bad_key_falls_back_to_the_default() {
        let mut s = Settings::default();
        s.dictation_key = "custom:27:1".into(); // Esc
        assert_eq!(s.key(), DictationKey::default());
    }
}
