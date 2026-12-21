# ToFu ACME SSL Certificate Management, Manual Import & Expiry Reporting

install_acme() {
    if ! command -v socat >/dev/null 2>&1; then
        info "正在安装 acme 依赖组件 (socat)..."
        if [[ "${PKG_MANAGER}" == "apt-get" ]]; then
            apt-get install -y socat >/dev/null 2>&1 || true
        elif [[ "${PKG_MANAGER}" == "yum" ]]; then
            yum install -y socat >/dev/null 2>&1 || true
        elif [[ "${PKG_MANAGER}" == "apk" ]]; then
            apk add --no-cache socat >/dev/null 2>&1 || true
        fi
    fi
    if [[ -x "$HOME/.acme.sh/acme.sh" ]]; then
        return 0
    fi
    info "正在安装 acme.sh 证书申请工具..."
    local acme_version="3.1.8"
    local acme_sha256="86aaff8ad8b4fd1c93a3fd376d2f7a90640d904fd84ccb28fdb60bdd72a1a3a7"
    local acme_archive acme_tmpdir actual_sha acme_source
    acme_archive=$(mktemp) || { error "无法创建 acme.sh 下载文件！"; return 1; }
    acme_tmpdir=$(mktemp -d) || { rm -f "$acme_archive"; error "无法创建 acme.sh 临时目录！"; return 1; }

    if ! curl -fLsS --connect-timeout 10 --max-time 60 \
        "https://github.com/acmesh-official/acme.sh/archive/refs/tags/${acme_version}.tar.gz" \
        -o "$acme_archive" 2>/dev/null || [[ ! -s "$acme_archive" ]]; then
        if ! wget -qO "$acme_archive" -T 60 \
            "https://github.com/acmesh-official/acme.sh/archive/refs/tags/${acme_version}.tar.gz" 2>/dev/null || \
            [[ ! -s "$acme_archive" ]]; then
            rm -f "$acme_archive"
            rm -rf "$acme_tmpdir"
            error "acme.sh 官方归档下载失败！"
            return 1
        fi
    fi

    actual_sha=$(sha256sum "$acme_archive" 2>/dev/null | awk '{print $1}')
    if [[ "${actual_sha,,}" != "$acme_sha256" ]]; then
        rm -f "$acme_archive"
        rm -rf "$acme_tmpdir"
        error "acme.sh 官方归档 SHA-256 校验失败；已停止安装。"
        return 1
    fi

    if ! tar -xzf "$acme_archive" -C "$acme_tmpdir" 2>/dev/null; then
        rm -f "$acme_archive"
        rm -rf "$acme_tmpdir"
        error "acme.sh 官方归档解压失败！"
        return 1
    fi
    acme_source="${acme_tmpdir}/acme.sh-${acme_version}/acme.sh"
    local acme_inst_log="${acme_tmpdir}/install.log"
    local -a acme_inst_args=(--install --home "$HOME/.acme.sh")
    if ! command -v crontab >/dev/null 2>&1; then
        acme_inst_args+=(--nocron)
    fi
    if [[ ! -f "$acme_source" ]] || ! ( cd "${acme_tmpdir}/acme.sh-${acme_version}" && sh "./acme.sh" "${acme_inst_args[@]}" ) >"$acme_inst_log" 2>&1; then
        error "acme.sh 固定版本安装失败！"
        if [[ -s "$acme_inst_log" ]]; then
            tail -n 6 "$acme_inst_log" >&2
        fi
        rm -f "$acme_archive"
        rm -rf "$acme_tmpdir"
        return 1
    fi
    rm -f "$acme_archive"
    rm -rf "$acme_tmpdir"
    if [[ -x "$HOME/.acme.sh/acme.sh" ]]; then
        success "acme.sh 安装就绪！"
        return 0
    fi
    error "acme.sh 安装失败，请检查网络连接！"
    return 1
}

