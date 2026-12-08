"""JustSayIt engine: local speech-to-text in 99 languages + local text cleanup.

  speech  : Whisper large-v3-turbo (MLX) detects the language.
            Chinese / Cantonese -> SenseVoice-Small (sherpa-onnx), best for these and for
            Cantonese + English mixing. Every other language -> Whisper large-v3-turbo.
  cleanup : Qwen3-4B-Instruct-2507 4-bit (MLX).

Runs on 127.0.0.1 only. Downloads missing models on first start, then needs no network.

  GET  /health -> {"asr": bool, "llm": bool, "whisper": bool,
                   "models": {"state": "loading|downloading|ready|error", "progress": 0-1, "detail": str}}
  POST /transcribe?mode=spoken|written|raw   body: 16 kHz mono 16-bit PCM WAV
       -> {"raw", "text", "lang", "asr_ms", "llm_ms", "cleaned"}     (503 while speech isn't ready)
"""

from __future__ import annotations

import io
import json
import os
import re
import sys
import tarfile
import threading
import time
import urllib.request
import wave
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import numpy as np

HOST = "127.0.0.1"
PORT = int(os.environ.get("JUSTSAYIT_PORT", "47821"))
SUPPORT = Path.home() / "Library/Application Support/JustSayIt"
MODELS = SUPPORT / "models"
SV_NAME = "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17"
SV_DIR = MODELS / SV_NAME
SV_URL = f"https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/{SV_NAME}.tar.bz2"
SV_BYTES = 577_843_200  # compressed size, for progress
WHISPER_REPO = os.environ.get("JUSTSAYIT_WHISPER", "mlx-community/whisper-large-v3-turbo")
LLM_REPO = os.environ.get("JUSTSAYIT_LLM", "mlx-community/Qwen3-4B-Instruct-2507-4bit")
VOCAB_FILE = SUPPORT / "vocab.txt"
PROMPTS = Path(__file__).parent / "prompts"

DEFAULT_VOCAB = "JustSayIt\nClaude\nClaude Code\nChatDaddy\nWhatsApp\n"
SV_LANGS = {"zh", "yue"}  # SenseVoice only where it beats Whisper: Chinese + Cantonese mixing
CHINESE = {"zh", "yue"}

# MLX binds its GPU stream to the thread that created it, so every MLX load and call runs on this one thread.
MLX = ThreadPoolExecutor(max_workers=1, thread_name_prefix="mlx")


def on_mlx(fn, *a, **kw):
    return MLX.submit(fn, *a, **kw).result()


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, file=sys.stderr, flush=True)


# ---------- model download ----------

