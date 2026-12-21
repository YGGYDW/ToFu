# ToFu Subscription Daemon, Link Rendering (Single Source) & Management Menu

ensure_sub_server_up_to_date() {
    SUB_SERVER_SCRIPT="${TOFU_SUB_SCRIPT}"
    [[ -f "${TOFU_SUB_SCRIPT}" ]] || { warn "未找到订阅服务脚本: ${TOFU_SUB_SCRIPT}"; return 1; }
    chmod 700 "${TOFU_SUB_SCRIPT}" 2>/dev/null || true
    return 0
}

resolve_sub_endpoint() {
    local mode="${1:-ensure}"
    local host_ip="${IP}"
    if [[ "${IP}" =~ : ]]; then
        host_ip="[${IP}]"
    fi
    SUB_RESOLVED_PROTO="http"
    SUB_RESOLVED_HOST="${host_ip}"
    SUB_RESOLVED_URL="http://${host_ip}:${SUB_PORT:-54328}/sub/${SUB_TOKEN}"
    SUB_RESOLVED_DOMAIN=""
    SUB_RESOLVED_SOURCE=""
    SUB_RESOLVED_REASON="no_domain"

    if [[ "$mode" != "readonly" ]]; then
        ensure_sub_server_up_to_date
    fi

    if [[ -f "${SUB_SERVER_SCRIPT}" ]]; then
        local raw_json py_out
        raw_json=$(TOFU_DATA_FILE="${DATA_FILE}" python3 "${SUB_SERVER_SCRIPT}" --print-url 2>/dev/null)
        if [[ -n "$raw_json" ]]; then
            py_out=$(python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
for k, dv in [('proto','http'),('host',''),('url',''),('domain',''),('source',''),('reason','no_domain')]:
    print(d.get(k, dv))
" <<< "$raw_json" 2>/dev/null)
        fi
        if [[ -n "$py_out" ]]; then
            local -a parts
            mapfile -t parts <<< "$py_out"
            [[ -n "${parts[0]}" ]] && SUB_RESOLVED_PROTO="${parts[0]}"
            [[ -n "${parts[1]}" ]] && SUB_RESOLVED_HOST="${parts[1]}"
            [[ -n "${parts[2]}" ]] && SUB_RESOLVED_URL="${parts[2]}"
            SUB_RESOLVED_DOMAIN="${parts[3]}"
            SUB_RESOLVED_SOURCE="${parts[4]}"
            [[ -n "${parts[5]}" ]] && SUB_RESOLVED_REASON="${parts[5]}"
        fi
    fi
}

setup_sub_system_service() {
    ensure_sub_server_up_to_date
    local py_bin
    py_bin=$(command -v python3 2>/dev/null || echo "/usr/bin/python3")
    info "正在配置自适应节点订阅服务守护进程..."
    if [[ -d /run/systemd/system ]] || pidof systemd >/dev/null 2>&1; then
        cat > "${SUB_SERVICE_FILE}" <<EOF
[Unit]
Description=ToFu Subscription Service
Documentation=https://github.com/YGGYDW/ToFu
After=network.target tofu.service

[Service]
Type=simple
User=root
ProtectSystem=full
ProtectHome=yes
NoNewPrivileges=yes
ExecStart=${py_bin} ${SUB_SERVER_SCRIPT}
Restart=always
RestartSec=3s
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload
        systemctl enable tofu-sub >/dev/null 2>&1 || true
        if [[ "${SUB_ENABLED:-1}" == "1" ]]; then
            systemctl restart tofu-sub || { warn "订阅服务启动失败，请检查 journalctl -u tofu-sub -n 30"; return 1; }
        fi
    elif command -v rc-service >/dev/null 2>&1 && [[ -f /sbin/openrc-run ]]; then
        cat > "/etc/init.d/tofu-sub" <<EOF
#!/sbin/openrc-run
description="ToFu Subscription Service"
command="${py_bin}"
command_args="${SUB_SERVER_SCRIPT}"
pidfile="${SUB_FALLBACK_PID_FILE}"
command_background="yes"
EOF
        chmod +x "/etc/init.d/tofu-sub"
        rc-update add tofu-sub default >/dev/null 2>&1 || true
        if [[ "${SUB_ENABLED:-1}" == "1" ]]; then
            rc-service tofu-sub restart >/dev/null 2>&1 || start_sub_fallback_service
        fi
    else
        if [[ "${SUB_ENABLED:-1}" == "1" ]]; then
            start_sub_fallback_service
        fi
    fi
    success "ToFu 订阅服务启动成功（端口: ${SUB_PORT}）！"
}

start_sub_service() {
    if [[ "$SUB_ENABLED" != "1" ]]; then
        info "订阅服务已被手动禁用，跳过启动。"
        return 0
    fi
    info "正在启动 ToFu 订阅服务..."
    if [[ -d /run/systemd/system ]] || pidof systemd >/dev/null 2>&1; then
        systemctl start tofu-sub >/dev/null 2>&1
    elif command -v rc-service >/dev/null 2>&1 && [[ -f /etc/init.d/tofu-sub ]]; then
        rc-service tofu-sub start >/dev/null 2>&1
    else
        start_sub_fallback_service
    fi
}

stop_sub_service() {
    info "正在停止 ToFu 订阅服务..."
    if [[ -d /run/systemd/system ]] || pidof systemd >/dev/null 2>&1; then
        systemctl stop tofu-sub >/dev/null 2>&1
    elif command -v rc-service >/dev/null 2>&1 && [[ -f /etc/init.d/tofu-sub ]]; then
        rc-service tofu-sub stop >/dev/null 2>&1
    fi
    stop_sub_fallback_service
}

restart_sub_service() {
    if [[ "$SUB_ENABLED" != "1" ]]; then
        stop_sub_service
        return 0
    fi
    info "正在重启 ToFu 订阅服务..."
    if [[ -d /run/systemd/system ]] || pidof systemd >/dev/null 2>&1; then
        systemctl restart tofu-sub >/dev/null 2>&1
    elif command -v rc-service >/dev/null 2>&1 && [[ -f /etc/init.d/tofu-sub ]]; then
        rc-service tofu-sub restart >/dev/null 2>&1
    else
        stop_sub_fallback_service
        start_sub_fallback_service
    fi
}

is_sub_fallback_pid() {
    local pid=$1
    [[ "$pid" =~ ^[0-9]+$ ]] || return 1
    local exe_path cmdline
    exe_path=$(readlink -f "/proc/${pid}/exe" 2>/dev/null || echo "")
    [[ "$exe_path" == *python* ]] || return 1
    cmdline=$(tr '\0' ' ' < "/proc/${pid}/cmdline" 2>/dev/null || echo "")
    grep -Fq -- "${SUB_SERVER_SCRIPT}" <<< "$cmdline" || return 1
    ! grep -Fq -- "--print-url" <<< "$cmdline"
}

start_sub_fallback_service() {
    stop_sub_fallback_service
    local py_bin
    py_bin=$(command -v python3 2>/dev/null || echo "/usr/bin/python3")
    nohup "$py_bin" "${SUB_SERVER_SCRIPT}" >/dev/null 2>&1 &
    echo $! > "${SUB_FALLBACK_PID_FILE}"
}

stop_sub_fallback_service() {
    if [[ -f "${SUB_FALLBACK_PID_FILE}" ]]; then
        local pid
        pid=$(cat "${SUB_FALLBACK_PID_FILE}" 2>/dev/null)
        if is_sub_fallback_pid "$pid"; then
            kill -TERM "$pid" 2>/dev/null || true
            sleep 0.5
            kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null || true
        fi
        rm -f "${SUB_FALLBACK_PID_FILE}"
    fi
    local p
    for p in /proc/[0-9]*; do
        local cand=${p##*/}
        if is_sub_fallback_pid "$cand"; then
            kill -TERM "$cand" 2>/dev/null || true
        fi
    done
}

is_sub_service_running() {
    if [[ -d /run/systemd/system ]] || pidof systemd >/dev/null 2>&1; then
        systemctl is-active --quiet tofu-sub 2>/dev/null && return 0
    fi
    if [[ -f "${SUB_FALLBACK_PID_FILE}" ]]; then
        local pid
        pid=$(cat "${SUB_FALLBACK_PID_FILE}" 2>/dev/null)
        if is_sub_fallback_pid "$pid" && kill -0 "$pid" 2>/dev/null; then
            return 0
        fi
    fi
    local p
    for p in /proc/[0-9]*; do
        local cand=${p##*/}
        if is_sub_fallback_pid "$cand"; then
            return 0
        fi
    done
    return 1
}

generate_client_links() {
    if [[ ! -f "${TOFU_SUB_SCRIPT}" ]]; then
        error "缺少订阅服务脚本: ${TOFU_SUB_SCRIPT}"
        return 1
    fi
    local bundle_json parsed
    bundle_json=$(TOFU_DATA_FILE="${DATA_FILE}" python3 "${TOFU_SUB_SCRIPT}" --print-links 2>/dev/null) || {
        error "调用 sub_server.py --print-links 生成节点链接失败！"
        return 1
    }
    parsed=$(python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
lbl = d.get('labels', {})
lnk = d.get('links', {})
for v in [lbl.get('reality',''), lbl.get('hy2',''), lbl.get('xhttp',''), lbl.get('cdn',''),
          lnk.get('reality',''), lnk.get('hy2',''), lnk.get('xhttp',''), lnk.get('cdn','')]:
    print(v)
" <<< "$bundle_json" 2>/dev/null) || { error "解析节点链接输出失败！"; return 1; }

    local -a rows=()
    mapfile -t rows <<< "$parsed"
    local label_reality="${rows[0]:-}"
    local label_hy2="${rows[1]:-}"
    local label_xhttp="${rows[2]:-}"
    local label_cdn="${rows[3]:-}"
    LINK_REALITY="${rows[4]:-}"
    LINK_HY2="${rows[5]:-}"
    LINK_XHTTP="${rows[6]:-}"
    LINK_CDN="${rows[7]:-}"

    resolve_sub_endpoint "readonly"
    local sub_url="${SUB_RESOLVED_URL}"
    cat > "${NODES_TXT}" <<EOF
========================================================================
                      ToFu 节点配置直连与备份
========================================================================
【通用自适应订阅链接】
${sub_url}
【显式格式订阅（可选）】
Clash/Mihomo : ${sub_url}?target=clash   (或 ${sub_url}/clash.yaml)
Base64 链接  : ${sub_url}?target=v2ray   (或 ${sub_url}/nodes.txt)
────────────────────────────────────────────────────────────────────────
【节点1】${label_reality}
${LINK_REALITY}
────────────────────────────────────────────────────────────────────────
【节点2】${label_hy2}
${LINK_HY2}
────────────────────────────────────────────────────────────────────────
【节点3】${label_xhttp}
${LINK_XHTTP}
EOF
    if [[ -n "$LINK_CDN" ]]; then
        cat >> "${NODES_TXT}" <<EOF
────────────────────────────────────────────────────────────────────────
【节点4】${label_cdn}
${LINK_CDN}
EOF
    fi
    echo "========================================================================" >> "${NODES_TXT}"
    chmod 600 "${NODES_TXT}"
}

format_sub_fallback_reason() {
    local reason="$1"
    case "$reason" in
        disabled) echo "用户已手动强制切换为 HTTP 模式" ;;
        self_signed) echo "检测到自签证书，为避免客户端订阅报错，已自动回退 HTTP（可在菜单 3 强制开启）" ;;
        domain_mismatch) echo "当前证书绑定的域名与目标域名不匹配，已自动回退 HTTP" ;;
        expired) echo "当前域名证书已过期，已自动回退 HTTP，请及时续期或重新签发" ;;
        cert_invalid|cert_empty|cert_missing) echo "证书文件异常或缺失，已自动回退 HTTP" ;;
        *) echo "纯 IP 免域名运行" ;;
    esac
}

