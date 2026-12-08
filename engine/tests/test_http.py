"""HTTP integration tests against a real engine (started by the `engine` session fixture on port 47840)."""

from __future__ import annotations

import time
from concurrent.futures import ThreadPoolExecutor

import numpy as np
import pytest

import helpers
from helpers import HAN, HANGUL, KANA, THAI, VOCAB_FILE, known_bug, sine, wav_bytes

pytestmark = pytest.mark.usefixtures("engine")

KEYS = {"raw", "text", "lang", "asr_ms", "llm_ms", "cleaned"}


def tx(engine, clips, key, mode="spoken"):
    status, data, wall = engine.transcribe(clips(key), mode, label=key)
    assert status == 200, data
    return data


# ---------- health ----------

def test_health_ready(engine):
    status, data, _ = engine.health()
    assert status == 200
    assert data["asr"] is True and data["whisper"] is True and data["llm"] is True
    assert data["models"]["state"] == "ready"
    assert data["models"]["progress"] == 1.0


# ---------- language detection + per-language output ----------

# key -> (accepted lang codes, any-of expected words in the output, writing-system check)
LANGS = {
    "yue": ({"zh", "yue"}, ["開會", "聽日", "今日", "傾"], HAN),
    "zh": ({"zh", "yue"}, ["公園", "天氣", "散步"], HAN),
    "en": ({"en"}, ["Monday", "monday"], None),
    "fr": ({"fr"}, ["réserver", "table", "demain"], None),
    "de": ({"de"}, ["Termin", "Arzt", "Morgen"], None),
    "es": ({"es"}, ["mesa", "reservar", "mañana"], None),
    "ja": ({"ja"}, ["会議", "東京", "明日"], KANA),
    "ko": ({"ko"}, ["회의", "서울", "내일"], HANGUL),
    "th": ({"th"}, ["ประชุม", "สำนักงาน", "บ่าย"], THAI),
    "it": ({"it"}, ["tavolo", "prenotare", "domani"], None),
}


@pytest.mark.parametrize("key", list(LANGS))
def test_language_detected_and_output_sane(engine, clips, key):
    langs, words, script = LANGS[key]
    r = tx(engine, clips, key)
    assert set(r) == KEYS
    assert r["lang"] in langs, r
    assert r["text"].strip(), r
    assert any(w in r["text"] for w in words), f"none of {words} in {r['text']!r}"
    if script is not None:
        assert script.search(r["text"]), r
    if r["lang"] not in ("zh", "yue", "ja"):
        assert not HAN.search(r["text"]), f"Chinese characters in {r['lang']} output: {r['text']!r}"
    if key in ("fr", "de", "es", "it", "en"):
        # not translated: output stays in the Latin alphabet
        assert not HAN.search(r["text"]) and not HANGUL.search(r["text"]) and not KANA.search(r["text"])


def test_response_types(engine, clips):
    r = tx(engine, clips, "en")
    assert isinstance(r["raw"], str) and isinstance(r["text"], str) and isinstance(r["lang"], str)
    assert isinstance(r["asr_ms"], int) and isinstance(r["llm_ms"], int) and isinstance(r["cleaned"], bool)
    assert r["asr_ms"] > 0


def test_cantonese_output_is_traditional(engine, clips):
    r = tx(engine, clips, "yue")
    for simp in "们这个说开实时当对为过会": 
        assert simp not in r["text"], r
    assert "我哋" in r["text"] or "我們" in r["text"], r


def test_mandarin_output_is_traditional(engine, clips):
    r = tx(engine, clips, "zh")
    for simp in "们这个说开实时当对为过会气园": 
        assert simp not in r["text"], r


# ---------- modes ----------

def test_mode_raw_skips_cleanup(engine, clips):
    r = tx(engine, clips, "en", "raw")
    assert r["cleaned"] is False
    assert r["llm_ms"] == 0
    assert r["text"] == r["raw"]


