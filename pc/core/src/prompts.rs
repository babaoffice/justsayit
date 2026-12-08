//! The cleanup prompts. Port of `Prompts.swift`.
//! The prompt files are the Swift package's own (`app/Packages/JSICore/Sources/JSICore/Resources/prompts/*.txt`),
//! embedded at compile time: one source of truth.

use crate::is_chinese;

const SPOKEN: &str = include_str!("../../../app/Packages/JSICore/Sources/JSICore/Resources/prompts/spoken.txt");
const SPOKEN_OTHER: &str = include_str!("../../../app/Packages/JSICore/Sources/JSICore/Resources/prompts/spoken_other.txt");
const WRITTEN: &str = include_str!("../../../app/Packages/JSICore/Sources/JSICore/Resources/prompts/written.txt");
const WRITTEN_OTHER: &str = include_str!("../../../app/Packages/JSICore/Sources/JSICore/Resources/prompts/written_other.txt");

/// How the cleanup model should treat a transcript.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    /// Fix recognition errors, punctuation and fillers; keep the speaker's own wording.
    Spoken,
    /// Turn speech into clean written text.
    Written,
    /// No cleanup at all (the text is pasted as recognised). It has no prompt.
    Raw,
}

/// The vocabulary list that goes into the system prompt may not be longer than this many characters.
pub const MAX_VOCAB_CHARS: usize = 1200;

/// The raw template for a prompt file by name: `spoken`, `spoken_other`, `written`, `written_other`.
pub fn template(name: &str) -> Option<&'static str> {
    match name {
        "spoken" => Some(SPOKEN),
        "spoken_other" => Some(SPOKEN_OTHER),
        "written" => Some(WRITTEN),
        "written_other" => Some(WRITTEN_OTHER),
        _ => None,
    }
}

/// Builds the chat messages `(system, user)` for the cleanup model.
///
/// The system prompt is `<mode>.txt` for Chinese and Cantonese (zh, yue) and `<mode>_other.txt` for every other
/// language, with `{vocab}` replaced by the vocabulary joined with ", " and `{lang}` by the language code
/// ("unknown" if empty). The user message is the transcript wrapped as `<<<text>>>`.
///
/// `Mode::Raw` skips cleanup: it returns an empty system prompt and the text unchanged as the user message.
pub fn cleanup_prompt(mode: Mode, lang: &str, vocab: &[String], text: &str) -> (String, String) {
    let zh = is_chinese(lang);
    let tpl = match (mode, zh) {
        (Mode::Raw, _) => return (String::new(), text.to_string()),
        (Mode::Spoken, true) => SPOKEN,
        (Mode::Spoken, false) => SPOKEN_OTHER,
        (Mode::Written, true) => WRITTEN,
        (Mode::Written, false) => WRITTEN_OTHER,
    };
    let lang = if lang.is_empty() { "unknown" } else { lang };
    let system = tpl.replace("{vocab}", &vocab_list(vocab)).replace("{lang}", lang);
    (system, format!("<<<{}>>>", defang(text)))
}

/// Breaks up the start of a chat-template control token (`<|im_start|>`, `<|endoftext|>`...) so that text from the
/// user or from `vocab.txt` can never be read by the model as one: `<|` becomes `< |`.
pub fn defang(s: &str) -> String {
    s.replace("<|", "< |")
}

/// The words joined with ", ", control tokens defanged, cut to [`MAX_VOCAB_CHARS`] at a whole word (never mid-word).
pub fn vocab_list(words: &[String]) -> String {
    let mut out = String::new();
    let mut len = 0usize;
    for w in words {
        let word = defang(w);
        let wl = word.chars().count();
        let next_len = if out.is_empty() { wl } else { len + 2 + wl };
        if next_len > MAX_VOCAB_CHARS {
            break;
        }
        if !out.is_empty() {
            out.push_str(", ");
        }
        out.push_str(&word);
        len = next_len;
    }
    out
}

/// Cleans up what the model returned: removes `<think>…</think>` blocks, surrounding `<<<` `>>>` and whitespace.
pub fn strip_model_output(output: &str) -> String {
    let mut s = remove_think_blocks(output);
    // Unclosed think block (cut off by the token limit): drop everything from it on.
    if let Some(i) = find_ci(&s, "<think>", false) {
        s.truncate(i);
    }
    // A stray closing tag: keep what comes after the last one.
    if let Some(i) = find_ci(&s, "</think>", true) {
        s = s[i + "</think>".len()..].to_string();
    }
    let mut t = crate::ucd::trim_ws_nl(&s);
    if let Some(r) = t.strip_prefix("<<<") {
        t = r;
    }
    if let Some(r) = t.strip_suffix(">>>") {
        t = r;
    }
    crate::ucd::trim_ws_nl(t).to_string()
}

/// ASCII case-insensitive search (the tags are ASCII), first or last occurrence, as a byte offset.
fn find_ci(hay: &str, needle: &str, last: bool) -> Option<usize> {
    let h = hay.as_bytes();
    let n = needle.as_bytes();
    if n.len() > h.len() {
        return None;
    }
    let matches_at = |i: usize| h[i..i + n.len()].eq_ignore_ascii_case(n);
    if last {
        (0..=h.len() - n.len()).rev().find(|&i| matches_at(i))
    } else {
        (0..=h.len() - n.len()).find(|&i| matches_at(i))
    }
}

/// Removes every complete `<think>…</think>` block (case-insensitive, lazy, any content including newlines).
fn remove_think_blocks(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    loop {
        let Some(start) = find_ci(rest, "<think>", false) else {
            out.push_str(rest);
            return out;
        };
        let after = &rest[start + "<think>".len()..];
        match find_ci(after, "</think>", false) {
            Some(end) => {
                out.push_str(&rest[..start]);
                rest = &after[end + "</think>".len()..];
            }
            None => {
                out.push_str(rest);
                return out;
            }
        }
    }
}

#[cfg(test)]
mod tests;