show_node_info() {
    load_module env
    load_env_data
    if [[ ! -f "${CONFIG_FILE}" || ! -f "${DATA_FILE}" ]]; then
        error "未检测到 ToFu 节点配置，请先运行安装！"
        return 1
    fi

    generate_client_links

    local sub_url="${SUB_RESOLVED_URL}"

    clear
    show_logo
    echo -e "${cyan}========================================================================${plain}"
    if [[ "$1" == "installed" ]]; then
        echo -e "              ${bold}${green}ToFu 节点部署完成！${plain}"
        echo -e "${cyan}========================================================================${plain}"
    fi
    echo -e "                         ${bold}${yellow}ToFu 节点订阅信息${plain}"
    echo -e "${cyan}========================================================================${plain}"
    if [[ "$SUB_RESOLVED_PROTO" == "https" ]]; then
        echo -e "【全平台通用订阅链接】${green}[🔒 HTTPS 加密 · 域名: ${SUB_RESOLVED_DOMAIN}]${plain}\n"
    else
        echo -e "【全平台通用订阅链接】(一键导入全部节点，自动适配各客户端格式)\n"
    fi
    echo -e "  ${bold}${green}${sub_url}${plain}\n"
    if [[ "$SUB_RESOLVED_PROTO" != "https" && "$SUB_RESOLVED_REASON" != "no_domain" && "$SUB_RESOLVED_REASON" != "disabled" ]]; then
        echo -e "  ${yellow}⚠️ HTTPS 未启用原因: $(format_sub_fallback_reason "$SUB_RESOLVED_REASON")${plain}\n"
    fi
    echo -e "【各系统推荐客户端】"
    echo -e "  ├─ Windows : v2rayN、Clash Verge Rev、Karing"
    echo -e "  ├─ macOS   : Clash Verge Rev、Karing"
    echo -e "  ├─ iOS     : Shadowrocket、Karing、V2box、Clash Mi"
    echo -e "  └─ Android : v2rayNG、Karing"
    echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"
    echo -e "【备用：单节点原始链接】(如客户端不支持订阅时使用)"
    echo -e "  ▸ 节点 1 (REALITY 主力节点):"
    echo -e "    ${cyan}${LINK_REALITY}${plain}\n"
    echo -e "  ▸ 节点 2 (Hysteria 2 端口跳跃):"
    echo -e "    ${cyan}${LINK_HY2}${plain}\n"
    echo -e "  ▸ 节点 3 (XHTTP):"
    echo -e "    ${cyan}${LINK_XHTTP}${plain}"
    if [[ -n "$LINK_CDN" ]]; then
        echo -e "\n  ▸ 节点 4 (XHTTP CDN 可换优选IP):"
        echo -e "    ${cyan}${LINK_CDN}${plain}"
    fi
    echo -e "${cyan}========================================================================${plain}"
    echo -e "请选择二维码或订阅操作："
    echo
    echo -e "    ${green}1.${plain} 显示【通用订阅】二维码 (一次导入所有节点)"
    echo
    local qr_label="显示 3 个单节点的二维码"
    [[ -n "$LINK_CDN" ]] && qr_label="显示 4 个单节点的二维码"
    echo -e "    ${green}2.${plain} ${qr_label}"
    echo
    echo -e "    ${green}0.${plain} 返回管理菜单"
    echo -e "${cyan}========================================================================${plain}"
    while true; do
        read -rp "请输入选项 [默认: 1]: " qr_choice
        qr_choice=${qr_choice:-1}
        case "$qr_choice" in
            1)
                show_qr "通用节点自适应订阅" "${sub_url}"
                echo -e "\n按任意键返回管理菜单..."
                read -n 1 -s -r
                return 0
                ;;
            2)
                show_qr "REALITY-VLESS+XTLS-Vision-（主力节点）" "${LINK_REALITY}"
                show_qr "Hysteria 2-（UDP端口跳跃）" "${LINK_HY2}"
                show_qr "XHTTP-VLESS+TLS" "${LINK_XHTTP}"
                if [[ -n "$LINK_CDN" ]]; then
                    show_qr "XHTTP-（CDN可换优选IP）" "${LINK_CDN}"
                fi
                echo -e "\n按任意键返回管理菜单..."
                read -n 1 -s -r
                return 0
                ;;
            0)
                return 0
                ;;
            *)
                warn "输入错误，请输入 0-2 之间的数字！"
                ;;
        esac
    done
}

