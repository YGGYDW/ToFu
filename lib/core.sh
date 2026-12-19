# ToFu Core Constants, Logging, OS/Arch Detection & Lazy Module Loader

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
cyan='\033[0;36m'
plain='\033[0m'
bold='\033[1m'

TOFU_REPO="YGGYDW/ToFu"
TOFU_VERSION="${TOFU_VERSION:-v2.0.1}"
XRAY_STABLE_VERSION="v26.6.27"

TOFU_INSTALL_ROOT="/usr/local/lib/tofu"
TOFU_CURRENT_LINK="${TOFU_INSTALL_ROOT}/current"
TOFU_HOME="${TOFU_HOME:-${TOFU_CURRENT_LINK}}"
TOFU_LIB_DIR="${TOFU_HOME}/lib"
TOFU_SUB_SCRIPT="${TOFU_HOME}/sub/sub_server.py"
TOFU_REDIRECT_SCRIPT="${TOFU_HOME}/scripts/hy2-redirect.sh"
TOFU_BIN="/usr/local/bin/tofu"

CONFIG_DIR="/etc/tofu"
CONFIG_FILE="${CONFIG_DIR}/config.json"
DATA_FILE="${CONFIG_DIR}/node_info.env"
NODES_TXT="${CONFIG_DIR}/nodes.txt"
IPTABLES_SCRIPT="${CONFIG_DIR}/iptables.sh"
SYSTEM_STATE_FILE="${CONFIG_DIR}/system_state.tsv"
XRAY_BIN="/usr/local/bin/xray"
SYSTEMD_FILE="/etc/systemd/system/tofu.service"
OPENRC_FILE="/etc/init.d/tofu"
FALLBACK_PID_FILE="/run/tofu.pid"
SUB_SERVICE_FILE="/etc/systemd/system/tofu-sub.service"
SUB_FALLBACK_PID_FILE="/run/tofu-sub.pid"
SUB_SERVER_SCRIPT="${TOFU_SUB_SCRIPT}"
WARP_WG_FILE="${CONFIG_DIR}/warp_wg.json"

DEFAULT_REALITY_PORT=443
DEFAULT_HY2_PORT=8443
DEFAULT_XHTTP_PORT=2053
DEFAULT_HOP_PORTS="20000-50000"
CF_VALID_PORTS=("443" "2053" "2083" "2087" "2096" "8443")

CF_CDN_DOMAIN="${CF_CDN_DOMAIN:-}"
CF_CDN_PORT="${CF_CDN_PORT:-}"
SUB_DOMAIN="${SUB_DOMAIN:-}"
SUB_HTTPS="${SUB_HTTPS:-auto}"
IPV4="${IPV4:-}"
IPV6="${IPV6:-}"
IP_MODE="${IP_MODE:-auto}"
NODE_PREFIX="${NODE_PREFIX:-}"
WARP_STRATEGY="${WARP_STRATEGY:-ForceIPv4v6}"
TLS_SNI="${TLS_SNI:-}"
ACME_PREFERRED_CA="${ACME_PREFERRED_CA:-letsencrypt}"
DEFAULT_SNI_LIST=(
    "itunes.apple.com"
    "gateway.icloud.com"
    "swdist.apple.com"
    "updates.cdn-apple.com"
    "samsung.com"
    "api.onedrive.com"
    "speedtest.net"
    "addons.mozilla.org"
    "download.docker.com"
    "amazon.com"
)

if ! declare -p _TOFU_LOADED_MODULES >/dev/null 2>&1; then
    declare -gA _TOFU_LOADED_MODULES=()
fi
_TOFU_LOADED_MODULES["core"]=1

load_module() {
    local mod
    for mod in "$@"; do
        [[ -n "${_TOFU_LOADED_MODULES[$mod]:-}" ]] && continue
        local file="${TOFU_LIB_DIR}/${mod}.sh"
        if [[ ! -f "$file" ]]; then
            error "缺少模块文件: ${file}（请重新运行安装脚本或 'tofu self-update' 修复）"
            return 1
        fi
        # shellcheck source=/dev/null
        source "$file" || { error "加载模块失败: ${mod}"; return 1; }
        _TOFU_LOADED_MODULES["$mod"]=1
    done
}

