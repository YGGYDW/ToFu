# ToFu Cloudflare Inbound CDN Configuration & Menu

pick_free_cf_cdn_port() {
    load_module net
    local p
    for p in "2083" "2087" "2096" "8443" "443" "2053"; do
        [[ -n "${PORT_REALITY:-}" && "$p" == "$PORT_REALITY" ]] && continue
        [[ -n "${PORT_HY2:-}" && "$p" == "$PORT_HY2" ]] && continue
        [[ -n "${PORT_XHTTP:-}" && "$p" == "$PORT_XHTTP" ]] && continue
        [[ -n "${SUB_PORT:-}" && "$p" == "$SUB_PORT" ]] && continue
        if ! check_port_occupied "$p" "tcp"; then
            printf '%s\n' "$p"
            return 0
        fi
    done
    printf '%s\n' "2083"
}

get_cf_port_occupant() {
    local port="$1"
    local cur_port="${2:-}"
    if [[ -n "$cur_port" && "$port" == "$cur_port" ]]; then
        return 1
    fi
    if [[ -n "${PORT_REALITY:-}" && "$port" == "$PORT_REALITY" ]]; then
        echo "节点 1 (VLESS-Reality)"
        return 0
    fi
    if [[ -n "${PORT_HY2:-}" && "$port" == "$PORT_HY2" ]]; then
        echo "节点 2 (Hysteria 2)"
        return 0
    fi
    if [[ -n "${PORT_XHTTP:-}" && "$port" == "$PORT_XHTTP" ]]; then
        echo "节点 3 (VLESS-XHTTP)"
        return 0
    fi
    if [[ -n "${SUB_PORT:-}" && "$port" == "$SUB_PORT" ]]; then
        echo "订阅 Web 服务"
        return 0
    fi
    load_module net service
    if check_port_occupied "$port" "tcp"; then
        local ss_tlnp="" occ_proc=""
        if command -v ss >/dev/null 2>&1; then
            ss_tlnp=$(ss -tlnp 2>/dev/null)
        elif command -v netstat >/dev/null 2>&1; then
            ss_tlnp=$(netstat -tlnp 2>/dev/null | tail -n +2)
        fi
        occ_proc=$(get_listen_proc_name "$ss_tlnp" "$port" "tcp" 2>/dev/null || echo "")
        echo "外部进程${occ_proc:+ (${occ_proc})}"
        return 0
    fi
    return 1
}

render_cf_port_status() {
    local cur_port="${1:-}"
    local status_bar=""
    local best_def=""

    for p in "${CF_VALID_PORTS[@]}"; do
        local item=""
        if get_cf_port_occupant "$p" "$cur_port" >/dev/null; then
            item="${red}${p}${plain}"
        else
            item="${green}${p}${plain}"
            [[ -z "$best_def" ]] && best_def="$p"
        fi

        if [[ -z "$status_bar" ]]; then
            status_bar="$item"
        else
            status_bar="${status_bar}  |  ${item}"
        fi
    done

    CF_PORT_STATUS_BAR="$status_bar"
    CF_PORT_RECOMMENDED_DEF="${best_def:-2083}"
}

prompt_cf_cdn_port() {
    local allow_cancel=${1:-0}
    local cur_port=${2:-""}
    CF_SELECTED_PORT=""

    while true; do
        echo -e "\n${cyan}────────────────────────────────────────────────────────────────────────${plain}"
        render_cf_port_status "$cur_port"
        echo -e "✅ 提示: ${green}绿色${plain}为可用端口，${red}红色${plain}为已被监听占用端口（不可选）。"
        echo -e "Cloudflare 可选端口池 :  ${CF_PORT_STATUS_BAR}"
        local prompt_text="请输入节点 4 监听端口 [默认: ${CF_PORT_RECOMMENDED_DEF}"
        [[ "$allow_cancel" == "1" ]] && prompt_text="${prompt_text}, 按 0 取消"
        prompt_text="${prompt_text}]: "

        local input_port=""
        read -rp "$prompt_text" input_port || return 1
        input_port=$(echo "$input_port" | tr -d '[:space:]')
        input_port=${input_port:-$CF_PORT_RECOMMENDED_DEF}
        if [[ "$allow_cancel" == "1" && "$input_port" == "0" ]]; then
            return 1
        fi
        if [[ "$input_port" =~ ^0*([1-9][0-9]{0,4})$ ]]; then
            input_port=$((10#${BASH_REMATCH[1]}))
        else
            input_port=""
        fi

        local port_valid=0
        for p in "${CF_VALID_PORTS[@]}"; do
            if [[ "$p" == "$input_port" ]]; then
                port_valid=1
                break
            fi
        done
        if [[ "$port_valid" -ne 1 ]]; then
            warn "端口无效！Cloudflare 官方 HTTPS 代理仅支持：443、2053、2083、2087、2096、8443"
            continue
        fi

        if [[ -n "$cur_port" && "$input_port" == "$cur_port" ]]; then
            info "输入端口与当前节点 4 端口相同 (${cur_port})，无需修改。"
            return 2
        fi

        local occupant=""
        if occupant=$(get_cf_port_occupant "$input_port" "$cur_port"); then
            warn "端口 ${input_port} 不可用！当前已被【${occupant}】监听占用，请选择绿色可用端口。"
            continue
        fi

        local confirm_port
        while true; do
            read -rp "确认使用节点 4 端口: ${input_port}？[Y/n]: " confirm_port || return 1
            case "$confirm_port" in
                ""|[yY]|[yY][eE][sS])
                    CF_SELECTED_PORT="$input_port"
                    return 0
                    ;;
                [nN]|[nN][oO])
                    info "请重新输入端口..."
                    break
                    ;;
                *)
                    warn "输入无效，请按回车或输入 y 确认，或输入 n 重新输入！"
                    ;;
            esac
        done
    done
}