configure_sub_https_menu() {
    while true; do
        load_env_data
        resolve_sub_endpoint
        clear
        show_logo
        local has_sub_domain=0 has_hy2_domain=0 has_any_cert=0
        [[ -n "${SUB_DOMAIN:-}" ]] && has_sub_domain=1
        [[ "${HY2_MODE:-1}" == "2" && -n "${HY2_DOMAIN:-}" ]] && has_hy2_domain=1
        [[ $has_sub_domain -eq 1 || $has_hy2_domain -eq 1 ]] && has_any_cert=1

        echo -e "${cyan}========================================================================${plain}"
        echo -e "                    ${bold}${yellow}ToFu 订阅 HTTPS 与域名证书设置${plain}"
        echo -e "${cyan}========================================================================${plain}"
        if [[ "$SUB_RESOLVED_PROTO" == "https" ]]; then
            echo -e "  当前订阅协议 : ${green}🔒 HTTPS 已启用 (域名: ${SUB_RESOLVED_DOMAIN})${plain}"
        else
            echo -e "  当前订阅协议 : ${yellow}○ HTTP 基础模式（未加密）${plain}"
        fi
        if [[ $has_sub_domain -eq 1 ]]; then
            echo -e "  当前证书来源 : ${cyan}独立订阅域名 (${SUB_DOMAIN})${plain}"
        elif [[ $has_hy2_domain -eq 1 ]]; then
            echo -e "  当前证书来源 : ${green}第2节点Hysteria 2域名 (${HY2_DOMAIN})${plain}"
        else
            echo -e "  当前证书来源 : ${yellow}无可用域名证书${plain}"
        fi
        echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"
        echo

        local opt_idx=1
        local opt_unbind="" opt_toggle=""
        if [[ $has_sub_domain -eq 1 ]]; then
            echo -e "    ${green}1.${plain} 更换订阅专用域名"
        elif [[ $has_hy2_domain -eq 1 ]]; then
            echo -e "    ${green}1.${plain} 为订阅单独绑定专用域名"
        else
            echo -e "    ${green}1.${plain} 为订阅绑定独立域名并启用 HTTPS"
        fi
        echo

        if [[ $has_sub_domain -eq 1 ]]; then
            opt_idx=$((opt_idx + 1))
            opt_unbind="$opt_idx"
            if [[ $has_hy2_domain -eq 1 ]]; then
                echo -e "    ${green}${opt_idx}.${plain} 解绑独立域名（恢复使用第2节点Hysteria 2域名）"
            else
                echo -e "    ${green}${opt_idx}.${plain} 解绑独立域名（切回 HTTP）"
            fi
            echo
        fi

        if [[ $has_any_cert -eq 1 ]]; then
            opt_idx=$((opt_idx + 1))
            opt_toggle="$opt_idx"
            if [[ "$SUB_RESOLVED_PROTO" == "https" ]]; then
                echo -e "    ${green}${opt_idx}.${plain} 切换为 HTTP 基础模式"
            else
                echo -e "    ${green}${opt_idx}.${plain} 切换为 HTTPS 加密模式"
            fi
            echo
        fi

        echo -e "    ${green}0.${plain} 返回上级菜单"
        echo -e "${cyan}========================================================================${plain}"
        read -rp "请输入操作序号 [0-${opt_idx}]: " tls_opt || return 0
        if [[ "$tls_opt" == "0" ]]; then
            return 0
        elif [[ "$tls_opt" == "1" ]]; then
            local domain
            domain=$(prompt_for_domain "请输入已解析到本 VPS 的订阅域名 (如 sub.example.com，输入 0 返回): ")
            [[ "$domain" == "0" ]] && continue
            load_module cert net; verify_domain_dns_ready "$domain" || continue
            install_acme || { error "acme.sh 准备失败！"; echo -e "\n按任意键返回..."; read -n 1 -s -r || true; continue; }
            local cert_file="${CONFIG_DIR}/certs/sub.crt"
            local key_file="${CONFIG_DIR}/certs/sub.key"
            local sub_reload="if grep -qx 'SUB_ENABLED=1' '${DATA_FILE}' 2>/dev/null; then systemctl restart tofu-sub >/dev/null 2>&1 || (command -v rc-service >/dev/null 2>&1 && rc-service tofu-sub restart >/dev/null 2>&1) || '${TOFU_BIN}' sub-restart >/dev/null 2>&1 || true; fi"
            if issue_ssl_certificate "$domain" "$cert_file" "$key_file" "$sub_reload"; then
                SUB_DOMAIN="$domain"
                SUB_HTTPS="auto"
                save_env_data
                ensure_sub_server_up_to_date
                restart_sub_service
                generate_client_links
                success "订阅专属 HTTPS 证书已部署完成！当前地址: ${SUB_RESOLVED_URL}"
                echo -e "\n按任意键继续..."
                read -n 1 -s -r || true
            else
                warn "证书申请失败，订阅服务保持原状态不变。"
                echo -e "\n按任意键返回..."
                read -n 1 -s -r || true
            fi
        elif [[ -n "$opt_unbind" && "$tls_opt" == "$opt_unbind" ]]; then
            if [[ -f "${CONFIG_DIR}/certs/sub.crt" || -f "${CONFIG_DIR}/certs/sub.key" ]]; then
                local del_sub_cert="n"
                read -rp "确认解绑专用订阅域名并删除 sub.crt / sub.key？[y/N]: " del_sub_cert || continue
                [[ ! "$del_sub_cert" =~ ^[Yy]$ ]] && { info "已取消。"; sleep 1; continue; }
            fi
            SUB_DOMAIN=""
            SUB_HTTPS="auto"
            rm -f "${CONFIG_DIR}/certs/sub.crt" "${CONFIG_DIR}/certs/sub.key"
            save_env_data
            restart_sub_service
            generate_client_links
            if [[ $has_hy2_domain -eq 1 ]]; then
                success "已恢复使用第2节点Hysteria 2域名！当前地址: ${SUB_RESOLVED_URL}"
            else
                success "已解绑独立域名！当前地址: ${SUB_RESOLVED_URL}"
            fi
            sleep 1.5
        elif [[ -n "$opt_toggle" && "$tls_opt" == "$opt_toggle" ]]; then
            if [[ "$SUB_RESOLVED_PROTO" == "https" ]]; then
                SUB_HTTPS="0"
            else
                SUB_HTTPS="auto"
                save_env_data
                resolve_sub_endpoint "readonly"
                if [[ "$SUB_RESOLVED_PROTO" != "https" ]]; then
                    SUB_HTTPS="1"
                fi
            fi
            save_env_data
            ensure_sub_server_up_to_date
            restart_sub_service
            generate_client_links
            success "已切换协议！当前地址: ${SUB_RESOLVED_URL}"
            sleep 1.5
        else
            warn "输入错误，请输入 0-${opt_idx} 之间的序号！"
            sleep 1
        fi
    done
}

