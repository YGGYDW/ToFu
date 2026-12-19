#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP_DIR=$(mktemp -d)
if command -v cygpath >/dev/null 2>&1; then
    TMP_DIR=$(cygpath -m "$TMP_DIR")
fi
trap 'rm -rf "$TMP_DIR"' EXIT

# 1. Zero-dependency CLI commands
out_ver=$("$ROOT_DIR/tofu.sh" version)
[[ "$out_ver" =~ ^ToFu\ v[0-9]+(\.[0-9]+){1,3}$ ]] || { echo "FAIL_VERSION: $out_ver"; exit 1; }
out_help=$("$ROOT_DIR/tofu.sh" help)
[[ "$out_help" == *"rollback"* && "$out_help" == *"self-update"* ]] || { echo "FAIL_HELP"; exit 1; }

# 2. Source core + verify lazy-loading isolation
TOFU_HOME="$ROOT_DIR"
# shellcheck source=../lib/core.sh
source "$ROOT_DIR/lib/core.sh"
[[ -n "${_TOFU_LOADED_MODULES[core]:-}" && -z "${_TOFU_LOADED_MODULES[warp]:-}" ]] || { echo "FAIL_LAZY_INIT"; exit 2; }

# 3. is_newer_version
is_newer_version "v1.0.0" "v2.0.0" || { echo "FAIL_VER_1"; exit 3; }
is_newer_version "v2.0.0" "v2.0.0" && { echo "FAIL_VER_2"; exit 4; }
is_newer_version "v26.10.1" "v26.9.9" && { echo "FAIL_VER_3"; exit 5; }
is_newer_version "v26.9.9" "v26.10.1" || { echo "FAIL_VER_4"; exit 6; }

# 4. Port validation (octal, 20-digit overflow, UDP 80 allowed, TCP 80 blocked)
load_module env port
check_port_occupied() { return 1; }
PORT_REALITY=443; PORT_HY2=8443; PORT_XHTTP=2053; SUB_PORT=54328
validate_node_port_input "080" "tcp" "2053" "节点 3 (XHTTP)" >/dev/null && { echo "FAIL_080"; exit 7; }
validate_node_port_input "0443" "tcp" "2053" "节点 3 (XHTTP)" >/dev/null && { echo "FAIL_0443"; exit 8; }
validate_node_port_input "08443" "tcp" "2053" "节点 3 (XHTTP)" >/dev/null && { echo "FAIL_08443"; exit 9; }
validate_node_port_input "09000" "tcp" "2053" "节点 3 (XHTTP)" >/dev/null || { echo "FAIL_09000"; exit 10; }
validate_node_port_input "18446744073709552059" "tcp" "2053" "节点 3 (XHTTP)" >/dev/null && { echo "FAIL_OVERFLOW"; exit 11; }
validate_node_port_input "80" "udp" "8443" "节点 2 (Hysteria 2)" >/dev/null || { echo "FAIL_UDP80"; exit 12; }

# 5. UTF-8 CJK prefix truncation under LC_ALL=C
p_cjk=$(LC_ALL=C sanitize_node_prefix "测试节点名称一二三四五六七八九十甲乙丙丁戊己庚辛壬癸")
[[ "$p_cjk" == "测试节点名称一二三四五六七八九十甲乙丙丁戊己庚辛" ]] || { echo "FAIL_CJK: $p_cjk"; exit 13; }