info() { echo -e "${cyan}[信息]${plain} $1"; }
success() { echo -e "${green}[成功]${plain} $1"; }
warn() { echo -e "${yellow}[警告]${plain} $1"; }
error() { echo -e "${red}[错误]${plain} $1"; }

show_logo() {
    echo -e "${cyan}"
    cat <<'EOF'
 ████████╗ ██████╗ ███████╗██╗   ██╗
 ╚══██╔══╝██╔═══██╗██╔════╝██║   ██║
    ██║   ██║   ██║█████╗  ██║   ██║
    ██║   ██║   ██║██╔══╝  ██║   ██║
    ██║   ╚██████╔╝██║     ╚██████╔╝
    ╚═╝    ╚═════╝ ╚═╝      ╚═════╝ 

EOF
    printf '\033]8;;https://github.com/YGGYDW/ToFu\033\\https://github.com/YGGYDW/ToFu\033]8;;\033\\\n'
    echo -e "${plain}"
}

check_root() {
    if [[ $EUID -ne 0 ]]; then
        error "此脚本必须以 root 权限运行！请使用 sudo -i 或切换为 root 后再执行。"
        exit 1
    fi
}

check_arch() {
    local raw_arch
    raw_arch=$(uname -m)
    case "${raw_arch}" in
        x86_64 | amd64)
            ARCH="64"
            ARCH_NAME="amd64"
            ;;
        aarch64 | arm64)
            ARCH="arm64-v8a"
            ARCH_NAME="arm64"
            ;;
        *)
            error "目前不支持此 CPU 架构: ${raw_arch}"
            exit 1
            ;;
    esac
}

check_os() {
    if [[ -f /etc/redhat-release ]]; then
        OS_TYPE="centos"
        PKG_MANAGER="yum"
    elif grep -qi "ubuntu" /etc/os-release; then
        OS_TYPE="ubuntu"
        PKG_MANAGER="apt-get"
    elif grep -qi "debian" /etc/os-release; then
        OS_TYPE="debian"
        PKG_MANAGER="apt-get"
    elif grep -qi "alpine" /etc/os-release; then
        OS_TYPE="alpine"
        PKG_MANAGER="apk"
    else
        error "未受支持的操作系统类型，仅支持 Debian/Ubuntu/CentOS/Rocky/Alma/Alpine。"
        exit 1
    fi
}

is_newer_version() {
    local local_ver="${1#[vV]}"
    local remote_ver="${2#[vV]}"
    [[ "$local_ver" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || return 1
    [[ "$remote_ver" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || return 1
    local -a a b
    local IFS='.'
    read -ra a <<< "$local_ver"
    read -ra b <<< "$remote_ver"
    local n=${#a[@]}
    (( ${#b[@]} > n )) && n=${#b[@]}
    local i av bv
    for (( i=0; i<n; i++ )); do
        av=${a[i]:-0}
        bv=${b[i]:-0}
        av=$((10#$av))
        bv=$((10#$bv))
        if (( bv > av )); then
            return 0
        elif (( bv < av )); then
            return 1
        fi
    done
    return 1
}

# Read-only WARP status helpers (used by xray.sh / doctor.sh / cdn.sh without loading full warp UI)
is_warp_egress_enabled() {
    [[ -f "${CONFIG_FILE}" ]] && grep -qE '"outboundTag"[[:space:]]*:[[:space:]]*"warp-out"' "${CONFIG_FILE}" 2>/dev/null
}

get_warp_backend_mode() {
    if [[ -f "${CONFIG_FILE}" ]] && grep -qE '"outboundTag"[[:space:]]*:[[:space:]]*"warp-out"' "${CONFIG_FILE}" 2>/dev/null; then
        echo "wg"
        return 0
    fi
    echo "off"
}
