#!/usr/bin/env bash
# Prepares the relocatable Python the app carries inside itself (Contents/Resources/python).
#   tools/bundle-python.sh            -> prints nothing, leaves the tree in .build/pybundle/python
#
# Copies uv's python-build-standalone 3.12, installs the engine's locked dependencies into it, drops files the
# engine never needs, and ad-hoc signs every Mach-O file. The result is cached in .build/pybundle and rebuilt only
# when the dependency list (engine/uv.lock + pyproject.toml), the Python version or this script change.
# Set JUSTSAYIT_BUNDLE_TORCH=1 to keep torch (mlx-whisper lists it, but only its model-convert tool uses it: ~600 MB).
set -euo pipefail
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "$SELF")/.."
UV="${UV:-$HOME/.local/bin/uv}"
ENGINE="$(cd ../engine && pwd)"
CACHE=".build/pybundle"
PY_SRC="$("$UV" python find 3.12)"            # .../cpython-3.12.x-macos-aarch64-none/bin/python3.12
PY_ROOT="$(cd "$(dirname "$PY_SRC")/.." && pwd -P)"
PRUNE="torch sympy mpmath networkx"
[ "${JUSTSAYIT_BUNDLE_TORCH:-0}" = "1" ] && PRUNE=""

STAMP="$(cat "$ENGINE/uv.lock" "$ENGINE/pyproject.toml" "$SELF" | shasum -a 256 | cut -c1-16)-$(basename "$PY_ROOT")-prune[$PRUNE]"
if [ -f "$CACHE/stamp" ] && [ "$(cat "$CACHE/stamp")" = "$STAMP" ] && [ -x "$CACHE/python/bin/python3" ]; then
  echo "python bundle: cached ($STAMP)"; exit 0
fi
echo "python bundle: building from $PY_ROOT"
rm -rf "$CACHE"; mkdir -p "$CACHE"
cp -R "$PY_ROOT" "$CACHE/python"
PY="$CACHE/python/bin/python3"

# Locked runtime dependencies, minus Linux-only/pruned packages.
# The lockfile carries a SHA-256 for every file, and pip is told to insist on them (--require-hashes), so a package
# that was swapped on the index after the lock was made is refused instead of being shipped inside the app.
# A pruned package's whole entry (its --hash and "# via" lines too) is dropped, not just its first line.
"$UV" export --frozen --project "$ENGINE" --no-dev --format requirements-txt --no-emit-project > "$CACHE/req.txt"
awk -v pkgs="$PRUNE" 'BEGIN { n = split(pkgs, a, " "); for (i = 1; i <= n; i++) skip[a[i]] = 1 }
  /^[A-Za-z0-9_.-]+==/ { split($0, b, "=="); drop = (b[1] in skip) }
  /^[^ ]/ && !/^[A-Za-z0-9_.-]+==/ { drop = 0 }
  !drop { print }' "$CACHE/req.txt" > "$CACHE/req.pruned.txt"
grep -q -- '--hash=sha256:' "$CACHE/req.pruned.txt" || { echo "python bundle: lockfile export has no hashes" >&2; exit 1; }
"$UV" pip install --python "$PY" --break-system-packages --no-deps --require-hashes -r "$CACHE/req.pruned.txt" >/dev/null

# Trim: console scripts (their #! lines point at this build machine), caches, tests, docs, Tk, headers.
cd "$CACHE/python"
find bin -mindepth 1 -maxdepth 1 ! -name 'python' ! -name 'python3' ! -name 'python3.12' -exec rm -rf {} +
rm -rf share include lib/pkgconfig lib/tcl* lib/tk* lib/itcl* lib/thread* lib/libtcl* lib/libtk* lib/python3.12/config-3.12-darwin
rm -rf lib/python3.12/test lib/python3.12/idlelib lib/python3.12/turtledemo lib/python3.12/tkinter lib/python3.12/lib2to3
rm -f lib/python3.12/lib-dynload/_tkinter*
find . -name __pycache__ -type d -prune -exec rm -rf {} +
find . -name '*.pyc' -delete
cd - >/dev/null

# The engine must start with only the bundle: no user site, no uv, no source folder.
PYTHONNOUSERSITE=1 PYTHONDONTWRITEBYTECODE=1 "$PY" -I -c "
import numpy, soundfile, sherpa_onnx, mlx.core, mlx_lm, mlx_whisper, opencc, huggingface_hub, sys
assert sys.prefix.startswith('$(cd "$CACHE" && pwd)'), sys.prefix
print('python bundle: imports ok', sys.version.split()[0])"
find . -name __pycache__ -path "./$CACHE/*" -type d -prune -exec rm -rf {} + 2>/dev/null || true

# Ad-hoc sign every Mach-O file (the app signature alone does not cover them when they sit in Resources).
echo "python bundle: signing Mach-O files"
find "$CACHE/python" -type f \( -name '*.so' -o -name '*.dylib' -o -perm -u+x \) -print0 \
  | xargs -0 -n 200 -P 8 sh -c 'for f; do if [ "$(head -c 4 "$f" | xxd -p)" = "cffaedfe" ] || file -b "$f" | grep -q "Mach-O"; then codesign --force --sign - "$f" 2>/dev/null; fi; done' _
echo "$STAMP" > "$CACHE/stamp"
echo "python bundle: done ($(du -sh "$CACHE/python" | cut -f1))"
