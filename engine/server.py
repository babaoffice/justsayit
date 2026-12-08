"""JustSayIt engine: local speech-to-text in 99 languages + local text cleanup.

  speech  : Whisper large-v3-turbo (MLX) detects the language.
            Chinese / Cantonese -> SenseVoice-Small (sherpa-onnx), best for these and for
            Cantonese + English mixing. Every other language -> Whisper large-v3-turbo.
  cleanup : Qwen3-4B-Instruct-2507 4-bit (MLX).

Runs on 127.0.0.1 only. Downloads missing models on first start, then needs no network.

  GET  /health -> {"asr": bool, "llm": bool, "whisper": bool,
                   "models": {"state": "loading|downloading|ready|error", "progress": 0-1, "detail": str}}
                  (open, no token; with ?nonce=<hex> it also returns "proof" = HMAC-SHA256(token, nonce), so the
                  app can tell this is its own engine before it sends any audio)
  POST /transcribe?mode=spoken|written|raw   body: 16 kHz mono 16-bit PCM WAV, header X-JustSayIt-Token
       -> {"raw", "text", "lang", "asr_ms", "llm_ms", "cleaned"}     (503 while speech isn't ready)

Security (the engine is a local web server, so a web page or another local user must not be able to use it):
  - every request must carry Host 127.0.0.1:<port> or localhost:<port> (stops DNS rebinding) and no Origin header
    (stops browser requests); /transcribe also needs the random token in X-JustSayIt-Token
  - the token comes from the JUSTSAYIT_TOKEN environment variable (set by the app, never in argv); if it is missing
    the engine makes its own and writes it to ~/Library/Application Support/JustSayIt/engine[-<port>].token (0600)
  - bodies over MAX_BODY, slow clients and too many connections are refused
  - models are pinned: SenseVoice files by SHA-256, Hugging Face repos by commit + SHA-256
  - transcripts are not logged unless JUSTSAYIT_DEBUG=1
"""

from __future__ import annotations

import atexit
import hashlib
import hmac
import io
import json
import os
import posixpath
import re
import secrets
import shutil
import signal
import socket
import sys
import tarfile
import tempfile
import threading
import time
import urllib.error
import urllib.request
import wave
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

os.environ.setdefault("HF_HUB_DISABLE_TELEMETRY", "1")
os.environ.setdefault("DO_NOT_TRACK", "1")

import numpy as np

HOST = "127.0.0.1"
PORT = int(os.environ.get("JUSTSAYIT_PORT", "47821"))
SUPPORT = Path.home() / "Library/Application Support/JustSayIt"
MODELS = SUPPORT / "models"
SV_NAME = "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17"
SV_DIR = MODELS / SV_NAME
SV_URL = f"https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/{SV_NAME}.tar.bz2"
SV_BYTES = 1_047_870_769  # exact size of the official tarball (GitHub release asset), checked and used for progress
# GitHub publishes no digest for this 2024 asset and the 1 GB tarball was too slow to hash here, so what we pin is
# what we use: the SHA-256 of the two extracted files. model.int8.onnx equals the LFS hash that its author
# (csukuangfj) lists for the same file on Hugging Face (csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17).
SV_FILES = {  # name -> (sha256, size)
    "model.int8.onnx": ("c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51", 239_233_841),
    "tokens.txt": ("f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc", 315_894),
}
SV_EXTRACT = set(SV_FILES) | {"LICENSE", "README.md"}  # the rest of the tarball (fp32 model, test wavs) is never written
WHISPER_REPO = os.environ.get("JUSTSAYIT_WHISPER", "mlx-community/whisper-large-v3-turbo")
LLM_REPO = os.environ.get("JUSTSAYIT_LLM", "mlx-community/Qwen3-4B-Instruct-2507-4bit")
VOCAB_FILE = SUPPORT / "vocab.txt"
PROMPTS = Path(__file__).parent / "prompts"
DEBUG = os.environ.get("JUSTSAYIT_DEBUG") == "1"  # only then are transcripts written to the log

