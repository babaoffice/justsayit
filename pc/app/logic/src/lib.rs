//! JustSayIt for Windows: the pure logic of the app shell.
//!
//! Everything here is a port of a Swift file of the Mac app (v0.4.1) and is tested on any OS:
//!
//! | module            | Mac source                                   |
//! |-------------------|----------------------------------------------|
//! | `state_machine`   | `DictationStateMachine.swift`                |
//! | `dictation_key`   | `DictationKey.swift`, `Hotkey.swift`         |
//! | `paste_text`      | `PasteText.swift` (+ the Windows rules)      |
//! | `deliver`         | `App.swift` `deliver`                        |
//! | `level_meter`     | `LevelMeter.swift`                           |
//! | `stats`           | `StatsStore.swift`                           |
//! | `history`         | `HistoryStore.swift`                         |
//! | `vocab`           | `DictionaryView.swift` (`VocabularyStore`)   |
//! | `private_files`   | `PrivateFiles.swift`                         |
//! | `format`          | `Glass.swift`, `Engine.swift` helpers        |

pub mod deliver;
pub mod dictation_key;
pub mod format;
pub mod history;
pub mod level_meter;
pub mod paste_text;
pub mod paths;
pub mod private_files;
pub mod resample;
pub mod settings;
pub mod state_machine;
pub mod stats;
pub mod vocab;

/// The cleanup mode (Spoken / Written / Raw). The raw names are what `settings.json` and `history.json` store, the
/// same as the Mac app.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize, Default)]
#[serde(rename_all = "lowercase")]
pub enum Mode {
    #[default]
    Spoken,
    Written,
    Raw,
}

impl Mode {
    pub fn as_str(self) -> &'static str {
        match self {
            Mode::Spoken => "spoken",
            Mode::Written => "written",
            Mode::Raw => "raw",
        }
    }

    pub fn parse(s: &str) -> Option<Mode> {
        match s {
            "spoken" => Some(Mode::Spoken),
            "written" => Some(Mode::Written),
            "raw" => Some(Mode::Raw),
            _ => None,
        }
    }
}
