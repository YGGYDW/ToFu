# ToFu System Package Manager, Progress Helpers & BBR

install_deps() {
    info "正在准备必要的系统依赖。"
    mkdir -p "$CONFIG_DIR"
    local -a pkgs=()
    if [[ "${PKG_MANAGER}" == "apt-get" ]]; then
        export DEBIAN_FRONTEND=noninteractive
        pkgs=(curl wget tar unzip jq openssl iptables iproute2 qrencode python3 socat)
        local pending_pkgs
        pending_pkgs=$(collect_missing_packages "${pkgs[@]}")
        run_package_task "更新软件包索引" apt-get update || return 1
        run_package_task "安装系统依赖" apt-get install -y "${pkgs[@]}" || return 1
        [[ -n "$pending_pkgs" ]] && record_package_names "$pending_pkgs"
    elif [[ "${PKG_MANAGER}" == "yum" ]]; then
        pkgs=(epel-release curl wget tar unzip jq openssl iptables iproute qrencode python3 socat)
        local pending_pkgs
        pending_pkgs=$(collect_missing_packages "${pkgs[@]}")
        run_package_task "安装 EPEL 仓库" yum install -y epel-release || return 1
        run_package_task "安装系统依赖" yum install -y curl wget tar unzip jq openssl iptables iproute qrencode python3 socat || return 1
        [[ -n "$pending_pkgs" ]] && record_package_names "$pending_pkgs"
    elif [[ "${PKG_MANAGER}" == "apk" ]]; then
        pkgs=(curl wget tar unzip jq openssl iptables iproute2 bash python3 socat)
        local pending_pkgs
        pending_pkgs=$(collect_missing_packages "${pkgs[@]}")
        run_package_task "更新软件包索引" apk update || return 1
        run_package_task "安装系统依赖" apk add --no-cache "${pkgs[@]}" || return 1
        [[ -n "$pending_pkgs" ]] && record_package_names "$pending_pkgs"
    fi
    success "基础依赖组件准备完毕。"
}

run_package_task() {
    local label=$1; shift
    local log_file="" fifo_file="" fifo_dir="" progress_pid="" status=1 bar offset direction
    local man_flag="/var/lib/man-db/auto-update"
    local man_disabled=0
    log_file=$(mktemp) || return 1
    _cleanup_pkg_task() {
        if [[ $man_disabled -eq 1 && -f "${man_flag}.tofu_bak" ]]; then
            mv -f "${man_flag}.tofu_bak" "$man_flag" 2>/dev/null || true
        fi
        [[ -n "$progress_pid" ]] && kill "$progress_pid" >/dev/null 2>&1 || true
        [[ -n "$fifo_dir" ]] && rm -rf "$fifo_dir"
        [[ -n "$log_file" ]] && rm -f "$log_file"
    }
    trap '_cleanup_pkg_task' RETURN
    if [[ "$1" == "apt-get" ]]; then
        shift
        fifo_dir=$(mktemp -d) || { return 1; }
        fifo_file="${fifo_dir}/status"
        mkfifo "$fifo_file" || { return 1; }
        awk -F: '
            /^(dlstatus|pmstatus):/ && $3 ~ /^[0-9]+([.][0-9]+)?$/ {
                pct=$3+0; filled=int(pct/2+0.5); if (filled>50) filled=50
                eq=sprintf("%*s",filled,""); gsub(/ /,"=",eq)
                gap=26-filled; if (gap<0) gap=0
                pct_text=sprintf("%.1f%%",pct)
                tail=56-filled-gap-length(pct_text); if (tail<0) tail=0
                printf "\r%s [%s%*s%s%*s]", label, eq, gap, "", pct_text, tail, ""
                fflush()
            }
        ' label="$label" "$fifo_file" &
        progress_pid=$!
        if [[ -f "$man_flag" ]]; then
            mv -f "$man_flag" "${man_flag}.tofu_bak" 2>/dev/null && man_disabled=1
        elif [[ -f "${man_flag}.tofu_bak" ]]; then
            man_disabled=1
        fi

        DEBIAN_FRONTEND=noninteractive apt-get -o APT::Status-Fd=3 "$@" 3>"$fifo_file" >"$log_file" 2>&1
        status=$?

        if [[ $man_disabled -eq 1 && -f "${man_flag}.tofu_bak" ]]; then
            mv -f "${man_flag}.tofu_bak" "$man_flag" 2>/dev/null || true
            man_disabled=0
        fi

        wait "$progress_pid" 2>/dev/null || true
        progress_pid=""
        rm -rf "$fifo_dir"
        fifo_dir=""
    else
        offset=0; direction=1
        "$@" >"$log_file" 2>&1 &
        progress_pid=$!
        while kill -0 "$progress_pid" 2>/dev/null; do
            sleep 0.15
            bar=""
            for ((i=0; i<50; i++)); do
                if (( i >= offset && i < offset + 9 )); then bar+="="; else bar+=" "; fi
            done
            printf "\r%s [%s处理中]" "$label" "$bar"
            ((offset+=direction))
            if (( offset >= 41 )); then direction=-1; elif (( offset <= 0 )); then direction=1; fi
        done
        wait "$progress_pid"; status=$?
        progress_pid=""
    fi
    if [[ $status -eq 0 ]]; then
        printf "\r%s [==================================================100.0%%]\n" "$label"
    else
        printf "\n[错误] %s失败，简要诊断：\n" "$label"
        tail -n 12 "$log_file"
    fi
    _cleanup_pkg_task
    trap - RETURN
    unset -f _cleanup_pkg_task
    return "$status"
}

