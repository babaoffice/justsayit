"""JustSayIt engine: local speech-to-text (SenseVoice) + local text cleanup (Qwen via MLX).

Runs on 127.0.0.1 only. No network calls after the models are downloaded.

  GET  /health                      -> {"asr": bool, "llm": bool}
  POST /transcribe?clean=1&mode=spoken|written|raw
       body: 16 kHz mono 16-bit PCM WAV
       -> {"raw": str, "text": str, "asr_ms": int, "llm_ms": int, "cleaned": bool}
"""

from __future__ import annotations

import io
import json
import os
import re
import sys
import threading
import time
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import numpy as np

HOST = "127.0.0.1"
PORT = int(os.environ.get("JUSTSAYIT_PORT", "47821"))
SUPPORT = Path.home() / "Library/Application Support/JustSayIt"
MODELS = SUPPORT / "models"
SV_DIR = MODELS / "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17"
LLM_REPO = os.environ.get("JUSTSAYIT_LLM", "mlx-community/Qwen3-4B-Instruct-2507-4bit")
VOCAB_FILE = SUPPORT / "vocab.txt"
PROMPTS = Path(__file__).parent / "prompts"

DEFAULT_VOCAB = "JustSayIt\nClaude\nClaude Code\nChatDaddy\nWhatsApp\n"


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, file=sys.stderr, flush=True)


# ---------- speech recognition ----------

class ASR:
    def __init__(self):
        import sherpa_onnx

        model = SV_DIR / "model.int8.onnx"
        tokens = SV_DIR / "tokens.txt"
        if not model.exists():
            raise FileNotFoundError(f"SenseVoice model missing: {model}")
        self.rec = sherpa_onnx.OfflineRecognizer.from_sense_voice(
            model=str(model),
            tokens=str(tokens),
            use_itn=True,  # punctuation + numbers
            language="auto",
            num_threads=4,
        )
        self.lock = threading.Lock()

    def run(self, samples: np.ndarray, sr: int) -> str:
        with self.lock:
            s = self.rec.create_stream()
            s.accept_waveform(sr, samples)
            self.rec.decode_stream(s)
            return s.result.text.strip()


# ---------- text cleanup ----------

class Cleaner:
    def __init__(self):
        self.model = None
        self.tok = None
        self.lock = threading.Lock()
        self.ready = False
        threading.Thread(target=self._load, daemon=True).start()

    def _load(self):
        try:
            from mlx_lm import load

            t = time.time()
            self.model, self.tok = load(LLM_REPO)
            self.ready = True
            log(f"cleanup model ready ({LLM_REPO}) in {time.time() - t:.1f}s")
            # warm up so the first real request is fast
            self.clean("你好，測試一下。", "spoken")
        except Exception as e:  # engine still works without cleanup
            log("cleanup model failed to load:", e)

    def clean(self, text: str, mode: str) -> str | None:
        if not self.ready:
            return None
        from mlx_lm import generate
        from mlx_lm.sample_utils import make_sampler

        prompt_file = PROMPTS / f"{mode}.txt"
        system = prompt_file.read_text(encoding="utf-8")
        vocab = ", ".join(v.strip() for v in load_vocab() if v.strip())
        system = system.replace("{vocab}", vocab)
        messages = [
            {"role": "system", "content": system},
            {"role": "user", "content": f"<<<{text}>>>"},
        ]
        prompt = self.tok.apply_chat_template(messages, add_generation_prompt=True, tokenize=False)
        with self.lock:
            out = generate(
                self.model,
                self.tok,
                prompt=prompt,
                max_tokens=max(64, len(text) * 3),
                sampler=make_sampler(temp=0.0),
                verbose=False,
            )
        out = re.sub(r"<think>.*?</think>", "", out, flags=re.S).strip()
        out = out.strip("<>").strip()
        return out


