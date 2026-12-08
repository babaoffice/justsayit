use super::*;

// Ported from GuardTests.swift (looks_safe) and HallucinationTests.swift.

fn safe(raw: &str, cleaned: &str, lang: &str) -> bool {
    accept_cleanup(raw, cleaned, lang)
}

#[test]
fn rejects_empty() {
    assert!(!safe("hello world", "", "en"));
    assert!(!safe("你好嗎", "", "yue"));
}

#[test]
fn length_ratio_latin() {
    for (raw, cleaned, ok) in [
        ("0123456789", "01234", true),              // exactly 0.5 is allowed
        ("0123456789", "0123", false),              // 0.4: summarised away
        ("0123456789", "0123456789012345", true),   // exactly 1.6 is allowed
        ("0123456789", "01234567890123456", false), // 1.7: answered / expanded
    ] {
        assert_eq!(safe(raw, cleaned, "en"), ok, "{raw} -> {cleaned}");
    }
}

#[test]
fn length_ratio_chinese() {
    let raw = "我想問下聽日三點得唔得"; // 11 characters
    assert!(safe(raw, "我想問下，聽日三點得唔得？", "yue"));
    assert!(!safe(raw, "好", "yue"));
    assert!(!safe(raw, &"我想問下聽日三點得唔得".repeat(3), "yue"));
}

#[test]
fn empty_raw_does_not_crash() {
    assert!(!safe("", "hello there friend", "en"));
}

#[test]
fn chinese_stays_chinese() {
    let raw = "我想用 chat daddy 發 message";
    assert!(safe(raw, "我想用 ChatDaddy 發 message。", "yue"));
    assert!(safe(raw, "我想用 ChatDaddy 發 message。", "zh"));
    // translated to English: no Chinese character left
    assert!(!safe("我想用聊天工具發訊息俾客", "I want to use a chat tool to message customers", "zh"));
}

#[test]
fn chinese_mixed_with_english_ok() {
    assert!(safe("幫我 send 個 file 俾 Peter", "幫我 send 個 file 俾 Peter。", "yue"));
}

#[test]
fn korean_rejects_chinese() {
    for (raw, cleaned) in [
        ("내일 회의에서 만나요", "內일 회의에서 만나요"), // one hangul turned into a Chinese character
        ("내일 회의에서 만나요", "明天會議上見面"),       // whole sentence translated to Chinese
    ] {
        assert!(!safe(raw, cleaned, "ko"), "{cleaned}");
    }
}

#[test]
fn korean_ok() {
    assert!(safe("내일 회의에서 만나요", "내일 회의에서 만나요.", "ko"));
}

#[test]
fn latin_rejects_gained_chinese() {
    for (lang, raw, cleaned) in [
        ("en", "see you tomorrow at the meeting", "see you 明天 at the meeting"),
        ("fr", "rendez vous demain soir ok", "rendez vous 明天 soir ok"),
        ("en", "we meet at noon tomorrow okay", "我們明天中午見面好嗎"),
        ("de", "wir treffen uns morgen früh", "wir treffen uns 早上"),
    ] {
        assert!(!safe(raw, cleaned, lang), "{cleaned}");
    }
}

#[test]
fn latin_keeps_existing_chinese() {
    let raw = "we use 微信 to chat with the team";
    assert!(safe(raw, "We use 微信 to chat with the team.", "en"));
    assert!(!safe(raw, "We use 微信 to 聊天 with the team.", "en"));
}

#[test]
fn latin_ok() {
    assert!(safe("um so i think we should meet on monday", "So I think we should meet on Monday.", "en"));
    assert!(safe("bonjour je voudrais une table", "Bonjour, je voudrais une table.", "fr"));
}

#[test]
fn script_change_rejected() {
    // raw Latin, cleaned Hangul: different main script -> translated
    assert!(!safe("see you tomorrow at the office", "내일 사무실에서 봐요 정말", "en"));
}

#[test]
fn japanese_kanji_allowed() {
    assert!(safe("明日の会議は午後3時から", "明日の会議は午後3時からです。", "ja"));
}