extract_acme_error_reason() {
    local log_file=$1
    [[ -s "$log_file" ]] || { echo "未知验证异常"; return 0; }
    if grep -qi "too many certificates already issued" "$log_file"; then
        echo "触发官方防滥用风控：该域名在 7 天内申请已达 5 次上限！"
    elif grep -qi "too many failed authorizations" "$log_file"; then
        echo "1 小时内验证失败超过 5 次，触发官方防暴力验证风控（请稍后再试）"
    elif grep -qiE "Timeout during connect|Connection timed out" "$log_file"; then
        echo "连接 80 端口超时（请检查域名 AAAA/IPv6 解析或云厂商防火墙 80 端口放行）"
    elif grep -qi "Connection refused" "$log_file"; then
        echo "80 端口连接被拒绝（请检查 80 端口是否被其他进程占用）"
    elif grep -qi "CAA record" "$log_file"; then
        echo "域名的 CAA 记录限制了该机构的证书签发"
    elif grep -qiE "NXDOMAIN|SERVFAIL" "$log_file"; then
        echo "DNS 解析失败，未检测到该域名的公网 A/AAAA 记录"
    else
        local raw_err
        raw_err=$(grep -Ei 'error|failed|invalid' "$log_file" | tail -n 1 | tr -d '\r\n' | head -c 80)
        echo "${raw_err:-验证握手未通过}"
    fi
}

