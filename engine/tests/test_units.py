"""Unit tests: import server.py functions directly. No models, no network, no engine process."""

from __future__ import annotations

import wave

import numpy as np
import pytest

import server
from helpers import known_bug, sine, wav_bytes


# ---------- looks_safe ----------

def test_looks_safe_rejects_empty():
    assert not server.looks_safe("hello world", "", "en")
    assert not server.looks_safe("你好嗎", "", "yue")


@pytest.mark.parametrize("raw,cleaned,ok", [
    ("0123456789", "01234", True),           # exactly 0.5 is allowed
    ("0123456789", "0123", False),           # 0.4: summarised away
    ("0123456789", "0123456789012345", True),  # exactly 1.6 is allowed
    ("0123456789", "01234567890123456", False),  # 1.7: answered / expanded
])
def test_looks_safe_length_ratio_latin(raw, cleaned, ok):
    assert server.looks_safe(raw, cleaned, "en") is ok


def test_looks_safe_length_ratio_chinese():
    raw = "我想問下聽日三點得唔得"  # 11 chars
    assert server.looks_safe(raw, "我想問下，聽日三點得唔得？", "yue")
    assert not server.looks_safe(raw, "好", "yue")                       # too short
    assert not server.looks_safe(raw, "我想問下聽日三點得唔得" * 3, "yue")  # too long


def test_looks_safe_chinese_stays_chinese():
    raw = "我想用 chat daddy 發 message"
    assert server.looks_safe(raw, "我想用 ChatDaddy 發 message。", "yue")
    assert server.looks_safe(raw, "我想用 ChatDaddy 發 message。", "zh")
    # translated to English: no Chinese character left
    assert not server.looks_safe("我想用聊天工具發訊息俾客", "I want to use a chat tool to message customers", "zh")


def test_looks_safe_chinese_mixed_with_english_ok():
    assert server.looks_safe("幫我 send 個 file 俾 Peter", "幫我 send 個 file 俾 Peter。", "yue")


@pytest.mark.parametrize("raw,cleaned", [
    ("내일 회의에서 만나요", "內일 회의에서 만나요"),        # one hangul turned into a Chinese character
    ("내일 회의에서 만나요", "明天會議上見面"),              # whole sentence translated to Chinese
])
def test_looks_safe_korean_rejects_chinese(raw, cleaned):
    assert not server.looks_safe(raw, cleaned, "ko")


def test_looks_safe_korean_ok():
    assert server.looks_safe("내일 회의에서 만나요", "내일 회의에서 만나요.", "ko")


@pytest.mark.parametrize("lang,raw,cleaned", [
    ("en", "see you tomorrow at the meeting", "see you 明天 at the meeting"),
    ("fr", "rendez vous demain soir ok", "rendez vous 明天 soir ok"),
    ("en", "we meet at noon tomorrow okay", "我們明天中午見面好嗎"),
    ("de", "wir treffen uns morgen früh", "wir treffen uns 早上"),
])
def test_looks_safe_latin_rejects_gained_chinese(lang, raw, cleaned):
    assert not server.looks_safe(raw, cleaned, lang)


def test_looks_safe_latin_keeps_existing_chinese():
    # raw already has Chinese (mixed speech detected as English): cleanup may not add more, but may keep them
    raw = "we use 微信 to chat with the team"
    assert server.looks_safe(raw, "We use 微信 to chat with the team.", "en")
    assert not server.looks_safe(raw, "We use 微信 to 聊天 with the team.", "en")


def test_looks_safe_latin_ok():
    assert server.looks_safe("um so i think we should meet on monday",
                             "So I think we should meet on Monday.", "en")
    assert server.looks_safe("bonjour je voudrais une table", "Bonjour, je voudrais une table.", "fr")


def test_looks_safe_script_change_rejected():
    # raw Latin, cleaned Hangul: different main script -> translated
    assert not server.looks_safe("see you tomorrow at the office", "내일 사무실에서 봐요 정말", "en")