def load_vocab() -> list[str]:
    if not VOCAB_FILE.exists():
        SUPPORT.mkdir(parents=True, exist_ok=True)
        VOCAB_FILE.write_text(DEFAULT_VOCAB, encoding="utf-8")
    return VOCAB_FILE.read_text(encoding="utf-8").splitlines()


def looks_safe(raw: str, cleaned: str) -> bool:
    """Reject cleanups that answered, summarised or rewrote instead of fixing."""
    if not cleaned:
        return False
    r = len(cleaned) / max(1, len(raw))
    return 0.5 <= r <= 1.6


# ---------- traditional Chinese ----------

try:
    from opencc import OpenCC

    _s2t = OpenCC("s2t")  # s2hk in this package leaves 户 etc. unconverted
except Exception:  # optional
    _s2t = None

# SenseVoice often writes Cantonese 係 as 系; fix the unambiguous spots
_HAI = re.compile(r"系(?=[咪唔啦囉喎嘅咗])|(?<=[唔就都即又仲])系")


def to_traditional(t: str) -> str:
    t = _s2t.convert(t) if _s2t else t
    return _HAI.sub("係", t)


# ---------- HTTP ----------

def read_wav(data: bytes) -> tuple[np.ndarray, int]:
    with wave.open(io.BytesIO(data)) as w:
        sr = w.getframerate()
        ch = w.getnchannels()
        width = w.getsampwidth()
        frames = w.readframes(w.getnframes())
    if width != 2:
        raise ValueError("expected 16-bit PCM WAV")
    x = np.frombuffer(frames, dtype=np.int16).astype(np.float32) / 32768.0
    if ch > 1:
        x = x.reshape(-1, ch).mean(axis=1)
    return x, sr


ASR_ENGINE: ASR | None = None
CLEANER: Cleaner | None = None


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _json(self, code: int, body: dict):
        data = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if urlparse(self.path).path == "/health":
            return self._json(200, {"asr": ASR_ENGINE is not None, "llm": bool(CLEANER and CLEANER.ready)})
        self._json(404, {"error": "not found"})

    def do_POST(self):
        u = urlparse(self.path)
        if u.path != "/transcribe":
            return self._json(404, {"error": "not found"})
        q = parse_qs(u.query)
        mode = q.get("mode", ["spoken"])[0]
        if mode not in ("spoken", "written", "raw"):
            mode = "spoken"
        clean = q.get("clean", ["1"])[0] == "1" and mode != "raw"
        try:
            n = int(self.headers.get("Content-Length", "0"))
            samples, sr = read_wav(self.rfile.read(n))
        except Exception as e:
            return self._json(400, {"error": f"bad audio: {e}"})

        t0 = time.time()
        raw = to_traditional(ASR_ENGINE.run(samples, sr))
        asr_ms = int((time.time() - t0) * 1000)

        text, llm_ms, cleaned = raw, 0, False
        if clean and len(raw) >= 6 and CLEANER and CLEANER.ready:
            t1 = time.time()
            try:
                out = CLEANER.clean(raw, mode)
                if out and looks_safe(raw, out):
                    text, cleaned = to_traditional(out), True
                else:
                    log("cleanup rejected, using raw:", repr(out))
            except Exception as e:
                log("cleanup error:", e)
            llm_ms = int((time.time() - t1) * 1000)

        log(f"asr {asr_ms}ms llm {llm_ms}ms | {raw!r} -> {text!r}")
        self._json(200, {"raw": raw, "text": text, "asr_ms": asr_ms, "llm_ms": llm_ms, "cleaned": cleaned})


def main():
    global ASR_ENGINE, CLEANER
    t = time.time()
    ASR_ENGINE = ASR()
    log(f"speech model ready in {time.time() - t:.1f}s")
    if os.environ.get("JUSTSAYIT_NO_LLM") != "1":
        CLEANER = Cleaner()
    srv = ThreadingHTTPServer((HOST, PORT), Handler)
    log(f"JustSayIt engine on http://{HOST}:{PORT}")
    srv.serve_forever()


if __name__ == "__main__":
    main()
