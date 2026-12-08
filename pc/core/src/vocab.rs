//! The user's own words (names, products) that the speech and cleanup models should spell exactly.
//! Stored one per line in `vocab.txt` inside the support folder. Port of `Vocabulary.swift`.

use crate::fsutil;
use std::fs::File;
use std::io::{self, Read};
use std::path::Path;

/// What a new `vocab.txt` starts with.
pub const DEFAULT_TEXT: &str = "JustSayIt\nClaude\nClaude Code\nChatDaddy\nWhatsApp\n";
/// At most this many words are used...
pub const MAX_WORDS: usize = 150;
/// ...and each is cut to this many characters, so a runaway file cannot blow up every prompt.
pub const MAX_WORD_LENGTH: usize = 80;
/// `vocab.txt` is read only up to this size; the rest of a bigger file is ignored.
pub const MAX_FILE_BYTES: usize = 128 * 1024;

/// The words a fresh `vocab.txt` starts with.
pub fn default_words() -> Vec<String> {
    parse(DEFAULT_TEXT)
}

/// Reads the vocabulary from the file at `path` (normally `<support_dir>/vocab.txt`), creating the folder
/// (private) and the file (private, with the default words) if missing. Blank lines are skipped and whitespace
/// is trimmed. On any I/O error this returns what could be read (the default words if the file could not be
/// created, nothing if it could not be read); use [`try_load`] to see the error.
pub fn load(path: &Path) -> Vec<String> {
    match try_load(path) {
        Ok(w) => w,
        Err(_) if !path.exists() => default_words(),
        Err(_) => Vec::new(),
    }
}

/// Like [`load`], but returns the I/O error.
pub fn try_load(path: &Path) -> io::Result<Vec<String>> {
    if !path.exists() {
        if let Some(dir) = path.parent() {
            fsutil::ensure_private_dir(dir)?;
        }
        fsutil::write_private(path, DEFAULT_TEXT.as_bytes())?;
    }
    let mut f = File::open(path)?;
    let mut data = Vec::new();
    (&mut f).take(MAX_FILE_BYTES as u64).read_to_end(&mut data)?;
    // A file that was cut at the limit ends in a half line (maybe half a character): keep whole lines only.
    if data.len() == MAX_FILE_BYTES {
        let mut one = [0u8; 1];
        if f.read(&mut one)? == 1 {
            if let Some(nl) = data.iter().rposition(|&b| b == b'\n') {
                data.truncate(nl);
            }
        }
    }
    // Invalid bytes become U+FFFD, like errors="replace".
    Ok(parse(&String::from_utf8_lossy(&data)))
}

/// Writes the words, one per line, to `path` (private file, atomic replace). Words are trimmed; empty ones skipped.
pub fn save(path: &Path, words: &[String]) -> io::Result<()> {
    if let Some(dir) = path.parent() {
        fsutil::ensure_private_dir(dir)?;
    }
    let mut text = String::new();
    for w in words {
        let w = crate::ucd::trim_ws_nl(w);
        if w.is_empty() || w.contains(['\n', '\r']) {
            continue;
        }
        text.push_str(w);
        text.push('\n');
    }
    fsutil::write_private(path, text.as_bytes())
}

/// Splits vocabulary text into words (trimmed, non-empty, length- and count-limited).
pub fn parse(text: &str) -> Vec<String> {
    text.split(['\n', '\r', '\u{0B}', '\u{0C}', '\u{85}', '\u{2028}', '\u{2029}'])
        .map(|l| crate::ucd::trim_ws_nl(l).chars().take(MAX_WORD_LENGTH).collect::<String>())
        .filter(|w| !w.is_empty())
        .take(MAX_WORDS)
        .collect()
}

#[cfg(test)]
mod tests;