configure_node_prefix() {
    clear
    show_logo
    echo -e "${cyan}========================================================================${plain}"
    echo -e "                         ${bold}${yellow}设置节点名前缀${plain}"
    echo -e "${cyan}========================================================================${plain}"
    echo -e "  当前前缀 : ${cyan}${NODE_PREFIX:-未设置}${plain}"
    echo -e "  示例效果 : 输入 ${green}US-LA${plain} 后，节点名将显示为 ${green}US-LA-REALITY-主力节点${plain}"
    echo -e "  说明     : 输入 ${yellow}-${plain} 清除前缀；输入 ${yellow}0${plain} 取消返回"
    echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"
    local input_prefix
    read -rp "请输入节点名前缀 (最多 24 个字符): " input_prefix || { info "已取消修改。"; return 0; }
    [[ "$input_prefix" == "0" ]] && { info "已取消修改。"; sleep 1; return 0; }
    if [[ "$input_prefix" == "-" ]]; then
        NODE_PREFIX=""
    else
        input_prefix=$(sanitize_node_prefix "$input_prefix")
        [[ -z "$input_prefix" ]] && { warn "未输入有效前缀，保持不变。"; sleep 1; return 0; }
        NODE_PREFIX="$input_prefix"
    fi
    save_env_data
    generate_client_links
    restart_sub_service
    if [[ -n "$NODE_PREFIX" ]]; then
        success "节点名前缀已设置为: ${NODE_PREFIX}，客户端更新订阅即可生效。"
    else
        success "节点名前缀已清除，客户端更新订阅即可生效。"
    fi
    sleep 1.2
}

