# ToFu Dashboard & System Diagnostics

collect_cert_status_lines() {
    local hy2_crt="${CONFIG_DIR}/certs/hy2.crt"
    local sub_crt="${CONFIG_DIR}/certs/sub.crt"
    local ecc_crt="${CONFIG_DIR}/certs/ecc.crt"
    if [[ "$HY2_MODE" == "2" && -f "$hy2_crt" ]]; then
        report_cert_expiry "Hysteria 2 SSL 证书 (${HY2_DOMAIN:-自备})" "$hy2_crt"
    elif [[ "$HY2_MODE" == "1" ]]; then
        echo -e "  ├─ Hysteria 2 证书模式          : ${green}✅ 自签证书 SHA256 指纹认证模式${plain}"
    else
        echo -e "  ├─ Hysteria 2 SSL 证书          : ${red}❌ 域名模式但缺失 hy2.crt${plain}"
    fi

    if [[ -n "$SUB_DOMAIN" ]]; then
        if [[ -f "$sub_crt" ]]; then
            report_cert_expiry "订阅专用 SSL 证书 (${SUB_DOMAIN})" "$sub_crt"
        else
            echo -e "  ├─ 订阅专用 SSL 证书 (${SUB_DOMAIN}) : ${red}❌ 缺失 sub.crt${plain}"
        fi
    fi
    if [[ "$SUB_RESOLVED_PROTO" != "https" && "$SUB_RESOLVED_REASON" != "no_domain" && "$SUB_RESOLVED_REASON" != "disabled" ]]; then
        echo -e "  ├─ 订阅 HTTPS 状态说明          : ${yellow}⚠️ $(format_sub_fallback_reason "$SUB_RESOLVED_REASON")${plain}"
    fi

    if [[ "${XHTTP_REUSE_HY2_CERT:-0}" == "1" && "$HY2_MODE" == "2" && -f "$hy2_crt" ]]; then
        report_cert_expiry "XHTTP 复用 SSL 证书 (${HY2_DOMAIN:-自备})" "$hy2_crt"
    elif [[ -f "$ecc_crt" ]]; then
        report_cert_expiry "XHTTP 自签 TLS 证书 (SHA256: ${CERT_SHA256:0:12}...)" "$ecc_crt"
    fi
}

