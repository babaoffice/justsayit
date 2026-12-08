//! "Words" for the stats. Port of `app/Sources/JustSayIt/WordCount.swift`:
//! - every Han character and every kana counts as one word (Chinese, Japanese);
//! - every run of letters or digits in other scripts counts as one, apostrophes and hyphens inside it stay inside.
//!   That includes Korean: Hangul is written with spaces, so it counts words, not syllables;
//! - Thai, Lao, Khmer and Myanmar have no spaces between words, so the letter clusters are counted and divided by
//!   about 5 (an average word) as an estimate.

use crate::ucd;

/// Number of words in `s` (see the module docs).
pub fn count(s: &str) -> usize {
    let mut n = 0usize;
    let mut in_word = false;
    let mut clusters = 0usize;
    for c in s.chars() {
        if is_cjk(c) {
            n += 1;
            in_word = false;
        } else if is_unspaced(c) {
            if !ucd::is_nonspacing_mark(c) {
                clusters += 1; // marks sit on a letter: same cluster
            }
            in_word = false;
        } else if ucd::is_alnum(c) {
            if !in_word {
                n += 1;
                in_word = true;
            }
        } else if in_word && (c == '\'' || c == '\u{2019}' || c == '-') {
            continue;
        } else {
            in_word = false;
        }
    }
    if clusters > 0 {
        n += ((clusters as f64 / 5.0).round() as usize).max(1);
    }
    n
}

/// Han ideographs and kana: one word each.
fn is_cjk(c: char) -> bool {
    matches!(c as u32, 0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF | 0x20000..=0x2FA1F | 0x3040..=0x30FF)
}

/// Scripts written without spaces between words: Thai, Lao, Khmer (and its symbols), Myanmar (and its extensions).
fn is_unspaced(c: char) -> bool {
    matches!(c as u32, 0x0E00..=0x0EFF | 0x1780..=0x17FF | 0x19E0..=0x19FF | 0x1000..=0x109F | 0xA9E0..=0xA9FF | 0xAA60..=0xAA7F)
}

#[cfg(test)]
mod tests {
    use super::count;

    #[test]
    fn selfcheck_cases_from_swift() {
        assert_eq!(count("你好世界"), 4);
        assert_eq!(count("Hello, don't stop"), 3);
        assert_eq!(count("今日 meeting 三點"), 5);
        assert_eq!(count(""), 0);
    }

    #[test]
    fn apostrophes_and_hyphens_stay_inside_a_word() {
        assert_eq!(count("it's well-known, isn\u{2019}t it"), 4);
        assert_eq!(count("a - b"), 2);
        assert_eq!(count("-- ' --"), 0);
    }

    #[test]
    fn digits_and_letters_run_together() {
        assert_eq!(count("abc123 4.5"), 3);
        assert_eq!(count("COVID19"), 1);
    }

    #[test]
    fn kana_and_korean() {
        assert_eq!(count("こんにちは"), 5);
        assert_eq!(count("내일 회의에서 만나요"), 3);
    }

    #[test]
    fn thai_is_estimated_from_clusters() {
        // 5 letters (no marks) -> 1 word; 10 letters -> 2; at least 1
        assert_eq!(count("กขคงจ"), 1);
        assert_eq!(count("กขคงจฉชซฌญ"), 2);
        assert_eq!(count("ก"), 1);
        // a combining mark (Mn, U+0E31) does not add a cluster
        assert_eq!(count("กั"), 1);
        assert_eq!(count("hello กขคงจ world"), 3);
    }
}