configure_ip_export_mode() {
    clear
    show_logo
    echo -e "${cyan}========================================================================${plain}"
    echo -e "                     ${bold}${yellow}切换节点导出 IP 协议栈${plain}"
    echo -e "${cyan}========================================================================${plain}"
    if [[ -z "$IPV4" && -z "$IPV6" ]]; then
        info "正在重新探测服务器 IPv4 / IPv6 地址..."
        get_public_ip
        save_env_data
    elif [[ -z "$IPV6" ]]; then
        local det_v6=""
        det_v6=$(curl -fs6m2 "https://api64.ipify.org" 2>/dev/null | tr -d '[:space:]' || echo "")
        if validate_ip_literal "$det_v6" "6"; then
            IPV6="$det_v6"
            save_env_data
        fi
    fi
    local mode_label="自动 (默认)"
    [[ "$IP_MODE" == "4" ]] && mode_label="仅 IPv4"
    [[ "$IP_MODE" == "6" ]] && mode_label="仅 IPv6"
    echo -e "  当前导出模式 : ${green}${mode_label}${plain}"
    echo -e "  本机 IPv4    : ${cyan}${IPV4:-无}${plain}"
    echo -e "  本机 IPv6    : ${cyan}${IPV6:-无}${plain}"
    echo -e "  说明         : 仅影响使用 IP 直连的节点（节点 2/4 若已绑定域名则不受影响）"
    echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"
    echo -e "    ${green}1.${plain} 自动 (默认: ${IP:-自动})"
    echo -e "    ${green}2.${plain} 仅使用 IPv4 地址"
    echo -e "    ${green}3.${plain} 仅使用 IPv6 地址"
    echo -e "    ${green}0.${plain} 取消返回"
    echo -e "${cyan}========================================================================${plain}"
    local opt
    read -rp "请输入选项 [0-3]: " opt || return 0
    case "$opt" in
        1) IP_MODE="auto" ;;
        2)
            local det_v4="${IPV4:-}"
            if [[ -z "$det_v4" ]]; then
                det_v4=$(curl -fs4m5 "https://api.ipify.org" 2>/dev/null || curl -fs4m5 "https://icanhazip.com" 2>/dev/null || echo "")
                det_v4=$(printf '%s' "$det_v4" | tr -d '[:space:]')
            fi
            if ! validate_ip_literal "$det_v4" "4"; then
                error "当前 VPS 未检测到可用公网 IPv4 地址，无法切换为仅 IPv4。"
                sleep 1.5
                return 1
            fi
            IPV4="$det_v4"
            IP_MODE="4"
            ;;
        3)
            local det_v6="${IPV6:-}"
            if [[ -z "$det_v6" ]]; then
                det_v6=$(curl -fs6m5 "https://api64.ipify.org" 2>/dev/null || curl -fs6m5 "https://icanhazip.com" 2>/dev/null || echo "")
                det_v6=$(printf '%s' "$det_v6" | tr -d '[:space:]')
            fi
            if ! validate_ip_literal "$det_v6" "6"; then
                error "当前 VPS 未检测到可用公网 IPv6 地址，无法切换为仅 IPv6。"
                sleep 1.5
                return 1
            fi
            IPV6="$det_v6"
            IP_MODE="6"
            ;;
        0) return 0 ;;
        *) warn "输入无效！"; sleep 1; return 0 ;;
    esac
    save_env_data
    generate_client_links
    restart_sub_service
    resolve_sub_endpoint "readonly"
    local exported_ip=""
    if [[ "$IP_MODE" == "4" ]]; then
        exported_ip="${IPV4:-$IP}"
    elif [[ "$IP_MODE" == "6" ]]; then
        exported_ip="${IPV6:-$IP}"
    else
        exported_ip="${IP:-${IPV4:-$IPV6}}"
    fi
    success "导出 IP 模式已更新为: ${IP_MODE}（当前导出 IP: ${exported_ip:-未知}），客户端更新订阅即可生效。"
    sleep 1.2
}