# Hugging Face repos are pinned to one commit, and every file the engine loads to its SHA-256, so a changed or
# hijacked upstream repo (or a tampered download) is refused. A repo set through JUSTSAYIT_WHISPER / JUSTSAYIT_LLM
# is the user's own choice and is not pinned.
HF_PINS = {
    "mlx-community/whisper-large-v3-turbo": ("a4aaeec0636e6fef84abdcbe3544cb2bf7e9f6fb", {
        "config.json": "b34fc29e4e11e0a25e812775dd67f4dd16fc2c8eb43d28ae25ff7d660ecb6379",
        "weights.safetensors": "951ed3fc1203e6a62467abb2144a96ce7eafca8fa77e3704fdb8635ff3e7f8a6",
    }),
    "mlx-community/Qwen3-4B-Instruct-2507-4bit": ("50d427756c6b1b2fe0c0a10f67fbda1fc8e82c1b", {
        "added_tokens.json": "c0284b582e14987fbd3d5a2cb2bd139084371ed9acbae488829a1c900833c680",
        "chat_template.jinja": "40c21f34cf67d8c760ef72f8ad3ae5afad514299d4b06e91dd9a8d705af7b541",
        "config.json": "574349e5a343236546fda55e4744a76e181f534182d7dc60ff1bad7e7a502849",
        "generation_config.json": "835fffe355c9438e7a25be099b3fccaa98350b83451f9fd2d99512e74f1ade48",
        "merges.txt": "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5",
        "model.safetensors": "2a73c6c248601ab904e035548abd8e6abb65ea27dcb5f342fb0a8910eb44173f",
        "model.safetensors.index.json": "388d811b8b7c2608dd04cce1bcb04a8bf715d19b42790894e6d3427ff429a777",
        "special_tokens_map.json": "76862e765266b85aa9459767e33cbaf13970f327a0e88d1c65846c2ddd3a1ecd",
        "tokenizer_config.json": "4397cc477eb6d79715ccd2000accd6b3531928f30029665832fa1b255f24d2b9",
        "tokenizer.json": "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4",
        "vocab.json": "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910",
    }),
}

# ---- request limits and access control (see the module docstring) ----
MAX_BODY = 10 * 1024 * 1024    # 5 min of 16 kHz 16-bit mono is 9.6 MB; the app caps recordings at 5 min
MAX_SECONDS = 6 * 60           # audio longer than this (after the WAV header says so) is refused
READ_TIMEOUT = 10              # seconds a client may stay silent on the socket
REQUEST_DEADLINE = 30          # seconds for a whole request (headers + body) to arrive
MAX_CONNECTIONS = 32
TOKEN_HEADER = "X-JustSayIt-Token"
TOKEN = ""                     # set by setup_token() in main()
TOKEN_FILE = Path(os.environ.get("JUSTSAYIT_TOKEN_FILE") or
                  SUPPORT / ("engine.token" if PORT == 47821 else f"engine-{PORT}.token"))
_OWNS_TOKEN_FILE = False

DEFAULT_VOCAB = "JustSayIt\nClaude\nClaude Code\nChatDaddy\nWhatsApp\n"
SV_LANGS = {"zh", "yue"}  # SenseVoice only where it beats Whisper: Chinese + Cantonese mixing
CHINESE = {"zh", "yue"}

# MLX binds its GPU stream to the thread that created it, so every MLX load and call runs on this one thread.
MLX = ThreadPoolExecutor(max_workers=1, thread_name_prefix="mlx")


def on_mlx(fn, *a, **kw):
    return MLX.submit(fn, *a, **kw).result()


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, file=sys.stderr, flush=True)


def ensure_support() -> None:
    """The app's data folder is private to this user (it holds the vocabulary, models and the token)."""
    SUPPORT.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        if (SUPPORT.stat().st_mode & 0o077) and SUPPORT.stat().st_uid == os.getuid():
            SUPPORT.chmod(0o700)
    except OSError:
        pass


def write_private(path: Path, text: str) -> None:
    """Write a file that only this user can read, atomically (never visible with looser permissions)."""
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(tmp, path)


