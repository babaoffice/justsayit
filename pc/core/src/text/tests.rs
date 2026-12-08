use super::*;

// Ported from TextRulesTests.swift + QuestionMarkTests.swift (same inputs, same expected outputs).

#[test]
fn simplified_to_traditional() {
    for (simp, trad) in [
        ("客户", "客戶"), ("这个", "這個"), ("发送", "發送"), ("软件开发", "軟件開發"), ("今天天气很好", "今天天氣很好"),
        ("学习汉语", "學習漢語"), ("户口", "戶口"), ("这个问题", "這個問題"),
    ] {
        assert_eq!(to_traditional(simp), trad, "{simp}");
    }
}

#[test]
fn leaves_other_text() {
    for t in ["", "hello world", "ChatDaddy 123", "已經係繁體字"] {
        assert_eq!(to_traditional(t), t);
    }
}

#[test]
fn hai_contexts() {
    for (src, expected) in [
        ("系咪", "係咪"), ("佢系唔系", "佢係唔係"), ("你就系咁", "你就係咁"), ("我都系", "我都係"), ("即系", "即係"),
        ("又系", "又係"), ("仲系", "仲係"), ("系啦", "係啦"), ("系囉", "係囉"), ("系喎", "係喎"), ("系嘅", "係嘅"),
        ("系咗", "係咗"), ("Chat 系咪 ok", "Chat 係咪 ok"),
    ] {
        assert_eq!(to_traditional(src), expected, "{src}");
    }
}

#[test]
fn system_stays_system() {
    for (src, expected) in [
        ("系統", "系統"), ("系统", "系統"), ("操作系统", "操作系統"), ("这个系统很好", "這個系統很好"),
        ("我哋用嘅系统", "我哋用嘅系統"), ("体系", "體系"), ("关系", "關係"),
        ("他系我朋友", "他系我朋友"), // not a listed context: left alone on purpose
    ] {
        assert_eq!(to_traditional(src), expected, "{src}");
    }
}

/// Bug in the Python version: 都系統一 became 都係統一.
#[test]
fn system_after_cantonese_particle() {
    assert_eq!(to_traditional("都系統一"), "都系統一");
    assert_eq!(to_traditional("都系统一"), "都系統一");
    assert_eq!(to_traditional("就系統"), "就系統");
    assert_eq!(to_traditional("唔系統"), "唔系統");
    assert_eq!(to_traditional("即系統"), "即系統");
    assert_eq!(to_traditional("又系統"), "又系統");
    assert_eq!(to_traditional("仲系統"), "仲系統");
}

#[test]
fn words_made_with_xi_are_untouched() {
    for w in ["系統", "系列", "系數", "系譜", "體系", "我哋都系列入名單", "就系數而言"] {
        assert_eq!(fix_hai(w), w);
    }
}

#[test]
fn hai_still_fixed_beside_words() {
    assert_eq!(fix_hai("系咪系統"), "係咪系統");
    assert_eq!(fix_hai("都系咁，系統一"), "都係咁，系統一");
}

#[test]
fn sanitize_strips_control_and_bidi_characters() {
    assert_eq!(sanitize("hi\u{1B}[31mred\u{0}"), "hi[31mred"); // ESC and NUL gone
    assert_eq!(sanitize("a\u{202E}b\u{2066}c\u{FEFF}d"), "abcd"); // bidi overrides + BOM gone
    assert_eq!(sanitize("a\u{7F}b\u{85}c"), "abc"); // DEL and C1 controls
    assert_eq!(sanitize("a\u{2028}b\u{2029}c"), "abc");
    assert_eq!(sanitize("a\u{FFF9}b\u{FFFB}c"), "abc");
}

#[test]
fn sanitize_keeps_normal_text() {
    assert_eq!(sanitize("line1\nline2\ttab"), "line1\nline2\ttab");
    assert_eq!(sanitize("我哋 係 Café 😀 한국어 ไทย 日本語"), "我哋 係 Café 😀 한국어 ไทย 日本語");
    assert_eq!(sanitize(""), "");
}