class Models:
    """Makes sure all three models are on disk; reports progress for the app."""

    def __init__(self):
        self.state = "loading"  # becomes "downloading" only if something is actually missing
        self.detail = "Loading models"
        self.parts = {"sensevoice": 0.0, "whisper": 0.0, "llm": 0.0}
        self.weights = {"sensevoice": 0.6, "whisper": 1.6, "llm": 2.3}  # GB, for a fair overall %

    @property
    def progress(self) -> float:
        total = sum(self.weights.values())
        return round(sum(self.parts[k] * self.weights[k] for k in self.parts) / total, 3)

    def status(self) -> dict:
        return {"state": self.state, "progress": self.progress, "detail": self.detail}

    # SenseVoice: GitHub release tarball
    def ensure_sensevoice(self):
        if (SV_DIR / "model.int8.onnx").exists():
            self.parts["sensevoice"] = 1.0
            return
        self.state, self.detail = "downloading", "Speech model (Chinese, Cantonese, Japanese, Korean)"
        MODELS.mkdir(parents=True, exist_ok=True)
        tmp = MODELS / "sensevoice.tar.bz2.part"
        with urllib.request.urlopen(SV_URL, timeout=60) as r, open(tmp, "wb") as f:
            total = int(r.headers.get("Content-Length") or SV_BYTES)
            got = 0
            while chunk := r.read(1 << 20):
                f.write(chunk)
                got += len(chunk)
                self.parts["sensevoice"] = min(0.95, got / total)
        with tarfile.open(tmp, "r:bz2") as t:
            t.extractall(MODELS, filter="data")
        tmp.unlink()
        (SV_DIR / "model.onnx").unlink(missing_ok=True)  # keep only the int8 model
        self.parts["sensevoice"] = 1.0

    # Whisper + Qwen: Hugging Face snapshots
    def ensure_hf(self, key: str, repo: str, label: str):
        from huggingface_hub import HfApi, snapshot_download

        try:
            snapshot_download(repo, local_files_only=True)
            self.parts[key] = 1.0
            return
        except Exception:
            pass
        self.state, self.detail = "downloading", label
        info = HfApi().model_info(repo, files_metadata=True)
        total = sum((s.size or 0) for s in info.siblings) or 1
        cache = Path(os.environ.get("HF_HUB_CACHE", Path.home() / ".cache/huggingface/hub"))
        repo_dir = cache / ("models--" + repo.replace("/", "--"))
        done = threading.Event()

        def watch():
            while not done.wait(1):
                size = sum(p.stat().st_size for p in repo_dir.rglob("*") if p.is_file() and not p.is_symlink())
                self.parts[key] = min(0.99, size / total)

        threading.Thread(target=watch, daemon=True).start()
        try:
            snapshot_download(repo)
        finally:
            done.set()
        self.parts[key] = 1.0

    def ensure_all(self, on_speech_ready, on_whisper_ready, on_llm_ready):
        try:
            self.ensure_sensevoice()
            on_speech_ready()
            self.ensure_hf("whisper", WHISPER_REPO, "Speech model (all other languages)")
            on_whisper_ready()
            if os.environ.get("JUSTSAYIT_NO_LLM") != "1":
                self.ensure_hf("llm", LLM_REPO, "Cleanup model")
                on_llm_ready()
            self.state, self.detail = "ready", ""
        except Exception as e:
            self.state, self.detail = "error", f"Model download failed: {e}. Check the internet connection and reopen JustSayIt."
            log(self.detail)


# ---------- speech recognition ----------

class SenseVoice:
    def __init__(self):
        import sherpa_onnx

        self.rec = sherpa_onnx.OfflineRecognizer.from_sense_voice(
            model=str(SV_DIR / "model.int8.onnx"),
            tokens=str(SV_DIR / "tokens.txt"),
            use_itn=True,  # punctuation + numbers
            language="auto",
            num_threads=4,
        )
        self.lock = threading.Lock()

    def run(self, samples: np.ndarray, sr: int) -> tuple[str, str]:
        with self.lock:
            s = self.rec.create_stream()
            s.accept_waveform(sr, samples)
            self.rec.decode_stream(s)
            lang = (getattr(s.result, "lang", "") or "").strip("<|>") or "zh"
            return s.result.text.strip(), lang


class Whisper:
    def __init__(self):
        import mlx.core as mx
        from mlx_whisper.transcribe import ModelHolder

        self.mx = mx
        self.model = ModelHolder.get_model(WHISPER_REPO, mx.float16)
        self.lock = threading.Lock()

    def detect(self, samples: np.ndarray) -> dict[str, float]:
        from mlx_whisper.audio import N_FRAMES, N_SAMPLES, log_mel_spectrogram, pad_or_trim

        with self.lock:
            mel = log_mel_spectrogram(samples, n_mels=self.model.dims.n_mels, padding=N_SAMPLES)
            seg = pad_or_trim(mel, N_FRAMES, axis=-2).astype(self.mx.float16)
            _, probs = self.model.detect_language(seg)
        return probs

    def run(self, samples: np.ndarray, lang: str, vocab: str) -> str:
        import mlx_whisper

        with self.lock:
            r = mlx_whisper.transcribe(
                samples,
                path_or_hf_repo=WHISPER_REPO,
                language=lang,
                initial_prompt=vocab or None,
                temperature=0.0,
                condition_on_previous_text=False,
            )
        return r["text"].strip()


