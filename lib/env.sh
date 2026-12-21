# ToFu Environment Persistence & Public IP Helpers

validate_ip_literal() {
    local ip="$1" fam="${2:-any}"
    [[ -n "$ip" ]] || return 1
    python3 -c '
import ipaddress, sys
ip_s, fam = sys.argv[1], sys.argv[2]
try:
    addr = ipaddress.ip_address(ip_s)
except ValueError:
    raise SystemExit(1)
if fam == "4" and addr.version != 4:
    raise SystemExit(1)
if fam == "6" and addr.version != 6:
    raise SystemExit(1)
' "$ip" "$fam" 2>/dev/null
}

get_public_ip() {
    info "正在智能获取服务器公网 IP..."
    local det_v4="" det_v6="" u
    for u in "https://api.ipify.org" "https://icanhazip.com" "https://ip.sb"; do
        det_v4=$(curl -fs4m5 "$u" 2>/dev/null | tr -d '[:space:]' || echo "")
        validate_ip_literal "$det_v4" "4" && break
        det_v4=""
    done
    for u in "https://api64.ipify.org" "https://icanhazip.com" "https://ip.sb"; do
        det_v6=$(curl -fs6m5 "$u" 2>/dev/null | tr -d '[:space:]' || echo "")
        validate_ip_literal "$det_v6" "6" && break
        det_v6=""
    done
    IPV4="$det_v4"
    IPV6="$det_v6"
    if [[ -n "${IPV4}" && -n "${IPV6}" ]]; then
        IP="${IPV4}"
        success "检测到双栈公网 IP -> IPv4: ${IPV4} | IPv6: ${IPV6}"
    elif [[ -n "${IPV4}" ]]; then
        IP="${IPV4}"
        success "检测到公网 IPv4: ${IPV4}"
    elif [[ -n "${IPV6}" ]]; then
        IP="${IPV6}"
        warn "未检测到有效 IPv4 地址，将以 IPv6 地址模式继续: ${IPV6}"
    else
        warn "未能自动检测到公网 IP，请检查网络连通性。"
    fi
}

sanitize_node_prefix() {
    local raw="$1"
    python3 -c '
import sys
s = sys.stdin.read()
cleaned = "".join(
    ch for ch in s
    if ord(ch) >= 0x20 and ord(ch) != 0x7f and ch not in ("\u2028", "\u2029", "\"", "\x27", "\\", "$", "`", "#", "/", "?", "&")
)
print(cleaned.strip()[:24].strip(), end="")
' <<< "$raw" 2>/dev/null || printf '%s' "$raw" | tr -d '\000-\037\177"'\''\\$`#/?&' | cut -c1-24
}

save_env_data() {
    mkdir -p "${CONFIG_DIR}" 2>/dev/null || true
    local env_tmp
    env_tmp=$(mktemp "${DATA_FILE}.tmp.XXXXXX") || { error "无法创建临时环境变量文件！"; return 1; }
    chmod 600 "$env_tmp"
    cat > "${env_tmp}" <<EOF
IP="${IP:-}"
IPV4="${IPV4:-}"
IPV6="${IPV6:-}"
IP_MODE="${IP_MODE:-auto}"
NODE_PREFIX="${NODE_PREFIX:-}"
WARP_STRATEGY="${WARP_STRATEGY:-ForceIPv4v6}"
UUID="${UUID:-}"
PORT_REALITY=${PORT_REALITY:-443}
PORT_HY2=${PORT_HY2:-8443}
PORT_XHTTP=${PORT_XHTTP:-2053}
PORT_HOP_PORTS="${PORT_HOP_PORTS:-}"
REALITY_SNI="${REALITY_SNI:-}"
TLS_SNI="${TLS_SNI:-}"
REALITY_PUBLIC_KEY="${REALITY_PUBLIC_KEY:-}"
REALITY_PRIVATE_KEY="${REALITY_PRIVATE_KEY:-}"
REALITY_SHORT_ID="${REALITY_SHORT_ID:-}"
CERT_SHA256="${CERT_SHA256:-}"
HY2_MODE="${HY2_MODE:-1}"
HY2_DOMAIN="${HY2_DOMAIN:-}"
HY2_PIN_SHA256="${HY2_PIN_SHA256:-}"
XHTTP_REUSE_HY2_CERT="${XHTTP_REUSE_HY2_CERT:-0}"
SUB_PORT=${SUB_PORT:-54328}
SUB_TOKEN="${SUB_TOKEN:-}"
SUB_ENABLED=${SUB_ENABLED:-1}
SUB_DOMAIN="${SUB_DOMAIN:-}"
SUB_HTTPS="${SUB_HTTPS:-auto}"
CF_CDN_DOMAIN="${CF_CDN_DOMAIN:-}"
CF_CDN_PORT="${CF_CDN_PORT:-}"
ACME_EMAIL="${ACME_EMAIL:-}"
ACME_PREFERRED_CA="${ACME_PREFERRED_CA:-letsencrypt}"
EOF
    if ! mv -f "$env_tmp" "$DATA_FILE"; then
        rm -f "$env_tmp"
        error "写入节点环境文件失败！"
        return 1
    fi
    chmod 600 "$DATA_FILE"
}