#[test]
fn sanitize_normalises_line_endings() {
    assert_eq!(sanitize("a\r\nb\rc"), "a\nb\nc");
    assert_eq!(sanitize("a\r\n\r\nb"), "a\n\nb");
    assert_eq!(sanitize("a\r\u{1B}\nb"), "a\n\nb"); // an ESC between CR and LF is removed, the LF is kept
}

#[test]
fn reply_wording_uses_hong_kong_form() {
    assert_eq!(to_traditional("佢哋想用 ChatDaddy 做 WhatsApp 自动回复"), "佢哋想用 ChatDaddy 做 WhatsApp 自動回覆");
    assert_eq!(to_traditional("请尽快回复客人"), "請盡快回覆客人");
    assert_eq!(to_traditional("系统已经回复正常"), "系統已經回復正常");
}

#[test]
fn questions_get_a_question_mark() {
    assert_eq!(fix_question_mark("點樣先可以令個細佛快啲。"), "點樣先可以令個細佛快啲？");
    assert_eq!(fix_question_mark("香港今日天氣點樣。"), "香港今日天氣點樣？");
    assert_eq!(fix_question_mark("你知道嗎。"), "你知道嗎？");
    assert_eq!(fix_question_mark("我哋開會。幾時有空。"), "我哋開會。幾時有空？");
}

#[test]
fn statements_and_other_endings_are_kept() {
    assert_eq!(fix_question_mark("我唔知點樣做。"), "我唔知點樣做。"); // "how" inside a statement
    assert_eq!(fix_question_mark("呢個好貴。"), "呢個好貴。");
    assert_eq!(fix_question_mark("點樣先可以煮好一碗粥？"), "點樣先可以煮好一碗粥？");
    assert_eq!(fix_question_mark("Please send it."), "Please send it.");
}

// Extra cases that go beyond the Swift tests.

#[test]
fn question_mark_edge_cases() {
    assert_eq!(fix_question_mark(""), "");
    assert_eq!(fix_question_mark("。"), "。");
    assert_eq!(fix_question_mark("好嗎 。"), "好嗎 ？"); // trailing blank inside the sentence is trimmed first
    assert_eq!(fix_question_mark("你係咪好。"), "你係咪好？"); // starts with a question word
    assert_eq!(fix_question_mark("第一。\n你去邊度。"), "第一。\n你去邊度？");
}

/// Context rules of ICU's Hans-Hant: 余 after a number, 周 before a number, 只 after a number.
#[test]
fn icu_context_rules() {
    assert_eq!(to_traditional("三十余人"), "三十餘人");
    assert_eq!(to_traditional("我余下的钱"), "我余下的錢");
    assert_eq!(to_traditional("周三"), "週三");
    assert_eq!(to_traditional("周围"), "周圍");
    assert_eq!(to_traditional("三只猫"), "三隻貓");
}

/// Words where ICU picks a different character than the plain character mapping.
#[test]
fn icu_word_rules() {
    assert_eq!(to_traditional("汇报"), "彙報");
    assert_eq!(to_traditional("汇款"), "匯款");
    assert_eq!(to_traditional("长发"), "長髮");
    assert_eq!(to_traditional("内脏"), "內臟");
    assert_eq!(to_traditional("脏话"), "髒話");
    assert_eq!(to_traditional("鲜于"), "鮮于");
}

#[test]
fn mixed_text_and_non_han_scripts() {
    assert_eq!(to_traditional("我想用 ChatDaddy 发 message 俾客户。"), "我想用 ChatDaddy 發 message 俾客戶。");
    assert_eq!(to_traditional("こんにちは 한국어 ไทย"), "こんにちは 한국어 ไทย");
    assert_eq!(to_traditional("😀 emoji 😀 软件"), "😀 emoji 😀 軟件");
}
