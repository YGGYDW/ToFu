# ToFu Xray Daemon Service Management & Exact PID Helpers

setup_system_service() {
    info "正在配置后台守护进程服务..."
    if [[ -d /run/systemd/system ]] || pidof systemd >/dev/null 2>&1; then
        cat > "${SYSTEMD_FILE}" <<EOF
[Unit]
Description=ToFu Anti-Censorship Service
Documentation=https://github.com/XTLS/Xray-core
After=network.target nss-lookup.target

[Service]
Type=simple
User=root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
NoNewPrivileges=true
ExecStartPre=-/bin/bash ${IPTABLES_SCRIPT} apply
ExecStart=${XRAY_BIN} run -config ${CONFIG_FILE}
ExecStopPost=-/bin/bash ${IPTABLES_SCRIPT} flush
Restart=always
RestartSec=3s
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload
        systemctl enable tofu >/dev/null 2>&1 || true
        systemctl restart tofu || { error "systemd 启动 ToFu 失败，请检查 journalctl -u tofu -n 30"; return 1; }
    elif command -v rc-service >/dev/null 2>&1 && [[ -f /sbin/openrc-run ]]; then
        cat > "${OPENRC_FILE}" <<EOF
#!/sbin/openrc-run
description="ToFu Service"
command="${XRAY_BIN}"
command_args="run -config ${CONFIG_FILE}"
pidfile="/run/tofu.pid"
command_background="yes"

start_pre() {
    /bin/bash ${IPTABLES_SCRIPT} apply
}

stop_post() {
    /bin/bash ${IPTABLES_SCRIPT} flush
}
EOF
        chmod +x "${OPENRC_FILE}"
        rc-update add tofu default >/dev/null 2>&1 || true
        rc-service tofu restart || { error "OpenRC 启动 ToFu 失败。"; return 1; }
    else
        start_fallback_service || return 1
    fi
    success "ToFu 后台守护进程启动成功！"
}

start_fallback_service() {
    if [[ -f "$FALLBACK_PID_FILE" ]]; then
        local old_pid
        old_pid=$(cat "$FALLBACK_PID_FILE" 2>/dev/null)
        if is_tofu_fallback_pid "$old_pid"; then
            kill -0 "$old_pid" 2>/dev/null && { info "ToFu 已在运行（PID ${old_pid}）。"; return 0; }
        fi
        rm -f "$FALLBACK_PID_FILE"
    fi
    nohup "${XRAY_BIN}" run -config "${CONFIG_FILE}" >/dev/null 2>&1 &
    echo $! > "$FALLBACK_PID_FILE"
    sleep 1
    kill -0 "$(cat "$FALLBACK_PID_FILE")" 2>/dev/null || { rm -f "$FALLBACK_PID_FILE"; error "ToFu 启动失败。"; return 1; }
}

is_tofu_fallback_pid() {
    local pid=$1
    [[ "$pid" =~ ^[0-9]+$ ]] || return 1
    [[ "$(readlink -f "/proc/${pid}/exe" 2>/dev/null)" == "$(readlink -f "$XRAY_BIN")" ]] || return 1
    tr '\0' ' ' < "/proc/${pid}/cmdline" 2>/dev/null | grep -Fq -- "$CONFIG_FILE"
}

stop_fallback_service() {
    [[ -f "$FALLBACK_PID_FILE" ]] || return 0
    local pid
    pid=$(cat "$FALLBACK_PID_FILE" 2>/dev/null)
    if is_tofu_fallback_pid "$pid"; then
        kill -TERM "$pid" 2>/dev/null || true
        for _ in {1..10}; do
            kill -0 "$pid" 2>/dev/null || break
            sleep 1
        done
        kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null || true
    fi
    rm -f "$FALLBACK_PID_FILE"
}

