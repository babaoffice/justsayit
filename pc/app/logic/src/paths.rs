//! Where JustSayIt keeps its files on Windows: `%APPDATA%\JustSayIt` (the same folder the engine's models live in).
//! `JUSTSAYIT_DATA_DIR` overrides it (tests, a portable copy, running on another OS during development).

use std::path::PathBuf;

pub fn support_directory() -> PathBuf {
    if let Some(p) = std::env::var_os("JUSTSAYIT_DATA_DIR") {
        if !p.is_empty() {
            return PathBuf::from(p);
        }
    }
    if let Some(p) = std::env::var_os("APPDATA") {
        return PathBuf::from(p).join("JustSayIt");
    }
    // Not Windows (development on a Mac or Linux): a folder in the home directory.
    let home = std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
    home.join(".justsayit-pc")
}

pub fn history_file() -> PathBuf {
    support_directory().join("history.json")
}
pub fn stats_file() -> PathBuf {
    support_directory().join("stats.json")
}
pub fn vocab_file() -> PathBuf {
    support_directory().join("vocab.txt")
}
pub fn settings_file() -> PathBuf {
    support_directory().join("settings.json")
}