setup_cf_inbound_cdn() {
    load_env_data
    local is_update=0
    [[ -n "$CF_CDN_DOMAIN" ]] && is_update=1
    clear
    show_logo
    echo -e "${cyan}========================================================================${plain}"
    echo -e "                       ${bold}${yellow}配置 Cloudflare 入站 CDN${plain}"
    echo -e "${cyan}========================================================================${plain}"
    echo -e "✅ 提示: 域名需开启【橙色云】。"
    echo -e "✅ 提示：域名SSL/TLS需配置成完全模式【SSL/TLS -> 概述 -> 自定义 (Custom) -> 完全 (Full)】"
    if [[ $is_update -eq 1 ]]; then
        echo -e "当前已配置 : ${green}${CF_CDN_DOMAIN}:${CF_CDN_PORT:-2083}${plain}"
    fi
    echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}\n"

    local input_domain=""
    while true; do
        read -rp "输入你在 Cloudflare 解析的域名 [按 0 取消]: " input_domain || return 0
        input_domain=$(echo "$input_domain" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')
        if [[ "$input_domain" == "0" ]]; then
            info "已取消入站 CDN 配置。"
            return 0
        fi
        if [[ -z "$input_domain" ]]; then
            warn "域名不能为空，请重新输入！"
            continue
        fi
        if (( ${#input_domain} > 253 )) || ! [[ "$input_domain" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+(xn--[a-z0-9-]{2,59}|[a-z]{2,63})$ ]]; then
            warn "域名格式不正确（总长不超过 253 字符），请输入有效域名（如: cdn.example.com）！"
            continue
        fi

        local conflict_warn=""
        if [[ "${HY2_MODE:-1}" == "2" && -n "$HY2_DOMAIN" && "$input_domain" == "$HY2_DOMAIN" ]]; then
            conflict_warn="该域名已用于节点 2 (Hysteria 2) 域名证书（需灰云直连），与 CDN 橙色云冲突，可能导致节点 2 与 HTTPS 订阅失效！"
        elif [[ -n "$SUB_DOMAIN" && "$input_domain" == "$SUB_DOMAIN" ]]; then
            conflict_warn="该域名已用于 HTTPS 订阅服务（需灰云直连），与 CDN 橙色云冲突，可能导致订阅链接无法访问！"
        fi
        if [[ -n "$conflict_warn" ]]; then
            warn "$conflict_warn"
            local confirm_conflict=""
            while true; do
                read -rp "仍要继续使用该域名？[y/N]: " confirm_conflict || return 0
                case "${confirm_conflict:-n}" in
                    [yY]|[yY][eE][sS]) break ;;
                    [nN]|[nN][oO])
                        info "请重新输入域名..."
                        conflict_warn="RETRY"
                        break
                        ;;
                    *) warn "输入无效，请输入 y 继续，或输入 n 重新输入！" ;;
                esac
            done
            [[ "$conflict_warn" == "RETRY" ]] && continue
        fi

        local resolved_ips="" dns_hit="" dns_retry=0
        resolved_ips=$(get_domain_ips "$input_domain")
        if [[ -z "$resolved_ips" ]]; then
            warn "未能解析到 ${input_domain} 的 A/AAAA 记录！请确认已在 Cloudflare 添加 DNS 记录并开启橙色云。"
            local confirm_empty=""
            read -rp "是否仍继续使用该域名（稍后补配 DNS）？[y/N]: " confirm_empty || return 0
            if [[ ! "$confirm_empty" =~ ^[Yy]$ ]]; then
                continue
            fi
        else
            local _rip
            while IFS= read -r _rip; do
                [[ -z "$_rip" ]] && continue
                if [[ ( -n "$IP" && "$_rip" == "$IP" ) || ( -n "$IPV4" && "$_rip" == "$IPV4" ) || ( -n "$IPV6" && "$_rip" == "$IPV6" ) ]]; then
                    dns_hit="$_rip"
                    break
                fi
            done <<< "$resolved_ips"
            if [[ -n "$dns_hit" ]]; then
                warn "检测到 ${input_domain} 当前解析包含本机 IP (${dns_hit})，可能尚未开启 Cloudflare【橙色云 (已代理)】！"
                local confirm_dns=""
                while true; do
                    read -rp "是否仍继续使用该域名（可稍后去 CF 开启橙色云）？[y/N]: " confirm_dns || return 0
                    case "${confirm_dns:-n}" in
                        [yY]|[yY][eE][sS]) break ;;
                        [nN]|[nN][oO])
                            info "请重新输入域名或先在 Cloudflare 开启橙色云..."
                            dns_retry=1
                            break
                            ;;
                        *) warn "输入无效，请输入 y 继续，或输入 n 重新输入！" ;;
                    esac
                done
                [[ $dns_retry -eq 1 ]] && continue
            fi
        fi

        local confirm_domain
        while true; do
            read -rp "请再次确认域名 [ ${input_domain} ]？[Y/n]: " confirm_domain || return 0
            case "$confirm_domain" in
                ""|[yY]|[yY][eE][sS])
                    break 2
                    ;;
                [nN]|[nN][oO])
                    info "请重新输入域名..."
                    break
                    ;;
                *)
                    warn "输入无效，请按回车或输入 y 确认，或输入 n 重新输入！"
                    ;;
            esac
        done
    done

    load_module xray service
    local old_cdn_port="${CF_CDN_PORT:-}"
    local target_cdn_port=""
    prompt_cf_cdn_port 1 "${old_cdn_port}"
    local port_rc=$?
    if [[ $port_rc -eq 1 ]]; then
        info "已取消入站 CDN 配置。"
        return 0
    elif [[ $port_rc -eq 2 ]]; then
        target_cdn_port="$old_cdn_port"
    else
        target_cdn_port="$CF_SELECTED_PORT"
    fi

    CF_CDN_DOMAIN="$input_domain"
    CF_CDN_PORT="$target_cdn_port"
    if ! sync_cf_cdn_inbound_to_config 1 "$CF_CDN_PORT"; then
        error "配置节点 4 Xray 入站失败，未保存变更！"
        sleep 1.5
        return 1
    fi
    if ! restart_service "xray-only"; then
        error "Xray 重启失败，请检查端口 ${CF_CDN_PORT} 是否被占用！"
        sleep 1.5
        return 1
    fi

    if [[ -n "$old_cdn_port" && "$old_cdn_port" =~ ^[0-9]+$ && "$old_cdn_port" != "$CF_CDN_PORT" ]]; then
        iptables -D INPUT -p tcp --dport "$old_cdn_port" -j ACCEPT 2>/dev/null || true
        ip6tables -D INPUT -p tcp --dport "$old_cdn_port" -j ACCEPT 2>/dev/null || true
        if command -v ufw >/dev/null 2>&1 && LC_ALL=C ufw status 2>/dev/null | grep -qw "active"; then
            ufw delete allow "${old_cdn_port}/tcp" >/dev/null 2>&1 || true
        fi
        if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
            firewall-cmd --permanent --remove-port="${old_cdn_port}/tcp" >/dev/null 2>&1 || true
        fi
    fi
    iptables -C INPUT -p tcp --dport "$CF_CDN_PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport "$CF_CDN_PORT" -j ACCEPT 2>/dev/null || true
    ip6tables -C INPUT -p tcp --dport "$CF_CDN_PORT" -j ACCEPT 2>/dev/null || ip6tables -I INPUT -p tcp --dport "$CF_CDN_PORT" -j ACCEPT 2>/dev/null || true
    if command -v ufw >/dev/null 2>&1 && LC_ALL=C ufw status 2>/dev/null | grep -qw "active"; then
        ufw allow "${CF_CDN_PORT}/tcp" >/dev/null 2>&1 || true
    fi
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --add-port="${CF_CDN_PORT}/tcp" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi

    save_env_data
    generate_client_links
    restart_sub_service
    if [[ $is_update -eq 1 ]]; then
        success "入站 CDN 节点配置已更新！"
    else
        success "入站 CDN 节点配置完成！"
    fi
    echo -e "           已成功创建【节点 4（XHTTP CDN 可换优选IP）】，更新客户端的订阅链接即可使用节点4。"
    echo
    read -n 1 -s -r -p "按任意键返回 Cloudflare CDN + WARP..." || true
}