def choose_engine(probs: dict[str, float]) -> str:
    """Language code to transcribe as. Any real Chinese share -> SenseVoice handles the mix."""
    top = max(probs, key=probs.get)
    if probs.get("zh", 0) + probs.get("yue", 0) >= 0.25:
        return "yue" if probs.get("yue", 0) > probs.get("zh", 0) else "zh"
    return top


# ---------- text cleanup ----------

class Cleaner:
    def __init__(self):
        from mlx_lm import load

        t = time.time()
        self.model, self.tok = load(LLM_REPO)
        self.lock = threading.Lock()
        log(f"cleanup model ready in {time.time() - t:.1f}s")
        self.clean("你好，測試一下。", "spoken", "yue")  # warm up

    def clean(self, text: str, mode: str, lang: str) -> str:
        from mlx_lm import generate
        from mlx_lm.sample_utils import make_sampler

        name = mode if lang in CHINESE else f"{mode}_other"
        system = (PROMPTS / f"{name}.txt").read_text(encoding="utf-8")
        system = system.replace("{vocab}", ", ".join(vocab_list())).replace("{lang}", lang or "unknown")
        messages = [{"role": "system", "content": system}, {"role": "user", "content": f"<<<{text}>>>"}]
        prompt = self.tok.apply_chat_template(messages, add_generation_prompt=True, tokenize=False)
        with self.lock:
            out = generate(self.model, self.tok, prompt=prompt, max_tokens=max(64, len(text) * 3),
                           sampler=make_sampler(temp=0.0), verbose=False)
        out = re.sub(r"<think>.*?</think>", "", out, flags=re.S).strip()
        return out.strip("<>").strip()


def vocab_list() -> list[str]:
    if not VOCAB_FILE.exists():
        SUPPORT.mkdir(parents=True, exist_ok=True)
        VOCAB_FILE.write_text(DEFAULT_VOCAB, encoding="utf-8")
    return [v.strip() for v in VOCAB_FILE.read_text(encoding="utf-8").splitlines() if v.strip()]


_SCRIPTS = {
    "han": re.compile(r"[\u4e00-\u9fff]"),
    "kana": re.compile(r"[\u3040-\u30ff]"),
    "hangul": re.compile(r"[\uac00-\ud7af]"),
    "latin": re.compile(r"[A-Za-z\u00c0-\u024f]"),
    "cyrillic": re.compile(r"[\u0400-\u04ff]"),
    "arabic": re.compile(r"[\u0600-\u06ff]"),
    "thai": re.compile(r"[\u0e00-\u0e7f]"),
}


def _main_script(s: str) -> str | None:
    counts = {k: len(rx.findall(s)) for k, rx in _SCRIPTS.items()}
    k = max(counts, key=counts.get)
    return k if counts[k] else None


def looks_safe(raw: str, cleaned: str, lang: str) -> bool:
    """Reject cleanups that answered, summarised, translated or rewrote instead of fixing."""
    if not cleaned:
        return False
    r = len(cleaned) / max(1, len(raw))
    if not 0.5 <= r <= 1.6:
        return False
    han = _SCRIPTS["han"]
    if lang in CHINESE:  # mixed Chinese + English: just make sure it's still Chinese
        return bool(han.search(cleaned))
    # Other languages: same main writing system, and no Chinese characters sneaking in
    # (stops "내일" -> "內일" or a whole sentence translated into Chinese). Japanese uses kanji, so allow those.
    if _main_script(raw) != _main_script(cleaned):
        return False
    return lang == "ja" or len(han.findall(cleaned)) <= len(han.findall(raw))


