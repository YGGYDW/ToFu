# ToFu Deployment, Reinstall Wipe & Full Uninstall

install_all() {
    clear
    show_logo
    echo -e "${bold}${cyan}ToFu 节点部署运行中......${plain}"
    echo -e "${cyan}========================================================================${plain}"
    check_root
    check_arch
    check_os
    load_module env sys net service xray cert sni sub

    install_deps || { error "依赖安装失败；已停止部署，请按包管理器输出检查原因。"; return 1; }
    enable_bbr
    get_public_ip
    if [[ -z "$IP" ]]; then
        error "未能获取有效的公网 IPv4 或 IPv6 地址，请检查网络后重试！"
        return 1
    fi
    scan_and_display_ports

    echo -e "\n${bold}${cyan}ToFu 节点部署将生成 3 套核心协议组合：${plain}\n"

    echo -e "✅ ${bold}${yellow}节点 1【REALITY】：${plain}"
    echo -e "   ${bold}VLESS + REALITY + XTLS-Vision${plain}"
    echo -e "   ├─ 协议架构: 应用层 VLESS │ 安全层 REALITY │ 传输层 TCP │ 流控 XTLS-Vision"
    echo -e "   ├─ 端口分配: 端口 443 (TCP)"
    echo -e "   ├─ 核心定位: 【主力直连】"
    echo -e "   ├─ 特点属性: 无需域名、免证书、CPU 占用几乎为 0，适合轻量主机，不可套 CDN"
    echo -e "   └─ 调度内核: 客户端调度 ${green}Xray${plain} 内核\n"

    echo -e "✅ ${bold}${yellow}节点 2【Hysteria 2】：${plain}"
    echo -e "   ${bold}Hysteria 2 (UDP 端口跳跃)${plain}"
    echo -e "   ├─ 协议架构: 应用层 Hysteria 2 │ 传输层 UDP (Brutal) │ 内核 NAT 端口跳跃"
    echo -e "   ├─ 端口分配: 主端口 8443 │ 动态跳跃段 20000-50000"
    echo -e "   ├─ 核心定位: 【暴力带宽】"
    echo -e "   ├─ 特点属性: 面向 UDP 网络与高延迟/丢包场景，不可套 CDN，两种证书方式可选"
    echo -e "   └─ 调度内核: 客户端调度 ${green}Xray${plain} 内核\n"

    echo -e "✅ ${bold}${yellow}节点 3【XHTTP】：${plain}"
    echo -e "   ${bold}VLESS + XHTTP + TLS${plain}"
    echo -e "   ├─ 协议架构: 应用层 VLESS │ 传输层 XHTTP │ 安全层 TLS"
    echo -e "   ├─ 端口分配: 端口 2053 (TCP)"
    echo -e "   ├─ 核心定位: 【直连备用】"
    echo -e "   ├─ 特点属性: 域名证书、自签证书 自由选择。"
    echo -e "   └─ 调度内核: 客户端调度 ${green}Xray${plain} 内核\n"

    echo -e "${cyan}============================ 请选择部署模式 ============================${plain}"
    echo -e "  ${green}1.${plain} 小白模式 (回车即可)"
    echo
    echo -e "  ${green}2.${plain} 自定义高级模式"
    echo
    echo -e "  ${green}0.${plain} 取消安装并返回"
    echo -e "${cyan}========================================================================${plain}"
    local mode_choice
    while true; do
        read -rp "请输入模式编号 [默认: 1]: " mode_choice || return 2
        mode_choice=${mode_choice:-1}
        case "$mode_choice" in
            0)
                info "已取消安装。"
                return 2
                ;;
            1|2)
                break
                ;;
            *)
                warn "输入无效，请输入 1、2 或 0！"
                ;;
        esac
    done

    if [[ "$mode_choice" == "2" ]]; then
        echo -e "\n${cyan}--- 进入自定义参数配置 ---${plain}"
        while true; do
            read -rp "请输入 REALITY 端口 [默认: 443]: " user_reality_port || return 2
            user_reality_port=$(echo "${user_reality_port:-443}" | tr -d '[:space:]')
            if [[ "$user_reality_port" =~ ^0*([1-9][0-9]{0,4})$ ]] && (( 10#${BASH_REMATCH[1]} <= 65535 )); then
                user_reality_port=$((10#${BASH_REMATCH[1]}))
                if (( user_reality_port == 80 )); then
                    warn "TCP 80 端口保留给 ACME 证书申请与续签，请更换其他端口！"
                    continue
                fi
                if check_port_occupied "$user_reality_port" "tcp"; then
                    warn "TCP 端口 ${user_reality_port} 已被占用，请更换其他端口！"
                    continue
                fi
                PORT_REALITY=$user_reality_port
                break
            else
                warn "端口范围无效 (1-65535)，请重新输入！"
            fi
        done

        while true; do
            read -rp "请输入 Hysteria 2 主端口 [默认: 8443]: " user_hy2_port || return 2
            user_hy2_port=$(echo "${user_hy2_port:-8443}" | tr -d '[:space:]')
            if [[ "$user_hy2_port" =~ ^0*([1-9][0-9]{0,4})$ ]] && (( 10#${BASH_REMATCH[1]} <= 65535 )); then
                user_hy2_port=$((10#${BASH_REMATCH[1]}))
                if check_port_occupied "$user_hy2_port" "udp"; then
                    warn "UDP 端口 ${user_hy2_port} 已被占用，请更换其他端口！"
                    continue
                fi
                PORT_HY2=$user_hy2_port
                break
            else
                warn "端口范围无效 (1-65535)，请重新输入！"
            fi
        done

        configure_hy2_hop_ports

        while true; do
            read -rp "请输入 XHTTP 端口 [默认: 2053]: " user_xhttp_port || return 2
            user_xhttp_port=$(echo "${user_xhttp_port:-2053}" | tr -d '[:space:]')
            if [[ "$user_xhttp_port" =~ ^0*([1-9][0-9]{0,4})$ ]] && (( 10#${BASH_REMATCH[1]} <= 65535 )); then
                user_xhttp_port=$((10#${BASH_REMATCH[1]}))
                if (( user_xhttp_port == 80 )); then
                    warn "TCP 80 端口保留给 ACME 证书申请与续签，请更换其他端口！"
                    continue
                fi
                if (( user_xhttp_port == PORT_REALITY )); then
                    warn "XHTTP 端口不能与 REALITY 端口 (${PORT_REALITY}) 相同，请重新输入！"
                    continue
                fi
                if check_port_occupied "$user_xhttp_port" "tcp"; then
                    warn "TCP 端口 ${user_xhttp_port} 已被占用，请更换其他端口！"
                    continue
                fi
                PORT_XHTTP=$user_xhttp_port
                break
            else
                warn "端口范围无效 (1-65535)，请重新输入！"
            fi
        done

        probe_best_sni
    else
        PORT_HOP_PORTS=$DEFAULT_HOP_PORTS

        if check_port_occupied 443 "tcp"; then
            warn "端口 443 已被占用，正在动态寻找可用高位端口..."
            PORT_REALITY=$(find_free_port 10443)
        else
            PORT_REALITY=443
        fi

        if check_port_occupied 8443 "udp"; then
            PORT_HY2=$(find_free_port 18443)
        else
            PORT_HY2=8443
        fi

        if check_port_occupied 2053 "tcp"; then
            PORT_XHTTP=$(find_free_port 12053)
        else
            PORT_XHTTP=2053
        fi

        local top3=("itunes.apple.com" "gateway.icloud.com" "swdist.apple.com")
        REALITY_SNI="${top3[$((RANDOM % 3))]}"
        TLS_SNI="${REALITY_SNI}"
        success "小白模式已随机选定 REALITY SNI：${REALITY_SNI}"
    fi

    [[ -z "$TLS_SNI" ]] && TLS_SNI="${REALITY_SNI}"
    SUB_PORT=$(find_free_sub_port)
    SUB_TOKEN=$(python3 -c "import secrets; print(secrets.token_hex(16))" 2>/dev/null || od -vN 16 -An -tx1 /dev/urandom | tr -d ' \n')
    SUB_ENABLED=1
    SUB_DOMAIN="${SUB_DOMAIN:-}"
    SUB_HTTPS="${SUB_HTTPS:-auto}"

    echo -e "\n${cyan}========================================================================${plain}"
    info "选定端口: REALITY: ${PORT_REALITY}, Hysteria2 主端口: ${PORT_HY2}，跳跃端口: ${PORT_HOP_PORTS}, XHTTP: ${PORT_XHTTP}, 订阅: ${SUB_PORT}"

    install_xray_core || { error "Xray 核心安装失败，停止部署。"; return 1; }
    if [[ "$mode_choice" == "2" ]]; then
        generate_credentials "custom" || { error "凭证或证书生成失败，已停止部署。"; return 1; }
    else
        generate_credentials "auto" || { error "凭证或证书生成失败，已停止部署。"; return 1; }
    fi
    generate_server_config || { error "服务端配置生成或校验失败，已停止部署。"; return 1; }
    save_env_data
    configure_firewalls "${PORT_REALITY}" "${PORT_HY2}" "${PORT_XHTTP}" "${PORT_HOP_PORTS}" "${SUB_PORT}"
    setup_iptables_port_hopping
    setup_system_service
    setup_sub_system_service

    if [[ -f "${TOFU_HOME}/tofu.sh" && "${TOFU_HOME}" == "${TOFU_CURRENT_LINK}" ]]; then
        chmod +x "${TOFU_HOME}/tofu.sh" 2>/dev/null || true
        ln -sfn "${TOFU_HOME}/tofu.sh" "${TOFU_BIN}" 2>/dev/null || true
    fi

    show_node_info "installed"
}

clean_wipe_for_reinstall() {
    load_module env service sub
    info "正在停止现有服务并释放端口与转发规则..."
    stop_service
    local _pdir _pid
    for _pdir in /proc/[0-9]*; do
        _pid="${_pdir##*/}"
        if is_tofu_fallback_pid "$_pid" || is_sub_fallback_pid "$_pid"; then
            kill -9 "$_pid" >/dev/null 2>&1 || true
        fi
    done
    if [[ -f "${IPTABLES_SCRIPT}" ]]; then
        /bin/bash "${IPTABLES_SCRIPT}" flush >/dev/null 2>&1 || true
    fi
    if [[ -n "${CF_CDN_PORT:-}" && "${CF_CDN_PORT}" =~ ^[0-9]+$ ]]; then
        iptables -D INPUT -p tcp --dport "${CF_CDN_PORT}" -j ACCEPT 2>/dev/null || true
        ip6tables -D INPUT -p tcp --dport "${CF_CDN_PORT}" -j ACCEPT 2>/dev/null || true
        if command -v ufw >/dev/null 2>&1 && LC_ALL=C ufw status 2>/dev/null | grep -qw "active"; then
            ufw delete allow "${CF_CDN_PORT}/tcp" >/dev/null 2>&1 || true
        fi
        if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
            firewall-cmd --permanent --remove-port="${CF_CDN_PORT}/tcp" >/dev/null 2>&1 || true
            firewall-cmd --reload >/dev/null 2>&1 || true
        fi
    fi
    rm -f "${CONFIG_FILE}" "${DATA_FILE}" "${NODES_TXT}" "${CONFIG_DIR}/certs/sub.crt" "${CONFIG_DIR}/certs/sub.key" "${CONFIG_DIR}/certs/hy2.crt" "${CONFIG_DIR}/certs/hy2.key" "${CONFIG_DIR}/ip_cache" "${WARP_WG_FILE}"
    CF_CDN_DOMAIN=""
    CF_CDN_PORT=""
    SUB_DOMAIN=""
    SUB_HTTPS="auto"
    IPV4=""
    IPV6=""
    IP_MODE="auto"
    NODE_PREFIX=""
    WARP_STRATEGY="ForceIPv4v6"
    HY2_MODE=1
    HY2_DOMAIN=""
    XHTTP_REUSE_HY2_CERT="0"
    TLS_SNI=""
    ACME_EMAIL=""
    ACME_PREFERRED_CA=""
    success "历史服务已停止，端口与转发规则已全部释放。"
}

uninstall_all() {
    clear
    show_logo
    echo -e "${yellow}此操作将完整彻底卸载 ToFu：停止服务、删除程序核心、清理证书工具、撤销系统防火墙与内核规则，恢复纯净系统。${plain}"
    local delete_confirm
    while true; do
        read -rp "确认完整卸载 ToFu？[Y/n]: " delete_confirm || return 0
        case "$delete_confirm" in
            ""|[yY]|[yY][eE][sS]) break ;;
            [nN]|[nN][oO])
                info "已取消卸载。"
                return 0
                ;;
            *)
                warn "输入无效，请输入 y 确认卸载，或输入 n 取消！"
                ;;
        esac
    done
    local install_source_path=""
    [[ -f "${CONFIG_DIR}/install_source_path" ]] && IFS= read -r install_source_path < "${CONFIG_DIR}/install_source_path"
    load_module env sys service sub
    load_env_data

    info "正在停止 ToFu 服务及相关进程..."
    if [[ -d /run/systemd/system ]] || pidof systemd >/dev/null 2>&1; then
        systemctl stop tofu >/dev/null 2>&1 || true
        systemctl disable tofu >/dev/null 2>&1 || true
        rm -f "${SYSTEMD_FILE}"
        systemctl stop tofu-sub >/dev/null 2>&1 || true
        systemctl disable tofu-sub >/dev/null 2>&1 || true
        rm -f "${SUB_SERVICE_FILE}"
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    if command -v rc-service >/dev/null 2>&1 || [[ -f "${OPENRC_FILE}" || -f /etc/init.d/tofu-sub ]]; then
        rc-service tofu stop >/dev/null 2>&1 || true
        rc-update del tofu default >/dev/null 2>&1 || true
        rm -f "${OPENRC_FILE}"
        rc-service tofu-sub stop >/dev/null 2>&1 || true
        rc-update del tofu-sub default >/dev/null 2>&1 || true
        rm -f /etc/init.d/tofu-sub
    fi
    stop_fallback_service
    stop_sub_fallback_service
    local _pdir _pid
    for _pdir in /proc/[0-9]*; do
        _pid="${_pdir##*/}"
        if is_tofu_fallback_pid "$_pid" || is_sub_fallback_pid "$_pid"; then
            kill -9 "$_pid" >/dev/null 2>&1 || true
        fi
    done
    rm -f "$FALLBACK_PID_FILE" "$SUB_FALLBACK_PID_FILE"

    info "正在清理内核 iptables/ip6tables 端口转发与放行规则..."
    if [[ -f "${IPTABLES_SCRIPT}" ]]; then
        /bin/bash "$IPTABLES_SCRIPT" flush >/dev/null 2>&1 || true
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

    info "正在清理系统防火墙放行规则..."
    local all_known_ports=(443 8443 2053 10443 18443 12053 80)
    local p
    for p in "$PORT_REALITY" "$PORT_HY2" "$PORT_XHTTP" "$SUB_PORT" "$CF_CDN_PORT"; do
        [[ -n "$p" ]] || continue
        local exists=0 kp
        for kp in "${all_known_ports[@]}"; do
            [[ "$kp" == "$p" ]] && { exists=1; break; }
        done
        [[ $exists -eq 0 ]] && all_known_ports+=("$p")
    done
    for p in "${all_known_ports[@]}"; do
        iptables -D INPUT -p tcp --dport "$p" -j ACCEPT 2>/dev/null || true
        iptables -D INPUT -p udp --dport "$p" -j ACCEPT 2>/dev/null || true
        ip6tables -D INPUT -p tcp --dport "$p" -j ACCEPT 2>/dev/null || true
        ip6tables -D INPUT -p udp --dport "$p" -j ACCEPT 2>/dev/null || true
    done
    local -a hop_ranges_ipt=("20000:50000" "20000:35000" "35001:50000")
    local -a hop_ranges_fd=("20000-50000" "20000-35000" "35001-50000")
    if [[ -n "$PORT_HOP_PORTS" ]]; then
        local hp hp_ipt hp_fd
        local -a cur_hps
        IFS=',' read -ra cur_hps <<< "$PORT_HOP_PORTS"
        for hp in "${cur_hps[@]}"; do
            [[ -n "$hp" ]] || continue
            hp_ipt=${hp/-/:}
            hp_fd=${hp/:/-}
            hop_ranges_ipt+=("$hp_ipt")
            hop_ranges_fd+=("$hp_fd")
        done
    fi
    for r in "${hop_ranges_ipt[@]}"; do
        iptables -D INPUT -p udp --dport "$r" -j ACCEPT 2>/dev/null || true
        ip6tables -D INPUT -p udp --dport "$r" -j ACCEPT 2>/dev/null || true
    done

    if command -v ufw >/dev/null 2>&1 && LC_ALL=C ufw status 2>/dev/null | grep -qw "active"; then
        for p in "${all_known_ports[@]}"; do
            ufw delete allow "${p}/tcp" >/dev/null 2>&1 || true
            ufw delete allow "${p}/udp" >/dev/null 2>&1 || true
        done
        for r in "${hop_ranges_ipt[@]}"; do
            ufw delete allow "${r}/udp" >/dev/null 2>&1 || true
        done
    fi

    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        for p in "${all_known_ports[@]}"; do
            firewall-cmd --permanent --remove-port="${p}/tcp" >/dev/null 2>&1 || true
            firewall-cmd --permanent --remove-port="${p}/udp" >/dev/null 2>&1 || true
        done
        for r in "${hop_ranges_fd[@]}"; do
            firewall-cmd --permanent --remove-port="${r}/udp" >/dev/null 2>&1 || true
        done
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi

    if [[ -d "$HOME/.acme.sh" ]]; then
        local has_certs=0
        if ls "$HOME/.acme.sh"/*/*.cer >/dev/null 2>&1 || ls "$HOME/.acme.sh"/*_ecc/*.cer >/dev/null 2>&1; then
            has_certs=1
        fi
        if [[ $has_certs -eq 1 ]]; then
            local keep_certs="y"
            while true; do
                read -rp "检测到历史申请的有效 SSL 证书，是否保留？保留后重新部署同域名可 0 秒免申复用，防止消耗每周额度 [Y/n]: " keep_certs
                case "${keep_certs:-y}" in
                    [yY]|[yY][eE][sS])
                        info "已为您保留历史 SSL 证书环境，下次部署同域名将直接 0 秒复用。"
                        break
                        ;;
                    [nN]|[nN][oO])
                        info "正在彻底清理 acme.sh 证书工具及历史证书..."
                        "$HOME/.acme.sh/acme.sh" --uninstall >/dev/null 2>&1 || true
                        if crontab -l >/dev/null 2>&1; then
                            (crontab -l 2>/dev/null | grep -Fv "$HOME/.acme.sh" | crontab -) >/dev/null 2>&1 || true
                        fi
                        rm -rf "$HOME/.acme.sh"
                        break
                        ;;
                    *)
                        warn "输入无效，请按回车或输入 y 确认保留，或输入 n 彻底清理！"
                        ;;
                esac
            done
        else
            "$HOME/.acme.sh/acme.sh" --uninstall >/dev/null 2>&1 || true
            if crontab -l >/dev/null 2>&1; then
                (crontab -l 2>/dev/null | grep -Fv "$HOME/.acme.sh" | crontab -) >/dev/null 2>&1 || true
            fi
            rm -rf "$HOME/.acme.sh"
        fi
    fi

    if [[ -f "${CONFIG_DIR}/xray.original" ]]; then
        if cp -p "${CONFIG_DIR}/xray.original" "${XRAY_BIN}.restore" && mv -f "${XRAY_BIN}.restore" "${XRAY_BIN}"; then
            rm -f "${CONFIG_DIR}/xray.original"
        else
            rm -f "${XRAY_BIN}.restore"
            warn "恢复原始 ${XRAY_BIN} 失败，已保留备份文件: ${CONFIG_DIR}/xray.original"
        fi
    elif [[ -f "${CONFIG_DIR}/xray_managed" ]]; then
        rm -f "${XRAY_BIN}"
    fi
    restore_managed_asset /usr/local/share/xray/geoip.dat geoip_share
    restore_managed_asset /usr/local/bin/geoip.dat geoip_bin
    restore_managed_asset /usr/local/share/xray/geosite.dat geosite_share
    restore_managed_asset /usr/local/bin/geosite.dat geosite_bin
    [[ -f "${CONFIG_DIR}/xray_share_dir_managed" ]] && rmdir /usr/local/share/xray 2>/dev/null || true

    if [[ -f "${CONFIG_DIR}/tofu_bbr_managed" ]]; then
        rm -f /etc/sysctl.d/99-tofu-bbr.conf
        if [[ -f "$SYSTEM_STATE_FILE" ]]; then
            local prior_cc prior_qdisc prior_rmem prior_wmem prior_slow
            prior_cc=$(awk -F '\t' '$1=="tcp_congestion_control" {print $2}' "$SYSTEM_STATE_FILE")
            prior_qdisc=$(awk -F '\t' '$1=="default_qdisc" {print $2}' "$SYSTEM_STATE_FILE")
            prior_rmem=$(awk -F '\t' '$1=="rmem_max" {print $2}' "$SYSTEM_STATE_FILE")
            prior_wmem=$(awk -F '\t' '$1=="wmem_max" {print $2}' "$SYSTEM_STATE_FILE")
            prior_slow=$(awk -F '\t' '$1=="tcp_slow_start_after_idle" {print $2}' "$SYSTEM_STATE_FILE")
            [[ -n "$prior_cc" && "$prior_cc" != unknown ]] && sysctl -w "net.ipv4.tcp_congestion_control=$prior_cc" >/dev/null 2>&1 || true
            [[ -n "$prior_qdisc" && "$prior_qdisc" != unknown ]] && sysctl -w "net.core.default_qdisc=$prior_qdisc" >/dev/null 2>&1 || true
            [[ -n "$prior_rmem" && "$prior_rmem" != unknown ]] && sysctl -w "net.core.rmem_max=$prior_rmem" >/dev/null 2>&1 || true
            [[ -n "$prior_wmem" && "$prior_wmem" != unknown ]] && sysctl -w "net.core.wmem_max=$prior_wmem" >/dev/null 2>&1 || true
            [[ -n "$prior_slow" && "$prior_slow" != unknown ]] && sysctl -w "net.ipv4.tcp_slow_start_after_idle=$prior_slow" >/dev/null 2>&1 || true
        fi
    fi

    remove_recorded_packages
    if [[ -f "${CONFIG_DIR}/xray.original" ]]; then
        warn "为保留原始 Xray 备份，未删除 ${CONFIG_DIR}/xray.original（其余配置已清理）。"
        find "${CONFIG_DIR}" -mindepth 1 ! -name 'xray.original' -exec rm -rf {} + 2>/dev/null || true
    else
        rm -rf "${CONFIG_DIR}"
    fi
    rm -f "${TOFU_BIN}"
    rm -rf "${TOFU_INSTALL_ROOT}"
    if [[ "$install_source_path" == /* && "$(basename "$install_source_path")" == "tofu.sh" && "$install_source_path" != "$TOFU_BIN" && "$install_source_path" != "$CONFIG_DIR"/* && -f "$install_source_path" ]]; then
        local rm_src="n"
        read -rp "检测到安装源脚本 ${install_source_path}，是否一并删除？[y/N]: " rm_src || rm_src="n"
        [[ "$rm_src" =~ ^[Yy]$ ]] && rm -f -- "$install_source_path"
    fi
    success "ToFu 全部组件已彻底干净卸载！"
    echo -e "✅ 系统环境、端口防火墙已恢复纯净。\n"
    exit 0
}