def test_looks_safe_japanese_kanji_allowed():
    raw = "明日の会議は午後3時から"
    assert server.looks_safe(raw, "明日の会議は午後3時からです。", "ja")
    assert server.looks_safe("明日の会議は午後3時から", "明日の会議は午後3時からです。", "ja")


@known_bug("looks_safe compares the main script even for Japanese, so a legitimate hiragana -> kanji fix that flips "
           "the majority from kana to han is rejected (cleanup silently dropped)")
def test_looks_safe_japanese_hiragana_to_kanji():
    assert server.looks_safe("明日のかいぎは午後3時から", "明日の会議は午後3時から。", "ja")


def test_looks_safe_japanese_kanji_not_allowed_for_others():
    # same cleaned text under a non-Japanese code must be rejected when it gains Han characters
    assert not server.looks_safe("あしたの会議はごごさんじ", "明日の会議は午後三時です", "ko")


# ---------- choose_engine ----------

def test_choose_engine_chinese_share_threshold():
    assert server.choose_engine({"zh": 0.2, "yue": 0.1, "en": 0.5, "fr": 0.2}) == "zh"   # 0.30 >= 0.25
    assert server.choose_engine({"zh": 0.1, "yue": 0.2, "en": 0.5, "fr": 0.2}) == "yue"
    assert server.choose_engine({"zh": 0.1, "yue": 0.1, "en": 0.6, "fr": 0.2}) == "en"   # 0.20 < 0.25


def test_choose_engine_boundary_is_inclusive():
    assert server.choose_engine({"zh": 0.125, "yue": 0.125, "en": 0.75}) == "zh"   # exactly 0.25, tie -> zh
    assert server.choose_engine({"zh": 0.25, "en": 0.75}) == "zh"
    assert server.choose_engine({"yue": 0.25, "en": 0.75}) == "yue"
    assert server.choose_engine({"yue": 0.2499, "en": 0.7501}) == "en"


def test_choose_engine_pure_chinese_and_other():
    assert server.choose_engine({"zh": 0.9, "en": 0.1}) == "zh"
    assert server.choose_engine({"yue": 0.95, "zh": 0.04}) == "yue"
    assert server.choose_engine({"ja": 0.8, "zh": 0.1, "ko": 0.1}) == "ja"
    assert server.choose_engine({"ko": 0.99}) == "ko"


def test_choose_engine_chinese_wins_over_larger_other_language():
    # code-switching: English is top but 30 % Chinese -> SenseVoice handles the mix
    assert server.choose_engine({"en": 0.7, "yue": 0.3}) == "yue"


def test_choose_engine_missing_keys():
    assert server.choose_engine({"fr": 1.0}) == "fr"


# ---------- to_traditional ----------

@pytest.mark.parametrize("simp,trad", [
    ("软件开发", "軟件開發"),
    ("今天天气很好", "今天天氣很好"),
    ("学习汉语", "學習漢語"),
    ("户口", "戶口"),            # s2hk would leave 户; s2t converts it
    ("这个问题", "這個問題"),
])
def test_to_traditional_simplified_to_traditional(simp, trad):
    assert server.to_traditional(simp) == trad


@pytest.mark.parametrize("text", ["", "hello world", "ChatDaddy 123", "已經係繁體字"])
def test_to_traditional_leaves_other_text(text):
    assert server.to_traditional(text) == text


@pytest.mark.parametrize("src,expected", [
    ("系咪", "係咪"),              # 系 + 咪
    ("佢系唔系", "佢係唔係"),       # 系 + 唔, and 唔 + 系
    ("你就系咁", "你就係咁"),       # 就 + 系
    ("我都系", "我都係"),           # 都 + 系
    ("即系", "即係"),               # 即 + 系
    ("又系", "又係"),               # 又 + 系
    ("仲系", "仲係"),               # 仲 + 系
    ("系啦", "係啦"),
    ("系囉", "係囉"),
    ("系喎", "係喎"),
    ("系嘅", "係嘅"),
    ("系咗", "係咗"),
    ("Chat 系咪 ok", "Chat 係咪 ok"),
])
def test_to_traditional_hai_contexts(src, expected):
    assert server.to_traditional(src) == expected


