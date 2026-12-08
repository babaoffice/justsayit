//! Where JustSayIt keeps its files on disk. Port of `Paths.swift`.
//!
//! - macOS: `~/Library/Application Support/JustSayIt`
//! - Windows: `%APPDATA%\JustSayIt` (the roaming AppData folder; models are in `models\`)
//! - Linux: `$XDG_DATA_HOME/JustSayIt` (default `~/.local/share/JustSayIt`)
//!
//! Private files and folders: on Unix the folder is created with mode 0700 and files with 0600. On Windows there
//! is no mode: a new folder under the user's own profile (`%APPDATA%`) inherits an ACL that only gives access to
//! that user, SYSTEM and Administrators, so nothing extra is set (a per-user ACL, same as Chrome and VS Code use for
//! their profile folders). Do not point the support folder at a shared location.

use std::path::PathBuf;

/// The support folder (not created by this call; use [`ensure_support_dir`]).
pub fn support_dir() -> PathBuf {
    #[cfg(windows)]
    let base = dirs::config_dir(); // %APPDATA% (Roaming)
    #[cfg(not(windows))]
    let base = dirs::data_dir(); // macOS: ~/Library/Application Support, Linux: ~/.local/share
    base.or_else(|| dirs::home_dir().map(|h| h.join(".local").join("share")))
        .unwrap_or_else(|| PathBuf::from("."))
        .join("JustSayIt")
}

/// `<support>/models`, where the `ModelManager` installs the downloaded model files.
pub fn models_dir() -> PathBuf {
    support_dir().join("models")
}

/// `<support>/vocab.txt`
pub fn vocab_file() -> PathBuf {
    support_dir().join("vocab.txt")
}

/// Creates the support folder (private: 0700 on Unix) and returns its path.
pub fn ensure_support_dir() -> std::io::Result<PathBuf> {
    let d = support_dir();
    crate::fsutil::ensure_private_dir(&d)?;
    Ok(d)
}

pub use crate::fsutil::ensure_private_dir;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn folder_names() {
        let s = support_dir();
        assert_eq!(s.file_name().unwrap(), "JustSayIt");
        assert_eq!(models_dir(), s.join("models"));
        assert_eq!(vocab_file(), s.join("vocab.txt"));
        #[cfg(target_os = "macos")]
        assert!(s.ends_with("Library/Application Support/JustSayIt"));
        #[cfg(windows)]
        assert!(s.to_string_lossy().contains("AppData"));
    }
}
