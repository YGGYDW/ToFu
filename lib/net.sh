# ToFu Ports, Firewall, DNS & Hy2 Redirect Helpers

scan_and_display_ports() {
    echo -e "${cyan}[端口] 检查以下必要端口开放状态:${plain}"
    echo -e "${cyan}─────────────────────────────────────────────────────${plain}"
    
    local http_ports=(80 8080 8880 2052 2082 2086 2095)
    local https_ports=(443 2053 2083 2087 2096)
    local p

    echo -e "  🔹【 80系端口 (HTTP TCP) 】"
    for p in "${http_ports[@]}"; do
        printf "    • %-4s ------------------------------ " "$p"
        sleep 0.03
        if check_port_occupied "$p" "tcp"; then
            echo -e "[ ${red}❌ 占用${plain} ]"
        else
            echo -e "[ ${green}✅${plain} ]"
        fi
    done
    echo

    echo -e "  🔹【 443系端口 (HTTPS TCP) 】"
    for p in "${https_ports[@]}"; do
        printf "    • %-4s ------------------------------ " "$p"
        sleep 0.03
        if check_port_occupied "$p" "tcp"; then
            echo -e "[ ${red}❌ 占用${plain} ]"
        else
            echo -e "[ ${green}✅${plain} ]"
        fi
    done
    echo

    echo -e "  🔹【 Hysteria 2 主端口 (UDP) 】"
    local hy2_scan_port=${PORT_HY2:-8443}
    printf "    • %-4s ------------------------------ " "$hy2_scan_port"
    sleep 0.03
    if check_port_occupied "$hy2_scan_port" "udp"; then
        echo -e "[ ${red}❌ 占用${plain} ]"
    else
        echo -e "[ ${green}✅${plain} ]"
    fi
    echo

    echo -e "  🔹【 Hysteria 2  跳跃段 (UDP) 】"
    printf "    • 20000 ~ 50000 --------------------- "
    sleep 0.04
    local c1=0
    if command -v ss >/dev/null 2>&1; then
        c1=$(ss -uln 2>/dev/null | awk '{print $(NF-1)}' | awk -F: '{print $NF}' | awk '$1>=20000 && $1<=50000' | wc -l)
    fi
    if [[ "$c1" -eq 0 ]]; then
        echo -e "[ ${green}无冲突 (30001个)${plain} ]"
    else
        echo -e "[ ${yellow}有冲突 (${c1}个)${plain} ]"
    fi

    echo -e "${cyan}┌──────────────────────────────────────────────────────────────────────┐${plain}"
    echo -e "${cyan}│${plain} ${bold}${green}✅ [安全组/防火墙放行提示]${plain}                                           ${cyan}│${plain}"
    echo -e "${cyan}├──────────────────────────────────────────────────────────────────────┤${plain}"
    echo -e "${cyan}│${plain} 若部署在 AWS、Oracle、GCP、Hetzner、搬瓦工等云服务器，请务必在       ${cyan}│${plain}"
    echo -e "${cyan}│${plain} 【控制台防火墙】提前放行以下端口，否则影响正常使用：                 ${cyan}│${plain}"
    echo -e "${cyan}│                                                                      │${plain}"
    echo -e "${cyan}│${plain}   * ${green}80${plain}          : 域名证书申请专用端口                               ${cyan}│${plain}"
    echo -e "${cyan}│${plain}   * ${green}443${plain}         : VLESS-REALITY 默认端口                             ${cyan}│${plain}"
    echo -e "${cyan}│${plain}   * ${green}8443${plain}        : Hysteria 2 默认端口                                ${cyan}│${plain}"
    echo -e "${cyan}│${plain}   * ${green}2053${plain}        : VLESS-XHTTP 默认端口                               ${cyan}│${plain}"
    echo -e "${cyan}│${plain}   * ${green}20000-50000${plain} : Hysteria 2 UDP 端口跳跃范围                        ${cyan}│${plain}"
    echo -e "${cyan}│${plain}   * ${green}50001-60000${plain} : 订阅服务随机选择端口段                             ${cyan}│${plain}"
    echo -e "${cyan}│${plain}   * 或者自定义以上端口                                               ${cyan}│${plain}"
    echo -e "${cyan}│                                                                      │${plain}"
    echo -e "${cyan}│${plain} ${yellow}[i] 若系统内部开启了 UFW 或 Firewalld，请确保同步放行！${plain}              ${cyan}│${plain}"
    echo -e "${cyan}└──────────────────────────────────────────────────────────────────────┘${plain}"
}