# 6. commit_xray_config enforces .json suffix and atomic replace with mock xray binary
load_module xray
CONFIG_DIR="$TMP_DIR/etc_tofu"
CONFIG_FILE="$CONFIG_DIR/config.json"
mkdir -p "$CONFIG_DIR/certs"
XRAY_BIN="$TMP_DIR/mock_xray.sh"
cat > "$XRAY_BIN" <<'MOCK'
#!/usr/bin/env bash
cfg=""
while [[ $# -gt 0 ]]; do
    if [[ "$1" == "-config" ]]; then cfg="$2"; shift 2; else shift; fi
done
if [[ "$cfg" != *.json ]]; then
    echo "Failed to get format of $cfg" >&2
    exit 2
fi
grep -q '"INVALID"' "$cfg" && { echo "syntax error" >&2; exit 1; }
exit 0
MOCK
chmod +x "$XRAY_BIN"
printf '{"ok": true}\n' > "$CONFIG_FILE"
printf '{"INVALID": true}\n' > "$TMP_DIR/bad.json"
commit_xray_config "$TMP_DIR/bad.json" >/dev/null 2>&1 && { echo "FAIL_COMMIT_BAD"; exit 14; }
grep -q '"ok": true' "$CONFIG_FILE" || { echo "FAIL_COMMIT_PRESERVE"; exit 15; }
printf '{"good": 2}\n' > "$TMP_DIR/good.json"
commit_xray_config "$TMP_DIR/good.json" >/dev/null || { echo "FAIL_COMMIT_GOOD"; exit 16; }
grep -q '"good": 2' "$CONFIG_FILE" || { echo "FAIL_COMMIT_REPLACE"; exit 17; }
[[ -z "$(find "$CONFIG_DIR" -maxdepth 1 -name 'cfg_commit.*')" ]] || { echo "FAIL_COMMIT_LEAK"; exit 18; }

# 7. generate_server_config: no warp-socks, routing rule order, hy2 sniffing
UUID="376b951e-18d2-45c5-9656-235672c749ae"
HY2_MODE=1; REALITY_SNI="swdist.apple.com"; TLS_SNI="swdist.apple.com"
REALITY_PRIVATE_KEY="priv"; REALITY_PUBLIC_KEY="pub"; REALITY_SHORT_ID="abcd1234"
touch "$CONFIG_DIR/certs/ecc.crt" "$CONFIG_DIR/certs/ecc.key"
generate_server_config >/dev/null || { echo "FAIL_GEN_CFG"; exit 19; }
python3 - "$CONFIG_FILE" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1], encoding='utf-8'))
tags = [o.get('tag') for o in cfg['outbounds']]
assert 'warp-socks' not in tags, tags
hy2 = [i for i in cfg['inbounds'] if i.get('tag') == 'hysteria2'][0]
assert 'sniffing' in hy2, hy2
rules = cfg['routing']['rules']
bt_i = next(i for i, r in enumerate(rules) if 'bittorrent' in r.get('protocol', []))
priv_i = next(i for i, r in enumerate(rules) if 'geoip:private' in r.get('ip', []))
xhttp_i = next(i for i, r in enumerate(rules) if 'vless-xhttp' in r.get('inboundTag', []))
assert bt_i < xhttp_i and priv_i < xhttp_i, rules
PY

# 8. Native WireGuard WARP (Node 4 cf-cdn-xhttp only; Node 3 vless-xhttp stays direct)
load_module warp
apply_cf_cdn_inbound_to_config "$CONFIG_FILE" 1 2083 "$UUID" "$CONFIG_DIR/certs" || { echo "FAIL_CDN_ADD"; exit 20; }
WARP_WG_FILE="$CONFIG_DIR/warp_wg.json"
kp=$(generate_x25519_wg_keypair) || { echo "FAIL_WG_KP"; exit 20; }
priv=$(printf '%s\n' "$kp" | sed -n '1p')
printf '%s\n%s\n%s\n%s\n%s\n%s\n' "$priv" "2606:4700:110::1" "172.16.0.2" "AQID" "" "" | configure_warp_wg_manual "$WARP_WG_FILE" >/dev/null || { echo "FAIL_WG_MANUAL"; exit 21; }
apply_warp_outbound_to_config "$CONFIG_FILE" "wg" "ForceIPv6" "$WARP_WG_FILE" || { echo "FAIL_WG_APPLY"; exit 22; }
is_warp_egress_enabled || { echo "FAIL_WG_ENABLED"; exit 23; }
[[ "$(get_warp_backend_mode)" == "wg" ]] || { echo "FAIL_WG_MODE"; exit 24; }
python3 - "$CONFIG_FILE" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1], encoding='utf-8'))
rules = cfg['routing']['rules']
n3_out = next(r['outboundTag'] for r in rules if r.get('inboundTag') == ['vless-xhttp'])
n4_out = next(r['outboundTag'] for r in rules if r.get('inboundTag') == ['cf-cdn-xhttp'])
assert n3_out == 'direct' and n4_out == 'warp-out', (n3_out, n4_out)
PY
apply_warp_outbound_to_config "$CONFIG_FILE" "off" || { echo "FAIL_WG_OFF"; exit 25; }
is_warp_egress_enabled && { echo "FAIL_WG_STILL_ON"; exit 26; }
apply_cf_cdn_inbound_to_config "$CONFIG_FILE" 0 || { echo "FAIL_CDN_DEL"; exit 26; }

# 9. Single-source generate_client_links via sub/sub_server.py --print-links
load_module sub
DATA_FILE="$CONFIG_DIR/node_info.env"
NODES_TXT="$CONFIG_DIR/nodes.txt"
IP="198.51.100.10"; IPV4="198.51.100.10"; IPV6=""; IP_MODE="4"; NODE_PREFIX="SG"
PORT_HOP_PORTS="20000-30000"; CERT_SHA256="$(printf 'a%.0s' {1..64})"; HY2_PIN_SHA256="$CERT_SHA256"
SUB_TOKEN="tokunit123456"; SUB_ENABLED=1; SUB_DOMAIN=""; SUB_HTTPS="0"; CF_CDN_DOMAIN="cdn.example.com"; CF_CDN_PORT=2053
save_env_data
generate_client_links >/dev/null || { echo "FAIL_GEN_LINKS"; exit 27; }
grep -q "SG-REALITY" "$NODES_TXT" && ! grep -q "hpkp=" "$NODES_TXT" || { echo "FAIL_NODES_TXT"; exit 28; }