/// Bug in the Python version: hiragana -> kanji flipped the main script from kana to han and the cleanup was dropped.
#[test]
fn japanese_hiragana_to_kanji() {
    assert!(safe("明日のかいぎは午後3時から", "明日の会議は午後3時から。", "ja"));
    assert!(safe("きょうのかいぎはごごさんじからです", "今日の会議は午後三時からです。", "ja"));
}

#[test]
fn japanese_still_rejects_translation() {
    assert!(!safe("明日の会議は午後3時から", "Tomorrow's meeting starts at 3 pm.", "ja"));
    assert!(!safe("明日の会議は午後3時から", "내일 회의는 오후 3시부터", "ja"));
}

#[test]
fn kanji_not_allowed_for_others() {
    // the same text under a non-Japanese code must be rejected when it gains Han characters
    assert!(!safe("あしたの会議はごごさんじ", "明日の会議は午後三時です", "ko"));
}

// MARK: hallucination

#[test]
fn known_phrase_on_short_speech() {
    for t in [
        "Thank you.", "Thank you", "thank you!", "Thanks for watching!", "Thank you for watching.",
        "And I'll see you next time.", "And I\u{2019}ll see you next time.", "Please subscribe", "Please subscribe to my channel.",
        "Bye.", "you", "謝謝", "謝謝大家。", "感谢观看", "請不吝點贊訂閱轉發打賞支持明鏡與點點欄目",
        "請不吝點贊 訂閱 轉發", "字幕由 Amara.org 社群提供", "ご視聴ありがとうございました", "Thank you. Thank you.",
    ] {
        assert!(is_likely_hallucination(t, 0.4), "{t}");
        assert!(is_likely_hallucination(t, 1.49), "{t}");
        assert!(is_hallucination(t), "{t}");
    }
}

#[test]
fn known_phrase_on_longer_speech_is_kept() {
    for t in ["Thank you.", "Thanks for watching!", "And I'll see you next time.", "謝謝大家"] {
        assert!(!is_likely_hallucination(t, 1.5), "{t}");
        assert!(!is_likely_hallucination(t, 6.0), "{t}");
    }
}

#[test]
fn credit_patterns_at_any_length() {
    for t in [
        "Closed Captioning by www.blogspot.com", "Closed captioning by CaptionMax", "Captioning by Amara",
        "Subtitles by the Amara.org community", "subtitles by Alex", "Subtitled by the community",
        "字幕由Amara.org社群提供", "字幕由 志願者 提供", "字幕提供", "字幕 by 某某",
        "Closed Captioning by CaptionMax. Thanks for watching!",
    ] {
        assert!(is_likely_hallucination(t, 0.2), "{t}");
        assert!(is_likely_hallucination(t, 12.0), "{t}");
    }
}

#[test]
fn real_speech_is_kept() {
    for t in [
        "Thank you for sending the report, I will review it tomorrow.",
        "Thanks, let's meet at three.",
        "我哋聽日開會",
        "幫我 send 個 file 俾 Peter",
        "Please subscribe me to the newsletter about gardening",
        "The subtitles are too small to read on this screen",
        "Thank you. See you at the office tomorrow.",
    ] {
        assert!(!is_likely_hallucination(t, 0.8), "{t}");
        assert!(!is_likely_hallucination(t, 5.0), "{t}");
        assert!(!is_hallucination(t), "{t}");
    }
}

#[test]
fn empty_is_not_a_hallucination() {
    assert!(!is_likely_hallucination("", 0.0));
    assert!(!is_likely_hallucination("  \n", 0.0));
    assert!(!is_hallucination(""));
}

#[test]
fn normalisation_helpers() {
    assert_eq!(normalize("  Thank   YOU!! "), "thank you");
    assert_eq!(normalize("I\u{2019}ll"), "ill");
    assert_eq!(squash("謝謝 大家。"), "謝謝大家");
    assert_eq!(split_sentences("Thank you. Thank you!"), vec!["thankyou", "thankyou"]);
    assert_eq!(split_sentences("...!?"), Vec::<String>::new());
}