configure_firewalls() {
    local reality_port=$1
    local hy2_port=$2
    local xhttp_port=$3
    local hop_ports=$4
    local sub_port=$5
    local cdn_port="${6:-${CF_CDN_PORT:-}}"
    local p hp

    info "正在检测并配置系统防火墙放行必要服务端口..."

    for p in "$reality_port" "$xhttp_port" "$sub_port" "$cdn_port"; do
        [[ -n "$p" ]] || continue
        iptables -C INPUT -p tcp --dport "$p" -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport "$p" -j ACCEPT 2>/dev/null || true
        ip6tables -C INPUT -p tcp --dport "$p" -j ACCEPT 2>/dev/null || ip6tables -I INPUT -p tcp --dport "$p" -j ACCEPT 2>/dev/null || true
    done
    if [[ -n "$hy2_port" ]]; then
        iptables -C INPUT -p udp --dport "$hy2_port" -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport "$hy2_port" -j ACCEPT 2>/dev/null || true
        ip6tables -C INPUT -p udp --dport "$hy2_port" -j ACCEPT 2>/dev/null || ip6tables -I INPUT -p udp --dport "$hy2_port" -j ACCEPT 2>/dev/null || true
    fi
    if [[ -n "$hop_ports" ]]; then
        local -a HP_LIST
        IFS=',' read -ra HP_LIST <<< "$hop_ports"
        for hp in "${HP_LIST[@]}"; do
            [[ -n "$hp" ]] || continue
            hp=${hp/-/:}
            iptables -C INPUT -p udp --dport "$hp" -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport "$hp" -j ACCEPT 2>/dev/null || true
            ip6tables -C INPUT -p udp --dport "$hp" -j ACCEPT 2>/dev/null || ip6tables -I INPUT -p udp --dport "$hp" -j ACCEPT 2>/dev/null || true
        done
    fi

    if command -v ufw >/dev/null 2>&1; then
        if LC_ALL=C ufw status 2>/dev/null | grep -qw "active"; then
            info "检测到系统处于 UFW 激活状态，正在放行端口规则..."
            [[ -n "$reality_port" ]] && ufw allow "${reality_port}/tcp" >/dev/null 2>&1 || true
            [[ -n "$xhttp_port" ]] && ufw allow "${xhttp_port}/tcp" >/dev/null 2>&1 || true
            [[ -n "$sub_port" ]] && ufw allow "${sub_port}/tcp" >/dev/null 2>&1 || true
            [[ -n "$cdn_port" ]] && ufw allow "${cdn_port}/tcp" >/dev/null 2>&1 || true
            [[ -n "$hy2_port" ]] && ufw allow "${hy2_port}/udp" >/dev/null 2>&1 || true
            if [[ -n "$hop_ports" ]]; then
                local -a HP_LIST
                IFS=',' read -ra HP_LIST <<< "$hop_ports"
                for hp in "${HP_LIST[@]}"; do
                    [[ -n "$hp" ]] || continue
                    hp=${hp/-/:}
                    ufw allow "${hp}/udp" >/dev/null 2>&1 || true
                done
            fi
        fi
    fi

    if command -v firewall-cmd >/dev/null 2>&1; then
        if firewall-cmd --state >/dev/null 2>&1; then
            info "检测到系统处于 firewalld 运行状态，正在放行端口规则..."
            [[ -n "$reality_port" ]] && firewall-cmd --permanent --add-port="${reality_port}/tcp" >/dev/null 2>&1 || true
            [[ -n "$xhttp_port" ]] && firewall-cmd --permanent --add-port="${xhttp_port}/tcp" >/dev/null 2>&1 || true
            [[ -n "$sub_port" ]] && firewall-cmd --permanent --add-port="${sub_port}/tcp" >/dev/null 2>&1 || true
            [[ -n "$cdn_port" ]] && firewall-cmd --permanent --add-port="${cdn_port}/tcp" >/dev/null 2>&1 || true
            [[ -n "$hy2_port" ]] && firewall-cmd --permanent --add-port="${hy2_port}/udp" >/dev/null 2>&1 || true
            if [[ -n "$hop_ports" ]]; then
                local -a HP_LIST
                IFS=',' read -ra HP_LIST <<< "$hop_ports"
                for hp in "${HP_LIST[@]}"; do
                    [[ -n "$hp" ]] || continue
                    hp=${hp/:/-}
                    firewall-cmd --permanent --add-port="${hp}/udp" >/dev/null 2>&1 || true
                done
            fi
            firewall-cmd --reload >/dev/null 2>&1 || true
        fi
    fi
}

