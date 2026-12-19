# ToFu Live Port Modification & Rollback

validate_node_port_input() {
    local port="$1"
    local proto="${2:-tcp}"
    local cur_port="$3"
    local node_name="$4"
    port=$(echo "$port" | tr -d '[:space:]')

    if [[ ! "$port" =~ ^0*([1-9][0-9]{0,4})$ ]] || (( 10#${BASH_REMATCH[1]} > 65535 )); then
        warn "端口无效！请输入 1-65535 之间的有效端口号！"
        return 1
    fi
    port=$((10#${BASH_REMATCH[1]}))

    if [[ "$proto" == "tcp" ]] && (( port == 80 )); then
        warn "【安全拦截】TCP 80 端口已被 ToFu 脚本严格保留用于 ACME Standalone 证书申请与自动化静默续签！"
        echo -e "${yellow}为确保 SSL 证书签发与自动续期不受阻断，请勿将 TCP 节点绑定至 80 端口。${plain}\n"
        return 1
    fi

    if [[ -n "$cur_port" && "$cur_port" =~ ^[0-9]+$ ]] && (( port == 10#$cur_port )); then
        info "输入端口与当前【${node_name}】端口相同 (${cur_port})，无需修改。"
        return 2
    fi

    local conflict_node=""
    if [[ "$node_name" != *"Reality"* && "$PORT_REALITY" =~ ^[0-9]+$ ]] && (( port == 10#$PORT_REALITY )); then
        conflict_node="节点 1 (REALITY)"
    elif [[ "$node_name" != *"Hysteria"* && "$PORT_HY2" =~ ^[0-9]+$ ]] && (( port == 10#$PORT_HY2 )); then
        conflict_node="节点 2 (Hysteria 2)"
    elif [[ "$node_name" != *"节点 3"* && "$PORT_XHTTP" =~ ^[0-9]+$ ]] && (( port == 10#$PORT_XHTTP )); then
        conflict_node="节点 3 (XHTTP)"
    elif [[ "$node_name" != *"节点 4"* && "$node_name" != *"CDN"* && -n "${CF_CDN_DOMAIN:-}" && "${CF_CDN_PORT:-}" =~ ^[0-9]+$ ]] && (( port == 10#$CF_CDN_PORT )); then
        conflict_node="节点 4 (CF-CDN-XHTTP)"
    elif [[ "$node_name" != *"订阅"* && "$SUB_PORT" =~ ^[0-9]+$ ]] && (( port == 10#$SUB_PORT )); then
        conflict_node="订阅 Web 服务"
    fi

    if [[ -n "$conflict_node" ]]; then
        warn "端口冲突！端口 ${port} 已被当前 ToFu 系统内的【${conflict_node}】占用！请更换其他端口。"
        return 1
    fi

    if check_port_occupied "$port" "$proto"; then
        warn "端口 ${port} (${proto^^}) 已被系统其他运行中的进程占用！请更换其他可用端口。"
        return 1
    fi

    return 0
}

is_port_in_hop_range() {
    local target_p="$1"
    local hop_list="$2"
    [[ -z "$target_p" || -z "$hop_list" ]] && return 1
    local IFS=','
    local -a parts
    read -ra parts <<< "$hop_list"
    for token in "${parts[@]}"; do
        if [[ "$token" =~ ^([0-9]{1,5})-([0-9]{1,5})$ ]]; then
            local s=$((10#${BASH_REMATCH[1]}))
            local e=$((10#${BASH_REMATCH[2]}))
            if (( target_p >= s && target_p <= e )); then
                return 0
            fi
        elif [[ "$token" =~ ^[0-9]{1,5}$ ]]; then
            if (( target_p == 10#$token )); then
                return 0
            fi
        fi
    done
    return 1
}

modify_node_reality_port() {
    load_env_data
    echo -e "${cyan}========================================================================${plain}"
    echo -e "                   ${bold}${yellow}修改 节点 1 (VLESS-Reality) 端口${plain}"
    echo -e "${cyan}========================================================================${plain}"
    echo -e "当前 节点 1 监听端口 : ${cyan}${PORT_REALITY}${plain} / TCP"
    echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"

    local new_port=""
    while true; do
        read -rp "请输入新的 节点 1 端口 (1-65535) [按 0 取消]: " new_port
        new_port=$(echo "$new_port" | tr -d ' ')
        [[ "$new_port" == "0" ]] && { info "已取消修改。"; return 0; }
        [[ -z "$new_port" ]] && continue

        local val_res
        validate_node_port_input "$new_port" "tcp" "$PORT_REALITY" "节点 1 (REALITY)"
        val_res=$?
        if [[ $val_res -eq 2 ]]; then
            return 0
        elif [[ $val_res -eq 0 ]]; then
            break
        fi
    done

    local confirm
    while true; do
        read -rp "确认将 节点 1 端口由 ${PORT_REALITY} 修改为 ${new_port}？[Y/n]: " confirm
        case "$confirm" in
            ""|[yY]|[yY][eE][sS]) break ;;
            [nN]|[nN][oO]) info "操作已取消。"; return 0 ;;
            *) warn "输入无效，请按回车或输入 y 确认，或输入 n 取消！" ;;
        esac
    done

    info "正在更新服务端配置并验证新端口..."
    local old_port="$PORT_REALITY"
    local config_bak="${CONFIG_FILE}.port_bak"
    cp -p "$CONFIG_FILE" "$config_bak" || { error "无法备份现有配置文件，操作已终止。"; return 1; }

    PORT_REALITY="$new_port"
    if ! generate_server_config; then
        error "新端口配置语法或绑定校验失败，正在回滚旧配置！"
        mv -f "$config_bak" "$CONFIG_FILE"
        PORT_REALITY="$old_port"
        sleep 2
        return 1
    fi

    if ! restart_service "xray-only"; then
        error "Xray 服务在新端口启动失败，正在回滚旧配置！"
        mv -f "$config_bak" "$CONFIG_FILE"
        PORT_REALITY="$old_port"
        restart_service "xray-only" || true
        sleep 2
        return 1
    fi

    rm -f "$config_bak"
    info "正在更新系统防火墙规则..."
    iptables -D INPUT -p tcp --dport "$old_port" -j ACCEPT 2>/dev/null || true
    ip6tables -D INPUT -p tcp --dport "$old_port" -j ACCEPT 2>/dev/null || true
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qw "active"; then
        ufw delete allow "${old_port}/tcp" >/dev/null 2>&1 || true
    fi
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --remove-port="${old_port}/tcp" >/dev/null 2>&1 || true
    fi

    iptables -C INPUT -p tcp --dport "$new_port" -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport "$new_port" -j ACCEPT 2>/dev/null || true
    ip6tables -C INPUT -p tcp --dport "$new_port" -j ACCEPT 2>/dev/null || ip6tables -I INPUT -p tcp --dport "$new_port" -j ACCEPT 2>/dev/null || true
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qw "active"; then
        ufw allow "${new_port}/tcp" >/dev/null 2>&1 || true
    fi
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --add-port="${new_port}/tcp" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi

    save_env_data
    generate_client_links
    restart_sub_service
    success "节点 1 (REALITY) 端口已成功修改为: ${PORT_REALITY}！"
    echo -e "${yellow}⚠️ 提示：如您的 VPS 开启了云厂商安全组（阿里云、腾讯云、AWS、甲骨文等），请务必在云控制台放行 TCP 端口 ${PORT_REALITY}！${plain}"
    echo -e "\n按回车 [Enter] 返回端口管理菜单..."
    read -r
}

modify_node_hy2_port() {
    load_env_data
    clear
    show_logo
    echo -e "${cyan}========================================================================${plain}"
    echo -e "                   ${bold}${yellow}修改 节点 2 (Hysteria 2) 端口${plain}"
    echo -e "${cyan}========================================================================${plain}"
    echo -e "当前 Hysteria 2 主端口   : ${cyan}${PORT_HY2}${plain} / UDP"
    echo -e "当前 Hysteria 2 跳跃端口 : ${cyan}${PORT_HOP_PORTS}${plain} / UDP"
    echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"
    echo -e "    ${green}1.${plain} 修改主端口 (当前: ${PORT_HY2})"
    echo
    echo -e "    ${green}2.${plain} 修改端口跳跃范围 (当前: ${PORT_HOP_PORTS})"
    echo
    echo -e "    ${green}3.${plain} 同时修改主端口与跳跃范围"
    echo
    echo -e "    ${green}0.${plain} 返回上级菜单"
    echo -e "${cyan}========================================================================${plain}"

    local hy_choice
    read -rp "请选择操作序号 [0-3]: " hy_choice
    case "$hy_choice" in
        1)
            local new_main=""
            while true; do
                read -rp "请输入新的 Hysteria 2 主端口 (1-65535) [按 0 取消]: " new_main
                new_main=$(echo "$new_main" | tr -d ' ')
                [[ "$new_main" == "0" ]] && { info "已取消修改。"; return 0; }
                [[ -z "$new_main" ]] && continue

                local val_res
                validate_node_port_input "$new_main" "udp" "$PORT_HY2" "节点 2 (Hysteria 2)"
                val_res=$?
                if [[ $val_res -eq 2 ]]; then
                    return 0
                elif [[ $val_res -ne 0 ]]; then
                    continue
                fi

                if is_port_in_hop_range "$new_main" "$PORT_HOP_PORTS"; then
                    warn "警告：新主端口 ${new_main} 位于当前跳跃范围 (${PORT_HOP_PORTS}) 内！主端口不能与自身跳跃端口重叠。请更换其他端口或选择选项 3 同时调整跳跃范围。"
                    continue
                fi
                break
            done

            local confirm
            while true; do
                read -rp "确认将 Hysteria 2 主端口由 ${PORT_HY2} 修改为 ${new_main}？[Y/n]: " confirm
                case "$confirm" in
                    ""|[yY]|[yY][eE][sS]) break ;;
                    [nN]|[nN][oO]) info "操作已取消。"; return 0 ;;
                    *) warn "输入无效，请按回车或输入 y 确认，或输入 n 取消！" ;;
                esac
            done

            info "正在更新 Hysteria 2 服务配置..."
            local old_main="$PORT_HY2"
            local old_hop="$PORT_HOP_PORTS"
            local config_bak="${CONFIG_FILE}.port_bak"
            cp -p "$CONFIG_FILE" "$config_bak" || { error "无法备份现有配置文件，操作已终止。"; return 1; }

            if [[ -f "${IPTABLES_SCRIPT}" ]]; then
                /bin/bash "${IPTABLES_SCRIPT}" flush "$old_main" "$old_hop" >/dev/null 2>&1 || true
            fi

            PORT_HY2="$new_main"
            if ! generate_server_config; then
                error "新端口配置语法或绑定校验失败，正在回滚旧配置！"
                mv -f "$config_bak" "$CONFIG_FILE"
                PORT_HY2="$old_main"
                if [[ -f "${IPTABLES_SCRIPT}" ]]; then
                    /bin/bash "${IPTABLES_SCRIPT}" apply "$old_main" "$old_hop" >/dev/null 2>&1 || true
                fi
                sleep 2
                return 1
            fi

            if ! restart_service "xray-only"; then
                error "Xray 服务在新主端口启动失败，正在回滚旧配置！"
                mv -f "$config_bak" "$CONFIG_FILE"
                PORT_HY2="$old_main"
                restart_service "xray-only" || true
                if [[ -f "${IPTABLES_SCRIPT}" ]]; then
                    /bin/bash "${IPTABLES_SCRIPT}" apply "$old_main" "$old_hop" >/dev/null 2>&1 || true
                fi
                sleep 2
                return 1
            fi

            rm -f "$config_bak"
            if [[ -f "${IPTABLES_SCRIPT}" ]]; then
                /bin/bash "${IPTABLES_SCRIPT}" apply "${PORT_HY2}" "${PORT_HOP_PORTS}" >/dev/null 2>&1 || warn "NAT 端口跳跃规则应用失败，请检查内核模块。"
            fi

            info "正在更新防火墙规则..."
            iptables -D INPUT -p udp --dport "$old_main" -j ACCEPT 2>/dev/null || true
            ip6tables -D INPUT -p udp --dport "$old_main" -j ACCEPT 2>/dev/null || true
            if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qw "active"; then
                ufw delete allow "${old_main}/udp" >/dev/null 2>&1 || true
            fi
            if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
                firewall-cmd --permanent --remove-port="${old_main}/udp" >/dev/null 2>&1 || true
            fi

            iptables -C INPUT -p udp --dport "$new_main" -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport "$new_main" -j ACCEPT 2>/dev/null || true
            ip6tables -C INPUT -p udp --dport "$new_main" -j ACCEPT 2>/dev/null || ip6tables -I INPUT -p udp --dport "$new_main" -j ACCEPT 2>/dev/null || true
            if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qw "active"; then
                ufw allow "${new_main}/udp" >/dev/null 2>&1 || true
            fi
            if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
                firewall-cmd --permanent --add-port="${new_main}/udp" >/dev/null 2>&1 || true
                firewall-cmd --reload >/dev/null 2>&1 || true
            fi

            save_env_data
            generate_client_links
            restart_sub_service
            success "节点 2 (Hysteria 2) 主端口已成功修改为: ${PORT_HY2}！"
            echo -e "${yellow}⚠️ 提示：如您的 VPS 开启了云厂商安全组，请务必在云控制台放行 UDP 端口 ${PORT_HY2}！${plain}"
            echo -e "\n按回车 [Enter] 返回端口管理菜单..."
            read -r
            ;;
        2)
            local new_hop=""
            while true; do
                echo
                echo "Hysteria 2 跳跃端口格式："
                echo "  1. 固定离散端口（例如：1369,2468,6688）"
                echo "  2. 连续端口范围（例如：20000-50000）"
                echo "  3. 混合格式（例如：2899,3800-8300,9968,11888-21986）"
                local hmode
                read -rp "请选择跳跃端口输入模式 [默认: 2, 按 0 取消]: " hmode
                hmode=${hmode:-2}
                [[ "$hmode" == "0" ]] && { info "已取消修改。"; return 0; }
                case "$hmode" in
                    1)
                        read -rp "请输入离散端口 [例如: 1369,2468,6688]: " new_hop
                        ;;
                    2)
                        read -rp "请输入连续端口范围 [例如: 20000-50000]: " new_hop
                        ;;
                    3)
                        read -rp "请输入混合端口 [例如: 2899,3800-8300,9968]: " new_hop
                        ;;
                    *) warn "请输入 1、2 或 3！"; continue ;;
                esac
                new_hop=$(echo "$new_hop" | tr -d ' ')
                [[ -z "$new_hop" ]] && continue
                if ! validate_hop_ports "$new_hop"; then
                    warn "格式或端口范围错误！必须为 1025-65535 之间，且范围起点不能大于终点。"
                    continue
                fi
                if is_port_in_hop_range "$PORT_HY2" "$new_hop"; then
                    warn "警告：当前主端口 (${PORT_HY2}) 位于您输入的跳跃范围 (${new_hop}) 内！跳跃端口不能包含主端口。"
                    continue
                fi
                if ! check_hop_ports_available "$new_hop"; then
                    continue
                fi
                break
            done

            local confirm
            while true; do
                read -rp "确认将 Hysteria 2 跳跃端口修改为 ${new_hop}？[Y/n]: " confirm
                case "$confirm" in
                    ""|[yY]|[yY][eE][sS]) break ;;
                    [nN]|[nN][oO]) info "操作已取消。"; return 0 ;;
                    *) warn "输入无效，请按回车或输入 y 确认，或输入 n 取消！" ;;
                esac
            done

            info "正在更新 Hysteria 2 端口跳跃转发规则..."
            local old_hop="$PORT_HOP_PORTS"
            if [[ -f "${IPTABLES_SCRIPT}" ]]; then
                /bin/bash "${IPTABLES_SCRIPT}" flush "$PORT_HY2" "$old_hop" >/dev/null 2>&1 || true
            fi

            local -a old_hps
            IFS=',' read -ra old_hps <<< "$old_hop"
            for ohp in "${old_hps[@]}"; do
                [[ -n "$ohp" ]] || continue
                local ohp_ipt=${ohp/-/:}
                local ohp_fd=${ohp/:/-}
                iptables -D INPUT -p udp --dport "$ohp_ipt" -j ACCEPT 2>/dev/null || true
                ip6tables -D INPUT -p udp --dport "$ohp_ipt" -j ACCEPT 2>/dev/null || true
                if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qw "active"; then
                    ufw delete allow "${ohp_ipt}/udp" >/dev/null 2>&1 || true
                fi
                if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
                    firewall-cmd --permanent --remove-port="${ohp_fd}/udp" >/dev/null 2>&1 || true
                fi
            done

            PORT_HOP_PORTS="$new_hop"
            if [[ -f "${IPTABLES_SCRIPT}" ]]; then
                /bin/bash "${IPTABLES_SCRIPT}" apply "${PORT_HY2}" "${PORT_HOP_PORTS}" >/dev/null 2>&1 || warn "NAT 端口跳跃规则应用失败，请检查内核模块。"
            fi

            configure_firewalls "$PORT_REALITY" "$PORT_HY2" "$PORT_XHTTP" "$PORT_HOP_PORTS" "$SUB_PORT"

            save_env_data
            generate_client_links
            restart_sub_service
            success "节点 2 (Hysteria 2) 端口跳跃范围已成功修改为: ${PORT_HOP_PORTS}！"
            echo -e "${yellow}⚠️ 提示：如您的 VPS 开启了云厂商安全组，请务必在云控制台放行 UDP 跳跃范围: ${PORT_HOP_PORTS}！${plain}"
            echo -e "\n按回车 [Enter] 返回端口管理菜单..."
            read -r
            ;;
        3)
            local new_main=""
            while true; do
                read -rp "请输入新的 Hysteria 2 主端口 (1-65535) [按 0 取消]: " new_main
                new_main=$(echo "$new_main" | tr -d ' ')
                [[ "$new_main" == "0" ]] && { info "已取消修改。"; return 0; }
                [[ -z "$new_main" ]] && continue
                local val_res
                validate_node_port_input "$new_main" "udp" "" "节点 2 (Hysteria 2)"
                val_res=$?
                if [[ $val_res -ne 0 && $val_res -ne 2 ]]; then
                    continue
                fi
                break
            done

            local new_hop=""
            while true; do
                echo
                echo "Hysteria 2 跳跃端口格式："
                echo "  1. 固定离散端口（例如：1369,2468,6688）"
                echo "  2. 连续端口范围（例如：20000-50000）"
                echo "  3. 混合格式（例如：2899,3800-8300,9968,11888-21986）"
                local hmode
                read -rp "请选择跳跃端口输入模式 [默认: 2, 按 0 取消]: " hmode
                hmode=${hmode:-2}
                [[ "$hmode" == "0" ]] && { info "已取消修改。"; return 0; }
                case "$hmode" in
                    1) read -rp "请输入离散端口 [例如: 1369,2468,6688]: " new_hop ;;
                    2) read -rp "请输入连续端口范围 [例如: 20000-50000]: " new_hop ;;
                    3) read -rp "请输入混合端口 [例如: 2899,3800-8300,9968]: " new_hop ;;
                    *) warn "请输入 1、2 或 3！"; continue ;;
                esac
                new_hop=$(echo "$new_hop" | tr -d ' ')
                [[ -z "$new_hop" ]] && continue
                if ! validate_hop_ports "$new_hop"; then
                    warn "格式或端口范围错误！必须为 1025-65535 之间，且范围起点不能大于终点。"
                    continue
                fi
                if is_port_in_hop_range "$new_main" "$new_hop"; then
                    warn "警告：新主端口 (${new_main}) 位于您输入的跳跃范围 (${new_hop}) 内！主端口不能与自身跳跃端口重叠。"
                    continue
                fi
                if ! check_hop_ports_available "$new_hop"; then
                    continue
                fi
                break
            done

            local confirm
            while true; do
                read -rp "确认将 Hysteria 2 主端口设为 ${new_main}，跳跃设为 ${new_hop}？[Y/n]: " confirm
                case "$confirm" in
                    ""|[yY]|[yY][eE][sS]) break ;;
                    [nN]|[nN][oO]) info "操作已取消。"; return 0 ;;
                    *) warn "输入无效，请按回车或输入 y 确认，或输入 n 取消！" ;;
                esac
            done

            info "正在更新 Hysteria 2 服务与跳跃配置..."
            local old_main="$PORT_HY2"
            local old_hop="$PORT_HOP_PORTS"
            local config_bak="${CONFIG_FILE}.port_bak"
            cp -p "$CONFIG_FILE" "$config_bak" || { error "无法备份现有配置文件，操作已终止。"; return 1; }

            if [[ -f "${IPTABLES_SCRIPT}" ]]; then
                /bin/bash "${IPTABLES_SCRIPT}" flush "$old_main" "$old_hop" >/dev/null 2>&1 || true
            fi

            PORT_HY2="$new_main"
            PORT_HOP_PORTS="$new_hop"
            if ! generate_server_config; then
                error "新端口配置语法或绑定校验失败，正在回滚旧配置！"
                mv -f "$config_bak" "$CONFIG_FILE"
                PORT_HY2="$old_main"
                PORT_HOP_PORTS="$old_hop"
                if [[ -f "${IPTABLES_SCRIPT}" ]]; then
                    /bin/bash "${IPTABLES_SCRIPT}" apply "$old_main" "$old_hop" >/dev/null 2>&1 || true
                fi
                sleep 2
                return 1
            fi

            if ! restart_service "xray-only"; then
                error "Xray 服务在新主端口启动失败，正在回滚旧配置！"
                mv -f "$config_bak" "$CONFIG_FILE"
                PORT_HY2="$old_main"
                PORT_HOP_PORTS="$old_hop"
                restart_service "xray-only" || true
                if [[ -f "${IPTABLES_SCRIPT}" ]]; then
                    /bin/bash "${IPTABLES_SCRIPT}" apply "$old_main" "$old_hop" >/dev/null 2>&1 || true
                fi
                sleep 2
                return 1
            fi

            rm -f "$config_bak"
            if [[ -f "${IPTABLES_SCRIPT}" ]]; then
                /bin/bash "${IPTABLES_SCRIPT}" apply "${PORT_HY2}" "${PORT_HOP_PORTS}" >/dev/null 2>&1 || warn "NAT 端口跳跃规则应用失败，请检查内核模块。"
            fi

            iptables -D INPUT -p udp --dport "$old_main" -j ACCEPT 2>/dev/null || true
            ip6tables -D INPUT -p udp --dport "$old_main" -j ACCEPT 2>/dev/null || true
            if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qw "active"; then
                ufw delete allow "${old_main}/udp" >/dev/null 2>&1 || true
            fi
            if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
                firewall-cmd --permanent --remove-port="${old_main}/udp" >/dev/null 2>&1 || true
            fi
            local -a old_hps
            IFS=',' read -ra old_hps <<< "$old_hop"
            for ohp in "${old_hps[@]}"; do
                [[ -n "$ohp" ]] || continue
                local ohp_ipt=${ohp/-/:}
                local ohp_fd=${ohp/:/-}
                iptables -D INPUT -p udp --dport "$ohp_ipt" -j ACCEPT 2>/dev/null || true
                ip6tables -D INPUT -p udp --dport "$ohp_ipt" -j ACCEPT 2>/dev/null || true
                if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qw "active"; then
                    ufw delete allow "${ohp_ipt}/udp" >/dev/null 2>&1 || true
                fi
                if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
                    firewall-cmd --permanent --remove-port="${ohp_fd}/udp" >/dev/null 2>&1 || true
                fi
            done

            configure_firewalls "$PORT_REALITY" "$PORT_HY2" "$PORT_XHTTP" "$PORT_HOP_PORTS" "$SUB_PORT"

            save_env_data
            generate_client_links
            restart_sub_service
            success "节点 2 (Hysteria 2) 主端口与跳跃范围已全部更新成功！"
            echo -e "${yellow}⚠️ 提示：如您的 VPS 开启了云厂商安全组，请务必在云控制台放行 UDP 主端口 ${PORT_HY2} 及跳跃范围 ${PORT_HOP_PORTS}！${plain}"
            echo -e "\n按回车 [Enter] 返回端口管理菜单..."
            read -r
            ;;
        0) return 0 ;;
        *) warn "输入错误，请重新选择！"; sleep 1 ;;
    esac
}