@pytest.mark.parametrize("key", ["yue", "en", "de"])
def test_mode_raw_all_languages(engine, clips, key):
    r = tx(engine, clips, key, "raw")
    assert r["cleaned"] is False and r["text"] == r["raw"] and r["llm_ms"] == 0


@pytest.mark.parametrize("mode", ["spoken", "written"])
@pytest.mark.parametrize("key", ["yue", "en", "fr"])
def test_cleanup_modes_clean(engine, clips, key, mode):
    r = tx(engine, clips, key, mode)
    assert r["cleaned"] is True, r
    assert r["llm_ms"] > 0
    assert r["text"].strip()
    if key != "yue":
        assert not HAN.search(r["text"])


def test_spoken_vs_raw_adds_punctuation(engine, clips):
    spoken = tx(engine, clips, "en", "spoken")
    assert spoken["text"].rstrip()[-1] in ".?!"
    assert spoken["text"][0].isupper()
    assert "monday" not in spoken["text"]  # capitalised


def test_spoken_english_has_no_fillers(engine, clips):
    t = tx(engine, clips, "en")["text"].lower().replace(",", " ").replace(".", " ").split()
    assert "um" not in t and "uh" not in t


def test_written_cantonese_becomes_written_chinese(engine, clips):
    spoken = tx(engine, clips, "yue", "spoken")
    written = tx(engine, clips, "yue", "written")
    assert HAN.search(written["text"])
    assert written["text"] != written["raw"]
    assert "我哋" not in written["text"], written  # spoken Cantonese -> 書面語
    assert "我哋" in spoken["text"] or "我們" in spoken["text"]


def test_missing_mode_defaults_to_spoken(engine, clips):
    spoken = tx(engine, clips, "en", "spoken")
    status, default, _ = engine.transcribe(clips("en"), None, label="en(no mode)")
    assert status == 200
    assert default["cleaned"] is True and default["text"] == spoken["text"]


@pytest.mark.parametrize("mode", ["bogus", "", "RAW", "Spoken", "written%20"])
def test_unknown_mode_falls_back_to_spoken(engine, clips, mode):
    spoken = tx(engine, clips, "en", "spoken")
    status, r, _ = engine.transcribe(clips("en"), mode, label=f"en(mode={mode!r})")
    assert status == 200
    assert r["cleaned"] is True
    assert r["text"] == spoken["text"]


# ---------- vocabulary ----------

def _vocab_has(word: str) -> bool:
    return VOCAB_FILE.exists() and word in VOCAB_FILE.read_text(encoding="utf-8").split("\n")


def test_vocab_chatdaddy_cantonese(engine, clips):
    if not _vocab_has("ChatDaddy"):
        pytest.skip("ChatDaddy is not in the user's vocab.txt")
    r = tx(engine, clips, "yue_mix")
    assert "ChatDaddy" in r["text"], r
    assert "WhatsApp" in r["text"], r


def test_vocab_chatdaddy_english(engine, clips):
    if not _vocab_has("ChatDaddy"):
        pytest.skip("ChatDaddy is not in the user's vocab.txt")
    r = tx(engine, clips, "en_vocab")
    assert r["lang"] == "en"
    assert "ChatDaddy" in r["text"], r
    assert "WhatsApp" in r["text"], r


# ---------- dictated questions are corrected, never answered ----------

def test_question_english_not_answered(engine, clips):
    r = tx(engine, clips, "en_q")
    t = r["text"]
    assert r["lang"] == "en"
    assert "server" in t.lower() and "faster" in t.lower()
    assert t.rstrip().endswith("?")
    assert len(t) <= len(r["raw"]) + 10  # an answer would be much longer


def test_question_french_not_answered(engine, clips):
    r = tx(engine, clips, "fr_q")
    t = r["text"]
    assert r["lang"] == "fr"
    assert "serveur" in t.lower()
    assert len(t) <= len(r["raw"]) + 10
    assert not HAN.search(t)


def test_question_cantonese_not_answered(engine, clips):
    r = tx(engine, clips, "yue_q")
    t = r["text"]
    assert "點樣" in t and "快" in t
    assert t.rstrip()[-1] in "？?"
    assert len(t) <= len(r["raw"]) + 8