load_env_data() {
    local env_file="$DATA_FILE" line key value
    PORT_REALITY=${PORT_REALITY:-$DEFAULT_REALITY_PORT}
    PORT_HY2=${PORT_HY2:-$DEFAULT_HY2_PORT}
    PORT_XHTTP=${PORT_XHTTP:-$DEFAULT_XHTTP_PORT}
    PORT_HOP_PORTS=${PORT_HOP_PORTS:-$DEFAULT_HOP_PORTS}
    IPV4=${IPV4:-}
    IPV6=${IPV6:-}
    IP_MODE=${IP_MODE:-auto}
    NODE_PREFIX=${NODE_PREFIX:-}
    WARP_STRATEGY=${WARP_STRATEGY:-ForceIPv4v6}
    XHTTP_REUSE_HY2_CERT=${XHTTP_REUSE_HY2_CERT:-0}
    SUB_PORT=${SUB_PORT:-}
    SUB_TOKEN=${SUB_TOKEN:-}
    SUB_ENABLED=${SUB_ENABLED:-1}
    SUB_DOMAIN=${SUB_DOMAIN:-}
    SUB_HTTPS=${SUB_HTTPS:-auto}
    CF_CDN_DOMAIN=${CF_CDN_DOMAIN:-}
    CF_CDN_PORT=${CF_CDN_PORT:-}
    ACME_EMAIL=${ACME_EMAIL:-}
    ACME_PREFERRED_CA=${ACME_PREFERRED_CA:-letsencrypt}
    [[ -f "$env_file" ]] || return 0
    IP=""
    IPV4=""
    IPV6=""
    IP_MODE="auto"
    NODE_PREFIX=""
    WARP_STRATEGY="ForceIPv4v6"
    UUID=""
    PORT_REALITY=$DEFAULT_REALITY_PORT
    PORT_HY2=$DEFAULT_HY2_PORT
    PORT_XHTTP=$DEFAULT_XHTTP_PORT
    PORT_HOP_PORTS=$DEFAULT_HOP_PORTS
    REALITY_SNI=""
    TLS_SNI=""
    REALITY_PUBLIC_KEY=""
    REALITY_PRIVATE_KEY=""
    REALITY_SHORT_ID=""
    CERT_SHA256=""
    HY2_MODE=1
    HY2_DOMAIN=""
    HY2_PIN_SHA256=""
    XHTTP_REUSE_HY2_CERT="0"
    SUB_PORT=""
    SUB_TOKEN=""
    SUB_ENABLED=1
    SUB_DOMAIN=""
    SUB_HTTPS="auto"
    CF_CDN_DOMAIN=""
    CF_CDN_PORT=""
    ACME_EMAIL=""
    ACME_PREFERRED_CA="letsencrypt"
    chmod 700 "$CONFIG_DIR" 2>/dev/null || true
    chmod 600 "$env_file" "$CONFIG_FILE" "${CONFIG_DIR}/certs/ecc.key" "${CONFIG_DIR}/certs/hy2.key" "${CONFIG_DIR}/certs/sub.key" "$WARP_WG_FILE" "$NODES_TXT" 2>/dev/null || true
    while IFS= read -r line || [[ -n "$line" ]]; do
        line=${line%$'\r'}
        [[ "$line" == *=* ]] || continue
        key=${line%%=*}
        value=${line#*=}
        if [[ ${#value} -ge 2 && "$value" == \"*\" ]]; then
            value=${value#\"}
            value=${value%\"}
        elif [[ ${#value} -ge 2 && "$value" == \'*\' ]]; then
            value=${value#\'}
            value=${value%\'}
        fi
        case "$key" in
            IP|IPV4|IPV6) [[ "$value" =~ ^[A-Fa-f0-9:.]+$ ]] && printf -v "$key" '%s' "$value" ;;
            IP_MODE) [[ "$value" =~ ^(auto|4|6)$ ]] && printf -v "$key" '%s' "$value" ;;
            NODE_PREFIX)
                NODE_PREFIX=$(sanitize_node_prefix "$value")
                ;;
            WARP_STRATEGY)
                [[ "$value" =~ ^(ForceIPv4v6|ForceIPv4|ForceIPv6)$ ]] && printf -v "$key" '%s' "$value"
                ;;
            UUID) [[ "$value" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]] && printf -v "$key" '%s' "${value,,}" ;;
            PORT_REALITY|PORT_HY2|PORT_XHTTP|SUB_PORT)
                if [[ "$value" =~ ^[0-9]{1,5}$ ]] && (( 10#$value >= 1 && 10#$value <= 65535 )); then printf -v "$key" '%s' "$((10#$value))"; fi
                ;;
            PORT_HOP_PORTS) [[ "$value" =~ ^[0-9,-]+$ ]] && printf -v "$key" '%s' "$value" ;;
            REALITY_SNI|TLS_SNI|HY2_DOMAIN)
                if [[ "$value" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]; then printf -v "$key" '%s' "${value,,}"; fi
                ;;
            REALITY_PUBLIC_KEY|REALITY_PRIVATE_KEY)
                [[ "$value" =~ ^[A-Za-z0-9_+/=-]+$ ]] && printf -v "$key" '%s' "$value"
                ;;
            REALITY_SHORT_ID)
                [[ "$value" =~ ^[[:xdigit:]]{8,16}$ ]] && printf -v "$key" '%s' "$value"
                ;;
            CERT_SHA256|HY2_PIN_SHA256)
                [[ "$value" =~ ^[[:xdigit:]]{64}$ ]] && printf -v "$key" '%s' "${value,,}"
                ;;
            HY2_MODE)
                [[ "$value" =~ ^[12]$ ]] && printf -v "$key" '%s' "$value"
                ;;
            XHTTP_REUSE_HY2_CERT)
                [[ "$value" =~ ^[01]$ ]] && printf -v "$key" '%s' "$value"
                ;;
            SUB_TOKEN)
                [[ "$value" =~ ^[[:alnum:]_-]+$ ]] && printf -v "$key" '%s' "$value"
                ;;
            SUB_ENABLED)
                [[ "$value" =~ ^[01]$ ]] && printf -v "$key" '%s' "$value"
                ;;
            SUB_HTTPS)
                [[ "$value" =~ ^(auto|0|1)$ ]] && printf -v "$key" '%s' "$value"
                ;;
            SUB_DOMAIN|CF_CDN_DOMAIN)
                if [[ "$value" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]; then printf -v "$key" '%s' "${value,,}"; fi
                ;;
            CF_CDN_PORT)
                if [[ "$value" =~ ^[0-9]{1,5}$ ]] && (( 10#$value >= 1 && 10#$value <= 65535 )); then printf -v "$key" '%s' "$((10#$value))"; fi
                ;;
            ACME_EMAIL)
                [[ "$value" =~ ^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$ ]] && printf -v "$key" '%s' "$value"
                ;;
            ACME_PREFERRED_CA)
                [[ "$value" =~ ^(letsencrypt|zerossl)$ ]] && printf -v "$key" '%s' "$value"
                ;;
        esac
    done < "$env_file"
    if [[ -z "$SUB_PORT" ]]; then
        load_module net
        SUB_PORT=$(find_free_sub_port)
    fi
    if [[ -z "$SUB_TOKEN" ]]; then
        SUB_TOKEN=$(python3 -c "import secrets; print(secrets.token_hex(16))" 2>/dev/null || od -vN 16 -An -tx1 /dev/urandom | tr -d ' \n')
    fi
}
