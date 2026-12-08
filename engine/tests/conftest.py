"""Fixtures: a real engine on port 47840 (session), TTS clips, latency table.

Run:  cd engine && uv add --dev pytest && uv run pytest tests -v        (units only: pytest tests/test_units.py)
Needs macOS `say` + `afconvert` and the models already downloaded. Known engine bugs are xfail (see known_bug);
JUSTSAYIT_STRICT_BUGS=1 turns them into real failures.
"""

from __future__ import annotations

import os
import secrets
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import pytest

TESTS = Path(__file__).parent
ENGINE_DIR = TESTS.parent
for p in (str(ENGINE_DIR), str(TESTS)):
    if p not in sys.path:
        sys.path.insert(0, p)

import helpers  # noqa: E402
from helpers import CLIPS, LATENCY, PORT, Engine  # noqa: E402,F401

STARTUP_TIMEOUT = 240  # models load in ~40 s normally; cold disk cache can take longer


def _engine_command() -> list[str]:
    venv_py = ENGINE_DIR / ".venv/bin/python"
    if venv_py.exists():
        return [str(venv_py), "server.py"]
    return [os.path.expanduser("~/.local/bin/uv"), "run", "--frozen", "python", "server.py"]


@pytest.fixture(scope="session")
def engine():
    """Start `server.py` on port 47840, wait until the cleanup model is loaded, kill it at the end."""
    token = secrets.token_hex(32)  # handed to the engine in JUSTSAYIT_TOKEN (the app does the same)
    eng = Engine(token=token)
    try:
        eng.health()
        pytest.fail(f"something already listens on port {PORT}; stop it first")
    except OSError:
        pass  # connection refused is what we want
    log = tempfile.NamedTemporaryFile("w+", prefix="justsayit-engine-test-", suffix=".log", delete=False)
    env = dict(os.environ, JUSTSAYIT_PORT=str(PORT), JUSTSAYIT_TOKEN=token)
    env.pop("JUSTSAYIT_DEBUG", None)
    proc = subprocess.Popen(_engine_command(), cwd=ENGINE_DIR, env=env, stdout=log, stderr=subprocess.STDOUT,
                            start_new_session=True)
    try:
        deadline = time.time() + STARTUP_TIMEOUT
        ready = False
        while time.time() < deadline:
            if proc.poll() is not None:
                break
            try:
                status, data, _ = eng.health()
                if status == 200 and data.get("llm") is True and data.get("asr") is True:
                    ready = True
                    break
            except OSError:
                pass
            time.sleep(1)
        if not ready:
            log.flush()
            tail = Path(log.name).read_text()[-3000:]
            pytest.fail(f"engine did not become ready (exit={proc.poll()}). Log {log.name}:\n{tail}")
        yield eng
    finally:
        try:
            os.killpg(proc.pid, signal.SIGTERM)
            proc.wait(timeout=10)
        except Exception:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except Exception:
                pass
        log.close()


@pytest.fixture(scope="session")
def clips(tmp_path_factory):
    """clips('yue') -> WAV bytes (16 kHz mono 16-bit) made with the macOS `say` voice listed in helpers.CLIPS."""
    if not helpers.say_available():
        pytest.skip("macOS `say` / `afconvert` not available")
    d = tmp_path_factory.mktemp("tts")
    cache: dict[str, bytes] = {}

    def get(key: str) -> bytes:
        if key not in cache:
            voice, text = CLIPS[key]
            cache[key] = helpers.make_clip(voice, text, d / f"{key}.wav").read_bytes()
        return cache[key]

    return get


def pytest_terminal_summary(terminalreporter):
    """Latency table: one row per clip + mode (median over repeats), then concurrent / odd-input rows."""
    if not LATENCY:
        return
    w = terminalreporter
    med = lambda xs: sorted(xs)[len(xs) // 2] if xs else 0
    groups: dict[tuple[str, str], list[dict]] = {}
    for r in LATENCY:
        mode = r["mode"] if r["mode"] in ("spoken", "written", "raw") else "spoken*"
        label = r["label"].split(" (")[0] if "(" in r["label"] and "concurrent" not in r["label"] else r["label"]
        label = label.split("(mode=")[0] if label.startswith("en(") else label
        groups.setdefault((label, mode), []).append(r)
    w.write_sep("=", f"engine latency, ms ({len(LATENCY)} requests; median per row)")
    w.write_line(f"{'clip':<22}{'mode':<9}{'lang':<5}{'n':>3}{'asr_ms':>8}{'llm_ms':>8}{'wall_ms':>9}")
    for (label, mode), rs in groups.items():
        lang = max({r["lang"] for r in rs}, key=[r["lang"] for r in rs].count)
        w.write_line(f"{label[:21]:<22}{mode:<9}{lang:<5}{len(rs):>3}{med([r['asr_ms'] for r in rs]):>8}"
                     f"{med([r['llm_ms'] for r in rs if r['llm_ms']]):>8}{med([r['wall_ms'] for r in rs]):>9}")
    w.write_line(f"{'ALL requests':<22}{'':<9}{'':<5}{len(LATENCY):>3}{med([r['asr_ms'] for r in LATENCY]):>8}"
                 f"{med([r['llm_ms'] for r in LATENCY if r['llm_ms']]):>8}{med([r['wall_ms'] for r in LATENCY]):>9}")
