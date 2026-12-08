//! Cleanup guard and hallucination filter. Port of `Guard.swift` and the filter in `TextRules.swift`.

use crate::ucd;
use regex::{Regex, RegexBuilder};
use std::collections::HashSet;
use std::sync::OnceLock;

// MARK: - Cleanup guard

#[derive(Clone, Copy, PartialEq, Eq)]
enum Script {
    // The order breaks ties, as in the Python version.
    Han = 0,
    Kana,
    Hangul,
    Latin,
    Cyrillic,
    Arabic,
    Thai,
}
const SCRIPTS: [Script; 7] = [
    Script::Han,
    Script::Kana,
    Script::Hangul,
    Script::Latin,
    Script::Cyrillic,
    Script::Arabic,
    Script::Thai,
];

fn script_of(c: char) -> Option<Script> {
    match c as u32 {
        0x4E00..=0x9FFF => Some(Script::Han),
        0x3040..=0x30FF => Some(Script::Kana),
        0xAC00..=0xD7AF => Some(Script::Hangul),
        0x41..=0x5A | 0x61..=0x7A | 0xC0..=0x24F => Some(Script::Latin),
        0x0400..=0x04FF => Some(Script::Cyrillic),
        0x0600..=0x06FF => Some(Script::Arabic),
        0x0E00..=0x0E7F => Some(Script::Thai),
        _ => None,
    }
}

/// The writing system that has the most characters in `s`. Japanese mixes three scripts,
/// so for `japanese` kanji and kana are counted together (as `Han`).
fn main_script(s: &str, japanese: bool) -> Option<Script> {
    let mut counts = [0usize; 7];
    for c in s.chars() {
        let Some(mut sc) = script_of(c) else { continue };
        if japanese && sc == Script::Kana {
            sc = Script::Han;
        }
        counts[sc as usize] += 1;
    }
    let mut best = None;
    let mut best_count = 0;
    for sc in SCRIPTS {
        if counts[sc as usize] > best_count {
            best = Some(sc);
            best_count = counts[sc as usize];
        }
    }
    best
}

fn han_count(s: &str) -> usize {
    s.chars().filter(|&c| script_of(c) == Some(Script::Han)).count()
}

/// Rejects cleanups that answered, summarised, translated or rewrote the text instead of fixing it.
///
/// - The length ratio `cleaned / raw` (in Unicode characters) must be within 0.5 to 1.6.
/// - Chinese (zh, yue): the output must still contain Han characters.
/// - Any other language: same main writing system as the raw text, and no new Han characters.
///   For Japanese, hiragana, katakana and kanji count as one script, and kanji may be added
///   (「かいぎ」 -> 「会議」).
pub fn accept_cleanup(raw: &str, cleaned: &str, lang: &str) -> bool {
    if cleaned.is_empty() {
        return false;
    }
    // 0.5 <= cleaned/raw <= 1.6, in integers so the boundaries are exact.
    let c = cleaned.chars().count();
    let r = raw.chars().count().max(1);
    if 2 * c < r || 5 * c > 8 * r {
        return false;
    }
    if crate::is_chinese(lang) {
        return han_count(cleaned) > 0;
    }
    let ja = lang == "ja";
    if main_script(raw, ja) != main_script(cleaned, ja) {
        return false;
    }
    ja || han_count(cleaned) <= han_count(raw)
}

// MARK: - Hallucination filter

/// Speech shorter than this makes a stock phrase suspicious.
pub const SHORT_SPEECH_SECONDS: f64 = 1.5;

/// Whisper turns silence or noise into stock phrases ("Thank you.", "Thanks for watching!", ...).
/// Returns true when `text` should be dropped, assuming the speech was very short (the strictest setting):
/// a credit line ("Closed captioning by ...", "字幕由...提供") or a known stock phrase, alone or repeated.
///
/// Use [`is_likely_hallucination`] when the VAD speech length is known: a stock phrase after 1.5 s or more of
/// real speech is kept, because people do say "thank you".
pub fn is_hallucination(text: &str) -> bool {
    is_likely_hallucination(text, 0.0)
}

/// Returns true when `text` should be dropped:
/// - any text that credits captions or subtitles ("Closed captioning by ...", "Subtitles by ...", "字幕由...提供"), at any length of speech;
/// - a known stock phrase (alone, or repeated) when the speech was shorter than 1.5 seconds.
pub fn is_likely_hallucination(text: &str, speech_seconds: f64) -> bool {
    let trimmed = ucd::trim_ws_nl(text);
    if trimmed.is_empty() {
        return false;
    }
    if credit_patterns().iter().any(|re| re.is_match(trimmed)) {
        return true;
    }
    if speech_seconds >= SHORT_SPEECH_SECONDS {
        return false;
    }
    // Every sentence must be a known phrase ("Thank you. Thank you." counts).
    let parts = split_sentences(trimmed);
    let known = known_phrases();
    !parts.is_empty() && parts.iter().all(|p| known.contains(p.as_str()))
}