modify_node_xhttp_port() {
    load_env_data
    echo -e "${cyan}========================================================================${plain}"
    echo -e "                   ${bold}${yellow}修改 节点 3 (VLESS-XHTTP) 端口${plain}"
    echo -e "${cyan}========================================================================${plain}"
    echo -e "当前 节点 3 本地监听端口 : ${cyan}${PORT_XHTTP}${plain} / TCP"
    echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"

    local new_port=""
    while true; do
        read -rp "请输入新的 节点 3 端口 (1-65535) [按 0 取消]: " new_port
        new_port=$(echo "$new_port" | tr -d ' ')
        [[ "$new_port" == "0" ]] && { info "已取消修改。"; return 0; }
        [[ -z "$new_port" ]] && continue

        local val_res
        validate_node_port_input "$new_port" "tcp" "$PORT_XHTTP" "节点 3 (XHTTP)"
        val_res=$?
        if [[ $val_res -eq 2 ]]; then
            return 0
        elif [[ $val_res -eq 0 ]]; then
            break
        fi
    done

    local confirm
    while true; do
        read -rp "确认将 节点 3 端口由 ${PORT_XHTTP} 修改为 ${new_port}？[Y/n]: " confirm
        case "$confirm" in
            ""|[yY]|[yY][eE][sS]) break ;;
            [nN]|[nN][oO]) info "操作已取消。"; return 0 ;;
            *) warn "输入无效，请按回车或输入 y 确认，或输入 n 取消！" ;;
        esac
    done

    info "正在更新服务端配置并验证新端口..."
    local old_port="$PORT_XHTTP"
    local config_bak="${CONFIG_FILE}.port_bak"
    cp -p "$CONFIG_FILE" "$config_bak" || { error "无法备份现有配置文件，操作已终止。"; return 1; }

    PORT_XHTTP="$new_port"
    if ! generate_server_config; then
        error "新端口配置语法或绑定校验失败，正在回滚旧配置！"
        mv -f "$config_bak" "$CONFIG_FILE"
        PORT_XHTTP="$old_port"
        sleep 2
        return 1
    fi

    if ! restart_service "xray-only"; then
        error "Xray 服务在新端口启动失败，正在回滚旧配置！"
        mv -f "$config_bak" "$CONFIG_FILE"
        PORT_XHTTP="$old_port"
        restart_service "xray-only" || true
        sleep 2
        return 1
    fi

    rm -f "$config_bak"
    info "正在更新系统防火墙规则..."
    iptables -D INPUT -p tcp --dport "$old_port" -j ACCEPT 2>/dev/null || true
    ip6tables -D INPUT -p tcp --dport "$old_port" -j ACCEPT 2>/dev/null || true
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qw "active"; then
        ufw delete allow "${old_port}/tcp" >/dev/null 2>&1 || true
    fi
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --remove-port="${old_port}/tcp" >/dev/null 2>&1 || true
    fi

    iptables -C INPUT -p tcp --dport "$new_port" -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport "$new_port" -j ACCEPT 2>/dev/null || true
    ip6tables -C INPUT -p tcp --dport "$new_port" -j ACCEPT 2>/dev/null || ip6tables -I INPUT -p tcp --dport "$new_port" -j ACCEPT 2>/dev/null || true
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qw "active"; then
        ufw allow "${new_port}/tcp" >/dev/null 2>&1 || true
    fi
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --add-port="${new_port}/tcp" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi

    save_env_data
    generate_client_links
    restart_sub_service
    success "节点 3 (VLESS-XHTTP) 端口已成功修改为: ${PORT_XHTTP}！"
    echo -e "${yellow}⚠️ 提示：如您的 VPS 开启了云厂商安全组，请务必在云控制台放行 TCP 端口 ${PORT_XHTTP}！${plain}"
    echo -e "\n按回车 [Enter] 返回端口管理菜单..."
    read -r
}

