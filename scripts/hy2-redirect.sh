#!/usr/bin/env bash
CONFIG_DIR="/etc/tofu"
DATA_FILE="${CONFIG_DIR}/node_info.env"

load_env_safe() {
    if [[ -f "$DATA_FILE" ]]; then
        PORT_HY2=$(grep -E '^[[:space:]]*PORT_HY2=' "$DATA_FILE" | head -n 1 | cut -d= -f2- | tr -d ' "\047')
        PORT_HOP_PORTS=$(grep -E '^[[:space:]]*PORT_HOP_PORTS=' "$DATA_FILE" | head -n 1 | cut -d= -f2- | tr -d ' "\047')
    fi
}

apply_redirect() {
    local tport=$1
    local plist=$2
    [[ -z "$tport" || -z "$plist" ]] && return 0
    local IFS=','
    local -a PORTS
    read -ra PORTS <<< "$plist"
    for PORT_SPEC in "${PORTS[@]}"; do
        PORT_SPEC=${PORT_SPEC//[[:space:]]/}
        [[ -n "$PORT_SPEC" ]] || continue
        PORT_SPEC=${PORT_SPEC/-/:}
        iptables -t nat -C PREROUTING -p udp --dport "$PORT_SPEC" -m comment --comment "tofu-hy2-hop" -j REDIRECT --to-ports "$tport" 2>/dev/null || \
            iptables -t nat -A PREROUTING -p udp --dport "$PORT_SPEC" -m comment --comment "tofu-hy2-hop" -j REDIRECT --to-ports "$tport" 2>/dev/null || \
            iptables -t nat -C PREROUTING -p udp --dport "$PORT_SPEC" -j REDIRECT --to-ports "$tport" 2>/dev/null || \
            iptables -t nat -A PREROUTING -p udp --dport "$PORT_SPEC" -j REDIRECT --to-ports "$tport" || true
        iptables -C INPUT -p udp --dport "$PORT_SPEC" -m comment --comment "tofu-hy2-hop" -j ACCEPT 2>/dev/null || \
            iptables -I INPUT -p udp --dport "$PORT_SPEC" -m comment --comment "tofu-hy2-hop" -j ACCEPT 2>/dev/null || \
            iptables -C INPUT -p udp --dport "$PORT_SPEC" -j ACCEPT 2>/dev/null || \
            iptables -I INPUT -p udp --dport "$PORT_SPEC" -j ACCEPT 2>/dev/null || true
        ip6tables -t nat -C PREROUTING -p udp --dport "$PORT_SPEC" -m comment --comment "tofu-hy2-hop" -j REDIRECT --to-ports "$tport" 2>/dev/null || \
            ip6tables -t nat -A PREROUTING -p udp --dport "$PORT_SPEC" -m comment --comment "tofu-hy2-hop" -j REDIRECT --to-ports "$tport" 2>/dev/null || \
            ip6tables -t nat -C PREROUTING -p udp --dport "$PORT_SPEC" -j REDIRECT --to-ports "$tport" 2>/dev/null || \
            ip6tables -t nat -A PREROUTING -p udp --dport "$PORT_SPEC" -j REDIRECT --to-ports "$tport" || true
        ip6tables -C INPUT -p udp --dport "$PORT_SPEC" -m comment --comment "tofu-hy2-hop" -j ACCEPT 2>/dev/null || \
            ip6tables -I INPUT -p udp --dport "$PORT_SPEC" -m comment --comment "tofu-hy2-hop" -j ACCEPT 2>/dev/null || \
            ip6tables -C INPUT -p udp --dport "$PORT_SPEC" -j ACCEPT 2>/dev/null || \
            ip6tables -I INPUT -p udp --dport "$PORT_SPEC" -j ACCEPT 2>/dev/null || true
    done
    iptables -C INPUT -p udp --dport "$tport" -j ACCEPT 2>/dev/null || \
        iptables -I INPUT -p udp --dport "$tport" -j ACCEPT 2>/dev/null || true
    ip6tables -C INPUT -p udp --dport "$tport" -j ACCEPT 2>/dev/null || \
        ip6tables -I INPUT -p udp --dport "$tport" -j ACCEPT 2>/dev/null || true
}

flush_redirect() {
    local tport=$1
    local plist=$2
    if [[ -n "$plist" && -n "$tport" ]]; then
        local IFS=','
        local -a PORTS
        read -ra PORTS <<< "$plist"
        for PORT_SPEC in "${PORTS[@]}"; do
            PORT_SPEC=${PORT_SPEC//[[:space:]]/}
            [[ -n "$PORT_SPEC" ]] || continue
            PORT_SPEC=${PORT_SPEC/-/:}
            iptables -t nat -D PREROUTING -p udp --dport "$PORT_SPEC" -m comment --comment "tofu-hy2-hop" -j REDIRECT --to-ports "$tport" 2>/dev/null || true
            iptables -t nat -D PREROUTING -p udp --dport "$PORT_SPEC" -j REDIRECT --to-ports "$tport" 2>/dev/null || true
            iptables -D INPUT -p udp --dport "$PORT_SPEC" -m comment --comment "tofu-hy2-hop" -j ACCEPT 2>/dev/null || true
            iptables -D INPUT -p udp --dport "$PORT_SPEC" -j ACCEPT 2>/dev/null || true
            ip6tables -t nat -D PREROUTING -p udp --dport "$PORT_SPEC" -m comment --comment "tofu-hy2-hop" -j REDIRECT --to-ports "$tport" 2>/dev/null || true
            ip6tables -t nat -D PREROUTING -p udp --dport "$PORT_SPEC" -j REDIRECT --to-ports "$tport" 2>/dev/null || true
            ip6tables -D INPUT -p udp --dport "$PORT_SPEC" -m comment --comment "tofu-hy2-hop" -j ACCEPT 2>/dev/null || true
            ip6tables -D INPUT -p udp --dport "$PORT_SPEC" -j ACCEPT 2>/dev/null || true
        done
        iptables -D INPUT -p udp --dport "$tport" -j ACCEPT 2>/dev/null || true
        ip6tables -D INPUT -p udp --dport "$tport" -j ACCEPT 2>/dev/null || true
    fi
    while true; do
        local num
        num=$(iptables -t nat -L PREROUTING -n --line-numbers 2>/dev/null | grep -F "tofu-hy2-hop" | grep -F "REDIRECT" | head -n 1 | awk '{print $1}')
        [[ -n "$num" && "$num" =~ ^[0-9]+$ ]] || break
        iptables -t nat -D PREROUTING "$num" 2>/dev/null || break
    done
    while true; do
        local num6
        num6=$(ip6tables -t nat -L PREROUTING -n --line-numbers 2>/dev/null | grep -F "tofu-hy2-hop" | grep -F "REDIRECT" | head -n 1 | awk '{print $1}')
        [[ -n "$num6" && "$num6" =~ ^[0-9]+$ ]] || break
        ip6tables -t nat -D PREROUTING "$num6" 2>/dev/null || break
    done
    while true; do
        local in_num
        in_num=$(iptables -L INPUT -n --line-numbers 2>/dev/null | grep -F "tofu-hy2-hop" | head -n 1 | awk '{print $1}')
        [[ -n "$in_num" && "$in_num" =~ ^[0-9]+$ ]] || break
        iptables -D INPUT "$in_num" 2>/dev/null || break
    done
    while true; do
        local in_num6
        in_num6=$(ip6tables -L INPUT -n --line-numbers 2>/dev/null | grep -F "tofu-hy2-hop" | head -n 1 | awk '{print $1}')
        [[ -n "$in_num6" && "$in_num6" =~ ^[0-9]+$ ]] || break
        ip6tables -D INPUT "$in_num6" 2>/dev/null || break
    done
}

action="${1:-apply}"
tport="${2:-}"
plist="${3:-}"

case "$action" in
    apply|enable)
        if [[ -z "$tport" || -z "$plist" ]]; then
            load_env_safe
            tport="${tport:-$PORT_HY2}"
            plist="${plist:-$PORT_HOP_PORTS}"
        fi
        if [[ -n "$tport" && -n "$plist" ]]; then
            apply_redirect "$tport" "$plist"
        fi
        ;;
    flush|disable)
        if [[ -z "$tport" || -z "$plist" ]]; then
            load_env_safe
            tport="${tport:-$PORT_HY2}"
            plist="${plist:-$PORT_HOP_PORTS}"
        fi
        flush_redirect "$tport" "$plist"
        ;;
    *)
        echo "Usage: $0 {apply|enable|flush|disable} [target_port] [hop_port_range]"
        exit 1
        ;;
esac