check_port_occupied() {
    local port=$1
    local proto=${2:-"tcp"}
    [[ "$port" =~ ^[0-9]+$ ]] || return 1
    if command -v ss >/dev/null 2>&1; then
        local ss_out
        if [[ "$proto" == "udp" ]]; then
            ss_out=$(ss -uln 2>/dev/null)
        else
            ss_out=$(ss -tln 2>/dev/null)
        fi
        printf '%s\n' "$ss_out" | awk 'NR>1 {print $4}' | grep -qE ":${port}$"
        return $?
    elif command -v netstat >/dev/null 2>&1; then
        local ns_out
        if [[ "$proto" == "udp" ]]; then
            ns_out=$(netstat -uln 2>/dev/null)
        else
            ns_out=$(netstat -tln 2>/dev/null)
        fi
        printf '%s\n' "$ns_out" | awk '{print $4}' | grep -qE ":${port}$"
        return $?
    fi
    return 1
}

find_free_sub_port() {
    local port
    for _ in {1..50}; do
        port=$(( 50001 + RANDOM % 10000 ))
        if ! check_port_occupied "$port" "tcp"; then
            echo "$port"
            return 0
        fi
    done
    for ((port=50001; port<=60000; port++)); do
        if ! check_port_occupied "$port" "tcp"; then
            echo "$port"
            return 0
        fi
    done
    echo "54328"
}

