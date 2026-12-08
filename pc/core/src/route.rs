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
