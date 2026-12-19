# ToFu REALITY SNI Probe

probe_best_sni() {
    info "正在多线程并发测速探测候选 REALITY 伪装域名 (SNI) 的真实握手延迟与可用性..."
    local sorted_list=()
    local display_lines=()
    local probe_output

    probe_output=$(python3 - "${DEFAULT_SNI_LIST[@]}" <<'PY_EOF' 2>/dev/null
import sys, socket, ssl, time, concurrent.futures

domains = [d.strip() for d in sys.argv[1:] if d.strip()]
if not domains:
    domains = [
        "itunes.apple.com", "gateway.icloud.com", "swdist.apple.com",
        "updates.cdn-apple.com", "samsung.com", "api.onedrive.com",
        "speedtest.net", "addons.mozilla.org", "download.docker.com", "amazon.com"
    ]

def check_sni(domain):
    try:
        infos = socket.getaddrinfo(domain, 443, type=socket.SOCK_STREAM)
        if not infos:
            return domain, 9999, False, "NO_DNS"
        af, socktype, proto, _, sa = infos[0]
        ctx = ssl.create_default_context()
        ctx.check_hostname = True
        ctx.verify_mode = ssl.CERT_REQUIRED
        ctx.set_alpn_protocols(["h2", "http/1.1"])
        if hasattr(ssl, "TLSVersion"):
            ctx.minimum_version = ssl.TLSVersion.TLSv1_3
        t0 = time.monotonic()
        with socket.socket(af, socktype, proto) as sock:
            sock.settimeout(2.5)
            sock.connect(sa)
            with ctx.wrap_socket(sock, server_hostname=domain) as ssock:
                lat = int((time.monotonic() - t0) * 1000)
                ver = ssock.version() or ""
                alpn = ssock.selected_alpn_protocol() or ""
                if ver == "TLSv1.3" and alpn == "h2":
                    return domain, lat, True, "OK"
                return domain, 9999, False, f"{ver or '?'}/{alpn or 'none'}"
    except Exception:
        return domain, 9999, False, "FAIL"

with concurrent.futures.ThreadPoolExecutor(max_workers=10) as executor:
    results = list(executor.map(check_sni, domains))

results.sort(key=lambda x: (0 if x[2] else 1, x[1]))
for dom, lat, ok, reason in results:
    tag = f"{lat}ms" if ok else f"FAIL:{reason}"
    print(f"{dom}\t{tag}")
PY_EOF
)

    local idx=0
    local ok_count=0
    if [[ -n "$probe_output" ]]; then
        while IFS=$'\t' read -r dom lat_str; do
            [[ -z "$dom" ]] && continue
            sorted_list+=("$dom")
            if [[ "$lat_str" == FAIL:* ]]; then
                local f_reason="${lat_str#FAIL:}"
                if [[ "$f_reason" == "FAIL" || "$f_reason" == "NO_DNS" ]]; then
                    display_lines+=("$(printf "  %2d. %-26s ${red}[超时/阻断/证书异常]${plain}" "$((idx+1))" "$dom")")
                else
                    display_lines+=("$(printf "  %2d. %-26s ${yellow}[不满足TLS1.3+h2: %s]${plain}" "$((idx+1))" "$dom" "$f_reason")")
                fi
            else
                local rec_tag=""
                [[ $ok_count -eq 0 ]] && rec_tag="${green} (推荐最优)${plain}"
                ok_count=$((ok_count+1))
                display_lines+=("$(printf "  %2d. %-26s ${green}[握手延迟: %s | TLS1.3+h2]${plain}%b" "$((idx+1))" "$dom" "$lat_str" "$rec_tag")")
            fi
            idx=$((idx+1))
        done <<< "$probe_output"
    fi

    if [[ ${#sorted_list[@]} -eq 0 ]]; then
        sorted_list=("${DEFAULT_SNI_LIST[@]}")
        for i in "${!DEFAULT_SNI_LIST[@]}"; do
            display_lines+=("$(printf "  %2d. %-26s" "$((i+1))" "${DEFAULT_SNI_LIST[$i]}")")
        done
    fi

    echo -e "${cyan}========================================================================${plain}"
    echo -e "                   REALITY 伪装域名 (SNI) 测速推荐排名列表"
    echo -e "${cyan}------------------------------------------------------------------------${plain}"
    for line in "${display_lines[@]}"; do
        echo -e "$line"
    done
    echo -e "${cyan}------------------------------------------------------------------------${plain}"
    if [[ $ok_count -eq 0 ]]; then
        warn "所有候选域名均未通过 TLS 1.3 + HTTP/2 探测（可能是本机出站受限），请谨慎选择或手动输入！"
        echo -e "⚠️ 提示：直接按 ${yellow}回车${plain} 仍将回退选中第 1 个候选 [${yellow}${sorted_list[0]}${plain}]"
    else
        echo -e "✅ 提示：直接按 ${green}回车${plain} 智能默认选中第 1 个最优推荐域名 [${green}${sorted_list[0]}${plain}]"
    fi
    echo -e "✅ 输入序号 [1-${#sorted_list[@]}] 直接选用对应排名域名"
    echo -e "✅ 输入 ${yellow}m${plain} 可手动自定义输入任意其他域名"
    echo -e "${cyan}========================================================================${plain}"
    local choice sni
    read -rp "请输入选项 [默认: 1]: " choice
    choice=${choice:-1}
    if [[ "$choice" == "m" || "$choice" == "M" ]]; then
        while true; do
            read -rp "请输入 REALITY SNI 域名: " sni
            if [[ "$sni" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]; then
                REALITY_SNI="${sni,,}"
                break
            else
                warn "域名格式无效，请重新输入（例如: itunes.apple.com）"
            fi
        done
    elif [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#sorted_list[@]} )); then
        REALITY_SNI="${sorted_list[$((choice-1))]}"
    else
        warn "输入无效，默认选中第 1 项: ${sorted_list[0]}"
        REALITY_SNI="${sorted_list[0]}"
    fi
    TLS_SNI="${REALITY_SNI}"
    success "已选定 REALITY SNI：${REALITY_SNI}"
}