issue_ssl_certificate() {
    load_module env
    local domain=$1
    local cert_file=$2
    local key_file=$3
    local reload_cmd=${4:-"/usr/local/bin/tofu restart >/dev/null 2>&1 || systemctl restart tofu tofu-sub >/dev/null 2>&1 || true"}
    local acme_bin="$HOME/.acme.sh/acme.sh"

    [[ -x "$acme_bin" ]] || return 1

    local existing_cert="$HOME/.acme.sh/${domain}_ecc/fullchain.cer"
    local existing_key="$HOME/.acme.sh/${domain}_ecc/${domain}.key"
    local ecc_flag="--ecc"
    if [[ ! -f "$existing_cert" ]]; then
        existing_cert="$HOME/.acme.sh/${domain}/fullchain.cer"
        existing_key="$HOME/.acme.sh/${domain}/${domain}.key"
        ecc_flag=""
    fi
    if [[ -f "$existing_cert" && -f "$existing_key" ]]; then
        if openssl x509 -checkend 86400 -noout -in "$existing_cert" >/dev/null 2>&1; then
            info "检测到本地已有该域名有效证书，正在直接复用安装..."
            mkdir -p "$(dirname "$cert_file")"
            if ! "$acme_bin" --install-cert -d "$domain" ${ecc_flag} \
                --fullchain-file "$cert_file" \
                --key-file "$key_file" \
                --reloadcmd "$reload_cmd" >/dev/null 2>&1; then
                cp -f "$existing_cert" "$cert_file" || { error "复制已有证书失败！"; return 1; }
                cp -f "$existing_key" "$key_file" || { error "复制已有私钥失败！"; return 1; }
            fi
            if [[ ! -s "$cert_file" || ! -s "$key_file" ]]; then
                error "证书或私钥文件为空，复用失败！"
                return 1
            fi
            chmod 644 "$cert_file"
            chmod 600 "$key_file"
            success "已成功复用本地有效 SSL 证书，无需重复申请！"
            return 0
        fi
    fi

    # 预检提示：探测域名是否存在 AAAA (IPv6) 解析但本地缺乏 IPv6 外网联通
    local dom_has_aaaa=0
    if python3 -c "import socket, sys; sys.exit(0 if socket.getaddrinfo(sys.argv[1], None, socket.AF_INET6) else 1)" "$domain" 2>/dev/null; then
        dom_has_aaaa=1
    fi
    if [[ $dom_has_aaaa -eq 1 ]]; then
        local local_has_v6=0
        if [[ "$IP" =~ : ]] || ip -6 route get 2001:4860:4860::8888 >/dev/null 2>&1; then
            local_has_v6=1
        fi
        if [[ $local_has_v6 -eq 0 ]]; then
            warn "【预检提示】检测到域名 [${domain}] 解析了 AAAA (IPv6) 地址，但当前 VPS 缺乏公网 IPv6 联通！"
            warn "Let's Encrypt 强制走 IPv6 可能会导致超时，若受阻脚本将自动无缝切换 ZeroSSL IPv4 签发。"
            sleep 1.2
        fi
    fi

    iptables -C INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null || iptables -I INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null || true
    ip6tables -C INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null || ip6tables -I INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null || true
    if command -v ufw >/dev/null 2>&1 && LC_ALL=C ufw status 2>/dev/null | grep -qw "active"; then
        ufw allow 80/tcp >/dev/null 2>&1 || true
    fi
    if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --add-port=80/tcp >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi

    local p80_listening=0
    if command -v ss >/dev/null 2>&1; then
        ss -tln 2>/dev/null | awk 'NR>1 && $4 ~ /:80$/ {f=1} END{exit !f}' && p80_listening=1
    elif command -v netstat >/dev/null 2>&1; then
        netstat -tln 2>/dev/null | awk 'NR>2 && $4 ~ /:80$/ {f=1} END{exit !f}' && p80_listening=1
    fi
    if [[ $p80_listening -eq 1 ]]; then
        local p80_occ_proc=""
        if command -v ss >/dev/null 2>&1; then
            p80_occ_proc=$(ss -tlnp 2>/dev/null | awk 'NR>1 && $4 ~ /:80$/ {print; exit}' | sed -nE 's/.*users:\(\("([^"]+)".*/\1/p' 2>/dev/null)
        fi
        if [[ -z "$p80_occ_proc" ]] && command -v lsof >/dev/null 2>&1; then
            p80_occ_proc=$(lsof -iTCP:80 -sTCP:LISTEN -t 2>/dev/null | head -n 1 | xargs -r ps -o comm= 2>/dev/null)
        fi
        warn "检测到 TCP 80 端口已被进程 [${p80_occ_proc:-未知}] 占用！"
        warn "申请证书需要临时独占 80 端口以完成 HTTP-01 验证。"
        if ! command -v fuser >/dev/null 2>&1 && ! command -v lsof >/dev/null 2>&1; then
            error "系统缺少 fuser 和 lsof，请手动释放 TCP 80 端口后重试。"
            return 1
        fi
        local release_80
        read -rp "是否允许终止该占用进程以继续申请证书？[y/N]: " release_80 || release_80="n"
        case "${release_80:-n}" in
            [yY]|[yY][eE][sS])
                if command -v fuser >/dev/null 2>&1; then
                    fuser -k 80/tcp >/dev/null 2>&1 || true
                elif command -v lsof >/dev/null 2>&1; then
                    local p80_pids
                    p80_pids=$(lsof -ti:80 2>/dev/null)
                    [[ -n "$p80_pids" ]] && kill -9 $p80_pids 2>/dev/null || true
                fi
                sleep 1
                ;;
            *)
                error "用户已取消释放 80 端口，证书申请终止。"
                return 1
                ;;
        esac
    fi

    local acme_email="${ACME_EMAIL:-}"
    if [[ -z "$acme_email" ]]; then
        echo -e "\n${cyan}【SSL 证书管理员通知邮箱设置】${plain}"
        echo -e "说明: 邮箱仅用于 Let's Encrypt / ZeroSSL 发送证书到期预警与安全通告，不公开。"
        read -rp "请输入接收证书通知的邮箱 [直接回车默认: admin@${domain}]: " acme_email
        acme_email=$(echo "$acme_email" | tr -d '[:space:]')
        if [[ -z "$acme_email" || ! "$acme_email" =~ ^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$ ]]; then
            acme_email="admin@${domain}"
            info "已采用合规的本域回退邮箱: ${acme_email}"
        fi
        ACME_EMAIL="$acme_email"
        save_env_data
    fi

    mkdir -p "$(dirname "$cert_file")"
    local issue_log
    issue_log=$(mktemp) || { error "无法创建临时日志文件！"; return 1; }
    trap 'rm -f "$issue_log"' RETURN

    local timeout_cmd=""
    if command -v timeout >/dev/null 2>&1; then
        timeout_cmd="timeout 90s"
    fi

    # 智能双向 CA 记忆与快速轮换
    local primary_ca="${ACME_PREFERRED_CA:-letsencrypt}"
    local backup_ca="zerossl"
    [[ "$primary_ca" == "zerossl" ]] && backup_ca="letsencrypt"

    info "正在通过 ${primary_ca} 申请 SSL 证书..."
    "$acme_bin" --register-account -m "$acme_email" --server "$primary_ca" >/dev/null 2>&1 || true
    if $timeout_cmd "$acme_bin" --issue -d "$domain" --standalone -k ec-256 --server "$primary_ca" --force >"$issue_log" 2>&1; then
        if "$acme_bin" --install-cert -d "$domain" --ecc \
            --fullchain-file "$cert_file" \
            --key-file "$key_file" \
            --reloadcmd "$reload_cmd" >/dev/null 2>&1 && [[ -s "$cert_file" && -s "$key_file" ]]; then
            chmod 644 "$cert_file"
            chmod 600 "$key_file"
            ACME_PREFERRED_CA="$primary_ca"
            save_env_data
            rm -f "$issue_log"
            trap - RETURN
            return 0
        fi
        warn "${primary_ca} 签发成功但安装证书文件失败，正在尝试备用 CA..."
    fi

    # 提取首选 CA 失败原因并切换备用 CA
    local primary_fail_reason
    primary_fail_reason=$(extract_acme_error_reason "$issue_log")
    warn "${primary_ca} 申请未通过 [原因: ${primary_fail_reason}]"
    info "正在切换 ${backup_ca} 备用 CA 重新申请 (最多等待 90 秒)..."

    "$acme_bin" --register-account -m "$acme_email" --server "$backup_ca" >/dev/null 2>&1 || true
    if $timeout_cmd "$acme_bin" --issue -d "$domain" --standalone -k ec-256 --server "$backup_ca" --force >>"$issue_log" 2>&1; then
        if "$acme_bin" --install-cert -d "$domain" --ecc \
            --fullchain-file "$cert_file" \
            --key-file "$key_file" \
            --reloadcmd "$reload_cmd" >/dev/null 2>&1 && [[ -s "$cert_file" && -s "$key_file" ]]; then
            chmod 644 "$cert_file"
            chmod 600 "$key_file"
            ACME_PREFERRED_CA="$backup_ca"
            save_env_data
            rm -f "$issue_log"
            trap - RETURN
            return 0
        fi
        warn "${backup_ca} 签发成功但安装证书文件失败。"
    fi

    echo -e "${yellow}--- ACME 申请失败诊断输出 ---${plain}"
    tail -n 8 "$issue_log" 2>/dev/null
    echo -e "${yellow}----------------------------${plain}"
    rm -f "$issue_log"
    trap - RETURN
    return 1
}

