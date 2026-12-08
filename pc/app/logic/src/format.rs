//! Small text helpers shared by the tray menu, the overlay and the window (ports of the helpers in `Glass.swift`
//! and `Engine.swift`).

/// Language names for the codes the engine reports ("yue" is Cantonese).
pub fn language_name(lang: Option<&str>) -> Option<&'static str> {
    let l = lang?.to_lowercase();
    let base = l.split(|c| c == '-' || c == '_').next()?.to_string();
    Some(match base.as_str() {
        "yue" => "Cantonese",
        "zh" => "Chinese",
        "en" => "English",
        "ja" => "Japanese",
        "ko" => "Korean",
        "fr" => "French",
        "de" => "German",
        "es" => "Spanish",
        "it" => "Italian",
        "pt" => "Portuguese",
        "ru" => "Russian",
        "ar" => "Arabic",
        "hi" => "Hindi",
        "th" => "Thai",
        "vi" => "Vietnamese",
        "id" => "Indonesian",
        "ms" => "Malay",
        "tl" => "Tagalog",
        "tr" => "Turkish",
        "nl" => "Dutch",
        "pl" => "Polish",
        "uk" => "Ukrainian",
        "sv" => "Swedish",
        "he" => "Hebrew",
        "el" => "Greek",
        "cs" => "Czech",
        _ => return None,
    })
}

/// A short tag for the language ("EN", "YUE", "\u{1F310}" when unknown). The Mac app shows a flag emoji; Windows has no
/// flag glyphs (they render as two letters), so the app shows this tag instead.
pub fn language_tag(lang: Option<&str>) -> String {
    match lang.map(|l| l.to_lowercase()) {
        Some(l) if !l.is_empty() => l.split(|c| c == '-' || c == '_').next().unwrap_or("").to_uppercase(),
        _ => "\u{1F310}".into(),
    }
}

/// Mode names as shown in the card and the windows.
pub fn mode_label(raw: &str) -> &'static str {
    match raw {
        "written" => "Written",
        "raw" => "Raw",
        _ => "Spoken",
    }
}

/// "m:ss".
pub fn clock_text(seconds: i64) -> String {
    let s = seconds.max(0);
    format!("{}:{:02}", s / 60, s % 60)
}

/// One line of at most `max` characters, for the tray menu: line breaks become spaces, a cut text ends in "…".
pub fn one_line(text: &str, max: usize) -> String {
    let one = text.split(|c: char| c == '\n' || c == '\r').map(str::trim).filter(|l| !l.is_empty()).collect::<Vec<_>>().join(" ");
    if one.chars().count() > max {
        format!("{}\u{2026}", one.chars().take(max).collect::<String>())
    } else {
        one
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_and_tags() {
        assert_eq!(language_name(Some("yue")), Some("Cantonese"));
        assert_eq!(language_name(Some("en-GB")), Some("English"));
        assert_eq!(language_name(Some("xx")), None);
        assert_eq!(language_name(None), None);
        assert_eq!(language_tag(Some("yue")), "YUE");
        assert_eq!(language_tag(Some("en_US")), "EN");
        assert_eq!(language_tag(None), "\u{1F310}");
    }

    #[test]
    fn labels_and_clock() {
        assert_eq!(mode_label("written"), "Written");
        assert_eq!(mode_label("raw"), "Raw");
        assert_eq!(mode_label("whatever"), "Spoken");
        assert_eq!(clock_text(7), "0:07");
        assert_eq!(clock_text(125), "2:05");
        assert_eq!(clock_text(-3), "0:00");
    }

    #[test]
    fn one_line_for_the_menu() {
        assert_eq!(one_line("a\nb\n\nc", 40), "a b c");
        assert_eq!(one_line("0123456789", 5), "01234\u{2026}");
        assert_eq!(one_line("你好嗎", 2), "你好\u{2026}");
    }
}