clear_cf_inbound_cdn() {
    load_env_data
    if [[ -z "$CF_CDN_DOMAIN" ]]; then
        info "当前未配置入站 CDN 节点，无需清除。"
        sleep 1
        return 0
    fi
    local confirm_clear
    while true; do
        read -rp "确认清除入站 CDN 节点配置？[Y/n]: " confirm_clear || return 0
        case "$confirm_clear" in
            ""|[yY]|[yY][eE][sS])
                load_module xray service
                local old_cdn_port="${CF_CDN_PORT:-}"
                CF_CDN_DOMAIN=""
                CF_CDN_PORT=""
                sync_cf_cdn_inbound_to_config 0 || true
                restart_service "xray-only" || true
                if [[ -n "$old_cdn_port" && "$old_cdn_port" =~ ^[0-9]+$ && "$old_cdn_port" != "${PORT_XHTTP:-2053}" ]]; then
                    iptables -D INPUT -p tcp --dport "$old_cdn_port" -j ACCEPT 2>/dev/null || true
                    ip6tables -D INPUT -p tcp --dport "$old_cdn_port" -j ACCEPT 2>/dev/null || true
                    if command -v ufw >/dev/null 2>&1 && LC_ALL=C ufw status 2>/dev/null | grep -qw "active"; then
                        ufw delete allow "${old_cdn_port}/tcp" >/dev/null 2>&1 || true
                    fi
                    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
                        firewall-cmd --permanent --remove-port="${old_cdn_port}/tcp" >/dev/null 2>&1 || true
                        firewall-cmd --reload >/dev/null 2>&1 || true
                    fi
                fi
                save_env_data
                generate_client_links
                restart_sub_service
                success "已清除入站 CDN 节点配置（节点 4 已移除，节点 3 保持不变）。"
                sleep 1
                return 0
                ;;
            [nN]|[nN][oO])
                info "操作已取消。"
                sleep 1
                return 0
                ;;
            *)
                warn "输入无效，请按回车或输入 y 确认，或输入 n 取消！"
                ;;
        esac
    done
}