prompt_for_domain() {
    local prompt_msg=${1:-"请输入绑定的域名 (如 example.com，输入 0 返回): "}
    local dom confirm_dom
    while true; do
        read -rp "$prompt_msg" dom
        [[ "$dom" == "0" ]] && { echo "0"; return 0; }
        dom=${dom,,}
        if ! [[ "$dom" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]; then
            warn "域名格式无效，请重新输入！" >&2
            continue
        fi
        local confirmed=false
        while true; do
            read -rp "您输入的域名是: ${dom}，确认是否正确？[Y/n]: " confirm_dom
            case "${confirm_dom:-y}" in
                [yY]|[yY][eE][sS]) confirmed=true; break ;;
                [nN]|[nN][oO]) confirmed=false; break ;;
                *) warn "输入无效，请输入 y 确认，或输入 n 取消并重新输入！" >&2 ;;
            esac
        done
        if [[ "$confirmed" == true ]]; then
            echo "$dom"
            return 0
        else
            warn "已取消，请重新输入！" >&2
        fi
    done
}

verify_cert_key_pair() {
    local cert_f="$1"
    local key_f="$2"
    local cert_pub key_pub
    cert_pub=$(openssl x509 -in "$cert_f" -pubkey -noout 2>/dev/null) || return 1
    key_pub=$(openssl pkey -in "$key_f" -passin pass: -pubout 2>/dev/null || openssl rsa -in "$key_f" -passin pass: -pubout 2>/dev/null || openssl ec -in "$key_f" -passin pass: -pubout 2>/dev/null) || return 1
    [[ -n "$cert_pub" && "$cert_pub" == "$key_pub" ]] || return 1
    return 0
}

