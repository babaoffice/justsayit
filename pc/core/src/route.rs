//! Which speech engine transcribes: SenseVoice (Chinese / Cantonese) or Whisper (everything else).
//! Port of `chooseLanguage` / `usesSenseVoice` in `Guard.swift`.

use std::collections::BTreeMap;

/// The speech engine to use for one recording.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Asr {
    /// SenseVoice, for Chinese ("zh") and Cantonese ("yue"), also when mixed with English.
    /// Use [`choose_language`] if you also need to know which of the two (for the cleanup prompt).
    SenseVoice,
    /// Whisper, with the language code to transcribe as.
    Whisper { lang: String },
}

/// Picks the language to transcribe as from Whisper's language probabilities.
/// If zh + yue together reach 0.25, returns "yue" or "zh" (whichever is higher; a tie gives "zh"),
/// so SenseVoice can handle Chinese mixed with English. Otherwise returns the most likely language
/// (a tie goes to the alphabetically first code). An empty list gives "en".
/// A code that appears twice counts with its last value.
pub fn choose_language(lang_probs: &[(String, f32)]) -> String {
    let probs: BTreeMap<&str, f32> = lang_probs.iter().map(|(k, v)| (k.as_str(), *v)).collect();
    let zh = probs.get("zh").copied().unwrap_or(0.0);
    let yue = probs.get("yue").copied().unwrap_or(0.0);
    if zh + yue >= 0.25 {
        return if yue > zh { "yue" } else { "zh" }.to_string();
    }
    // BTreeMap iterates alphabetically, so keeping the first maximum gives the alphabetical tie-break.
    let mut best: Option<(&str, f32)> = None;
    for (k, v) in &probs {
        if best.is_none_or(|(_, bv)| *v > bv) {
            best = Some((k, *v));
        }
    }
    best.map(|(k, _)| k.to_string()).unwrap_or_else(|| "en".to_string())
}

/// The small prior the Primary (first) preferred language gets, see [`choose_language_preferred`].
pub const PRIMARY_PRIOR: f32 = 0.10;

/// Like [`choose_language`], but only picks from the languages the user speaks ("Languages you speak").
/// Port of `chooseLanguage(probs:preferred:)` in `Guard.swift`.
///
/// - An empty `preferred` means Auto: exactly [`choose_language`].
/// - `preferred` is ordered: the first language is the Primary one and gets [`PRIMARY_PRIOR`] added to its
///   probability (to the Chinese group's when it is "yue" or "zh") before the comparison below.
/// - Otherwise only codes in `preferred` can win. "zh" and "yue" are compared as one Chinese group (their
///   probabilities are added). The group wins when it has at least as much (prior included) as the best other
///   preferred language, or when its probability reaches 0.25 (as in Auto, so Cantonese mixed with English still
///   goes to SenseVoice). Inside the group: only "yue" preferred gives "yue", only "zh" gives "zh", both give
///   "yue" when yue > zh and "zh" otherwise.
/// - Ties between other languages go to the Primary, else the alphabetically first code. If no preferred
///   language has any probability (or `lang_probs` is empty), the first preferred language is returned.
pub fn choose_language_preferred(lang_probs: &[(String, f32)], preferred: &[String]) -> String {
    let prefs = normalize_codes(preferred);
    if prefs.is_empty() {
        return choose_language(lang_probs);
    }
    let probs: BTreeMap<&str, f32> = lang_probs.iter().map(|(k, v)| (k.as_str(), *v)).collect();
    let prob = |c: &str| probs.get(c).copied().unwrap_or(0.0);
    let has_yue = prefs.iter().any(|c| c == "yue");
    let has_zh = prefs.iter().any(|c| c == "zh");
    let chinese = || -> String {
        if has_yue && has_zh {
            if prob("yue") > prob("zh") { "yue" } else { "zh" }.to_string()
        } else if has_yue {
            "yue".to_string()
        } else {
            "zh".to_string()
        }
    };
    let resolved = |c: &str| if crate::is_chinese(c) { chinese() } else { c.to_string() };
    let primary = prefs[0].as_str();
    let prior = |c: &str| if c == primary { PRIMARY_PRIOR } else { 0.0 };

    // (code, probability with prior, raw probability)
    let mut best: Option<(&str, f32, f32)> = None;
    for code in prefs.iter().filter(|c| !crate::is_chinese(c)) {
        let raw = prob(code);
        let m = raw + prior(code);
        if let Some((bc, bm, _)) = best {
            if !(m > bm || (m == bm && code.as_str() < bc)) {
                continue;
            }
        }
        best = Some((code.as_str(), m, raw));
    }
    if !has_yue && !has_zh {
        return match best {
            Some((c, _, raw)) if raw > 0.0 => c.to_string(),
            Some(_) => resolved(&prefs[0]),
            None => "en".to_string(),
        };
    }
    let chinese_raw = prob("zh") + prob("yue");
    let chinese_mass = chinese_raw + if crate::is_chinese(primary) { PRIMARY_PRIOR } else { 0.0 };
    let Some((bc, bm, braw)) = best else { return chinese() };
    if chinese_raw == 0.0 && braw == 0.0 {
        return resolved(&prefs[0]);
    }
    if chinese_raw >= 0.25 || chinese_mass >= bm { chinese() } else { bc.to_string() }
}