@pytest.mark.parametrize("src,expected", [
    ("系統", "系統"),
    ("系统", "系統"),
    ("操作系统", "操作系統"),
    ("这个系统很好", "這個系統很好"),
    ("我哋用嘅系统", "我哋用嘅系統"),
    ("体系", "體系"),
    ("关系", "關係"),
    ("他系我朋友", "他系我朋友"),   # not a listed context: left alone on purpose
])
def test_to_traditional_system_stays_system(src, expected):
    assert server.to_traditional(src) == expected


@known_bug("server.py _HAI lookbehind rewrites 系統 to 係統 after 唔/就/都/即/又/仲 (e.g. 都系統一 -> 都係統一)")
def test_to_traditional_system_after_cantonese_particle():
    assert server.to_traditional("都系統一") == "都系統一"
    assert server.to_traditional("就系統") == "就系統"


# ---------- read_wav ----------

def test_read_wav_mono16_roundtrip():
    pcm = sine(440, 0.5, 16000)
    x, sr = server.read_wav(wav_bytes(pcm))
    assert sr == 16000
    assert x.dtype == np.float32
    assert len(x) == len(pcm)
    np.testing.assert_allclose(x, pcm / 32768.0, atol=1e-6)
    assert -1.0 <= x.min() and x.max() < 1.0


def test_read_wav_empty_audio():
    # a header with zero frames: refused ("no audio") or returned empty, but never a crash of another kind
    try:
        x, sr = server.read_wav(wav_bytes(b""))
    except ValueError:
        return
    assert sr == 16000 and len(x) == 0


def test_read_wav_stereo_downmix_is_mean():
    left = np.full(1600, 10000, dtype=np.int16)
    right = np.full(1600, -4000, dtype=np.int16)
    inter = np.empty(3200, dtype=np.int16)
    inter[0::2], inter[1::2] = left, right
    x, sr = server.read_wav(wav_bytes(inter, ch=2))
    assert sr == 16000 and len(x) == 1600
    np.testing.assert_allclose(x, 3000 / 32768.0, atol=1e-6)


def test_read_wav_stereo_opposite_phase_cancels():
    s = sine(300, 0.1, 16000)
    inter = np.empty(len(s) * 2, dtype=np.int16)
    inter[0::2], inter[1::2] = s, -s
    x, _ = server.read_wav(wav_bytes(inter, ch=2))
    assert np.abs(x).max() < 1e-4


def test_read_wav_resamples_44k1_to_16k():
    pcm = sine(1000, 1.0, 44100)
    x, sr = server.read_wav(wav_bytes(pcm, sr=44100))
    assert sr == 16000
    assert len(x) == int(len(pcm) * 16000 / 44100)
    assert abs(len(x) - 16000) <= 1
    # the 1 kHz tone survives: ~2000 zero crossings per second
    crossings = int(np.sum(np.signbit(x[:-1]) != np.signbit(x[1:])))
    assert 1950 <= crossings <= 2050
    assert 0.45 < np.abs(x).max() <= 0.51


def test_read_wav_resamples_8k_up():
    x, sr = server.read_wav(wav_bytes(sine(500, 1.0, 8000), sr=8000))
    assert sr == 16000 and abs(len(x) - 16000) <= 1


def test_read_wav_stereo_and_44k_together():
    mono = sine(800, 0.5, 44100)
    inter = np.repeat(mono, 2)
    x, sr = server.read_wav(wav_bytes(inter, sr=44100, ch=2))
    assert sr == 16000 and abs(len(x) - 8000) <= 1


@pytest.mark.parametrize("width", [1, 3, 4])
def test_read_wav_rejects_non_16bit(width):
    with pytest.raises(ValueError, match="16-bit"):
        server.read_wav(wav_bytes(bytes(1600 * width), width=width))


@pytest.mark.parametrize("sr,ch", [(4000, 1), (7999, 1), (96001, 1), (192000, 1), (16000, 9)])
def test_read_wav_rejects_absurd_header(sr, ch):
    with pytest.raises(ValueError):
        server.read_wav(wav_bytes(bytes(2 * ch * 800), sr=sr, ch=ch))