configure_hy2_manual_cert() {
    while true; do
        clear
        show_logo
        echo -e "${cyan}========================================================================${plain}"
        echo -e "                   Hysteria 2 手动配置已拥有证书"
        echo -e "${cyan}========================================================================${plain}"
        echo -e "  ${green}1.${plain} 粘贴证书与私钥内容 (支持直接复制文本粘贴)"
        echo
        echo -e "  ${green}2.${plain} 指定 VPS 上的证书文件路径 (.crt / .key)"
        echo
        echo -e "  ${green}0.${plain} 返回上级选择"
        echo -e "${cyan}------------------------------------------------------------${plain}"
        local man_choice
        read -rp "请输入选项 [默认: 1]: " man_choice
        man_choice=${man_choice:-1}
        case "$man_choice" in
            1)
                local domain
                domain=$(prompt_for_domain "请输入该证书绑定的域名 (如 hy2.example.com，输入 0 返回): ")
                [[ "$domain" == "0" ]] && continue

                local temp_cert="${CONFIG_DIR}/certs/hy2.crt.tmp"
                local temp_key="${CONFIG_DIR}/certs/hy2.key.tmp"
                mkdir -p "${CONFIG_DIR}/certs"
                trap 'rm -f "$temp_cert" "$temp_key"' RETURN

                echo -e "${cyan}------------------------------------------------------------${plain}"
                echo -e "请复制本地证书内容 (含 -----BEGIN CERTIFICATE----- 及 -----END CERTIFICATE-----)"
                echo -e "在下方粘贴。粘贴完成后，请在${green}单独一行输入 EOF${plain} 并按回车 [Enter]："
                echo -e "${cyan}------------------------------------------------------------${plain}"
                : > "$temp_cert"
                chmod 600 "$temp_cert" 2>/dev/null || true
                while IFS= read -r line; do
                    line="${line%$'\r'}"
                    [[ "$line" == "EOF" || "$line" == "eof" ]] && break
                    printf '%s\n' "$line" >> "$temp_cert"
                done

                if ! openssl x509 -in "$temp_cert" -noout >/dev/null 2>&1; then
                    error "未能识别到有效的 X.509 证书内容！"
                    rm -f "$temp_cert"
                    echo -e "按任意键返回..."
                    read -n 1 -s -r || true
                    continue
                fi

                echo -e "${cyan}------------------------------------------------------------${plain}"
                echo -e "请复制私钥内容 (含 -----BEGIN PRIVATE KEY----- 等起始标记)"
                echo -e "在下方粘贴。粘贴完成后，请在${green}单独一行输入 EOF${plain} 并按回车 [Enter]："
                echo -e "${cyan}------------------------------------------------------------${plain}"
                : > "$temp_key"
                chmod 600 "$temp_key" 2>/dev/null || true
                while IFS= read -r line; do
                    line="${line%$'\r'}"
                    [[ "$line" == "EOF" || "$line" == "eof" ]] && break
                    printf '%s\n' "$line" >> "$temp_key"
                done

                if ! (openssl pkey -in "$temp_key" -passin pass: -noout >/dev/null 2>&1 || openssl rsa -in "$temp_key" -passin pass: -noout >/dev/null 2>&1 || openssl ec -in "$temp_key" -passin pass: -noout >/dev/null 2>&1); then
                    error "未能识别到有效的未加密私钥内容！"
                    rm -f "$temp_cert" "$temp_key"
                    echo -e "按任意键返回..."
                    read -n 1 -s -r || true
                    continue
                fi
                if ! verify_cert_key_pair "$temp_cert" "$temp_key"; then
                    error "证书与私钥不匹配，请核对后重新粘贴！"
                    rm -f "$temp_cert" "$temp_key"
                    echo -e "按任意键返回..."
                    read -n 1 -s -r || true
                    continue
                fi
                if ! openssl x509 -in "$temp_cert" -noout -checkend 0 >/dev/null 2>&1; then
                    warn "检测到该证书已过期！客户端或 HTTPS 订阅将无法通过验证。"
                    local use_exp=""
                    read -rp "仍要继续使用该过期证书吗？[y/N]: " use_exp || use_exp="n"
                    if [[ ! "$use_exp" =~ ^[Yy]$ ]]; then
                        rm -f "$temp_cert" "$temp_key"
                        continue
                    fi
                fi

                mv -f "$temp_cert" "${CONFIG_DIR}/certs/hy2.crt" || { rm -f "$temp_cert" "$temp_key"; error "保存证书失败！"; continue; }
                mv -f "$temp_key" "${CONFIG_DIR}/certs/hy2.key" || { rm -f "$temp_key"; error "保存私钥失败！"; continue; }
                chmod 644 "${CONFIG_DIR}/certs/hy2.crt"
                chmod 600 "${CONFIG_DIR}/certs/hy2.key"
                local acme_bin="$HOME/.acme.sh/acme.sh"
                if [[ -n "${HY2_DOMAIN:-}" && -x "$acme_bin" ]]; then
                    "$acme_bin" --remove -d "$HY2_DOMAIN" --ecc >/dev/null 2>&1 || true
                    "$acme_bin" --remove -d "$HY2_DOMAIN" >/dev/null 2>&1 || true
                fi

                HY2_MODE=2
                HY2_DOMAIN="$domain"
                HY2_PIN_SHA256=""
                success "自备证书与私钥已保存并就绪！已绑定域名: ${domain}"
                return 0
                ;;
            2)
                local domain
                domain=$(prompt_for_domain "请输入该证书绑定的域名 (如 hy2.example.com，输入 0 返回): ")
                [[ "$domain" == "0" ]] && continue

                local path_crt path_key
                while true; do
                    read -rp "请输入证书完整路径 (.crt/.pem，输入 0 返回): " path_crt
                    [[ "$path_crt" == "0" ]] && break
                    if [[ -f "$path_crt" ]]; then
                        if openssl x509 -in "$path_crt" -noout >/dev/null 2>&1; then
                            break
                        else
                            warn "指定的文件不是有效的 X.509 证书！"
                        fi
                    else
                        warn "文件不存在，请重新输入！"
                    fi
                done
                [[ "$path_crt" == "0" ]] && continue

                while true; do
                    read -rp "请输入私钥完整路径 (.key，输入 0 返回): " path_key || { path_key="0"; break; }
                    [[ "$path_key" == "0" ]] && break
                    if [[ -f "$path_key" ]]; then
                        if openssl pkey -in "$path_key" -passin pass: -noout >/dev/null 2>&1 || openssl rsa -in "$path_key" -passin pass: -noout >/dev/null 2>&1 || openssl ec -in "$path_key" -passin pass: -noout >/dev/null 2>&1; then
                            break
                        else
                            warn "指定的文件不是有效的未加密私钥！"
                        fi
                    else
                        warn "文件不存在，请重新输入！"
                    fi
                done
                [[ "$path_key" == "0" ]] && continue

                local cert_file="${CONFIG_DIR}/certs/hy2.crt"
                local key_file="${CONFIG_DIR}/certs/hy2.key"
                if ! verify_cert_key_pair "$path_crt" "$path_key"; then
                    error "指定的证书与私钥不匹配，请核对路径后重试！"
                    echo -e "按任意键返回..."
                    read -n 1 -s -r || true
                    continue
                fi
                if ! openssl x509 -in "$path_crt" -noout -checkend 0 >/dev/null 2>&1; then
                    warn "检测到该证书已过期！客户端或 HTTPS 订阅将无法通过验证。"
                    local use_exp2=""
                    read -rp "仍要继续使用该过期证书吗？[y/N]: " use_exp2 || use_exp2="n"
                    [[ ! "$use_exp2" =~ ^[Yy]$ ]] && continue
                fi
                mkdir -p "$(dirname "$cert_file")"
                if ! [[ "$path_crt" -ef "$cert_file" ]]; then
                    cp -f "$path_crt" "$cert_file" || { error "复制证书失败！"; continue; }
                fi
                if ! [[ "$path_key" -ef "$key_file" ]]; then
                    cp -f "$path_key" "$key_file" || { error "复制私钥失败！"; continue; }
                fi
                chmod 644 "$cert_file"
                chmod 600 "$key_file"
                local acme_bin="$HOME/.acme.sh/acme.sh"
                if [[ -n "${HY2_DOMAIN:-}" && -x "$acme_bin" ]]; then
                    "$acme_bin" --remove -d "$HY2_DOMAIN" --ecc >/dev/null 2>&1 || true
                    "$acme_bin" --remove -d "$HY2_DOMAIN" >/dev/null 2>&1 || true
                fi

                HY2_MODE=2
                HY2_DOMAIN="$domain"
                HY2_PIN_SHA256=""
                success "自备域名与证书已就绪！已绑定域名: ${domain}"
                return 0
                ;;
            0)
                return 1
                ;;
            *)
                warn "无效选项，请重新选择！"
                sleep 1
                ;;
        esac
    done
}