modify_node_cdn_port() {
    load_env_data
    if [[ -z "$CF_CDN_DOMAIN" ]]; then
        warn "当前尚未配置 节点 4 (Cloudflare 入站 CDN)，无需修改端口！"
        sleep 1.5
        return 0
    fi

    echo -e "${cyan}========================================================================${plain}"
    echo -e "                 ${bold}${yellow}修改 节点 4 (CF-CDN-XHTTP) 监听端口${plain}"
    echo -e "${cyan}========================================================================${plain}"
    echo -e "当前 节点 4 监听端口 : ${cyan}${CF_CDN_PORT:-2083}${plain} / TCP"
    echo -e "绑定 CDN 域名        : ${green}${CF_CDN_DOMAIN}${plain}"
    echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"

    prompt_cf_cdn_port 1 "${CF_CDN_PORT:-2083}"
    local port_rc=$?
    if [[ $port_rc -eq 1 ]]; then
        info "已取消修改。"
        return 0
    elif [[ $port_rc -eq 2 ]]; then
        return 0
    fi

    local old_cdn_port="${CF_CDN_PORT:-2083}"
    if ! validate_node_port_input "$CF_SELECTED_PORT" "tcp" "$old_cdn_port" "节点 4 (CF-CDN-XHTTP)"; then
        sleep 1.5
        return 1
    fi

    local config_bak="${CONFIG_FILE}.port_bak"
    cp -p "$CONFIG_FILE" "$config_bak" || { error "无法备份现有配置文件，操作已终止。"; return 1; }
    CF_CDN_PORT="$CF_SELECTED_PORT"
    if ! sync_cf_cdn_inbound_to_config 1 "$CF_CDN_PORT"; then
        error "新端口配置校验失败，正在回滚旧配置！"
        mv -f "$config_bak" "$CONFIG_FILE"
        CF_CDN_PORT="$old_cdn_port"
        sleep 2
        return 1
    fi
    if ! restart_service "xray-only"; then
        error "Xray 服务在新端口启动失败，正在回滚旧配置！"
        mv -f "$config_bak" "$CONFIG_FILE"
        CF_CDN_PORT="$old_cdn_port"
        restart_service "xray-only" || true
        sleep 2
        return 1
    fi
    rm -f "$config_bak"

    iptables -D INPUT -p tcp --dport "$old_cdn_port" -j ACCEPT 2>/dev/null || true
    ip6tables -D INPUT -p tcp --dport "$old_cdn_port" -j ACCEPT 2>/dev/null || true
    if command -v ufw >/dev/null 2>&1 && LC_ALL=C ufw status 2>/dev/null | grep -qw "active"; then
        ufw delete allow "${old_cdn_port}/tcp" >/dev/null 2>&1 || true
        ufw allow "${CF_CDN_PORT}/tcp" >/dev/null 2>&1 || true
    fi
    iptables -C INPUT -p tcp --dport "$CF_CDN_PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport "$CF_CDN_PORT" -j ACCEPT 2>/dev/null || true
    ip6tables -C INPUT -p tcp --dport "$CF_CDN_PORT" -j ACCEPT 2>/dev/null || ip6tables -I INPUT -p tcp --dport "$CF_CDN_PORT" -j ACCEPT 2>/dev/null || true
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --remove-port="${old_cdn_port}/tcp" >/dev/null 2>&1 || true
        firewall-cmd --permanent --add-port="${CF_CDN_PORT}/tcp" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi

    save_env_data
    generate_client_links
    restart_sub_service
    success "节点 4 (CF-CDN-XHTTP) 端口已成功修改为: ${CF_CDN_PORT}！（节点 3 不受任何影响）"
    echo -e "\n按回车 [Enter] 返回端口管理菜单..."
    read -r
}