def setup_token() -> str:
    """The shared secret between the app and this engine. The app passes it in JUSTSAYIT_TOKEN (an environment
    variable, so it is not in the process list); started by hand, the engine makes one and writes it to TOKEN_FILE."""
    global TOKEN, _OWNS_TOKEN_FILE
    t = os.environ.pop("JUSTSAYIT_TOKEN", "")
    if len(t) >= 32 and t.isascii() and t.isprintable() and not any(c.isspace() for c in t):
        TOKEN = t
    else:
        TOKEN = secrets.token_hex(32)
        ensure_support()
        write_private(TOKEN_FILE, TOKEN + "\n")
        _OWNS_TOKEN_FILE = True
    return TOKEN


def shutdown(code: int = 0) -> None:
    """Leave at once (an MLX call in progress must not hold us up), and remove the token file we made."""
    if _OWNS_TOKEN_FILE:
        try:
            TOKEN_FILE.unlink()
        except OSError:
            pass
    os._exit(code)


def watch_parent() -> None:
    """Exit when the app that started us is gone (crash or force quit), so no engine is left running with the
    models in memory. Two signals: our parent process changes, or stdin (a pipe the app holds) reaches EOF."""
    ppid = os.getppid()

    def poll():
        while True:
            time.sleep(2)
            if os.getppid() != ppid:
                log("parent process is gone, exiting")
                shutdown()

    def stdin_eof():
        try:
            while sys.stdin.buffer.read(4096):
                pass
        except Exception:
            return
        log("stdin closed, exiting")
        shutdown()

    threading.Thread(target=poll, daemon=True).start()
    threading.Thread(target=stdin_eof, daemon=True).start()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while chunk := f.read(1 << 20):
            h.update(chunk)
    return h.hexdigest()


def short_error(e: BaseException) -> str:
    """An error for the menu: no home-folder path, one line, not endless."""
    return " ".join(str(e).replace(str(Path.home()), "~").split())[:200]


# ---------- model download ----------