configure_hy2_custom_cert() {
    while true; do
        clear
        show_logo
        echo -e "${cyan}========================================================================${plain}"
        echo -e "                   Hysteria 2 自备域名与 SSL 证书配置"
        echo -e "${cyan}========================================================================${plain}"
        local record_type="A"
        [[ "${IP}" =~ : ]] && record_type="AAAA"
        echo -e "  ${green}1.${plain} 自动申请 ACME 免费证书 (需域名提前解析 ${record_type} 记录到: ${cyan}${IP:-本机公网IP}${plain})"
        echo
        echo -e "  ${green}2.${plain} 手动配置已拥有证书"
        echo
        echo -e "  ${green}0.${plain} 返回上级选择"
        echo -e "${cyan}------------------------------------------------------------${plain}"
        echo -e "✅ 提示：在 Cloudflare 域名解析中指定 A 记录后，不要打开橙色云，保持橙色云为关闭状态。"
        echo -e "${cyan}------------------------------------------------------------${plain}"
        local sub_choice
        read -rp "请输入选项 [默认: 1]: " sub_choice
        sub_choice=${sub_choice:-1}
        case "$sub_choice" in
            1)
                local domain confirm_domain
                while true; do
                    read -rp "请输入已解析到本 VPS 的域名 (输入 0 返回): " domain
                    [[ "$domain" == "0" ]] && break
                    domain=${domain,,}
                    if ! [[ "$domain" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]; then
                        warn "域名格式无效，请重新输入！"
                        continue
                    fi
                    local confirmed=false
                    while true; do
                        read -rp "您输入的域名是: ${domain}，确认是否正确？[Y/n]: " confirm_domain
                        case "${confirm_domain:-y}" in
                            [yY]|[yY][eE][sS]) confirmed=true; break ;;
                            [nN]|[nN][oO]) confirmed=false; break ;;
                            *) warn "输入无效，请输入 y 确认，或输入 n 取消并重新输入！" ;;
                        esac
                    done
                    if [[ "$confirmed" == true ]]; then
                        break
                    else
                        warn "已取消，请重新输入！"
                    fi
                done
                [[ "$domain" == "0" ]] && continue

                load_module net; verify_domain_dns_ready "$domain" || continue

                install_acme || { error "acme.sh 准备失败！"; echo -e "\n按任意键返回..."; read -n 1 -s -r || true; continue; }
                local cert_file="${CONFIG_DIR}/certs/hy2.crt"
                local key_file="${CONFIG_DIR}/certs/hy2.key"
                if issue_ssl_certificate "$domain" "$cert_file" "$key_file"; then
                    HY2_MODE=2
                    HY2_DOMAIN="$domain"
                    HY2_PIN_SHA256=""
                    success "SSL 证书申请成功！已绑定域名: ${domain}"
                    return 0
                else
                    warn "证书申请失败！请重点排查以下常见原因："
                    echo -e "  ${cyan}1.${plain} 【Cloudflare 橙色云】: 节点 2 (Hy2) 申请证书时必须【关闭橙色云 (灰云直连)】！若开启了橙色云将阻断 80 端口验证。"
                    echo -e "  ${cyan}2.${plain} 【域名解析生效】: 请确认在 Cloudflare 添加的 A 记录已生效并指向本机公网 IP (${IP:-当前VPS})。"
                    echo -e "  ${cyan}3.${plain} 【服务商安全组】: 请检查云服务商后台控制台（如 AWS/阿里云/腾讯云/甲骨文等）是否放行了 TCP 80 端口。"
                    echo -e "\n按任意键重试或返回..."
                    read -n 1 -s -r
                fi
                ;;
            2)
                if configure_hy2_manual_cert; then
                    return 0
                fi
                ;;
            0)
                return 1
                ;;
            *)
                warn "无效选项，请重新选择！"
                sleep 1
                ;;
        esac
    done
}