render_curl_progress() {
    local label=$1
    tr '\r' '\n' | awk -v label="$label" '
        {
            if (match($0, /[0-9]+([.][0-9]+)?%/)) {
                pct_text = substr($0, RSTART, RLENGTH)
                sub(/%$/, "", pct_text)
                pct = pct_text + 0
                filled = int(pct / 2 + 0.5)
                if (filled > 50) filled = 50
                eq = sprintf("%*s", filled, "")
                gsub(/ /, "=", eq)
                pct_text = sprintf("%.1f%%", pct)
                printf "\r%s [%s%s]", label, eq, pct_text
                fflush()
            } else if ($0 ~ /^[#O= .\/-]+$/) {
                next
            } else if ($0 ~ /[^[:space:]]/) {
                print $0 > "/dev/stderr"
            }
        }
        END { printf "\n" }
    '
}

curl_with_progress() {
    local label=$1
    shift
    curl --fail --location --show-error --progress-bar --stderr >(render_curl_progress "$label") "$@"
}

collect_missing_packages() {
    local package
    for package in "$@"; do
        local installed=false
        case "$PKG_MANAGER" in
            apt-get) dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null | grep -qx installed && installed=true ;;
            yum) rpm -q "$package" >/dev/null 2>&1 && installed=true ;;
            apk) apk info -e "$package" >/dev/null 2>&1 && installed=true ;;
        esac
        if [[ "$installed" == false ]]; then
            printf '%s\n' "$package"
        fi
    done
}

record_package_names() {
    local manifest="${CONFIG_DIR}/packages-installed.txt"
    mkdir -p "$CONFIG_DIR"
    touch "$manifest"
    local package
    while IFS= read -r package; do
        [[ -z "$package" ]] && continue
        if ! grep -Fxq "$package" "$manifest"; then
            printf '%s\n' "$package" >> "$manifest"
        fi
    done <<< "$1"
    chmod 600 "$manifest"
}

remove_recorded_packages() {
    local manifest="${CONFIG_DIR}/packages-installed.txt"
    [[ -s "$manifest" ]] || return 0
    local -a raw_packages=() packages=()
    mapfile -t raw_packages < "$manifest"
    local pkg
    for pkg in "${raw_packages[@]}"; do
        [[ -z "$pkg" ]] && continue
        case "$pkg" in
            curl|wget|tar|unzip|jq|openssl|iptables|iproute2|iproute|python3|socat|epel-release|bash|ca-certificates|gpg|gnupg)
                continue
                ;;
            *)
                packages+=("$pkg")
                ;;
        esac
    done
    ((${#packages[@]})) || return 0
    info "检测到可清理的辅助依赖包: ${packages[*]}"
    local rm_pkgs="n"
    read -rp "是否一并卸载上述非核心辅助依赖包？[y/N]: " rm_pkgs || rm_pkgs="n"
    if [[ ! "$rm_pkgs" =~ ^[Yy]$ ]]; then
        info "已保留系统依赖包。"
        return 0
    fi
    case "$PKG_MANAGER" in
        apt-get) run_package_task "卸载依赖包" apt-get remove -y "${packages[@]}" || warn "部分依赖包未能移除。" ;;
        yum) run_package_task "卸载依赖包" yum remove -y "${packages[@]}" || warn "部分依赖包未能移除。" ;;
        apk) run_package_task "卸载依赖包" apk del "${packages[@]}" || warn "部分依赖包未能移除。" ;;
    esac
}

enable_bbr() {
    info "正在检测并优化系统 TCP BBR 加速..."
    mkdir -p "$CONFIG_DIR"
    if [[ ! -f "$SYSTEM_STATE_FILE" ]]; then
        printf 'tcp_congestion_control\t%s\ndefault_qdisc\t%s\n' \
            "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo unknown)" \
            "$(sysctl -n net.core.default_qdisc 2>/dev/null || echo unknown)" > "$SYSTEM_STATE_FILE"
    fi
    if ! sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null | grep -qw "bbr"; then
        if [[ -e /etc/sysctl.d/99-tofu-bbr.conf ]]; then
            warn "发现已有 /etc/sysctl.d/99-tofu-bbr.conf，未覆盖该文件；请手动检查 BBR 设置。"
        else
            mkdir -p /etc/sysctl.d 2>/dev/null || true
            cat > /etc/sysctl.d/99-tofu-bbr.conf <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF
            chmod 644 /etc/sysctl.d/99-tofu-bbr.conf 2>/dev/null || true
            touch "${CONFIG_DIR}/tofu_bbr_managed"
            sysctl --system >/dev/null 2>&1 || sysctl -p /etc/sysctl.d/99-tofu-bbr.conf >/dev/null 2>&1 || true
        fi
    fi
    if sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null | grep -qw "bbr"; then
        success "Linux TCP BBR 内核加速已启用！"
    else
        warn "当前内核或容器环境未能启用 BBR（不影响基础节点部署）。"
    fi
}