@known_bug("Cantonese cleanup copies the prompt example: ASR heard '令個細佛快啲', cleanup output 'app' "
           "(prompts/spoken.txt example) although no 'app' was said")
def test_question_cantonese_does_not_copy_prompt_example(engine, clips):
    r = tx(engine, clips, "yue_q")
    assert "app" not in r["text"].lower()


# ---------- silence / very short audio ----------

def test_silence_does_not_crash_and_is_quick(engine):
    t0 = time.time()
    status, r, wall = engine.transcribe(wav_bytes(np.zeros(32000, dtype=np.int16)), "spoken", label="silence 2s")
    assert status == 200
    assert time.time() - t0 < 5
    assert set(r) == KEYS
    assert status == 200 and engine.health()[0] == 200  # still alive


@known_bug("silence is transcribed as a Whisper hallucination and then 'cleaned' (2 s of zeros -> 'Thank you.'; "
           "0.1 s of zeros -> 'Closed Captioning by www.blogspot.com'; white noise -> 'Thank you.'); no VAD / "
           "no-speech check, so the hallucination gets pasted at the cursor")
@pytest.mark.parametrize("seconds", [2.0, 0.1])
def test_silence_returns_empty_text(engine, seconds):
    status, r, _ = engine.transcribe(wav_bytes(np.zeros(int(16000 * seconds), dtype=np.int16)), "spoken",
                                     label=f"silence {seconds}s")
    assert status == 200
    assert r["text"].strip() == "", r


@pytest.mark.parametrize("samples", [1, 160, 800])
def test_very_short_audio_is_quick(engine, samples):
    t0 = time.time()
    status, r, _ = engine.transcribe(wav_bytes(np.zeros(samples, dtype=np.int16)), "spoken", label=f"short {samples}")
    assert status == 200 and set(r) == KEYS
    assert time.time() - t0 < 5


def test_zero_frame_wav_is_refused_or_empty(engine):
    t0 = time.time()
    status, r, _ = engine.transcribe(wav_bytes(b""), "spoken", record=False)
    assert status in (200, 400), r
    assert time.time() - t0 < 5


def test_short_noise_does_not_crash(engine):
    rng = np.random.default_rng(0)
    noise = (rng.standard_normal(8000) * 3000).astype(np.int16)
    status, r, wall = engine.transcribe(wav_bytes(noise), "spoken", label="noise 0.5s")
    assert status == 200 and wall < 10_000


def test_loud_clipping_audio_does_not_crash(engine):
    status, r, wall = engine.transcribe(wav_bytes(sine(200, 1.0, 16000, amp=1.0)), "raw", label="sine 1s")
    assert status == 200 and wall < 10_000


def test_long_audio_does_not_crash(engine, clips):
    # five clips of English back to back (~35 s)
    from helpers import read_pcm16
    pcm, sr = read_pcm16(clips("en"))
    status, r, wall = engine.transcribe(wav_bytes(np.tile(pcm, 5)), "spoken", label="en x5 (long)")
    assert status == 200 and r["text"].strip()


# ---------- other WAV formats over HTTP ----------

def test_stereo_44k_wav_is_accepted(engine, clips):
    from helpers import read_pcm16
    pcm, sr = read_pcm16(clips("en"))
    n = int(len(pcm) * 44100 / sr)
    up = np.interp(np.linspace(0, len(pcm) - 1, n), np.arange(len(pcm)), pcm).astype(np.int16)
    status, r, _ = engine.transcribe(wav_bytes(np.repeat(up, 2), sr=44100, ch=2), "spoken", label="en 44.1k stereo")
    assert status == 200
    assert r["lang"] == "en" and "Monday" in r["text"], r


# ---------- bad requests ----------

def test_empty_body_is_400(engine):
    status, r, _ = engine.request("POST", "/transcribe?mode=spoken", b"")
    assert status == 400 and "error" in r