configure_hy2_security() {
    while true; do
        echo -e "${cyan}------------------------------------------------------------${plain}"
        echo -e "请选择 Hysteria 2 安全与证书模式："
        echo -e "  1. 自备域名模式（ACME 证书或自有证书）【推荐】"
        echo -e "  2. 无域名模式（自签证书 + pinSHA-256）"
        echo -e "${cyan}------------------------------------------------------------${plain}"
        echo -e "✅ 提示：自备域名模式的抗封锁能力/隐蔽性 远高于无域名模式，请尽量使用自备域名模式"
        echo -e "✅ 提示：自备域名模式，【Hysteria 2】、【XHTTP-VLESS+TLS】、【订阅链接】都将使用此域名证书。"
        echo -e "${cyan}------------------------------------------------------------${plain}"
        local h_choice
        read -rp "请输入选项 [默认: 1]: " h_choice
        h_choice=${h_choice:-1}
        case "$h_choice" in
            1)
                HY2_MODE=2
                HY2_DOMAIN=""
                HY2_PIN_SHA256=""
                XHTTP_REUSE_HY2_CERT="0"
                if configure_hy2_custom_cert; then
                    local reuse_ans
                    read -rp "是否同时将该域名证书复用给节点 3 (XHTTP)？[Y/n] (默认: Y，选 n 则节点 3 保持自签证书): " reuse_ans
                    reuse_ans=${reuse_ans:-Y}
                    if [[ "$reuse_ans" =~ ^[Nn]$ ]]; then
                        XHTTP_REUSE_HY2_CERT="0"
                    else
                        XHTTP_REUSE_HY2_CERT="1"
                    fi
                    break
                fi
                ;;
            2)
                HY2_MODE=1
                HY2_DOMAIN=""
                HY2_PIN_SHA256="$CERT_SHA256"
                XHTTP_REUSE_HY2_CERT="0"
                break
                ;;
            *)
                warn "输入无效，请输入 1 或 2！"
                ;;
        esac
    done
}