node_port_management_menu() {
    while true; do
        load_module env net service xray sub cdn
        load_env_data
        clear
        show_logo
        echo -e "${cyan}========================================================================${plain}"
        echo -e "                         ${bold}${yellow}ToFu 节点端口修改 ${plain}"
        echo -e "${cyan}========================================================================${plain}"
        echo -e "  当前监听与端口状态:"
        echo -e "  ├─ 节点 1 (VLESS-Reality) : ${green}${PORT_REALITY:-443}${plain} / TCP"
        echo -e "  ├─ 节点 2 (Hysteria 2)    : ${green}${PORT_HY2:-8443}${plain} / UDP (跳跃: ${green}${PORT_HOP_PORTS:-20000-50000}${plain})"
        echo -e "  ├─ 节点 3 (VLESS-XHTTP)   : ${green}${PORT_XHTTP:-2053}${plain} / TCP"
        local has_node4=0
        if [[ -n "$CF_CDN_DOMAIN" ]]; then
            has_node4=1
            echo -e "  ├─ 节点 4 (CF-CDN-XHTTP)  : ${green}${CF_CDN_PORT:-2083}${plain} / TCP (Cloudflare CDN 监听端口)"
        fi
        echo -e "  ├─ 订阅 Web 服务          : ${green}${SUB_PORT:-54328}${plain} / TCP"
        echo -e "  └─ ACME 证书申请保留端口  : ${green}80${plain} / TCP ${red}(严禁占用)${plain}"
        echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"
        echo
        echo -e "    ${green}1.${plain} 修改 节点 1 (VLESS-Reality) 端口"
        echo
        echo -e "    ${green}2.${plain} 修改 节点 2 (Hysteria 2) 端口 (包含主端口与端口跳跃)"
        echo
        echo -e "    ${green}3.${plain} 修改 节点 3 (VLESS-XHTTP) 端口"
        echo
        if [[ $has_node4 -eq 1 ]]; then
            echo -e "    ${green}4.${plain} 修改 节点 4 (CF-CDN-XHTTP) 端口"
            echo
            echo -e "    ${green}5.${plain} 修改 订阅服务 端口"
            echo
            echo -e "    ${green}0.${plain} 返回上级菜单"
            echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"
            read -rp "请输入操作序号 [0-5]: " p_choice
            case "$p_choice" in
                1) modify_node_reality_port ;;
                2) modify_node_hy2_port ;;
                3) modify_node_xhttp_port ;;
                4) modify_node_cdn_port ;;
                5) change_sub_port ;;
                0) return 0 ;;
                *) error "输入错误，请重新选择！"; sleep 1 ;;
            esac
        else
            echo -e "    ${green}4.${plain} 修改 订阅服务 端口"
            echo
            echo -e "    ${green}0.${plain} 返回上级菜单"
            echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"
            read -rp "请输入操作序号 [0-4]: " p_choice
            case "$p_choice" in
                1) modify_node_reality_port ;;
                2) modify_node_hy2_port ;;
                3) modify_node_xhttp_port ;;
                4) change_sub_port ;;
                0) return 0 ;;
                *) error "输入错误，请重新选择！"; sleep 1 ;;
            esac
        fi
    done
}
