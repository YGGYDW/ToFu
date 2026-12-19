# ToFu Interactive Main Menu (Lazy-loads feature modules on demand)

main_menu() {
    load_module env doctor xray update
    while true; do
        load_env_data
        clear
        show_logo
        show_dashboard_panel
        echo -e " ✅ 随时在终端输入 ${green}tofu${plain} 即可唤醒本管理菜单"
        echo -e "${cyan}------------------------------------------------------------------------${plain}"
        echo
        echo -e "    ${green}1.${plain} 查看节点信息"
        echo
        echo -e "    ${green}2.${plain} 设置 CDN + WARP"
        echo
        echo -e "    ${green}3.${plain} 设置管理"
        echo
        echo -e "    ${green}4.${plain} 重启 ToFu 服务"
        echo
        echo -e "    ${green}5.${plain} 停止 ToFu 服务"
        echo
        echo -e "    ${green}6.${plain} 重新部署节点"
        echo
        echo -e "    ${green}7.${plain} 卸载 ToFu 组件"
        echo
        local tofu_update_flag
        tofu_update_flag=$(check_tofu_update_status)
        if [[ "$tofu_update_flag" == "1" ]]; then
            echo -e "    ${green}8.${plain} 更新 ToFu 脚本 ${yellow}【有更新】${plain}"
        else
            echo -e "    ${green}8.${plain} 更新 ToFu 脚本"
        fi
        echo
        local update_flag
        update_flag=$(check_xray_update_status)
        if [[ "$update_flag" == "1" ]]; then
            echo -e "    ${green}9.${plain} 升级 Xray 或更换 Xray 内核版本 ${yellow}【有更新】${plain}"
        else
            echo -e "    ${green}9.${plain} 升级 Xray 或更换 Xray 内核版本"
        fi
        echo
        echo -e "    ${green}0.${plain} 退出菜单"
        echo
        echo -e "${cyan}------------------------------------------------------------------------${plain}"
        local choice
        read -rp "请输入操作序号 [0-9]: " choice || exit 0
        case "$choice" in
            1) load_module sub && show_node_info ;;
            2) load_module cdn && cloudflare_cdn_menu ;;
            3) load_module sub && subscription_management_menu ;;
            4) load_module service && restart_service; sleep 1 ;;
            5) load_module service && stop_service; sleep 1 ;;
            6)
                load_module deploy
                local confirm_reinstall
                while true; do
                    read -rp "确定要重新部署节点吗（取消或失败会自动恢复原配置）？[Y/n]: " confirm_reinstall || break
                    case "${confirm_reinstall:-y}" in
                        [yY]|[yY][eE][sS])
                            local reinstall_bak=""
                            reinstall_bak=$(mktemp -d "${CONFIG_DIR}/reinstall_bak.XXXXXX" 2>/dev/null || mktemp -d)
                            local bf
                            for bf in "${CONFIG_FILE}" "${DATA_FILE}" "${NODES_TXT}" "${WARP_WG_FILE}" \
                                "${CONFIG_DIR}/certs/sub.crt" "${CONFIG_DIR}/certs/sub.key" \
                                "${CONFIG_DIR}/certs/hy2.crt" "${CONFIG_DIR}/certs/hy2.key" \
                                "${CONFIG_DIR}/certs/ecc.crt" "${CONFIG_DIR}/certs/ecc.key"; do
                                if [[ -f "$bf" ]]; then
                                    mkdir -p "${reinstall_bak}$(dirname "$bf")" 2>/dev/null || true
                                    cp -p "$bf" "${reinstall_bak}${bf}" 2>/dev/null || true
                                fi
                            done
                            clean_wipe_for_reinstall
                            if install_all; then
                                rm -rf "$reinstall_bak"
                            else
                                warn "重新部署未完成或已取消，正在恢复原有配置与服务..."
                                for bf in "${CONFIG_FILE}" "${DATA_FILE}" "${NODES_TXT}" "${WARP_WG_FILE}" \
                                    "${CONFIG_DIR}/certs/sub.crt" "${CONFIG_DIR}/certs/sub.key" \
                                    "${CONFIG_DIR}/certs/hy2.crt" "${CONFIG_DIR}/certs/hy2.key" \
                                    "${CONFIG_DIR}/certs/ecc.crt" "${CONFIG_DIR}/certs/ecc.key"; do
                                    [[ -f "${reinstall_bak}${bf}" ]] && cp -p "${reinstall_bak}${bf}" "$bf" 2>/dev/null || true
                                done
                                rm -rf "$reinstall_bak"
                                load_env_data
                                if [[ -f "${CONFIG_FILE}" ]]; then
                                    [[ -f "${IPTABLES_SCRIPT}" ]] && /bin/bash "${IPTABLES_SCRIPT}" apply "${PORT_HY2}" "${PORT_HOP_PORTS}" >/dev/null 2>&1 || true
                                    restart_service || true
                                fi
                                sleep 1.5
                            fi
                            break
                            ;;
                        [nN]|[nN][oO]) info "已取消重新部署。"; sleep 1; break ;;
                        *) warn "输入无效，请输入 y 确认重新部署，或输入 n 取消！" ;;
                    esac
                done
                ;;
            7) load_module deploy && uninstall_all ;;
            8) self_update_tofu "menu" ;;
            9) xray_kernel_management_menu ;;
            0)
                echo -e "\n✅ 感谢使用 ToFu！随时在终端输入 ${green}tofu${plain} 即可再次唤出管理菜单。\n"
                exit 0
                ;;
            *) error "输入错误，请重新选择！"; sleep 1 ;;
        esac
    done
}
