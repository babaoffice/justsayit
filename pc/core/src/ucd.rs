//! Character classes with the same meaning as Foundation's `CharacterSet` (Unicode general categories).

use unicode_general_category::{get_general_category as cat, GeneralCategory as G};

/// `CharacterSet.whitespaces`: Zs and tab.
pub(crate) fn is_blank(c: char) -> bool {
    c == '\t' || cat(c) == G::SpaceSeparator
}

/// `CharacterSet.whitespacesAndNewlines`: Z*, U+0009..U+000D, U+0085.
pub(crate) fn is_ws_nl(c: char) -> bool {
    matches!(c as u32, 0x09..=0x0D | 0x85)
        || matches!(cat(c), G::SpaceSeparator | G::LineSeparator | G::ParagraphSeparator)
}

/// `CharacterSet.punctuationCharacters`: P*.
pub(crate) fn is_punct(c: char) -> bool {
    matches!(
        cat(c),
        G::ConnectorPunctuation
            | G::DashPunctuation
            | G::OpenPunctuation
            | G::ClosePunctuation
            | G::InitialPunctuation
            | G::FinalPunctuation
            | G::OtherPunctuation
    )
}

/// `CharacterSet.symbols`: S*.
pub(crate) fn is_symbol(c: char) -> bool {
    matches!(cat(c), G::MathSymbol | G::CurrencySymbol | G::ModifierSymbol | G::OtherSymbol)
}

/// `CharacterSet.alphanumerics`: L*, M*, N*.
pub(crate) fn is_alnum(c: char) -> bool {
    matches!(
        cat(c),
        G::UppercaseLetter
            | G::LowercaseLetter
            | G::TitlecaseLetter
            | G::ModifierLetter
            | G::OtherLetter
            | G::NonspacingMark
            | G::SpacingMark
            | G::EnclosingMark
            | G::DecimalNumber
            | G::LetterNumber
            | G::OtherNumber
    )
}

pub(crate) fn is_nonspacing_mark(c: char) -> bool {
    cat(c) == G::NonspacingMark
}

/// `str.trimmingCharacters(in: .whitespacesAndNewlines)`
pub(crate) fn trim_ws_nl(s: &str) -> &str {
    s.trim_matches(is_ws_nl)
}

/// `str.trimmingCharacters(in: .whitespaces)`
pub(crate) fn trim_blank(s: &str) -> &str {
    s.trim_matches(is_blank)
}
