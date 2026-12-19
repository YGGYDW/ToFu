#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PY_BIN=$(command -v python3 2>/dev/null || command -v python 2>/dev/null || true)
[[ -n "$PY_BIN" ]] || { echo "[ERROR] python3/python not found" >&2; exit 1; }

echo "[1/5] Checking LF line endings & Python AST..."
"$PY_BIN" - "$ROOT_DIR" <<'PY'
import ast, pathlib, sys
root = pathlib.Path(sys.argv[1])
count = 0
for p in sorted(root.rglob('*')):
    if not p.is_file() or p.suffix not in ('.sh', '.py', '.yml', '.md'):
        continue
    raw = p.read_bytes()
    assert b'\r' not in raw, f'CRLF found in {p}'
    if p.suffix == '.py':
        ast.parse(raw.decode('utf-8'), filename=str(p))
    count += 1
print(f'  OK ({count} files verified pure LF)')
PY

echo "[2/5] Running bash -n on all shell scripts..."
sh_count=0
while IFS= read -r -d '' sf; do
    bash -n "$sf"
    sh_count=$((sh_count + 1))
done < <(find "$ROOT_DIR" -type f -name '*.sh' -print0)
echo "  OK (${sh_count} shell scripts passed bash -n)"

echo "[3/5] Running shellcheck (if installed)..."
if command -v shellcheck >/dev/null 2>&1; then
    sc_fail=0
    while IFS= read -r -d '' sf; do
        shellcheck -s bash -S error -x "$sf" || sc_fail=1
    done < <(find "$ROOT_DIR" -type f -name '*.sh' -print0)
    [[ $sc_fail -eq 0 ]] || exit 1
    echo "  OK (shellcheck error-level clean)"
else
    echo "  SKIP (shellcheck not installed locally)"
fi

echo "[4/5] Running sub/sub_server.py unit & HTTPS tests..."
"$PY_BIN" "$ROOT_DIR/tests/test_sub_server.py"

echo "[5/5] Running modular Bash unit tests..."
bash "$ROOT_DIR/tests/test_modules.sh"

echo "=== ALL CHECKS PASSED ==="