def test_read_wav_rejects_audio_longer_than_limit():
    sr = 8000
    n = (server.MAX_SECONDS + 1) * sr
    with pytest.raises(ValueError, match="too long"):
        server.read_wav(wav_bytes(bytes(2 * n), sr=sr))


def test_read_wav_accepts_audio_at_limit_rate_bounds():
    for sr in (8000, 96000):
        x, out_sr = server.read_wav(wav_bytes(sine(300, 0.2, sr), sr=sr))
        assert out_sr == 16000 and abs(len(x) - 3200) <= 1


@pytest.mark.parametrize("data", [b"", b"hello", b"RIFF", b"\x00" * 100, b"RIFF\x00\x00\x00\x00WAVEjunk",
                                  b"ID3\x03\x00\x00\x00\x00\x00\x00" + b"\xff\xfb" * 50])
def test_read_wav_rejects_garbage(data):
    with pytest.raises((wave.Error, EOFError, ValueError)):
        server.read_wav(data)


def test_read_wav_truncated_body_does_not_crash():
    data = wav_bytes(sine(440, 0.5, 16000))
    x, sr = server.read_wav(data[: len(data) // 2])  # header promises more frames than are present
    assert sr == 16000 and 0 < len(x) < 8000


# ---------- sanitize (output is pasted into whatever app has focus) ----------

def test_sanitize_strips_control_and_bidi_characters():
    s = server.sanitize
    assert s("hi\x1b[31mred\x00") == "hi[31mred"        # ESC and NUL gone
    assert s("a\u202eb\u2066c\ufeffd") == "abcd"       # bidi overrides + BOM gone
    assert s("a\x7fb\x85c") == "abc"                    # DEL and C1 controls
    assert s("a\u2028b\u2029c") == "abc"


def test_sanitize_keeps_normal_text():
    s = server.sanitize
    assert s("line1\nline2\ttab") == "line1\nline2\ttab"
    assert s("我哋 係 Café 😀 한국어 ไทย 日本語") == "我哋 係 Café 😀 한국어 ไทย 日本語"
    assert s("a\r\nb\rc") == "a\nb\nc"
    assert s("") == ""


# ---------- small helpers ----------

def test_main_script():
    assert server._main_script("hello") == "latin"
    assert server._main_script("你好") == "han"
    assert server._main_script("안녕") == "hangul"
    assert server._main_script("สวัสดี") == "thai"
    assert server._main_script("あいう") == "kana"
    assert server._main_script("1234 !!!") is None


def test_vocab_list_reads_and_creates_default(tmp_path, monkeypatch):
    support = tmp_path / "support"
    monkeypatch.setattr(server, "SUPPORT", support)
    monkeypatch.setattr(server, "VOCAB_FILE", support / "vocab.txt")
    v = server.vocab_list()  # file missing -> default is written
    assert (support / "vocab.txt").exists()
    assert "ChatDaddy" in v and "WhatsApp" in v
    (support / "vocab.txt").write_text("Alpha\n\n  Beta Gamma  \n", encoding="utf-8")
    assert server.vocab_list() == ["Alpha", "Beta Gamma"]


def test_models_progress_weighted():
    m = server.Models()
    assert m.progress == 0 and m.status()["state"] == "loading"
    m.parts = {"sensevoice": 1.0, "whisper": 0.0, "llm": 0.0}
    assert m.progress == pytest.approx(0.6 / 4.5, abs=0.001)
    m.parts = {k: 1.0 for k in m.parts}
    assert m.progress == 1.0


@pytest.mark.parametrize("name", ["spoken", "spoken_other", "written", "written_other"])
def test_prompt_files_have_placeholders(name):
    text = (server.PROMPTS / f"{name}.txt").read_text(encoding="utf-8")
    assert "{vocab}" in text and "{lang}" in text
    assert "<<<" in text  # the transcript delimiter the server wraps the input in