/// Lower-cases the codes and drops empty and repeated ones (keeping the first of each).
fn normalize_codes(codes: &[String]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for c in codes {
        let code = c.to_lowercase();
        if !code.is_empty() && !out.contains(&code) {
            out.push(code);
        }
    }
    out
}

/// True only for Chinese ("zh") and Cantonese ("yue"): the languages SenseVoice transcribes.
/// Everything else goes to Whisper.
pub fn uses_sense_voice(lang: &str) -> bool {
    crate::is_chinese(lang)
}

/// Chooses the speech engine from Whisper's language probabilities (see [`choose_language`]).
pub fn choose(lang_probs: &[(String, f32)]) -> Asr {
    let lang = choose_language(lang_probs);
    if uses_sense_voice(&lang) {
        Asr::SenseVoice
    } else {
        Asr::Whisper { lang }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn p(items: &[(&str, f32)]) -> Vec<(String, f32)> {
        items.iter().map(|(k, v)| (k.to_string(), *v)).collect()
    }
    fn lang(items: &[(&str, f32)]) -> String {
        choose_language(&p(items))
    }

    // --- "Languages you speak" (port of PreferredRoutingTests) ---

    fn pref(items: &[&str]) -> Vec<String> {
        items.iter().map(|s| s.to_string()).collect()
    }
    fn lang_pref(items: &[(&str, f32)], preferred: &[&str]) -> String {
        choose_language_preferred(&p(items), &pref(preferred))
    }

    #[test]
    fn indonesian_is_never_chosen_when_not_preferred() {
        // Kenny's case: Whisper puts Indonesian on top, but he only speaks Cantonese and English.
        let probs = [("id", 0.55), ("en", 0.3), ("yue", 0.07), ("zh", 0.03), ("ms", 0.05)];
        assert_eq!(lang_pref(&probs, &["yue", "en"]), "en");
        assert_eq!(lang_pref(&[("id", 0.6), ("en", 0.05), ("yue", 0.2), ("zh", 0.15)], &["yue", "en"]), "yue");
    }

    #[test]
    fn empty_preferred_is_auto() {
        let cases: Vec<Vec<(&str, f32)>> = vec![
            vec![("id", 0.55), ("en", 0.25), ("yue", 0.1)],
            vec![("zh", 0.2), ("yue", 0.1), ("en", 0.5), ("fr", 0.2)],
            vec![("en", 0.7), ("yue", 0.3)],
            vec![("fr", 0.5), ("de", 0.5)],
            vec![],
            vec![("ja", 0.8), ("zh", 0.1), ("ko", 0.1)],
        ];
        for c in cases {
            assert_eq!(lang_pref(&c, &[]), lang(&c));
        }
    }

    #[test]
    fn one_language_only() {
        assert_eq!(lang_pref(&[("id", 0.9), ("en", 0.05), ("yue", 0.05)], &["en"]), "en");
        assert_eq!(lang_pref(&[("yue", 0.9), ("en", 0.1)], &["en"]), "en");
        assert_eq!(lang_pref(&[], &["en"]), "en");
        // Whisper says Mandarin: still Cantonese, because it is the only Chinese the user picked
        assert_eq!(lang_pref(&[("zh", 0.7), ("id", 0.2), ("yue", 0.1)], &["yue"]), "yue");
        assert_eq!(lang_pref(&[("id", 0.9), ("en", 0.1)], &["yue"]), "yue");
        assert_eq!(lang_pref(&[("yue", 0.8), ("en", 0.2)], &["zh"]), "zh");
    }

    #[test]
    fn both_chinese_languages() {
        assert_eq!(lang_pref(&[("yue", 0.5), ("zh", 0.2), ("id", 0.3)], &["zh", "yue"]), "yue");
        assert_eq!(lang_pref(&[("yue", 0.2), ("zh", 0.5), ("id", 0.3)], &["zh", "yue"]), "zh");
        assert_eq!(lang_pref(&[("yue", 0.25), ("zh", 0.25), ("id", 0.5)], &["zh", "yue"]), "zh"); // tie -> zh
    }

    #[test]
    fn chinese_group_mass_is_summed_and_code_switching_keeps_chinese() {
        assert_eq!(lang_pref(&[("en", 0.4), ("zh", 0.3), ("yue", 0.3)], &["yue", "en"]), "yue");
        assert_eq!(lang_pref(&[("en", 0.7), ("yue", 0.3)], &["yue", "en"]), "yue"); // same 0.25 rule as Auto
        assert_eq!(lang_pref(&[("en", 0.8), ("yue", 0.2)], &["yue", "en"]), "en");
    }

    #[test]
    fn primary_gets_a_small_prior() {
        assert_eq!(lang_pref(&[("en", 0.30), ("yue", 0.22), ("id", 0.48)], &["yue", "en"]), "yue");
        assert_eq!(lang_pref(&[("en", 0.20), ("yue", 0.22), ("id", 0.58)], &["en", "yue"]), "en");
        assert_eq!(lang_pref(&[("ja", 0.30), ("en", 0.35)], &["ja", "en"]), "ja");
        assert_eq!(lang_pref(&[("ja", 0.30), ("en", 0.35)], &["en", "ja"]), "en");
        assert_eq!(lang_pref(&[("ja", 0.15), ("en", 0.60)], &["ja", "en"]), "en");
        assert_eq!(lang_pref(&[("zh", 0.12), ("yue", 0.08), ("en", 0.28)], &["zh", "yue", "en"]), "zh");
        assert_eq!(lang_pref(&[("zh", 0.08), ("yue", 0.12), ("en", 0.28)], &["zh", "yue", "en"]), "yue");
        assert_eq!(lang_pref(&[("fr", 1.0)], &["ja", "en"]), "ja");
        assert_eq!(lang_pref(&[("en", 0.5), ("fr", 0.5)], &["ja", "en"]), "en");
    }

    #[test]
    fn only_preferred_codes_can_win() {
        assert_eq!(lang_pref(&[("fr", 0.9), ("de", 0.1)], &["de", "ja"]), "de");
        // nothing preferred has any probability: the first preferred language
        assert_eq!(lang_pref(&[("fr", 1.0)], &["ja", "ko"]), "ja");
        assert_eq!(lang_pref(&[], &["ko", "ja"]), "ko");
        assert_eq!(lang_pref(&[("fr", 1.0)], &["yue", "en"]), "yue");
        assert_eq!(lang_pref(&[("fr", 1.0)], &["en", "yue"]), "en");
        // ties go to the alphabetically first code; the codes are cleaned
        assert_eq!(lang_pref(&[("fr", 0.5), ("de", 0.5)], &["fr", "de"]), "fr"); // the Primary wins a tie
        assert_eq!(lang_pref(&[("fr", 0.5), ("de", 0.5)], &["de", "fr"]), "de");
        assert_eq!(lang_pref(&[("fr", 0.5), ("de", 0.5), ("es", 0.5)], &["it", "fr", "de", "es"]), "de");
        assert_eq!(lang_pref(&[("en", 0.6), ("id", 0.4)], &["", "EN", "en"]), "en");
    }

    #[test]
    fn chinese_share_threshold() {
        assert_eq!(lang(&[("zh", 0.2), ("yue", 0.1), ("en", 0.5), ("fr", 0.2)]), "zh"); // 0.30 >= 0.25
        assert_eq!(lang(&[("zh", 0.1), ("yue", 0.2), ("en", 0.5), ("fr", 0.2)]), "yue");
        assert_eq!(lang(&[("zh", 0.1), ("yue", 0.1), ("en", 0.6), ("fr", 0.2)]), "en"); // 0.20 < 0.25
    }

    #[test]
    fn boundary_is_inclusive() {
        assert_eq!(lang(&[("zh", 0.125), ("yue", 0.125), ("en", 0.75)]), "zh"); // exactly 0.25, tie -> zh
        assert_eq!(lang(&[("zh", 0.25), ("en", 0.75)]), "zh");
        assert_eq!(lang(&[("yue", 0.25), ("en", 0.75)]), "yue");
        assert_eq!(lang(&[("yue", 0.2499), ("en", 0.7501)]), "en");
    }

    #[test]
    fn pure_chinese_and_others() {
        assert_eq!(lang(&[("zh", 0.9), ("en", 0.1)]), "zh");
        assert_eq!(lang(&[("yue", 0.95), ("zh", 0.04)]), "yue");
        assert_eq!(lang(&[("ja", 0.8), ("zh", 0.1), ("ko", 0.1)]), "ja");
        assert_eq!(lang(&[("ko", 0.99)]), "ko");
    }

    #[test]
    fn chinese_wins_over_larger_other_language() {
        // code-switching: English is top but 30 % Cantonese -> SenseVoice handles the mix
        assert_eq!(lang(&[("en", 0.7), ("yue", 0.3)]), "yue");
    }

    #[test]
    fn missing_keys_and_empty() {
        assert_eq!(lang(&[("fr", 1.0)]), "fr");
        assert_eq!(lang(&[]), "en");
    }

    #[test]
    fn tie_between_others_is_deterministic() {
        for _ in 0..20 {
            assert_eq!(lang(&[("fr", 0.5), ("de", 0.5)]), "de");
            assert_eq!(lang(&[("de", 0.5), ("fr", 0.5)]), "de");
        }
    }

    #[test]
    fn uses_sense_voice_only_for_chinese() {
        assert!(uses_sense_voice("zh"));
        assert!(uses_sense_voice("yue"));
        for l in ["en", "ja", "ko", "fr", "de", "th", "", "zh-TW"] {
            assert!(!uses_sense_voice(l), "{l}");
        }
    }

    #[test]
    fn choose_maps_to_engine() {
        assert_eq!(choose(&p(&[("en", 0.7), ("yue", 0.3)])), Asr::SenseVoice);
        assert_eq!(choose(&p(&[("zh", 0.9), ("en", 0.1)])), Asr::SenseVoice);
        assert_eq!(choose(&p(&[("fr", 0.8), ("en", 0.2)])), Asr::Whisper { lang: "fr".into() });
        assert_eq!(choose(&[]), Asr::Whisper { lang: "en".into() });
    }
}