get_tofu_xray_pid() {
    local spid=""
    if [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet tofu 2>/dev/null; then
        spid=$(systemctl show -p MainPID --value tofu 2>/dev/null || echo "")
        if [[ "$spid" =~ ^[0-9]+$ ]] && (( spid > 0 )) && kill -0 "$spid" 2>/dev/null; then
            printf '%s\n' "$spid"
            return 0
        fi
    fi
    if [[ -f "$FALLBACK_PID_FILE" ]]; then
        spid=$(cat "$FALLBACK_PID_FILE" 2>/dev/null || echo "")
        if is_tofu_fallback_pid "$spid"; then
            printf '%s\n' "$spid"
            return 0
        fi
    fi
    local pdir pid
    for pdir in /proc/[0-9]*; do
        pid="${pdir##*/}"
        if is_tofu_fallback_pid "$pid"; then
            printf '%s\n' "$pid"
            return 0
        fi
    done
    return 1
}

get_listen_proc_name() {
    local ss_table="$1"
    local port="$2"
    local proto="${3:-tcp}"
    local line="" proc=""
    line=$(awk -v p=":${port}$" 'NR>1 && $4 ~ p {print; exit}' <<< "$ss_table" 2>/dev/null)
    if [[ -n "$line" && "$line" == *'users:(("'* ]]; then
        proc=$(printf '%s\n' "$line" | sed -nE 's/.*users:\(\("([^"]+)".*/\1/p' 2>/dev/null)
    fi
    if [[ -z "$proc" ]] && command -v lsof >/dev/null 2>&1; then
        local lpid=""
        if [[ "$proto" == "udp" ]]; then
            lpid=$(lsof -iUDP:"${port}" -t 2>/dev/null | head -n 1)
        else
            lpid=$(lsof -iTCP:"${port}" -sTCP:LISTEN -t 2>/dev/null | head -n 1)
        fi
        if [[ "$lpid" =~ ^[0-9]+$ ]]; then
            proc=$(ps -p "$lpid" -o comm= 2>/dev/null || tr '\0' ' ' < "/proc/${lpid}/comm" 2>/dev/null || echo "")
            proc=$(printf '%s' "$proc" | tr -d '\r\n')
        fi
    fi
    printf '%s' "$proc"
}

is_port_owned_by_pid() {
    local ss_table="$1"
    local port="$2"
    local owner_pid="$3"
    [[ -n "$owner_pid" ]] || return 1
    awk -v p=":${port}$" -v pid="pid=${owner_pid}" 'NR>1 && $4 ~ p {line=$0; if (index(line, pid) > 0) {found=1; exit}} END{exit !found}' <<< "$ss_table" 2>/dev/null
}

start_service() {
    load_module env sub
    [[ -f "${DATA_FILE}" ]] && load_env_data
    info "正在启动 ToFu 服务..."
    local start_ok=false
    if [[ -d /run/systemd/system ]] || pidof systemd >/dev/null 2>&1; then
        if systemctl start tofu >/dev/null 2>&1; then
            start_ok=true
        fi
    elif command -v rc-service >/dev/null 2>&1; then
        if rc-service tofu start >/dev/null 2>&1; then
            start_ok=true
        fi
    else
        if start_fallback_service; then
            start_ok=true
        fi
    fi

    sleep 1
    if [[ "$start_ok" == true ]] && ( get_tofu_xray_pid >/dev/null 2>&1 || ( [[ -d /run/systemd/system ]] && systemctl is-active --quiet tofu 2>/dev/null ) ); then
        success "ToFu 服务已成功启动！"
    else
        error "ToFu 服务启动失败！请检查配置文件 /etc/tofu/config.json 或运行 'journalctl -u tofu -n 30' 查看错误日志。"
        return 1
    fi
    start_sub_service
}

stop_service() {
    load_module env sub
    [[ -f "${DATA_FILE}" ]] && load_env_data
    info "正在停止 ToFu 服务..."
    if [[ -d /run/systemd/system ]] || pidof systemd >/dev/null 2>&1; then
        systemctl stop tofu >/dev/null 2>&1
    elif command -v rc-service >/dev/null 2>&1; then
        rc-service tofu stop >/dev/null 2>&1
    fi
    stop_fallback_service
    stop_sub_service
    success "ToFu 服务已成功停止。"
}

restart_service() {
    local mode="${1:-all}"
    if [[ "$mode" != "xray-only" && "$mode" != "no-reload" ]]; then
        load_module env
        [[ -f "${DATA_FILE}" ]] && load_env_data
    fi
    info "正在重启 ToFu 服务..."
    if [[ -d /run/systemd/system ]] || pidof systemd >/dev/null 2>&1; then
        if systemctl restart tofu; then
            success "服务已重启完毕。"
        else
            error "服务重启失败！请运行 'journalctl -u tofu -n 30' 查看错误日志。"
            return 1
        fi
    elif command -v rc-service >/dev/null 2>&1 && [[ -f /sbin/openrc-run ]]; then
        rc-service tofu restart || { error "OpenRC 服务重启失败。"; return 1; }
        success "服务已重启完毕。"
    else
        stop_fallback_service
        start_fallback_service || { error "ToFu 后台进程启动失败。"; return 1; }
        success "服务已重启完毕。"
    fi
    if [[ "$mode" != "xray-only" ]]; then
        load_module sub
        restart_sub_service || true
    fi
}