class _HttpsOnlyRedirect(urllib.request.HTTPRedirectHandler):
    """GitHub redirects release downloads to another host; never follow one that is not HTTPS."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if urlparse(newurl).scheme != "https":
            raise urllib.error.URLError("refusing redirect to a non-HTTPS URL")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


class Models:
    """Makes sure all three models are on disk; reports progress for the app."""

    def __init__(self):
        self.state = "loading"  # becomes "downloading" only if something is actually missing
        self.detail = "Loading models"
        self.parts = {"sensevoice": 0.0, "whisper": 0.0, "llm": 0.0}
        self.weights = {"sensevoice": 0.6, "whisper": 1.6, "llm": 2.3}  # GB, for a fair overall %
        self.paths: dict[str, str] = {}  # local snapshot folders of the Hugging Face models

    @property
    def progress(self) -> float:
        total = sum(self.weights.values())
        return round(sum(self.parts[k] * self.weights[k] for k in self.parts) / total, 3)

    def status(self) -> dict:
        return {"state": self.state, "progress": self.progress, "detail": self.detail}

    # SenseVoice: GitHub release tarball (HTTPS only, files checked against pinned SHA-256 before use)
    def ensure_sensevoice(self):
        if (SV_DIR / "model.int8.onnx").exists():
            self.parts["sensevoice"] = 1.0
            return
        if not SV_URL.startswith("https://"):
            raise RuntimeError("model URL must be HTTPS")
        self.state, self.detail = "downloading", "Speech model (Chinese, Cantonese, Japanese, Korean)"
        ensure_support()
        MODELS.mkdir(mode=0o700, parents=True, exist_ok=True)
        tmp = MODELS / "sensevoice.tar.bz2.part"
        stage = Path(tempfile.mkdtemp(prefix=".sv-extract-", dir=MODELS))
        try:
            opener = urllib.request.build_opener(_HttpsOnlyRedirect)
            with opener.open(SV_URL, timeout=60) as r, open(tmp, "wb") as f:
                total = int(r.headers.get("Content-Length") or SV_BYTES)
                if total != SV_BYTES:
                    raise RuntimeError(f"unexpected download size {total} (expected {SV_BYTES})")
                got = 0
                while chunk := r.read(1 << 20):
                    f.write(chunk)
                    got += len(chunk)
                    if got > SV_BYTES:
                        raise RuntimeError("download is larger than expected")
                    self.parts["sensevoice"] = min(0.95, got / total)
                if got != SV_BYTES:
                    raise RuntimeError("download was cut short")
            # Extract only the files we use, only regular files named exactly as expected, and check each one.
            (stage / SV_NAME).mkdir()
            with tarfile.open(tmp, "r:bz2") as t:
                for m in t:
                    name = posixpath.normpath(m.name)
                    base = posixpath.basename(name)
                    if not m.isreg() or name != f"{SV_NAME}/{base}" or base not in SV_EXTRACT:
                        continue
                    if base in SV_FILES and m.size != SV_FILES[base][1]:
                        raise RuntimeError(f"{base} has an unexpected size")
                    if m.size > 512 * 1024 * 1024:
                        raise RuntimeError(f"{base} is too large")
                    t.extract(m, stage, filter="data")
            for base, (digest, _size) in SV_FILES.items():
                f = stage / SV_NAME / base
                if not f.is_file() or sha256_file(f) != digest:
                    raise RuntimeError(f"{base} failed its integrity check")
            if SV_DIR.exists():
                shutil.rmtree(SV_DIR)
            os.replace(stage / SV_NAME, SV_DIR)  # appears only when complete and verified
        finally:
            tmp.unlink(missing_ok=True)
            shutil.rmtree(stage, ignore_errors=True)
        self.parts["sensevoice"] = 1.0

    # Whisper + Qwen: Hugging Face snapshots, pinned to a commit and checked against SHA-256
    def ensure_hf(self, key: str, repo: str, label: str) -> str:
        from huggingface_hub import HfApi, snapshot_download

        rev, files = HF_PINS.get(repo, (None, {}))
        if rev is None:
            log(f"warning: {repo} is not pinned to a commit or checked against known hashes")
        try:
            path = snapshot_download(repo, revision=rev, local_files_only=True)
            if all((Path(path) / name).exists() for name in files):
                self.parts[key], self.paths[key] = 1.0, path
                return path
        except Exception:
            pass
        self.state, self.detail = "downloading", label
        info = HfApi().model_info(repo, revision=rev, files_metadata=True)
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
            path = snapshot_download(repo, revision=rev)
        finally:
            done.set()
        for name, digest in files.items():
            f = Path(path) / name
            if not f.is_file() or sha256_file(f) != digest:
                blob = f.resolve()
                f.unlink(missing_ok=True)  # so the next start downloads it again
                if blob != f:
                    blob.unlink(missing_ok=True)
                raise RuntimeError(f"{repo}/{name} failed its integrity check")
        self.parts[key], self.paths[key] = 1.0, path
        return path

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
            self.state, self.detail = "error", f"Model download failed: {short_error(e)}. Check the internet connection and reopen JustSayIt."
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
    def __init__(self, path: str | None = None):
        import mlx.core as mx
        from mlx_whisper.transcribe import ModelHolder

        self.mx = mx
        self.path = path or WHISPER_REPO  # local pinned snapshot: loading never reaches the network
        self.model = ModelHolder.get_model(self.path, mx.float16)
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
                path_or_hf_repo=self.path,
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
    def __init__(self, path: str | None = None):
        from mlx_lm import load

        t = time.time()
        self.model, self.tok = load(path or LLM_REPO)  # local pinned snapshot: loading never reaches the network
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
        write_private(VOCAB_FILE, DEFAULT_VOCAB)
    names = [v.strip()[:80] for v in VOCAB_FILE.read_text(encoding="utf-8", errors="replace").splitlines() if v.strip()]
    return names[:300]  # a runaway file must not blow up every prompt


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


# ---------- output safety ----------

# What we return gets pasted into whatever app has focus, so nothing that is not plain text may get through:
# no control characters (ESC sequences, NUL, ...), and no invisible bidi overrides that make text look different
# from what it is. Newlines and tabs stay.
_UNSAFE = re.compile("[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f\u2028\u2029\u202a-\u202e\u2066-\u2069\ufeff\ufff9-\ufffb]")


def sanitize(text: str) -> str:
    return _UNSAFE.sub("", text.replace("\r\n", "\n").replace("\r", "\n"))


# ---------- HTTP ----------

def read_wav(data: bytes) -> tuple[np.ndarray, int]:
    with wave.open(io.BytesIO(data)) as w:
        sr, ch, width = w.getframerate(), w.getnchannels(), w.getsampwidth()
        # The header is the sender's claim; refuse values that would make us allocate absurd amounts of memory.
        if not 8000 <= sr <= 96000 or not 1 <= ch <= 8:
            raise ValueError("unsupported sample rate or channel count")
        if w.getnframes() > MAX_SECONDS * sr:
            raise ValueError("audio is too long")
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
    if len(x) == 0:
        raise ValueError("no audio")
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
    timeout = READ_TIMEOUT  # socket timeout: a client that goes quiet is dropped
    server_version = "JustSayIt"
    sys_version = ""

    def version_string(self):
        return "JustSayIt"

    def log_message(self, *a):
        pass

    # -- connection watchdog: headers + body must arrive within REQUEST_DEADLINE, however slowly they trickle --
    def setup(self):
        super().setup()
        self._watchdog = threading.Timer(REQUEST_DEADLINE, self._abort)
        self._watchdog.daemon = True
        self._watchdog.start()

    def _abort(self):
        try:
            self.connection.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass

    def finish(self):
        self._watchdog.cancel()
        super().finish()

    def _json(self, code: int, body: dict):
        data = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)
        self.close_connection = True

    def _guard(self, need_token: bool) -> bool:
        """Browser and rebinding defences, then the token. Sends the error itself and returns False if refused."""
        port = self.server.server_address[1]
        hosts = self.headers.get_all("Host") or []
        if len(hosts) != 1 or hosts[0].lower() not in (f"127.0.0.1:{port}", f"localhost:{port}"):
            self._json(403, {"error": "forbidden host"})  # DNS rebinding: the page's own hostname is in Host
            return False
        if self.headers.get("Origin") is not None or self.headers.get("Sec-Fetch-Site", "none") not in ("none", ""):
            self._json(403, {"error": "browser requests are not allowed"})  # only the app talks to the engine
            return False
        if need_token:
            given = (self.headers.get(TOKEN_HEADER) or "").encode("utf-8", "replace")
            if not TOKEN or not hmac.compare_digest(given, TOKEN.encode()):
                self._json(401, {"error": "missing or wrong token"})
                return False
        return True

    def _read_body(self) -> bytes | None:
        """The request body, bounded. Sends the error itself and returns None if it can't be accepted."""
        cl = self.headers.get("Content-Length", "")
        if self.headers.get("Transfer-Encoding") is not None or not (cl.isascii() and cl.isdigit() and len(cl) <= 18):
            self._json(411, {"error": "a Content-Length is required"})
            return None
        n = int(cl)
        if n > MAX_BODY:
            self._json(413, {"error": f"body too large (max {MAX_BODY // (1024 * 1024)} MB)"})
            return None
        if n == 0:
            self._json(400, {"error": "bad audio: empty body"})
            return None
        buf = bytearray()
        try:
            while len(buf) < n:
                chunk = self.rfile.read1(min(1 << 16, n - len(buf)))
                if not chunk:
                    self._json(400, {"error": "bad audio: body shorter than Content-Length"})
                    return None
                buf += chunk
        except OSError:  # includes the socket timeout and the watchdog closing the connection
            try:
                self._json(408, {"error": "request timed out"})
            except OSError:
                pass
            return None
        return bytes(buf)

    def do_GET(self):
        if not self._guard(need_token=False):
            return
        u = urlparse(self.path)
        if u.path == "/health":
            body = {"asr": SV is not None, "whisper": WH is not None,
                    "llm": CLEANER is not None, "models": MODELS_MGR.status()}
            nonce = parse_qs(u.query).get("nonce", [""])[0]
            if TOKEN and nonce and len(nonce) <= 128 and nonce.isascii():
                body["proof"] = hmac.new(TOKEN.encode(), nonce.encode(), hashlib.sha256).hexdigest()
            return self._json(200, body)
        self._json(404, {"error": "not found"})

    def do_POST(self):
        if not self._guard(need_token=True):
            return
        u = urlparse(self.path)
        if u.path != "/transcribe":
            return self._json(404, {"error": "not found"})
        body = self._read_body()
        if body is None:
            return
        self._watchdog.cancel()  # fully received: transcribing may take as long as it takes
        if SV is None:
            s = MODELS_MGR.status()
            return self._json(503, {"error": s["detail"] or "Speech model is loading", "models": s})
        mode = parse_qs(u.query).get("mode", ["spoken"])[0]
        if mode not in ("spoken", "written", "raw"):
            mode = "spoken"
        try:
            samples, sr = read_wav(body)
        except Exception as e:
            return self._json(400, {"error": f"bad audio: {e}"})
        try:
            t0 = time.time()
            raw, lang = transcribe(samples, sr)
            raw = sanitize(raw)
            asr_ms = int((time.time() - t0) * 1000)

            text, llm_ms, cleaned = raw, 0, False
            if mode != "raw" and len(raw) >= 6 and CLEANER is not None:
                t1 = time.time()
                try:
                    out = sanitize(on_mlx(CLEANER.clean, raw, mode, lang))
                    if looks_safe(raw, out, lang):
                        text, cleaned = (to_traditional(out) if lang in CHINESE else out), True
                    else:
                        log("cleanup rejected, using raw" + (f": {out!r}" if DEBUG else ""))
                except Exception as e:
                    log("cleanup error:", f"{e}" if DEBUG else type(e).__name__)
                llm_ms = int((time.time() - t1) * 1000)
        except Exception as e:
            log("transcribe error:", f"{e!r}" if DEBUG else type(e).__name__)
            return self._json(500, {"error": "transcription failed"})

        # Dictated text is private: by default the log gets lengths and timings only.
        log(f"[{lang}] asr {asr_ms}ms llm {llm_ms}ms | {len(raw)} chars -> {len(text)} chars"
            f"{' cleaned' if cleaned else ''} mode={mode}")
        if DEBUG:
            log(f"  raw={raw!r} text={text!r}")
        self._json(200, {"raw": raw, "text": text, "lang": lang, "asr_ms": asr_ms,
                         "llm_ms": llm_ms, "cleaned": cleaned})


