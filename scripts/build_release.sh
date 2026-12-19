#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:-}"
if [[ ! "$VERSION" =~ ^v?[0-9]+(\.[0-9]+){1,3}$ ]]; then
    echo "Usage: $0 <version-tag, e.g. v2.0.0>" >&2
    exit 1
fi

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT_DIR=$(cd "${SCRIPT_DIR}/.." && pwd)
DIST_DIR="${ROOT_DIR}/dist"
PKG_NAME="tofu-${VERSION}.tar.gz"

mkdir -p "$DIST_DIR"
rm -f "${DIST_DIR}/${PKG_NAME}" "${DIST_DIR}/${PKG_NAME}.sha256"

# Verify LF line endings and shell syntax before packaging
"${ROOT_DIR}/tests/check_all.sh"

PKG_VERSION="v${VERSION#[vV]}"
STAGE_DIR=$(mktemp -d)
trap 'rm -rf "$STAGE_DIR"' EXIT

tar --exclude='__pycache__' --exclude='*.pyc' -C "$ROOT_DIR" -cf - \
    tofu.sh \
    lib \
    sub \
    scripts/hy2-redirect.sh | tar -C "$STAGE_DIR" -xf -

PY_BIN=$(command -v python3 2>/dev/null || command -v python)
"$PY_BIN" - "$STAGE_DIR" "$PKG_VERSION" <<'PY'
import pathlib, re, sys

stage = pathlib.Path(sys.argv[1])
ver = sys.argv[2]

tofu_sh = stage / 'tofu.sh'
t_txt, n1 = re.subn(r'^TOFU_VERSION="[^"]*"$', f'TOFU_VERSION="{ver}"', tofu_sh.read_text('utf-8'), count=1, flags=re.M)
assert n1 == 1, 'Failed to stamp TOFU_VERSION in tofu.sh'
tofu_sh.write_text(t_txt, encoding='utf-8', newline='\n')

core_sh = stage / 'lib' / 'core.sh'
c_txt, n2 = re.subn(r'^TOFU_VERSION="[^"]*"$', f'TOFU_VERSION="${{TOFU_VERSION:-{ver}}}"', core_sh.read_text('utf-8'), count=1, flags=re.M)
assert n2 == 1, 'Failed to stamp TOFU_VERSION in lib/core.sh'
core_sh.write_text(c_txt, encoding='utf-8', newline='\n')
PY

[[ "$("$STAGE_DIR/tofu.sh" version)" == "ToFu ${PKG_VERSION}" ]] || {
    echo "[ERROR] Staged version verification failed" >&2
    exit 1
}

tar -C "$STAGE_DIR" -czf "${DIST_DIR}/${PKG_NAME}" \
    tofu.sh \
    lib \
    sub \
    scripts/hy2-redirect.sh

(
    cd "$DIST_DIR"
    sha256sum "$PKG_NAME" > "${PKG_NAME}.sha256"
)
echo "[OK] Built ${DIST_DIR}/${PKG_NAME} and ${PKG_NAME}.sha256"