subscription_management_menu() {
    load_module env
    while true; do
        load_env_data
        resolve_sub_endpoint
        local sub_base="${SUB_RESOLVED_URL}"
        local is_run="未运行"
        local status_color="${red}"
        if is_sub_service_running; then
            is_run="运行中"
            status_color="${green}"
        fi
        local ip_mode_desc="自动 (默认)"
        [[ "$IP_MODE" == "4" ]] && ip_mode_desc="仅 IPv4"
        [[ "$IP_MODE" == "6" ]] && ip_mode_desc="仅 IPv6"

        clear
        show_logo
        echo -e "${cyan}========================================================================${plain}"
        echo -e "                         ${bold}${yellow}ToFu 设置管理${plain}"
        echo -e "${cyan}========================================================================${plain}"
        echo -e "  当前订阅状态 : ${status_color}● ${is_run}${plain}"
        if [[ "$SUB_RESOLVED_PROTO" == "https" ]]; then
            echo -e "  当前传输协议 : ${green}🔒 HTTPS 加密 (域名: ${SUB_RESOLVED_DOMAIN})${plain}"
        else
            echo -e "  当前传输协议 : ${yellow}○ HTTP 基础模式（未加密）${plain}"
        fi
        echo -e "  当前监听端口 : ${cyan}${SUB_PORT}${plain}"
        local masked_token="${SUB_TOKEN}"
        if [[ ${#SUB_TOKEN} -ge 8 ]]; then
            masked_token="${SUB_TOKEN:0:4}****${SUB_TOKEN: -4}"
        fi
        echo -e "  当前安全密钥 : ${cyan}${masked_token}${plain}"
        echo -e "  节点名前缀   : ${cyan}${NODE_PREFIX:-未设置}${plain}  |  导出 IP 栈 : ${cyan}${ip_mode_desc}${plain}"
        echo -e "  完整订阅地址 : ${bold}${green}${sub_base}${plain}"
        echo -e "  显式格式参数 : ${cyan}?target=clash | v2ray  (或后缀 /clash.yaml)${plain}"
        echo -e "  完整分流模板 : ${cyan}Clash 默认含防泄漏 DNS+CN直连${plain}"
        echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"
        echo
        echo -e "    ${green}1.${plain} 一键重置订阅密钥 Token"
        echo
        echo -e "    ${green}2.${plain} 节点端口修改"
        echo
        local toggle_action="停止"
        [[ "$SUB_ENABLED" != "1" ]] && toggle_action="开启"
        echo -e "    ${green}3.${plain} ${toggle_action}订阅服务"
        echo
        echo -e "    ${green}4.${plain} 订阅 HTTPS 与域名证书设置"
        echo
        echo -e "    ${green}5.${plain} 设置节点名前缀"
        echo
        echo -e "    ${green}6.${plain} 节点切换IPv4或IPv6"
        echo
        echo -e "    ${green}7.${plain} 节点 3 (XHTTP) 证书切换"
        echo
        echo -e "    ${green}0.${plain} 返回上级菜单"
        echo -e "${cyan}========================================================================${plain}"
        read -rp "请输入操作序号 [0-7]: " sub_opt || return 0
        case "$sub_opt" in
            1) reset_sub_token ;;
            2) load_module port && node_port_management_menu ;;
            3) toggle_sub_service ;;
            4) configure_sub_https_menu ;;
            5) configure_node_prefix ;;
            6) configure_ip_export_mode ;;
            7) configure_xhttp_cert_menu ;;
            0)
                return 0
                ;;
            *)
                warn "输入错误，请输入 0-7 之间的操作序号！"
                sleep 1
                ;;
        esac
    done
}