# ---------- Traditional Chinese (only for Chinese output) ----------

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
        sr, ch, width = w.getframerate(), w.getnchannels(), w.getsampwidth()
        frames = w.readframes(w.getnframes())
    if width != 2:
        raise ValueError("expected 16-bit PCM WAV")
    x = np.frombuffer(frames, dtype=np.int16).astype(np.float32) / 32768.0
    if ch > 1:
        x = x.reshape(-1, ch).mean(axis=1)
    if sr != 16000:  # simple linear resample; the app always sends 16 kHz
        n = int(len(x) * 16000 / sr)
        x = np.interp(np.linspace(0, len(x) - 1, n), np.arange(len(x)), x).astype(np.float32)
        sr = 16000
    return x, sr


MODELS_MGR = Models()
SV: SenseVoice | None = None
WH: Whisper | None = None
CLEANER: Cleaner | None = None


def transcribe(samples: np.ndarray, sr: int) -> tuple[str, str]:
    if WH is not None:
        lang = choose_engine(on_mlx(WH.detect, samples))
        if lang in SV_LANGS:
            text, _ = SV.run(samples, sr)
        else:
            text = on_mlx(WH.run, samples, lang, ", ".join(vocab_list()))
    else:  # Whisper not downloaded yet
        text, lang = SV.run(samples, sr)
    if lang in CHINESE:
        text = to_traditional(text)
    return text, lang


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
            return self._json(200, {"asr": SV is not None, "whisper": WH is not None,
                                    "llm": CLEANER is not None, "models": MODELS_MGR.status()})
        self._json(404, {"error": "not found"})

    def do_POST(self):
        u = urlparse(self.path)
        if u.path != "/transcribe":
            return self._json(404, {"error": "not found"})
        if SV is None:
            s = MODELS_MGR.status()
            return self._json(503, {"error": s["detail"] or "Speech model is loading", "models": s})
        mode = parse_qs(u.query).get("mode", ["spoken"])[0]
        if mode not in ("spoken", "written", "raw"):
            mode = "spoken"
        try:
            samples, sr = read_wav(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        except Exception as e:
            return self._json(400, {"error": f"bad audio: {e}"})

        t0 = time.time()
        raw, lang = transcribe(samples, sr)
        asr_ms = int((time.time() - t0) * 1000)

        text, llm_ms, cleaned = raw, 0, False
        if mode != "raw" and len(raw) >= 6 and CLEANER is not None:
            t1 = time.time()
            try:
                out = on_mlx(CLEANER.clean, raw, mode, lang)
                if looks_safe(raw, out, lang):
                    text, cleaned = (to_traditional(out) if lang in CHINESE else out), True
                else:
                    log("cleanup rejected, using raw:", repr(out))
            except Exception as e:
                log("cleanup error:", e)
            llm_ms = int((time.time() - t1) * 1000)

        log(f"[{lang}] asr {asr_ms}ms llm {llm_ms}ms | {raw!r} -> {text!r}")
        self._json(200, {"raw": raw, "text": text, "lang": lang, "asr_ms": asr_ms,
                         "llm_ms": llm_ms, "cleaned": cleaned})


def main():
    def speech_ready():
        global SV
        SV = SenseVoice()
        log("SenseVoice ready")

    def whisper_ready():
        global WH
        WH = on_mlx(Whisper)
        log("Whisper ready")

    def llm_ready():
        global CLEANER
        try:
            CLEANER = on_mlx(Cleaner)
        except Exception as e:  # engine still works without cleanup
            log("cleanup model failed to load:", e)

    threading.Thread(target=MODELS_MGR.ensure_all, args=(speech_ready, whisper_ready, llm_ready),
                     daemon=True).start()
    srv = ThreadingHTTPServer((HOST, PORT), Handler)
    log(f"JustSayIt engine on http://{HOST}:{PORT}")
    srv.serve_forever()


if __name__ == "__main__":
    main()