class Server(ThreadingHTTPServer):
    """Threaded, but never more than MAX_CONNECTIONS at once: a flood of idle connections can't pile up threads."""

    daemon_threads = True
    request_queue_size = 32

    def __init__(self, *a, **kw):
        super().__init__(*a, **kw)
        self._slots = threading.BoundedSemaphore(MAX_CONNECTIONS)

    def process_request(self, request, client_address):
        if not self._slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        super().process_request(request, client_address)

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._slots.release()


def main():
    def speech_ready():
        global SV
        SV = SenseVoice()
        log("SenseVoice ready")

    def whisper_ready():
        global WH
        WH = on_mlx(Whisper, MODELS_MGR.paths.get("whisper"))
        log("Whisper ready")

    def llm_ready():
        global CLEANER
        try:
            CLEANER = on_mlx(Cleaner, MODELS_MGR.paths.get("llm"))
        except Exception as e:  # engine still works without cleanup
            log("cleanup model failed to load:", short_error(e))

    ensure_support()
    setup_token()
    atexit.register(lambda: TOKEN_FILE.unlink(missing_ok=True) if _OWNS_TOKEN_FILE else None)
    signal.signal(signal.SIGTERM, lambda *_: shutdown())
    signal.signal(signal.SIGINT, lambda *_: shutdown())
    if os.environ.get("JUSTSAYIT_PARENT_WATCH") == "1":
        watch_parent()
    threading.Thread(target=MODELS_MGR.ensure_all, args=(speech_ready, whisper_ready, llm_ready),
                     daemon=True).start()
    srv = Server((HOST, PORT), Handler)
    log(f"JustSayIt engine on http://{HOST}:{PORT}")
    srv.serve_forever()


if __name__ == "__main__":
    main()