/// Lowercased phrases with punctuation removed and spaces collapsed (then spaces removed).
fn known_phrases() -> &'static HashSet<String> {
    static S: OnceLock<HashSet<String>> = OnceLock::new();
    S.get_or_init(|| {
        const PHRASES: &[&str] = &[
            // English
            "thank you", "thanks", "thank you very much", "thank you so much", "thanks for watching",
            "thank you for watching", "thanks for watching this video", "thank you for watching this video",
            "thanks for listening", "thank you for listening", "thank you for your attention",
            "and ill see you next time", "ill see you next time", "see you next time", "see you in the next video",
            "see you in the next one", "see you later", "bye", "bye bye", "goodbye",
            "please subscribe", "please subscribe to my channel", "please like and subscribe",
            "like and subscribe", "dont forget to subscribe", "subscribe to my channel", "subscribe",
            "you", "the end",
            // Chinese (Simplified + Traditional)
            "謝謝", "谢谢", "謝謝大家", "谢谢大家", "謝謝觀看", "谢谢观看", "謝謝收看", "谢谢收看", "感謝觀看", "感谢观看",
            "感謝收看", "感谢收看", "謝謝你的觀看", "谢谢你的观看", "謝謝您的觀看", "谢谢您的观看",
            "謝謝大家收看", "谢谢大家收看", "謝謝大家觀看", "谢谢大家观看",
            "請訂閱", "请订阅", "請訂閱我的頻道", "请订阅我的频道", "請不吝點贊訂閱轉發打賞支持明鏡與點點欄目",
            "请不吝点赞订阅转发打赏支持明镜与点点栏目", "請不吝點贊訂閱", "请不吝点赞订阅", "請不吝點贊", "请不吝点赞",
            "下集再見", "下期再見", "下期见", "下期見", "下次再見", "下次再见", "我們下次見", "我们下次见", "再見", "再见", "拜拜",
            "謝謝觀賞", "谢谢观赏", "喜歡請訂閱", "喜欢请订阅", "點讚訂閱", "点赞订阅",
            // Japanese
            "ご視聴ありがとうございました", "ご視聴ありがとうございます", "ありがとうございました", "ありがとうございます",
            "チャンネル登録お願いします", "チャンネル登録をお願いします", "チャンネル登録よろしくお願いします",
            "最後までご視聴いただきありがとうございました", "おやすみなさい",
            // Korean
            "시청해 주셔서 감사합니다", "시청해주셔서 감사합니다", "구독과 좋아요 부탁드립니다", "감사합니다",
            // Other common ones
            "gracias", "gracias por ver el video", "merci", "merci davoir regardé cette vidéo", "danke", "danke fürs zuschauen",
            "vielen dank", "untertitel der amara.org-community",
        ];
        PHRASES.iter().map(|p| squash(p)).collect()
    })
}

/// "captioning by", "subtitles by" and friends; matches anywhere in the text.
fn credit_patterns() -> &'static [Regex] {
    static R: OnceLock<Vec<Regex>> = OnceLock::new();
    R.get_or_init(|| {
        [
            r"(closed[\s-]*)?captioning\s+(provided\s+)?by",
            r"(closed[\s-]*)?captions?\s+(provided\s+)?by",
            r"sub[\s-]*titles?\s+(provided\s+|made\s+)?(by|from)",
            r"sub[\s-]*titled\s+by",
            r"amara\.org",
            r"字幕\s*(由.{0,30}(提供|製作|制作|翻[译譯])|提供|志[愿願]者|by)",
            r"由.{1,30}提供字幕",
            r"[请請]不[吝啬吝嗇]*[点點][赞贊]",
            r"자막\s*(제공|by)",
        ]
        .iter()
        .map(|p| RegexBuilder::new(p).case_insensitive(true).build().expect("valid regex"))
        .collect()
    })
}

/// Lowercases, folds curly apostrophes, drops punctuation and symbols, collapses spaces.
fn normalize(s: &str) -> String {
    let mut out = String::new();
    let mut last_space = true;
    for ch in s.to_lowercase().chars() {
        if ucd::is_punct(ch) || ucd::is_symbol(ch) {
            // Apostrophes join ("I'll" -> "ill"); other punctuation separates words.
            if ch == '\'' || ch == '\u{2019}' || ch == '\u{2018}' {
                continue;
            }
            if !last_space {
                out.push(' ');
                last_space = true;
            }
        } else if ucd::is_ws_nl(ch) {
            if !last_space {
                out.push(' ');
                last_space = true;
            }
        } else {
            out.push(ch);
            last_space = false;
        }
    }
    ucd::trim_blank(&out).to_string()
}

/// `normalize` with the spaces removed, so Chinese phrases match however the transcript spaced them.
fn squash(s: &str) -> String {
    normalize(s).replace(' ', "")
}

/// Splits on sentence punctuation (ASCII and CJK), normalises each part, drops empty parts.
fn split_sentences(s: &str) -> Vec<String> {
    let mut parts = Vec::new();
    let mut current = String::new();
    for ch in s.chars() {
        if ".!?。！？\n…".contains(ch) {
            parts.push(std::mem::take(&mut current));
        } else {
            current.push(ch);
        }
    }
    parts.push(current);
    parts.iter().map(|p| squash(p)).filter(|p| !p.is_empty()).collect()
}

#[cfg(test)]
mod tests;