def test_non_wav_body_is_400(engine):
    for body in (b"hello world", b"\x00" * 1000, b"ID3\x03\x00" + b"\xff\xfb" * 100, '{"a": 1}'.encode()):
        status, r, _ = engine.request("POST", "/transcribe?mode=spoken", body)
        assert status == 400 and "error" in r


def test_8bit_wav_is_400(engine):
    status, r, _ = engine.request("POST", "/transcribe?mode=spoken", wav_bytes(bytes(16000), width=1))
    assert status == 400
    assert "16-bit" in r["error"]


def test_24bit_wav_is_400(engine):
    status, r, _ = engine.request("POST", "/transcribe", wav_bytes(bytes(3 * 1600), width=3))
    assert status == 400


@pytest.mark.parametrize("body", [b"hello world", b"RIFF\x00\x00\x00\x00WAVE", b"\x00" * 64])
def test_bad_audio_error_message_is_informative(engine, body):
    status, r, _ = engine.request("POST", "/transcribe", body)
    assert status == 400
    assert r["error"].strip() not in ("", "bad audio:"), r


@known_bug("a truncated WAV header ('RIFF' only) raises EOFError with no text, so the reply is {'error': 'bad audio: '}")
def test_truncated_header_error_message_is_informative(engine):
    status, r, _ = engine.request("POST", "/transcribe", b"RIFF")
    assert status == 400
    assert r["error"].strip() not in ("", "bad audio:"), r


def test_wav_with_absurd_header_is_400(engine):
    assert engine.request("POST", "/transcribe", wav_bytes(bytes(3200), sr=4000))[0] == 400
    assert engine.request("POST", "/transcribe", wav_bytes(bytes(3200), ch=9))[0] == 400


def test_too_long_audio_is_400(engine):
    status, r, _ = engine.request("POST", "/transcribe", wav_bytes(bytes(2 * 8000 * 361), sr=8000))
    assert status == 400 and "long" in r["error"]


def test_unknown_path_is_404(engine):
    assert engine.request("POST", "/nope", b"x")[0] == 404
    assert engine.request("POST", "/transcribe/extra", b"x")[0] == 404
    assert engine.request("GET", "/nope")[0] == 404
    assert engine.request("GET", "/")[0] == 404


def test_get_transcribe_is_not_served(engine):
    assert engine.request("GET", "/transcribe")[0] == 404


def test_engine_survives_bad_requests(engine, clips):
    engine.request("POST", "/transcribe", b"garbage")
    engine.request("POST", "/transcribe", wav_bytes(bytes(100), width=1))
    r = tx(engine, clips, "en", "raw")
    assert r["text"]


# ---------- concurrency ----------

def test_three_concurrent_requests_all_succeed(engine, clips):
    jobs = [("en", {"en"}), ("de", {"de"}), ("yue_q", {"zh", "yue"})]
    wavs = {k: clips(k) for k, _ in jobs}  # build clips before the threads start

    def go(job):
        key, _ = job
        return key, engine.transcribe(wavs[key], "spoken", label=f"{key} (concurrent)")

    t0 = time.time()
    with ThreadPoolExecutor(max_workers=3) as ex:
        results = list(ex.map(go, jobs))
    assert time.time() - t0 < 60
    for (key, langs), (k2, (status, r, wall)) in zip(jobs, results):
        assert key == k2
        assert status == 200, (key, r)
        assert r["lang"] in langs, (key, r)
        assert r["text"].strip() and r["cleaned"] is True


def test_concurrent_results_match_serial(engine, clips):
    """Serialised MLX work must not mix up results between simultaneous requests."""
    serial = {k: tx(engine, clips, k, "raw")["raw"] for k in ("en", "fr", "de", "es")}
    wavs = {k: clips(k) for k in serial}

    def go(k):
        return k, engine.transcribe(wavs[k], "raw", label=f"{k} (conc raw)")[1]["raw"]

    with ThreadPoolExecutor(max_workers=4) as ex:
        got = dict(ex.map(go, serial))
    assert got == serial
