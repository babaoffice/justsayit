//! Text rules: Simplified -> Traditional (+ Hong Kong wording fixes), output sanitising, question marks.
//! Port of `TextRules.swift`.

mod hans_hant;

/// Converts Simplified Chinese to Traditional (same rules as the ICU `Hans-Hant` transform the Mac app uses),
/// then applies [`fix_hai`] and [`fix_reply`].
/// Text with no Simplified characters (English, already-Traditional Chinese, empty) comes back unchanged.
pub fn to_traditional(s: &str) -> String {
    let converted = hans_hant::convert(s);
    fix_reply(&fix_hai(&converted))
}

/// ICU turns 回复 into 回復 (recover). For "reply", Hong Kong and Taiwan write 回覆, so fix the clear reply phrases.
/// 回復正常 / 回復健康 (recover) stay as they are.
pub fn fix_reply(s: &str) -> String {
    const PAIRS: [(&str, &str); 14] = [
        ("自動回復", "自動回覆"),
        ("快速回復", "快速回覆"),
        ("盡快回復", "盡快回覆"),
        ("回復訊息", "回覆訊息"),
        ("回復信息", "回覆信息"),
        ("回復郵件", "回覆郵件"),
        ("回復客", "回覆客"),
        ("回復你", "回覆你"),
        ("回復佢", "回覆佢"),
        ("回復我", "回覆我"),
        ("回復他", "回覆他"),
        ("回復她", "回覆她"),
        ("回復email", "回覆email"),
        ("回復 email", "回覆 email"),
    ];
    let mut t = s.to_string();
    for (a, b) in PAIRS {
        if t.contains(a) {
            t = t.replace(a, b);
        }
    }
    t
}

/// SenseVoice often writes the Cantonese 係 as 系. Rewrites 系 to 係 where that is unambiguous:
/// before one of 咪唔啦囉喎嘅咗, or after one of 唔就都即又仲.
///
/// It leaves 系 alone when the next character makes a word with it (系統, 系列, 系數, 系譜),
/// so 「都系統一」 stays 「都系統一」.
pub fn fix_hai(s: &str) -> String {
    if !s.contains('系') {
        return s.to_string();
    }
    const BEFORE: &str = "咪唔啦囉喎嘅咗";
    const AFTER: &str = "唔就都即又仲";
    const WORD_SECOND: &str = "統统列數数譜谱";
    let chars: Vec<char> = s.chars().collect();
    let mut out = String::with_capacity(s.len());
    for (i, &c) in chars.iter().enumerate() {
        if c != '系' {
            out.push(c);
            continue;
        }
        let next = chars.get(i + 1).copied();
        let prev = if i > 0 { Some(chars[i - 1]) } else { None };
        if next.is_some_and(|n| WORD_SECOND.contains(n)) {
            out.push(c);
            continue;
        }
        if next.is_some_and(|n| BEFORE.contains(n)) || prev.is_some_and(|p| AFTER.contains(p)) {
            out.push('係');
        } else {
            out.push(c);
        }
    }
    out
}

/// True for characters that must never reach the focused app: control characters (ESC, NUL, DEL, C1),
/// line/paragraph separators, bidi overrides and isolates, BOM, interlinear annotation marks.
/// `\n` and `\t` are kept.
fn is_unsafe(c: char) -> bool {
    matches!(c as u32,
        0x00..=0x08 | 0x0B | 0x0C | 0x0E..=0x1F | 0x7F..=0x9F
        | 0x2028 | 0x2029 | 0x202A..=0x202E | 0x2066..=0x2069 | 0xFEFF | 0xFFF9..=0xFFFB)
}

/// Makes text safe to paste into any app: normalises `\r\n` and `\r` to `\n`, then removes control
/// characters and bidi overrides. Keeps `\n` and `\t`.
pub fn sanitize(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut previous_was_cr = false;
    for c in s.chars() {
        if c == '\r' {
            out.push('\n');
            previous_was_cr = true;
            continue;
        }
        let after_cr = previous_was_cr;
        previous_was_cr = false;
        if c == '\n' && after_cr {
            continue;
        }
        if is_unsafe(c) {
            continue;
        }
        out.push(c);
    }
    out
}

/// The cleanup model often leaves 。 after a Chinese question when the recogniser already wrote one. If the last
/// sentence is clearly a question, the final 。 becomes ？. Conservative: the sentence has to start with a question
/// word (點樣, 幾時, 如何, 可唔可以 ...) or end with a question particle or word (嗎, 呢, 咩, 點樣 ...), so
/// 「我唔知點樣做。」 and 「呢個好貴。」 stay as they are.
pub fn fix_question_mark(s: &str) -> String {
    let Some(body) = s.strip_suffix('。') else {
        return s.to_string();
    };
    let last = body
        .rsplit(['。', '！', '？', '!', '?', '\n'])
        .next()
        .unwrap_or(body);
    let sentence = crate::ucd::trim_blank(last);
    const STARTS: [&str; 23] = [
        "點樣", "點解", "幾時", "邊個", "邊度", "邊啲", "幾多", "如何", "為什麼", "為甚麼", "什麼時候", "怎麼", "怎樣", "係咪",
        "是否", "有冇", "可唔可以", "可不可以", "得唔得", "好唔好", "你係咪", "你有冇", "你可唔可以",
    ];
    const ENDS: [&str; 11] = ["嗎", "呢", "咩", "點樣", "如何", "幾多", "邊度", "邊個", "幾時", "吖", "麼"];
    if STARTS.iter().any(|p| sentence.starts_with(p)) || ENDS.iter().any(|p| sentence.ends_with(p)) {
        let mut r = body.to_string();
        r.push('？');
        return r;
    }
    s.to_string()
}

#[cfg(test)]
mod tests;