report_cert_expiry() {
    local label="$1"
    local crt_file="$2"
    local expire_date parsed_out status_code left_days
    expire_date=$(openssl x509 -enddate -noout -in "$crt_file" 2>/dev/null | cut -d= -f2)
    [[ -n "$expire_date" ]] || { echo -e "  ├─ ${label} : ${yellow}⚠️ 无法读取证书有效期${plain}"; return 0; }
    parsed_out=$(python3 - "$expire_date" <<'PY' 2>/dev/null
import datetime, email.utils, sys
dt = email.utils.parsedate_to_datetime(sys.argv[1].strip())
if dt.tzinfo is None:
    dt = dt.replace(tzinfo=datetime.timezone.utc)
now = datetime.datetime.now(datetime.timezone.utc)
secs = int((dt - now).total_seconds())
if secs <= 0:
    print("EXPIRED 0")
elif secs < 86400:
    print("SOON 0")
else:
    print(f"OK {secs // 86400}")
PY
    ) || parsed_out=""
    read -r status_code left_days <<< "$parsed_out"
    if [[ "$status_code" == "OK" ]] && (( left_days > 15 )); then
        echo -e "  ├─ ${label} : ${green}✅ 正常${plain} (剩余有效期: ${left_days} 天)"
    elif [[ "$status_code" == "OK" ]]; then
        echo -e "  ├─ ${label} : ${yellow}⚠️ 即将到期${plain} (剩余有效期: ${left_days} 天)"
    elif [[ "$status_code" == "SOON" ]]; then
        echo -e "  ├─ ${label} : ${yellow}⚠️ 即将到期${plain} (剩余有效期: <1 天)"
    elif [[ "$status_code" == "EXPIRED" ]]; then
        echo -e "  ├─ ${label} : ${red}❌ 已过期${plain}"
    else
        echo -e "  ├─ ${label} : ${yellow}⚠️ 有效期解析失败 (${expire_date})${plain}"
    fi
}

show_domain_notice() {
    clear
    show_logo
    echo -e "${cyan}========================================================================${plain}"
    echo -e "                         涉及域名的注意事项"
    echo -e "${cyan}========================================================================${plain}"
    echo
    echo -e "【域名适用范围】"
    echo -e "  ├─ 域名层级 : 一级主域名 (aaa.com)、二级 (bbb.aaa.com)、三级子域名均可使用"
    echo -e "  ├─ 节点 2 (Hy2)   : 用于申请 SSL 证书（同时会自动复用升级 HTTPS 订阅链接）"
    echo -e "  └─ 节点 4 (CDN)   : 用于配置 Cloudflare CDN 代理"
    echo
    echo -e "【核心注意事项】"
    echo -e "  ├─ 节点 2 (Hy2)   : 走纯 UDP 协议，且自动联动高位端口 HTTPS 订阅 ➔ 需【关闭橙色云】"
    echo -e "  ├─ 节点 4 (CDN)   : 走标准 TCP 协议，套 CDN ➔ 需【开启橙色云】"
    echo -e "  └─ 核心原则       : 同一域名的云朵不能又开又关，共用主域名时必须使用【不同子域名】！"
    echo
    echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"
    echo
    echo -e "【正确示范】(在 Cloudflare 为两个节点解析不同子域名到 A 记录)"
    echo -e "  ${green}✅${plain} 节点 2 (Hy2)   : 解析 hy2.bbb.aaa.com  ➔ 【${green}关闭橙色云${plain}】"
    echo -e "  ${green}✅${plain} 节点 4 (CDN)   : 解析 ccc.bbb.aaa.com  ➔ 【${green}开启橙色云${plain}】"
    echo
    echo -e "【错误示范】"
    echo -e "  ${red}❌${plain} 节点 2 (Hy2)   : 解析 ccc.bbb.aaa.com  ➔ 【${green}开启橙色云${plain}】"
    echo -e "  ${red}❌${plain} 节点 4 (CDN)   : 解析 ccc.bbb.aaa.com  ➔ 【${green}关闭橙色云${plain}】"
    echo -e "  ${yellow}‼️${plain} 错误点 : 两个节点共用了同一个子域名 ccc 。"
    echo -e "  ${yellow}‼️${plain} 错误点 : 不同节点错误的使用了橙色云状态。"
    echo
    echo -e "${cyan}========================================================================${plain}"
    read -n 1 -s -r -p "按任意键返回管理菜单..."
    return 0
}
