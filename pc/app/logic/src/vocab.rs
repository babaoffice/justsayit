//! `vocab.txt`: one word or phrase per line, edited from the Dictionary page (port of `VocabularyStore` and
//! `Vocabulary.swift`). Saved in the format the engine reads (one per line, atomic), so the engine picks a change up with
//! the next dictation.

use std::path::PathBuf;

use crate::private_files::{self, ReadResult};

/// What a new `vocab.txt` starts with.
pub const DEFAULT_TEXT: &str = "JustSayIt\nClaude\nClaude Code\nChatDaddy\nWhatsApp\n";
/// At most this many words are used, and each is cut to `MAX_WORD_LENGTH` characters, so a runaway file cannot blow up
/// every prompt.
pub const MAX_WORDS: usize = 150;
pub const MAX_WORD_LENGTH: usize = 80;
/// `vocab.txt` is read only up to this size; the rest of a bigger file is ignored.
pub const MAX_FILE_BYTES: u64 = 128 * 1024;

/// Splits vocabulary text into words (trimmed, non-empty, length- and count-limited).
pub fn parse(text: &str) -> Vec<String> {
    text.lines()
        .map(|l| l.trim().chars().take(MAX_WORD_LENGTH).collect::<String>())
        .filter(|l| !l.is_empty())
        .take(MAX_WORDS)
        .collect()
}

#[derive(Debug, PartialEq, Eq)]
pub enum VocabError {
    /// Nothing to do (an empty entry): no message.
    Empty,
    Message(String),
}

pub struct VocabularyStore {
    pub words: Vec<String>,
    path: Option<PathBuf>,
}

impl VocabularyStore {
    pub fn new(path: PathBuf) -> Self {
        let mut s = Self { words: vec![], path: Some(path) };
        s.reload();
        s
    }

    pub fn in_memory(words: Vec<String>) -> Self {
        Self { words, path: None }
    }

    pub fn path(&self) -> Option<&PathBuf> {
        self.path.as_ref()
    }

    /// Reads the file again (it may have been edited in Notepad meanwhile); creates the starter file if missing.
    pub fn reload(&mut self) {
        let Some(path) = self.path.clone() else { return };
        if !path.exists() {
            let _ = private_files::write_private(DEFAULT_TEXT, &path);
        }
        match private_files::read_capped(&path, u64::MAX >> 1) {
            ReadResult::Data(mut bytes) => {
                if bytes.len() as u64 > MAX_FILE_BYTES {
                    bytes.truncate(MAX_FILE_BYTES as usize);
                    // cut in the middle of a line: keep whole lines only
                    if let Some(nl) = bytes.iter().rposition(|b| *b == b'\n') {
                        bytes.truncate(nl);
                    }
                }
                self.words = parse(&String::from_utf8_lossy(&bytes));
            }
            _ => {}
        }
    }

    pub fn add(&mut self, raw: &str) -> Result<(), VocabError> {
        let w = self.validated(raw, None)?;
        self.words.push(w);
        self.save()
    }

    pub fn rename(&mut self, old: &str, raw: &str) -> Result<(), VocabError> {
        let Some(i) = self.words.iter().position(|w| w == old) else { return Err(VocabError::Empty) };
        let w = self.validated(raw, Some(old))?;
        self.words[i] = w;
        self.save()
    }

    pub fn delete(&mut self, word: &str) {
        self.words.retain(|w| w != word);
        let _ = self.save();
    }

    fn validated(&self, raw: &str, replacing: Option<&str>) -> Result<String, VocabError> {
        let one_line = raw.lines().collect::<Vec<_>>().join(" ");
        let w = one_line.trim().to_string();
        if w.is_empty() {
            return Err(VocabError::Empty);
        }
        if w.chars().count() > MAX_WORD_LENGTH {
            return Err(VocabError::Message(format!("Too long: keep each entry under {MAX_WORD_LENGTH} characters.")));
        }
        let lower = w.to_lowercase();
        if self.words.iter().any(|x| x.to_lowercase() == lower && Some(x.as_str()) != replacing) {
            return Err(VocabError::Message(format!("\u{201C}{w}\u{201D} is already in the list.")));
        }
        if replacing.is_none() && self.words.len() >= MAX_WORDS {
            return Err(VocabError::Message(format!("The list is full ({MAX_WORDS} entries).")));
        }
        Ok(w)
    }

    fn save(&self) -> Result<(), VocabError> {
        let Some(path) = &self.path else { return Ok(()) };
        private_files::write_private(&(self.words.join("\n") + "\n"), path).map_err(|e| VocabError::Message(format!("Couldn't save: {e}")))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_trims_and_limits() {
        assert_eq!(parse("  a  \n\n b\r\n"), ["a", "b"]);
        let long = "x".repeat(200);
        assert_eq!(parse(&long)[0].chars().count(), MAX_WORD_LENGTH);
        let many: String = (0..300).map(|i| format!("w{i}\n")).collect();
        assert_eq!(parse(&many).len(), MAX_WORDS);
    }

    #[test]
    fn starter_file_and_edits() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("vocab.txt");
        let mut v = VocabularyStore::new(f.clone());
        assert_eq!(v.words, ["JustSayIt", "Claude", "Claude Code", "ChatDaddy", "WhatsApp"]);
        v.add("Kenny Lim").unwrap();
        assert_eq!(v.add("kenny lim"), Err(VocabError::Message("\u{201C}kenny lim\u{201D} is already in the list.".into())), "duplicates ignore case");
        assert_eq!(v.add("   "), Err(VocabError::Empty));
        assert!(matches!(v.add(&"y".repeat(81)), Err(VocabError::Message(_))));
        v.rename("Kenny Lim", "Kenny Lim Kam Ho").unwrap();
        v.rename("Claude", "claude").unwrap(); // renaming to its own different case is fine
        v.delete("WhatsApp");
        let again = VocabularyStore::new(f.clone());
        assert_eq!(again.words, ["JustSayIt", "claude", "Claude Code", "ChatDaddy", "Kenny Lim Kam Ho"]);
        assert!(std::fs::read_to_string(&f).unwrap().ends_with("Kenny Lim Kam Ho\n"));
    }

    #[test]
    fn list_can_be_full() {
        let words: Vec<String> = (0..MAX_WORDS).map(|i| format!("w{i}")).collect();
        let mut v = VocabularyStore::in_memory(words);
        assert_eq!(v.add("one more"), Err(VocabError::Message("The list is full (150 entries).".into())));
    }

    #[test]
    fn a_pasted_line_break_becomes_a_space() {
        let mut v = VocabularyStore::in_memory(vec![]);
        v.add("Dr.\nBaBa").unwrap();
        assert_eq!(v.words, ["Dr. BaBa"]);
    }
}