# 10. update.sh tarball SHA-256 + safe tar extraction (blocks traversal & symlinks)
load_module update
sha_hex="$(printf 'ab%.0s' {1..32})"
printf '%s  tofu-v2.0.1.tar.gz\n' "$sha_hex" > "$TMP_DIR/ok.sha256"
[[ "$(extract_tarball_sha256 "$TMP_DIR/ok.sha256" "tofu-v2.0.1.tar.gz")" == "$sha_hex" ]] || { echo "FAIL_SHA_GNU"; exit 29; }
printf 'SHA256 (tofu-v2.0.1.tar.gz) = %s\n' "$sha_hex" > "$TMP_DIR/bsd.sha256"
[[ "$(extract_tarball_sha256 "$TMP_DIR/bsd.sha256" "tofu-v2.0.1.tar.gz")" == "$sha_hex" ]] || { echo "FAIL_SHA_BSD"; exit 30; }
printf '%s  tofu-v2.0.1.tar.gz\n%s  tofu-v2.0.1.tar.gz\n' "$sha_hex" "$(printf '0%.0s' {1..64})" > "$TMP_DIR/dup.sha256"
extract_tarball_sha256 "$TMP_DIR/dup.sha256" "tofu-v2.0.1.tar.gz" && { echo "FAIL_SHA_DUP"; exit 31; }

python3 - "$TMP_DIR" <<'PY'
import io, os, sys, tarfile
d = sys.argv[1]
with tarfile.open(os.path.join(d, 'evil.tar.gz'), 'w:gz') as tf:
    info = tarfile.TarInfo('../escape.txt')
    data = b'nope'
    info.size = len(data)
    tf.addfile(info, io.BytesIO(data))
with tarfile.open(os.path.join(d, 'symlink.tar.gz'), 'w:gz') as tf:
    info = tarfile.TarInfo('bad_link')
    info.type = tarfile.SYMTYPE
    info.linkname = '/etc/passwd'
    tf.addfile(info)
with tarfile.open(os.path.join(d, 'good.tar.gz'), 'w:gz') as tf:
    info = tarfile.TarInfo('tofu.sh')
    data = b'#!/usr/bin/env bash\n'
    info.size = len(data)
    tf.addfile(info, io.BytesIO(data))
PY
safe_extract_release_tar "$TMP_DIR/evil.tar.gz" "$TMP_DIR/out_evil" 2>/dev/null && { echo "FAIL_TAR_EVIL"; exit 32; }
safe_extract_release_tar "$TMP_DIR/symlink.tar.gz" "$TMP_DIR/out_sym" 2>/dev/null && { echo "FAIL_TAR_SYMLINK"; exit 32; }
safe_extract_release_tar "$TMP_DIR/good.tar.gz" "$TMP_DIR/out_good" && [[ -f "$TMP_DIR/out_good/tofu.sh" ]] || { echo "FAIL_TAR_GOOD"; exit 33; }

# 11. restart_service "xray-only" skips load_env_data & restart_sub_service
load_module service
(
    LOAD_CALLED=0; SUB_CALLED=0; RESTART_CALLED=0
    load_env_data() { LOAD_CALLED=1; }
    systemctl() {
        if [[ "${1:-}" == "restart" && "${2:-}" == "tofu" ]]; then
            RESTART_CALLED=1
        fi
        return 0
    }
    rc-service() {
        if [[ "${1:-}" == "tofu" && "${2:-}" == "restart" ]]; then
            RESTART_CALLED=1
        fi
        return 0
    }
    stop_fallback_service() { :; }
    start_fallback_service() { RESTART_CALLED=1; return 0; }
    restart_sub_service() { SUB_CALLED=1; }
    restart_service "xray-only" >/dev/null || { echo "FAIL_RS_XRAYONLY"; exit 34; }
    [[ $LOAD_CALLED -eq 0 && $SUB_CALLED -eq 0 && $RESTART_CALLED -eq 1 ]] || { echo "FAIL_RS_CALLED"; exit 35; }
)

# 12. cert expiry Python parser
load_module cert
if command -v openssl >/dev/null 2>&1; then
    MSYS_NO_PATHCONV=1 openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
        -keyout "$TMP_DIR/t.key" -out "$TMP_DIR/t.crt" -subj "/CN=test.local" -days 30 >/dev/null 2>&1
    verify_cert_key_pair "$TMP_DIR/t.crt" "$TMP_DIR/t.key" || { echo "FAIL_CERT_PAIR"; exit 36; }
    exp_out=$(report_cert_expiry "TEST" "$TMP_DIR/t.crt")
    [[ "$exp_out" == *"剩余有效期:"* && "$exp_out" == *"正常"* ]] || { echo "FAIL_CERT_EXP: $exp_out"; exit 37; }
fi

echo "ALL MODULAR UNIT TESTS PASSED!"