cloudflare_cdn_menu() {
    while true; do
        load_module env net sub warp
        load_env_data
        clear
        show_logo
        echo -e "${cyan}========================================================================${plain}"
        echo -e "                      Cloudflare CDN + WARP 设置            "
        echo -e "${cyan}========================================================================${plain}"
        echo
        if [[ -n "$CF_CDN_DOMAIN" ]]; then
            echo -e "  ${green}1.${plain} 修改入站 CDN 域名 (${CF_CDN_DOMAIN}:${CF_CDN_PORT:-2083})"
        else
            echo -e "  ${green}1.${plain} 入站 CDN 设置"
        fi
        echo
        local toggle_label="出站 WARP：切换为【● 开启 (WARP 出口)】"
        if is_warp_egress_enabled; then
            toggle_label="出站 WARP：切换为【○ 关闭 (原生直连)】"
        fi
        echo -e "  ${green}2.${plain} ${toggle_label}"
        local max_choice=2
        if [[ -n "$CF_CDN_DOMAIN" ]]; then
            echo
            echo -e "  ${green}3.${plain} 清除入站 CDN 节点配置"
            max_choice=3
        fi
        echo
        echo -e "  ${green}0.${plain} 返回主菜单"
        echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"
        echo -e "✅ 提示: 新增一个节点 4 ，专用于 入站 CDN、出站 WARP ，操作完后，更新客户端的订阅链接即可使用节点4。"
        read -rp "请输入操作序号 [0-${max_choice}]: " cf_choice || return 0
        case "$cf_choice" in
            1)
                setup_cf_inbound_cdn
                ;;
            2)
                toggle_cf_egress
                ;;
            3)
                if [[ -n "$CF_CDN_DOMAIN" ]]; then
                    clear_cf_inbound_cdn
                else
                    error "输入错误，请重新选择！"
                    sleep 1
                fi
                ;;
            0)
                return 0
                ;;
            *)
                error "输入错误，请重新选择！"
                sleep 1
                ;;
        esac
    done
}