configure_xhttp_cert_menu() {
    load_module env cert xray service
    while true; do
        clear
        show_logo
        local hy2_crt="${CONFIG_DIR}/certs/hy2.crt"
        local hy2_key="${CONFIG_DIR}/certs/hy2.key"
        local has_hy2_cert=0
        [[ "$HY2_MODE" == "2" && -n "$HY2_DOMAIN" && -f "$hy2_crt" && -f "$hy2_key" ]] && has_hy2_cert=1
        local cur_desc="自签证书 (ecc.crt + SHA256 指纹)"
        if [[ "${XHTTP_REUSE_HY2_CERT:-0}" == "1" && $has_hy2_cert -eq 1 ]]; then
            cur_desc="复用节点 2 域名证书 (${HY2_DOMAIN})"
        fi
        echo -e "${cyan}========================================================================${plain}"
        echo -e "                     ${bold}${yellow}节点 3 (XHTTP) 证书切换${plain}"
        echo -e "${cyan}========================================================================${plain}"
        echo -e "  当前证书模式 : ${green}${cur_desc}${plain}"
        if [[ $has_hy2_cert -eq 1 ]]; then
            echo -e "  可用域名证书 : ${cyan}${HY2_DOMAIN}${plain}"
        else
            echo -e "  可用域名证书 : ${yellow}未配置 (节点 2 当前为无域名模式或缺失 hy2.crt)${plain}"
        fi
        echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"
        echo -e "    ${green}1.${plain} 复用节点 2 (Hy2) 域名证书【推荐】"
        echo
        echo -e "    ${green}2.${plain} 使用自签证书 (ecc.crt + SHA256 指纹)"
        echo
        echo -e "    ${green}0.${plain} 返回上级菜单"
        echo -e "${cyan}========================================================================${plain}"
        local c_opt
        read -rp "请输入操作序号 [0-2]: " c_opt || return 0
        case "$c_opt" in
            1)
                if [[ $has_hy2_cert -ne 1 ]]; then
                    warn "当前未检测到节点 2 (Hy2) 的域名证书，无法复用！请先在重新部署或证书配置中为节点 2 绑定域名。"
                    sleep 2
                    continue
                fi
                XHTTP_REUSE_HY2_CERT="1"
                ;;
            2)
                XHTTP_REUSE_HY2_CERT="0"
                ;;
            0)
                return 0
                ;;
            *)
                warn "输入无效，请输入 0-2！"
                sleep 1
                continue
                ;;
        esac
        save_env_data || return 1
        generate_server_config || return 1
        restart_service
        generate_client_links
        restart_sub_service
        success "节点 3 (XHTTP) 证书模式已切换，请更新客户端订阅！"
        sleep 1.5
        return 0
    done
}

reset_sub_token() {
    local confirm
    while true; do
        read -rp "确认重新生成订阅密钥 Token？旧链接将立即失效！[Y/n]: " confirm
        case "$confirm" in
            ""|[yY]|[yY][eE][sS])
                SUB_TOKEN=$(python3 -c "import secrets; print(secrets.token_hex(16))" 2>/dev/null || od -vN 16 -An -tx1 /dev/urandom | tr -d ' \n')
                save_env_data
                generate_client_links
                restart_sub_service
                success "订阅密钥 Token 已重置为: ${SUB_TOKEN}"
                echo -e "\n按任意键返回订阅设置..."
                read -n 1 -s -r
                return 0
                ;;
            [nN]|[nN][oO])
                info "已取消重置。"
                sleep 1
                return 0
                ;;
            *)
                warn "输入无效，请输入 y 确认重置，或输入 n 取消！"
                ;;
        esac
    done
}