validate_hop_ports() {
    local list=$1 token start end
    local -a parts
    [[ -n "$list" && "$list" != ,* && "$list" != *, && "$list" != *,,* ]] || return 1
    IFS=',' read -ra parts <<< "$list"
    for token in "${parts[@]}"; do
        if [[ "$token" =~ ^([0-9]{1,5})-([0-9]{1,5})$ ]]; then
            start=$((10#${BASH_REMATCH[1]})); end=$((10#${BASH_REMATCH[2]}))
        elif [[ "$token" =~ ^[0-9]{1,5}$ ]]; then
            start=$((10#$token)); end=$start
        else
            return 1
        fi
        (( start >= 1025 && end >= start && end <= 65535 )) || return 1
    done
    return 0
}

check_hop_ports_available() {
    local list=$1 addr port token start end conflicts=0 shown=""
    local -a parts
    IFS=',' read -ra parts <<< "$list"
    if ! command -v ss >/dev/null 2>&1; then
        warn "系统没有 ss，无法检查 UDP 跳跃端口占用情况。"
        return 0
    fi
    while IFS= read -r addr; do
        port=${addr##*:}
        [[ "$port" =~ ^[0-9]+$ ]] || continue
        for token in "${parts[@]}"; do
            if [[ "$token" == *-* ]]; then start=$((10#${token%-*})); end=$((10#${token#*-})); else start=$((10#$token)); end=$start; fi
            if (( port >= start && port <= end )); then
                ((conflicts++))
                if (( conflicts <= 12 )); then shown+=" ${port}"; fi
                break
            fi
        done
    done < <(ss -lun 2>/dev/null | awk 'NR>1 {print $(NF-1)}')
    if (( conflicts > 0 )); then
        warn "所选 UDP 跳跃端口中发现 ${conflicts} 个已监听端口（示例：${shown}）；请更换端口后重试。"
        return 1
    fi
    success "所选 UDP 跳跃端口未发现本机监听冲突。"
}

configure_hy2_hop_ports() {
    local def_range="20000-50000"
    local user_hop=""
    while true; do
        echo
        echo "Hy2 跳跃端口格式："
        echo "  1. 多个单端口（例：1369,2468,6688）"
        echo "  2. 端口范围（例：${def_range}）"
        echo "  3. 两者组合（例：2899,3800-8300,9968,11888-21986）"
        local hop_mode
        read -rp "请选择格式 [默认: 2]: " hop_mode || return 1
        hop_mode=${hop_mode:-2}
        case "$hop_mode" in
            1)
                read -rp "请输入多个单端口 [默认: 1369,2468,6688]: " user_hop || return 1
                user_hop=${user_hop:-"1369,2468,6688"}
                ;;
            2)
                read -rp "请输入端口范围 [默认: ${def_range}]: " user_hop || return 1
                user_hop=${user_hop:-"$def_range"}
                ;;
            3)
                read -rp "请输入端口组合 [默认: 2899,3800-8300,9968,11888-21986]: " user_hop || return 1
                user_hop=${user_hop:-"2899,3800-8300,9968,11888-21986"}
                ;;
            *) warn "请选择 1、2 或 3。"; continue ;;
        esac
        if ! validate_hop_ports "$user_hop"; then
            warn "格式或端口范围不正确。单端口用英文逗号，范围用连字符；端口须为 1025-65535，范围起点不能大于终点。"
            continue
        fi
        if ! check_hop_ports_available "$user_hop"; then continue; fi
        PORT_HOP_PORTS="$user_hop"
        break
    done
}

find_free_port() {
    local start_port=${1:-10000}
    local port=$start_port
    local tries=0
    while [[ $tries -lt 500 ]]; do
        if ! check_port_occupied "$port" "tcp" && ! check_port_occupied "$port" "udp"; then
            echo "$port"
            return 0
        fi
        ((port++))
        ((tries++))
        if [[ $port -gt 65000 ]]; then
            port=10000
        fi
    done
    echo "$start_port"
}

get_domain_ips() {
    local domain=$1
    python3 -c '
import socket, sys
seen = []
try:
    for res in socket.getaddrinfo(sys.argv[1], None):
        ip = res[4][0]
        if ip not in seen:
            seen.append(ip)
except Exception:
    pass
for ip in seen:
    print(ip)
' "$domain" 2>/dev/null
}

get_domain_ip() {
    local domain=$1
    local res
    res=$(get_domain_ips "$domain" | head -n 1)
    if [[ -z "$res" ]] && command -v getent >/dev/null 2>&1; then
        res=$(getent ahosts "$domain" 2>/dev/null | awk '{print $1; exit}')
    fi
    echo "$res"
}

verify_domain_dns_ready() {
    local domain="$1"
    info "正在检测域名解析..."
    local resolved_ips _rip matched_ip=""
    resolved_ips=$(get_domain_ips "$domain")
    if [[ -z "$resolved_ips" ]]; then
        warn "无法解析域名 ${domain} 的 IP 地址，请确认 DNS 解析已在域名服务商处生效！"
    else
        while IFS= read -r _rip; do
            [[ -z "$_rip" ]] && continue
            if [[ ( -n "${IP:-}" && "$_rip" == "$IP" ) || ( -n "${IPV4:-}" && "$_rip" == "$IPV4" ) || ( -n "${IPV6:-}" && "$_rip" == "$IPV6" ) ]]; then
                matched_ip="$_rip"
                break
            fi
        done <<< "$resolved_ips"
        if [[ -n "$matched_ip" ]]; then
            success "域名解析匹配成功！($matched_ip)"
            return 0
        fi
        local first_ip
        first_ip=$(printf '%s\n' "$resolved_ips" | head -n 1)
        warn "域名解析 IP ($first_ip) 与本机公网 IP (${IP:-未知}) 不一致！"
        warn "如已开启 Cloudflare 橙色云代理，请先切换为【灰云直连】后再继续。"
    fi
    local force_acme
    while true; do
        read -rp "是否仍要尝试继续申请？[Y/n]: " force_acme || return 1
        case "${force_acme:-y}" in
            [yY]|[yY][eE][sS]) return 0 ;;
            [nN]|[nN][oO]) return 1 ;;
            *) warn "输入无效，请输入 y 继续尝试，或输入 n 取消！" ;;
        esac
    done
}

setup_iptables_port_hopping() {
    info "正在配置 Hysteria 2 端口跳跃转发 (${PORT_HOP_PORTS} -> ${PORT_HY2})..."
    local src_script="${TOFU_REDIRECT_SCRIPT:-${TOFU_HOME}/scripts/hy2-redirect.sh}"
    if [[ ! -f "$src_script" ]]; then
        error "缺少端口跳跃脚本: ${src_script}"
        return 1
    fi
    mkdir -p "${CONFIG_DIR}" 2>/dev/null || true
    install -m 700 "$src_script" "${IPTABLES_SCRIPT}" || { error "安装 ${IPTABLES_SCRIPT} 失败！"; return 1; }
    sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
    sysctl -w net.ipv4.conf.all.rp_filter=2 >/dev/null 2>&1 || true
    sysctl -w net.ipv4.conf.default.rp_filter=2 >/dev/null 2>&1 || true
    /bin/bash "${IPTABLES_SCRIPT}" flush >/dev/null 2>&1 || true
    /bin/bash "${IPTABLES_SCRIPT}" apply "${PORT_HY2}" "${PORT_HOP_PORTS}"
    success "Hysteria 2 端口跳跃内核级 NAT 转发已就绪！"
}
