"""Shared helpers for the JustSayIt engine tests: TTS clips, WAV building, HTTP client, latency log."""

from __future__ import annotations

import io
import json
import os
import re
import shutil
import subprocess
import time
import urllib.error
import urllib.request
import wave
from pathlib import Path

import numpy as np
import pytest

PORT = 47840
SUPPORT = Path.home() / "Library/Application Support/JustSayIt"
TOKEN_FILE = SUPPORT / "engine.token"
VOCAB_FILE = SUPPORT / "vocab.txt"

HAN = re.compile(r"[一-鿿]")
KANA = re.compile(r"[぀-ヿ]")
HANGUL = re.compile(r"[가-힯]")
THAI = re.compile(r"[฀-๿]")

# key -> (macOS voice, text). TTS audio is not human speech, so tests assert on robust properties only.
CLIPS: dict[str, tuple[str, str]] = {
    "yue": ("Sinji", "我哋今日去開會，聽日再傾"),
    "yue_mix": ("Sinji", "我想用 chat daddy 嚟發 WhatsApp 訊息俾客"),
    "yue_q": ("Sinji", "點樣先可以令個 server 快啲"),
    "zh": ("Meijia", "今天天氣很好，我們一起去公園散步吧"),
    "en": ("Albert", "um so I think we should uh meet on monday at three"),
    "en_q": ("Albert", "how do I make the server faster"),
    "en_vocab": ("Albert", "we use chat daddy to send whatsapp messages to our customers"),
    "fr": ("Jacques", "Bonjour, je voudrais réserver une table pour demain soir à huit heures"),
    "fr_q": ("Jacques", "Comment puis-je rendre le serveur plus rapide"),
    "de": ("Anna", "Guten Morgen, ich möchte morgen früh einen Termin beim Arzt machen"),
    "es": ("Mónica", "Hola, quisiera reservar una mesa para mañana por la noche"),
    "ja": ("Kyoko", "明日の会議は午後三時から東京のオフィスで始まります"),
    "ko": ("Yuna", "내일 오후 세 시에 회의가 있으니까 서울 사무실로 오세요"),
    "th": ("Kanya", "พรุ่งนี้ฉันจะไปประชุมที่สำนักงานตอนบ่ายสามโมง"),
    "it": ("Alice", "Buongiorno, vorrei prenotare un tavolo per domani sera alle otto"),
}


def say_available() -> bool:
    return shutil.which("say") is not None and shutil.which("afconvert") is not None


def make_clip(voice: str, text: str, out: Path) -> Path:
    """macOS TTS -> 16 kHz mono 16-bit WAV."""
    aiff = out.with_suffix(".aiff")
    subprocess.run(["say", "-v", voice, text, "-o", str(aiff)], check=True, capture_output=True)
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(out)],
                   check=True, capture_output=True)
    aiff.unlink(missing_ok=True)
    return out


def wav_bytes(samples: bytes | np.ndarray, sr: int = 16000, width: int = 2, ch: int = 1) -> bytes:
    """Build a WAV in memory. `samples` is raw PCM bytes, or an int16 array."""
    if isinstance(samples, np.ndarray):
        samples = samples.astype("<i2").tobytes()
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(ch)
        w.setsampwidth(width)
        w.setframerate(sr)
        w.writeframes(samples)
    return buf.getvalue()


def read_pcm16(data: bytes) -> tuple[np.ndarray, int]:
    with wave.open(io.BytesIO(data)) as w:
        return np.frombuffer(w.readframes(w.getnframes()), dtype="<i2"), w.getframerate()


def sine(freq: float, seconds: float, sr: int, amp: float = 0.5) -> np.ndarray:
    t = np.arange(int(seconds * sr)) / sr
    return (np.sin(2 * np.pi * freq * t) * amp * 32767).astype(np.int16)


def known_bug(reason: str):
    """Mark a test that documents a real engine bug. Set JUSTSAYIT_STRICT_BUGS=1 to make them hard failures."""
    if os.environ.get("JUSTSAYIT_STRICT_BUGS") == "1":
        return pytest.mark.skipif(False, reason=reason)
    return pytest.mark.xfail(reason="BUG: " + reason, strict=False)


# ---------- latency log (printed as a table at the end of the run) ----------

LATENCY: list[dict] = []


class Engine:
    """Tiny HTTP client for the engine under test. Sends X-JustSayIt-Token when the token file exists."""

    def __init__(self, port: int = PORT, token: str | None = None):
        self.port = port
        self.base = f"http://127.0.0.1:{port}"
        self.token = token  # the fixture passes its own via JUSTSAYIT_TOKEN; otherwise look for a token file

    def headers(self) -> dict:
        tok = self.token
        if not tok:
            for f in ((SUPPORT / f"engine-{self.port}.token",) + ((TOKEN_FILE,) if self.port == 47821 else ())):
                try:
                    tok = f.read_text().strip()
                    break
                except OSError:
                    continue
        return {"X-JustSayIt-Token": tok} if tok else {}

    def request(self, method: str, path: str, body: bytes | None = None, timeout: float = 120,
                headers: dict | None = None):
        """headers=None -> the normal token header; a dict replaces it entirely (for auth / Host / Origin tests)."""
        hdr = self.headers() if headers is None else headers
        req = urllib.request.Request(self.base + path, data=body, method=method, headers=hdr)
        t0 = time.time()
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                status, raw = r.status, r.read()
        except urllib.error.HTTPError as e:
            status, raw = e.code, e.read()
        wall = int((time.time() - t0) * 1000)
        try:
            data = json.loads(raw)
        except ValueError:
            data = {"_raw": raw}
        return status, data, wall

    def health(self):
        return self.request("GET", "/health", timeout=5)

    def transcribe(self, wav: bytes, mode: str | None = "spoken", label: str = "", record: bool = True):
        path = "/transcribe" + (f"?mode={mode}" if mode is not None else "")
        status, data, wall = self.request("POST", path, wav)
        if record and status == 200:
            LATENCY.append({"label": label or "?", "mode": mode or "-", "lang": data.get("lang", ""),
                            "asr_ms": data.get("asr_ms", 0), "llm_ms": data.get("llm_ms", 0), "wall_ms": wall})
        return status, data, wall