show_dashboard_panel() {
    load_module env service sub cert
    local pid
    pid=$(get_tofu_xray_pid 2>/dev/null || echo "")
    local mem_mb="0.0"
    local cpu_usage="N/A"
    if [[ -n "$pid" ]]; then
        local mem_kb
        mem_kb=$(grep -i VmRSS "/proc/${pid}/status" 2>/dev/null | awk '{print $2}')
        if [[ -n "$mem_kb" ]]; then
            mem_mb=$(awk -v k="$mem_kb" 'BEGIN {printf "%.1f", k/1024}')
        fi
        local raw_cpu
        raw_cpu=$(ps -p "${pid}" -o %cpu --no-headers 2>/dev/null | tr -d '[:space:]' || echo "")
        [[ "$raw_cpu" =~ ^[0-9]+(\.[0-9]+)?$ ]] && cpu_usage="$raw_cpu"
    fi

    local bbr_flag=0 fq_flag=0 buf_mb=0
    if sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null | grep -qw "bbr"; then
        bbr_flag=1
    fi
    local def_iface=""
    def_iface=$(ip -o route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
    [[ -z "$def_iface" ]] && def_iface=$(ip -6 -o route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
    if [[ -n "$def_iface" ]] && command -v tc >/dev/null 2>&1; then
        tc qdisc show dev "$def_iface" 2>/dev/null | awk '$2=="fq" && ($4=="root" || $3=="root"){found=1} END{exit !found}' && fq_flag=1
    elif sysctl -n net.core.default_qdisc 2>/dev/null | grep -qw "fq"; then
        fq_flag=1
    fi
    local cur_rmem cur_wmem min_buf
    cur_rmem=$(sysctl -n net.core.rmem_max 2>/dev/null || echo 0)
    cur_wmem=$(sysctl -n net.core.wmem_max 2>/dev/null || echo 0)
    if [[ "$cur_rmem" =~ ^[0-9]+$ && "$cur_wmem" =~ ^[0-9]+$ ]]; then
        min_buf=$(( cur_rmem < cur_wmem ? cur_rmem : cur_wmem ))
        (( min_buf >= 8388608 )) && buf_mb=$(( min_buf / 1048576 ))
    fi

    local os_pretty=""
    if [[ -f /etc/os-release ]]; then
        os_pretty=$(awk -F= '/^PRETTY_NAME=/{v=substr($0, index($0,"=")+1); gsub(/^["'\'']|["'\'']$/,"",v); print v; exit}' /etc/os-release 2>/dev/null)
    fi
    [[ -z "$os_pretty" ]] && os_pretty="${OS_TYPE} (${ARCH_NAME})"

    local xray_raw xray_ver ver_date ver_display
    xray_raw=$("${XRAY_BIN}" version 2>/dev/null | head -n 1 | awk '{print $2}')
    xray_ver=${xray_raw#[vV]}
    if [[ "$xray_ver" =~ ^([0-9]{2})\.([0-9]{1,2})\.([0-9]{1,2})$ ]]; then
        ver_date="20${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]}"
        ver_display="Xray-core v${xray_ver} (${ver_date})"
    elif [[ -n "$xray_ver" ]]; then
        ver_display="Xray-core v${xray_ver}"
    else
        ver_display="未知/未安装"
    fi

    local ipv4="无" ipv6="无"
    local ip_cache="${CONFIG_DIR}/ip_cache"
    local cache_fresh=0
    if [[ -f "$ip_cache" ]]; then
        local cache_ts cache_v4 cache_v6 now_ts
        now_ts=$(date +%s)
        cache_ts=$(awk -F= '$1=="TS"{print $2}' "$ip_cache" 2>/dev/null || echo 0)
        cache_v4=$(awk -F= '$1=="IPV4"{print $2}' "$ip_cache" 2>/dev/null | tr -d '[:space:]')
        cache_v6=$(awk -F= '$1=="IPV6"{print $2}' "$ip_cache" 2>/dev/null | tr -d '[:space:]')
        if [[ "$cache_ts" =~ ^[0-9]+$ ]] && (( now_ts - cache_ts < 86400 )); then
            if [[ "$cache_v4" == "无" ]] || validate_ip_literal "$cache_v4" "4"; then
                if [[ "$cache_v6" == "无" ]] || validate_ip_literal "$cache_v6" "6"; then
                    [[ -n "$cache_v4" ]] && ipv4="$cache_v4"
                    [[ -n "$cache_v6" ]] && ipv6="$cache_v6"
                    cache_fresh=1
                fi
            fi
        fi
    fi
    if [[ $cache_fresh -eq 0 ]]; then
        if validate_ip_literal "${IPV4:-}" "4"; then
            ipv4="$IPV4"
        elif validate_ip_literal "${IP:-}" "4"; then
            ipv4="$IP"
        else
            local v4
            v4=$(curl -fs4m2 "https://api.ipify.org" 2>/dev/null || curl -fs4m2 "https://icanhazip.com" 2>/dev/null || echo "")
            v4=$(printf '%s' "$v4" | tr -d '[:space:]')
            validate_ip_literal "$v4" "4" && ipv4="$v4"
        fi
        if validate_ip_literal "${IPV6:-}" "6"; then
            ipv6="$IPV6"
        elif validate_ip_literal "${IP:-}" "6"; then
            ipv6="$IP"
        else
            local v6
            v6=$(curl -fs6m2 "https://api64.ipify.org" 2>/dev/null || echo "")
            v6=$(printf '%s' "$v6" | tr -d '[:space:]')
            validate_ip_literal "$v6" "6" && ipv6="$v6"
        fi
        mkdir -p "${CONFIG_DIR}" 2>/dev/null || true
        {
            printf 'TS=%s\n' "$(date +%s)"
            printf 'IPV4=%s\n' "$ipv4"
            printf 'IPV6=%s\n' "$ipv6"
        } > "${ip_cache}.tmp.$$" 2>/dev/null && mv -f "${ip_cache}.tmp.$$" "$ip_cache" 2>/dev/null || rm -f "${ip_cache}.tmp.$$" 2>/dev/null || true
        chmod 600 "$ip_cache" 2>/dev/null || true
    fi

    local warp_flag=0
    if is_warp_egress_enabled; then
        warp_flag=1
    fi

    local p_reality="${PORT_REALITY:-443}"
    local p_hy2="${PORT_HY2:-8443}"
    local p_hop="${PORT_HOP_PORTS:-20000-50000}"
    local p_xhttp="${PORT_XHTTP:-2053}"
    local p_sub="${SUB_PORT:-54328}"
    local cdn_domain="${CF_CDN_DOMAIN:-}"
    local cdn_port="${CF_CDN_PORT:-2083}"

    local p_reality_listen=0 p_reality_proc=""
    local p_hy2_listen=0 p_hy2_proc=""
    local p_xhttp_listen=0 p_xhttp_proc=""
    local p_cdn_listen=0 p_cdn_proc=""
    local p_sub_listen=0 p_sub_proc=""
    local p_80_listen=0 p_80_proc=""

    local ss_tlnp="" ss_ulnp=""
    if command -v ss >/dev/null 2>&1; then
        ss_tlnp=$(ss -tlnp 2>/dev/null)
        ss_ulnp=$(ss -ulnp 2>/dev/null)
    elif command -v netstat >/dev/null 2>&1; then
        ss_tlnp=$(netstat -tlnp 2>/dev/null | tail -n +2)
        ss_ulnp=$(netstat -ulnp 2>/dev/null | tail -n +2)
    fi

    if [[ -n "$pid" ]]; then
        if awk -v p=":${p_reality}$" 'NR>1 && $4 ~ p {f=1} END{exit !f}' <<< "$ss_tlnp"; then
            if [[ "$ss_tlnp" != *'pid='* ]] || is_port_owned_by_pid "$ss_tlnp" "$p_reality" "$pid"; then
                p_reality_listen=1
            fi
        fi
        if awk -v p=":${p_hy2}$" 'NR>1 && $4 ~ p {f=1} END{exit !f}' <<< "$ss_ulnp"; then
            if [[ "$ss_ulnp" != *'pid='* ]] || is_port_owned_by_pid "$ss_ulnp" "$p_hy2" "$pid"; then
                p_hy2_listen=1
            fi
        fi
        if awk -v p=":${p_xhttp}$" 'NR>1 && $4 ~ p {f=1} END{exit !f}' <<< "$ss_tlnp"; then
            if [[ "$ss_tlnp" != *'pid='* ]] || is_port_owned_by_pid "$ss_tlnp" "$p_xhttp" "$pid"; then
                p_xhttp_listen=1
            fi
        fi
        if [[ -n "$cdn_domain" ]] && awk -v p=":${cdn_port}$" 'NR>1 && $4 ~ p {f=1} END{exit !f}' <<< "$ss_tlnp"; then
            if [[ "$ss_tlnp" != *'pid='* ]] || is_port_owned_by_pid "$ss_tlnp" "$cdn_port" "$pid"; then
                p_cdn_listen=1
            fi
        fi
    fi
    resolve_sub_endpoint "readonly"
    local sub_proto="${SUB_RESOLVED_PROTO:-http}"
    if is_sub_service_running; then
        p_sub_listen=1
    fi

    if [[ "$p_reality_listen" -eq 0 ]] && awk -v p=":${p_reality}$" 'NR>1 && $4 ~ p {f=1} END{exit !f}' <<< "$ss_tlnp"; then
        p_reality_proc=$(get_listen_proc_name "$ss_tlnp" "$p_reality" "tcp")
    fi
    if [[ "$p_hy2_listen" -eq 0 ]] && awk -v p=":${p_hy2}$" 'NR>1 && $4 ~ p {f=1} END{exit !f}' <<< "$ss_ulnp"; then
        p_hy2_proc=$(get_listen_proc_name "$ss_ulnp" "$p_hy2" "udp")
    fi
    if [[ "$p_xhttp_listen" -eq 0 ]] && awk -v p=":${p_xhttp}$" 'NR>1 && $4 ~ p {f=1} END{exit !f}' <<< "$ss_tlnp"; then
        p_xhttp_proc=$(get_listen_proc_name "$ss_tlnp" "$p_xhttp" "tcp")
    fi
    if [[ -n "$cdn_domain" && "$p_cdn_listen" -eq 0 ]] && awk -v p=":${cdn_port}$" 'NR>1 && $4 ~ p {f=1} END{exit !f}' <<< "$ss_tlnp"; then
        p_cdn_proc=$(get_listen_proc_name "$ss_tlnp" "$cdn_port" "tcp")
    fi
    if [[ "$p_sub_listen" -eq 0 ]] && awk -v p=":${p_sub}$" 'NR>1 && $4 ~ p {f=1} END{exit !f}' <<< "$ss_tlnp"; then
        p_sub_proc=$(get_listen_proc_name "$ss_tlnp" "$p_sub" "tcp")
    fi
    if awk 'NR>1 && $4 ~ /:80$/ {f=1} END{exit !f}' <<< "$ss_tlnp"; then
        p_80_listen=1
        p_80_proc=$(get_listen_proc_name "$ss_tlnp" "80" "tcp")
    fi

    local cert_lines_raw
    cert_lines_raw=$(collect_cert_status_lines)

    TOFU_CERT_LINES="$cert_lines_raw" TOFU_FQ_FLAG="$fq_flag" TOFU_BUF_MB="$buf_mb" python3 - "$pid" "$mem_mb" "$cpu_usage" "$bbr_flag" "$os_pretty" "$ver_display" "$ipv4" "$ipv6" "$warp_flag" \
        "$p_reality" "$p_reality_listen" "$p_reality_proc" \
        "$p_hy2" "$p_hy2_listen" "$p_hy2_proc" "$p_hop" \
        "$p_xhttp" "$p_xhttp_listen" "$p_xhttp_proc" \
        "$p_sub" "$p_sub_listen" "$p_sub_proc" "$sub_proto" \
        "$cdn_domain" "$cdn_port" "$p_cdn_listen" "$p_cdn_proc" "$p_80_listen" "$p_80_proc" "${TOFU_VERSION:-}" <<'PY'
import os, sys, re, unicodedata

(
    pid, mem_mb, cpu_usage, bbr_flag,
    os_pretty, ver_display, ipv4, ipv6, warp_flag,
    p_reality, p_reality_listen, p_reality_proc,
    p_hy2, p_hy2_listen, p_hy2_proc, p_hop,
    p_xhttp, p_xhttp_listen, p_xhttp_proc,
    p_sub, p_sub_listen, p_sub_proc, sub_proto,
    cdn_domain, cdn_port, p_cdn_listen, p_cdn_proc,
    p_80_listen, p_80_proc, tofu_ver
) = sys.argv[1:31]

C_RESET  = '\x1b[0m'
C_RED    = '\x1b[0;31m'
C_GREEN  = '\x1b[0;32m'
C_YELLOW = '\x1b[0;33m'
C_CYAN   = '\x1b[0;36m'
C_WHITE  = '\x1b[0;37m'

def visible_width(s):
    clean = re.sub(r'\x1b\[[0-9;]*[a-zA-Z]', '', s)
    w = 0
    for ch in clean:
        if unicodedata.category(ch) in ('Mn', 'Cf'):
            continue
        ea = unicodedata.east_asian_width(ch)
        if ea in ('W', 'F'):
            w += 2
        else:
            w += 1
    return w

fq_flag = os.environ.get('TOFU_FQ_FLAG', '0')
buf_mb = int(os.environ.get('TOFU_BUF_MB', '0') or 0)
is_running = bool(pid.strip())
status_text = f"{C_GREEN}[ 运行中 ]{C_RESET}" if is_running else f"{C_RED}[ 未运行 ]{C_RESET}"
if bbr_flag == "1" and fq_flag == "1" and buf_mb >= 8:
    bbr_status = f"{C_GREEN}BBR+fq ({buf_mb}MB){C_RESET}"
elif bbr_flag == "1":
    bbr_status = f"{C_GREEN}BBR 已开启{C_RESET}"
else:
    bbr_status = f"{C_YELLOW}BBR 未开启{C_RESET}"

if is_running:
    proc_info = f"PID {C_CYAN}{pid}{C_RESET}  |  内存 {C_GREEN}{mem_mb}MB{C_RESET}  |  CPU {C_CYAN}{cpu_usage}%{C_RESET}  |  {bbr_status}"
else:
    proc_info = f"PID {C_WHITE}-{C_RESET}  |  内存 {C_WHITE}0.0MB{C_RESET}  |  CPU {C_WHITE}0.0%{C_RESET}  |  {bbr_status}"

os_str = f"{C_YELLOW}{os_pretty}{C_RESET}"
ver_str = f"{C_CYAN}{ver_display}{C_RESET}"
ipv4_str = f"{C_CYAN}{ipv4}{C_RESET}" if ipv4 != "无" else "无"
ipv6_str = f"{C_CYAN}{ipv6}{C_RESET}" if ipv6 != "无" else "无"
warp_status = f"{C_GREEN}● 已配置 [ Cloudflare WARP ]{C_RESET}" if warp_flag == "1" else f"{C_YELLOW}[ 原生 VPS 直连 ]{C_RESET}"
cdn_status = f"{C_GREEN}● 已配置 [ {cdn_domain}:{cdn_port} ]{C_RESET}" if cdn_domain else f"{C_YELLOW}○ 未配置{C_RESET}"

def format_port_status(port_str, is_listening, occupant_proc):
    if is_listening == "1":
        return f"{C_GREEN}{port_str}{C_RESET}"
    if occupant_proc:
        return f"{C_RED}{port_str} [已占用: {occupant_proc}]{C_RESET}"
    return f"{C_RED}{port_str} [未运行]{C_RESET}"

r_port = format_port_status(p_reality, p_reality_listen, p_reality_proc)
h_port = format_port_status(p_hy2, p_hy2_listen, p_hy2_proc)
if p_hy2_listen == "1":
    hop_str = f"{C_GREEN}{p_hop}{C_RESET}"
else:
    hop_str = f"{C_RED}{p_hop}{C_RESET}"

x_port = format_port_status(p_xhttp, p_xhttp_listen, p_xhttp_proc)
sub_proto_tag = f" {C_GREEN}(HTTPS){C_RESET}" if sub_proto == "https" else f" {C_RED}(HTTP){C_RESET}"
s_port = format_port_status(p_sub, p_sub_listen, p_sub_proc) + sub_proto_tag

if p_80_listen == "1":
    proc_desc = f": {p_80_proc}" if p_80_proc else ""
    c_port = f"{C_RED}80 [已占用{proc_desc}]{C_RESET}"
else:
    c_port = f"{C_GREEN}80 [空闲待用]{C_RESET}"

port_rows = [
    "监听端口  :",
    " - 1. REALITY : " + r_port,
    f" - 2. Hy2     : {h_port} (端口跳跃: {hop_str})",
    " - 3. XHTTP   : " + x_port,
]
if cdn_domain:
    cdn_p_port = format_port_status(cdn_port, p_cdn_listen, p_cdn_proc)
    cdn_egress_tag = f"（{C_GREEN}CDN +WARP{C_RESET}）" if warp_flag == "1" else f"（{C_CYAN}CDN +VPS{C_RESET}）"
    port_rows.append(f" - 4. XHTTP   : {cdn_p_port} {cdn_egress_tag}")
    port_rows.append(" - 5. 订阅端口 : " + s_port)
    port_rows.append(" - 6. 证书端口 : " + c_port)
else:
    port_rows.append(" - 4. 订阅端口 : " + s_port)
    port_rows.append(" - 5. 证书端口 : " + c_port)

cert_lines = [ln for ln in os.environ.get('TOFU_CERT_LINES', '').splitlines() if ln.strip()]

raw_rows = [
    "运行状态  : " + status_text,
    "进程信息  : " + proc_info,
    "系统环境  : " + os_str,
    "核心版本  : " + ver_str,
    "---sep---",
    "IPv4 地址 : " + ipv4_str,
    "IPv6 地址 : " + ipv6_str,
    "CDN 入站  : " + cdn_status,
    "节点4出站 : " + warp_status,
    "---sep---",
    *port_rows,
]
if cert_lines:
    raw_rows.append("---sep---")
    raw_rows.append("证书与有效期检测 :")
    raw_rows.extend(cert_lines)

max_content_w = max(visible_width(r) for r in raw_rows if r != "---sep---")
W = max(72, max_content_w + 6)

def row(content):
    pad = W - 6 - visible_width(content)
    if pad < 0:
        pad = 0
    return '|  ' + content + ' ' * pad + '  |'

title = f"ToFu 节点部署管理 【{tofu_ver}】" if tofu_ver else "ToFu 节点部署管理"
t_w = visible_width(title)
W = max(W, t_w + 4)
line = '+-' + '-' * (W - 4) + '-+'
left_space = (W - 2 - t_w) // 2
right_space = W - 2 - left_space - t_w
title_row = '|' + ' ' * left_space + title + ' ' * right_space + '|'

print(line)
print(title_row)
print(line)
for r in raw_rows:
    if r == "---sep---":
        print(line)
    else:
        print(row(r))
print(line)
PY
}

run_tofu_doctor() {
    local mode="${1:-menu}"
    if [[ "$mode" != "cli" ]]; then
        clear
        show_logo
    fi
    echo -e "${cyan}========================================================================${plain}"
    echo -e "                 ${bold}${yellow}ToFu 系统 | 节点 | 订阅 | 证书 状态查询${plain}"
    echo -e "${cyan}========================================================================${plain}"
    load_module env net service sub cert
    load_env_data
    if [[ ! -f "${CONFIG_FILE}" || ! -f "${DATA_FILE}" ]]; then
        error "未检测到 ToFu 节点配置，请先运行部署！"
        return 1
    fi

    echo -e "${bold}【1. 核心进程运行状态】${plain}"
    local xray_pid
    xray_pid=$(get_tofu_xray_pid 2>/dev/null || echo "")
    if [[ -n "$xray_pid" ]]; then
        local mem_kb
        mem_kb=$(grep -i VmRSS "/proc/${xray_pid}/status" 2>/dev/null | awk '{print $2}')
        local mem_mb="0.0"
        [[ -n "$mem_kb" ]] && mem_mb=$(awk -v k="$mem_kb" 'BEGIN {printf "%.1f", k/1024}')
        local cpu_usage="N/A" raw_cpu
        raw_cpu=$(ps -p "${xray_pid}" -o %cpu --no-headers 2>/dev/null | tr -d '[:space:]' || echo "")
        [[ "$raw_cpu" =~ ^[0-9]+(\.[0-9]+)?$ ]] && cpu_usage="$raw_cpu"
        echo -e "  ├─ Xray-core 守护进程 : ${green}● 正常运行${plain} (PID: ${xray_pid}, 内存: ${mem_mb}MB, CPU: ${cpu_usage}%)"
    else
        echo -e "  ├─ Xray-core 守护进程 : ${red}❌ 未运行${plain} (请尝试选择主菜单 4 重启服务)"
    fi

    resolve_sub_endpoint "readonly"
    local sub_proto_desc="${yellow}HTTP 基础模式${plain}"
    [[ "$SUB_RESOLVED_PROTO" == "https" ]] && sub_proto_desc="${green}HTTPS 加密 (${SUB_RESOLVED_DOMAIN})${plain}"
    if is_sub_service_running; then
        echo -e "  └─ 订阅 Web 服务      : ${green}● 正常运行${plain} (端口: ${SUB_PORT:-54328}, 协议: ${sub_proto_desc})"
    else
        echo -e "  └─ 订阅 Web 服务      : ${yellow}○ 未运行 / 已停用${plain} (协议: ${sub_proto_desc})"
    fi
    if [[ "$SUB_RESOLVED_PROTO" == "https" && -n "$SUB_RESOLVED_DOMAIN" ]]; then
        local sub_dns_ips="" dns_match=0 _sip
        sub_dns_ips=$(get_domain_ips "$SUB_RESOLVED_DOMAIN")
        if [[ -z "$sub_dns_ips" ]]; then
            echo -e "     ${yellow}⚠️ 未能解析到域名 ${SUB_RESOLVED_DOMAIN} 的 A/AAAA 记录！${plain}"
        else
            while IFS= read -r _sip; do
                [[ -z "$_sip" ]] && continue
                if [[ ( -n "$IP" && "$_sip" == "$IP" ) || ( -n "$IPV4" && "$_sip" == "$IPV4" ) || ( -n "$IPV6" && "$_sip" == "$IPV6" ) ]]; then
                    dns_match=1
                    break
                fi
            done <<< "$sub_dns_ips"
            if [[ $dns_match -eq 0 ]]; then
                echo -e "     ${yellow}⚠️ 域名 ${SUB_RESOLVED_DOMAIN} 解析 IP (${sub_dns_ips//$'\n'/, }) 与本机 (${IP}) 不一致！若开启了 Cloudflare 橙色云代理，高位订阅端口 (${SUB_PORT:-54328}) 将无法连通，请改回灰云直连。${plain}"
            fi
        fi
    fi

    echo -e "\n${bold}【2. 节点监听端口与网络联通】${plain}"
    local cur_tcp="" cur_udp=""
    if command -v ss >/dev/null 2>&1; then
        cur_tcp=$(ss -tlnp 2>/dev/null)
        cur_udp=$(ss -ulnp 2>/dev/null)
    elif command -v netstat >/dev/null 2>&1; then
        cur_tcp=$(netstat -tlnp 2>/dev/null | tail -n +2)
        cur_udp=$(netstat -ulnp 2>/dev/null | tail -n +2)
    fi

    if awk -v p=":${PORT_REALITY:-443}$" 'NR>1 && $4 ~ p {f=1} END{exit !f}' <<< "$cur_tcp"; then
        echo -e "  ├─ 节点 1 REALITY (${PORT_REALITY:-443}/TCP)  : ${green}✅ 监听正常${plain}"
    else
        echo -e "  ├─ 节点 1 REALITY (${PORT_REALITY:-443}/TCP)  : ${red}❌ 未监听${plain}"
    fi

    if awk -v p=":${PORT_HY2:-8443}$" 'NR>1 && $4 ~ p {f=1} END{exit !f}' <<< "$cur_udp"; then
        echo -e "  ├─ 节点 2 Hysteria 2 (${PORT_HY2:-8443}/UDP) : ${green}✅ 监听正常${plain}"
    else
        echo -e "  ├─ 节点 2 Hysteria 2 (${PORT_HY2:-8443}/UDP) : ${red}❌ 未监听${plain}"
    fi

    local hop_v4_cnt hop_v6_cnt hop_rule_count
    hop_v4_cnt=$(iptables -t nat -L PREROUTING -n 2>/dev/null | grep -F "tofu-hy2-hop" | grep -c "REDIRECT" || true)
    hop_v6_cnt=$(ip6tables -t nat -L PREROUTING -n 2>/dev/null | grep -F "tofu-hy2-hop" | grep -c "REDIRECT" || true)
    [[ "$hop_v4_cnt" =~ ^[0-9]+$ ]] || hop_v4_cnt=0
    [[ "$hop_v6_cnt" =~ ^[0-9]+$ ]] || hop_v6_cnt=0
    hop_rule_count=$(( hop_v4_cnt + hop_v6_cnt ))
    if (( hop_rule_count > 0 )); then
        echo -e "  ├─ Hy2 UDP 端口跳跃转发规则     : ${green}✅ 内核 NAT 已生效${plain} (IPv4: ${hop_v4_cnt}, IPv6: ${hop_v6_cnt})"
    else
        echo -e "  ├─ Hy2 UDP 端口跳跃转发规则     : ${yellow}⚠️ 未检测到活跃 NAT 转发规则${plain}"
    fi

    if awk -v p=":${PORT_XHTTP:-2053}$" 'NR>1 && $4 ~ p {f=1} END{exit !f}' <<< "$cur_tcp"; then
        echo -e "  ├─ 节点 3 XHTTP (${PORT_XHTTP:-2053}/TCP)    : ${green}✅ 监听正常${plain}"
    else
        echo -e "  ├─ 节点 3 XHTTP (${PORT_XHTTP:-2053}/TCP)    : ${red}❌ 未监听${plain}"
    fi

    if [[ -n "${CF_CDN_DOMAIN:-}" ]]; then
        if awk -v p=":${CF_CDN_PORT:-2083}$" 'NR>1 && $4 ~ p {f=1} END{exit !f}' <<< "$cur_tcp"; then
            echo -e "  ├─ 节点 4 CDN-XHTTP (${CF_CDN_PORT:-2083}/TCP) : ${green}✅ 监听正常${plain}"
        else
            echo -e "  ├─ 节点 4 CDN-XHTTP (${CF_CDN_PORT:-2083}/TCP) : ${red}❌ 未监听${plain}"
        fi
    fi

    if awk 'NR>1 && $4 ~ /:80$/ {f=1} END{exit !f}' <<< "$cur_tcp"; then
        local p80_name
        p80_name=$(get_listen_proc_name "$cur_tcp" "80" "tcp")
        echo -e "  └─ 证书验证专用端口 (80/TCP)     : ${red}⚠️ 已被外部进程 [${p80_name:-占用}] 占用${plain}"
    else
        echo -e "  └─ 证书验证专用端口 (80/TCP)     : ${green}✅ 空闲待命 (随时支持证书签发与续期)${plain}"
    fi

    echo -e "\n${bold}【3. 系统加速与内核环境】${plain}"
    if sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null | grep -qw "bbr"; then
        echo -e "  ├─ TCP BBR 拥塞控制算法        : ${green}✅ 已启用并生效${plain}"
    else
        echo -e "  ├─ TCP BBR 拥塞控制算法        : ${yellow}○ 未开启${plain}"
    fi

    if is_warp_egress_enabled; then
        local w_mode
        w_mode=$(get_warp_backend_mode)
        echo -e "  ├─ 节点 4 WARP 出站扩展         : ${green}● 已开启并接管节点 4 出站${plain} (后端: ${w_mode:-unknown})"
    else
        echo -e "  ├─ 节点 4 WARP 出站扩展         : [ 原生 VPS 直连出站 ]"
    fi

    if [[ -n "$CF_CDN_DOMAIN" ]]; then
        echo -e "  └─ 节点 4 Cloudflare CDN 入站   : ${green}● 已绑定 [ ${CF_CDN_DOMAIN}:${CF_CDN_PORT:-2083} ]${plain}"
    else
        echo -e "  └─ 节点 4 Cloudflare CDN 入站   : ○ 未配置"
    fi

    echo -e "\n${bold}【4. 证书与有效期检测】${plain}"
    collect_cert_status_lines

    echo -e "${cyan}========================================================================${plain}"
    if [[ "$mode" != "cli" ]]; then
        echo -e "查询完成！按回车 [Enter] 返回管理菜单..."
        read -r || true
    fi
}