change_sub_port() {
    load_module net env
    clear
    show_logo
    echo -e "${cyan}========================================================================${plain}"
    echo -e "                       ${bold}${yellow}修改订阅服务监听端口${plain}"
    echo -e "${cyan}========================================================================${plain}"
    echo -e "当前订阅端口 : ${cyan}${SUB_PORT}${plain}"
    echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"
    echo -e "    ${green}1.${plain} 重新随机生成高位端口 (50001-60000)"
    echo
    echo -e "    ${green}2.${plain} 手动自定义输入端口 (1024-65535)"
    echo
    echo -e "    ${green}0.${plain} 取消返回"
    echo -e "${cyan}========================================================================${plain}"
    local p_choice new_sub_port=""
    while true; do
        read -rp "请选择模式 [默认: 1]: " p_choice
        p_choice=${p_choice:-1}
        case "$p_choice" in
            1)
                new_sub_port=$(find_free_sub_port)
                info "已随机选定可用端口: ${new_sub_port}"
                break
                ;;
            2)
                while true; do
                    read -rp "请输入自定义订阅端口 (1024-65535，按 0 取消): " custom_p || return 0
                    custom_p=$(echo "$custom_p" | tr -d '[:space:]')
                    [[ "$custom_p" == "0" ]] && return 0
                    if [[ "$custom_p" =~ ^0*([1-9][0-9]{0,4})$ ]] && (( 10#${BASH_REMATCH[1]} >= 1024 && 10#${BASH_REMATCH[1]} <= 65535 )); then
                        custom_p=$((10#${BASH_REMATCH[1]}))
                        if (( custom_p == SUB_PORT )); then
                            info "输入的端口与当前端口相同，无需修改。"
                            return 0
                        fi
                        if [[ "${PORT_REALITY:-}" =~ ^[0-9]+$ ]] && (( custom_p == 10#$PORT_REALITY )); then
                            warn "端口 ${custom_p} 已被【节点 1 (REALITY)】占用，请换用其他端口！"
                        elif [[ "${PORT_HY2:-}" =~ ^[0-9]+$ ]] && (( custom_p == 10#$PORT_HY2 )); then
                            warn "端口 ${custom_p} 已被【节点 2 (Hysteria 2)】占用，请换用其他端口！"
                        elif [[ "${PORT_XHTTP:-}" =~ ^[0-9]+$ ]] && (( custom_p == 10#$PORT_XHTTP )); then
                            warn "端口 ${custom_p} 已被【节点 3 (XHTTP)】占用，请换用其他端口！"
                        elif [[ -n "${CF_CDN_DOMAIN:-}" && "${CF_CDN_PORT:-}" =~ ^[0-9]+$ ]] && (( custom_p == 10#$CF_CDN_PORT )); then
                            warn "端口 ${custom_p} 已被【节点 4 (CF-CDN-XHTTP)】占用，请换用其他端口！"
                        elif check_port_occupied "$custom_p" "tcp"; then
                            warn "端口 ${custom_p} 已被系统其他进程占用，请换用其他端口！"
                        else
                            new_sub_port="$custom_p"
                            break
                        fi
                    else
                        warn "端口无效，请输入 1024-65535 之间的有效端口！"
                    fi
                done
                break
                ;;
            0)
                return 0
                ;;
            *)
                warn "输入错误，请输入 0-2 之间的选项！"
                ;;
        esac
    done

    if [[ -n "$new_sub_port" ]]; then
        info "正在更新防火墙规则..."
        iptables -D INPUT -p tcp --dport "$SUB_PORT" -j ACCEPT 2>/dev/null || true
        ip6tables -D INPUT -p tcp --dport "$SUB_PORT" -j ACCEPT 2>/dev/null || true
        if command -v ufw >/dev/null 2>&1 && LC_ALL=C ufw status 2>/dev/null | grep -qw "active"; then
            ufw delete allow "${SUB_PORT}/tcp" >/dev/null 2>&1 || true
        fi
        if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
            firewall-cmd --permanent --remove-port="${SUB_PORT}/tcp" >/dev/null 2>&1 || true
        fi

        iptables -I INPUT -p tcp --dport "$new_sub_port" -j ACCEPT 2>/dev/null || true
        ip6tables -I INPUT -p tcp --dport "$new_sub_port" -j ACCEPT 2>/dev/null || true
        if command -v ufw >/dev/null 2>&1 && LC_ALL=C ufw status 2>/dev/null | grep -qw "active"; then
            ufw allow "${new_sub_port}/tcp" >/dev/null 2>&1 || true
        fi
        if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
            firewall-cmd --permanent --add-port="${new_sub_port}/tcp" >/dev/null 2>&1 || true
            firewall-cmd --reload >/dev/null 2>&1 || true
        fi

        SUB_PORT="$new_sub_port"
        save_env_data
        generate_client_links
        restart_sub_service
        success "订阅监听端口已成功修改为: ${SUB_PORT}"
        echo -e "${yellow}⚠️ 提示：如您的 VPS 开启了云厂商安全组，请务必在云控制台放行 TCP 端口 ${SUB_PORT}！${plain}"
        echo -e "\n按任意键返回订阅设置..."
        read -n 1 -s -r
    fi
}

toggle_sub_service() {
    local confirm
    if [[ "$SUB_ENABLED" == "1" ]]; then
        while true; do
            read -rp "确认停止订阅服务？客户端将无法获取节点更新！[Y/n]: " confirm
            case "$confirm" in
                ""|[yY]|[yY][eE][sS])
                    SUB_ENABLED=0
                    save_env_data
                    stop_sub_service
                    success "订阅服务已成功停止。"
                    sleep 1.5
                    return 0
                    ;;
                [nN]|[nN][oO])
                    info "操作已取消。"
                    sleep 1
                    return 0
                    ;;
                *)
                    warn "输入无效，请输入 y 确认停止，或输入 n 取消！"
                    ;;
            esac
        done
    else
        while true; do
            read -rp "确认开启订阅服务？[Y/n]: " confirm
            case "$confirm" in
                ""|[yY]|[yY][eE][sS])
                    SUB_ENABLED=1
                    save_env_data
                    start_sub_service
                    success "订阅服务已成功开启！"
                    sleep 1.5
                    return 0
                    ;;
                [nN]|[nN][oO])
                    info "操作已取消。"
                    sleep 1
                    return 0
                    ;;
                *)
                    warn "输入无效，请输入 y 确认开启，或输入 n 取消！"
                    ;;
            esac
        done
    fi
}

show_qr() {
    local title=$1
    local link=$2
    echo -e "\n${green}=== ${title} ===${plain}"
    if command -v qrencode >/dev/null 2>&1; then
        qrencode -t ANSIUTF8 "${link}"
    else
        warn "未检测到 qrencode 组件，无法在终端渲染二维码。"
    fi
}
