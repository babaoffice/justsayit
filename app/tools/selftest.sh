#!/usr/bin/env bash
# End-to-end check of the installed app: make a Cantonese WAV, run `JustSayIt --selftest <wav>` (the app posts it to
# the engine it started on 47821 and prints the JSON), and verify the result has a non-empty "text" and "lang".
# Does not quit, restart or reinstall the app. Needs macOS `say`/`afconvert` and python3.
#   tools/selftest.sh [path/to/JustSayIt]      (default /Applications/JustSayIt.app/Contents/MacOS/JustSayIt)
set -euo pipefail
APP_BIN="${1:-/Applications/JustSayIt.app/Contents/MacOS/JustSayIt}"
PORT="${JUSTSAYIT_PORT:-47821}"
TIMEOUT="${SELFTEST_TIMEOUT:-90}"
fail() { echo "FAIL: $*" >&2; exit 1; }

[ -x "$APP_BIN" ] || fail "app binary not found: $APP_BIN"
command -v say >/dev/null && command -v afconvert >/dev/null || fail "macOS say/afconvert not available"

DIR="$(mktemp -d "${TMPDIR:-/tmp}/justsayit-selftest.XXXXXX")"
trap 'rm -rf "$DIR"' EXIT

# 1. Cantonese test clip, 16 kHz mono 16-bit
say -v Sinji "我哋今日去開會，聽日再傾" -o "$DIR/yue.aiff"
afconvert -f WAVE -d LEI16@16000 -c 1 "$DIR/yue.aiff" "$DIR/yue.wav"
[ -s "$DIR/yue.wav" ] || fail "could not make the test WAV"

# 2. the engine the app uses must be up (the app starts it; we never start or stop anything here)
if ! curl -fsS -m 5 "http://127.0.0.1:$PORT/health" >"$DIR/health.json" 2>/dev/null; then
  fail "engine not answering on 127.0.0.1:$PORT (is JustSayIt running?)"
fi
python3 - "$DIR/health.json" <<'PY' || fail "engine is up but models are not ready yet"
import json, sys
h = json.load(open(sys.argv[1]))
sys.exit(0 if h.get("asr") and h.get("llm") else 1)
PY

# 3. run the app's own --selftest, with a watchdog (macOS has no `timeout`)
run_selftest() {  # run_selftest <mode> <outfile>
  "$APP_BIN" --selftest "$DIR/yue.wav" "$1" >"$2" 2>"$2.err" &
  local pid=$! n=0
  while kill -0 "$pid" 2>/dev/null; do
    sleep 1; n=$((n + 1))
    if [ "$n" -ge "$TIMEOUT" ]; then kill "$pid" 2>/dev/null || true; fail "--selftest ($1) timed out after ${TIMEOUT}s"; fi
  done
  wait "$pid" || { cat "$2.err" >&2; fail "--selftest ($1) exited with an error"; }
}

# 4. check the JSON
check() {  # check <outfile> <expect cleaned: true|false|any>
  python3 - "$1" "$2" <<'PY'
import json, re, sys
raw = open(sys.argv[1], encoding="utf-8").read()
try:
    j = json.loads(raw[raw.index("{"):])
except Exception as e:
    sys.exit(f"output is not JSON ({e}): {raw[:200]!r}")
errs = []
for k in ("text", "lang"):
    if not isinstance(j.get(k), str) or not j[k].strip():
        errs.append(f'"{k}" is missing or empty')
if j.get("lang") not in ("zh", "yue"):
    errs.append(f'lang {j.get("lang")!r} is not zh/yue for a Cantonese clip')
if not re.search(r"[一-鿿]", j.get("text", "")):
    errs.append("text has no Chinese characters")
want = sys.argv[2]
if want != "any" and j.get("cleaned") is not (want == "true"):
    errs.append(f'cleaned is {j.get("cleaned")!r}, expected {want}')
if errs:
    sys.exit("; ".join(errs) + f"\n{json.dumps(j, ensure_ascii=False)}")
print(f'  ok  lang={j["lang"]} cleaned={j.get("cleaned")} asr={j.get("asr_ms")}ms llm={j.get("llm_ms")}ms  text={j["text"]!r}')
PY
}

echo "JustSayIt app self-test ($APP_BIN, engine :$PORT)"
run_selftest spoken "$DIR/spoken.json"; echo "spoken:"; check "$DIR/spoken.json" true  || fail "spoken result is wrong"
run_selftest raw "$DIR/raw.json";       echo "raw:";    check "$DIR/raw.json" false   || fail "raw result is wrong"
echo "PASS"
