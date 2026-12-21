# ToFu Xray Core Installation, Atomic Config Validation & Kernel Switching

commit_xray_config() {
    local src_cfg="$1"
    if [[ ! -f "$src_cfg" ]]; then
        error "待校验的配置文件不存在: ${src_cfg}"
        return 1
    fi
    if [[ ! -x "$XRAY_BIN" ]]; then
        error "未检测到可执行的 Xray 内核 (${XRAY_BIN})，无法校验配置！"
        return 1
    fi
    local tmp_dir tmp_json test_err
    mkdir -p "${CONFIG_DIR}" 2>/dev/null || true
    tmp_dir=$(mktemp -d "${CONFIG_DIR}/cfg_commit.XXXXXX") || { error "无法创建临时校验目录！"; return 1; }
    chmod 700 "$tmp_dir" 2>/dev/null || true
    tmp_json="${tmp_dir}/config.json"
    trap 'rm -rf "$tmp_dir"' RETURN
    cp -f "$src_cfg" "$tmp_json" || { rm -rf "$tmp_dir"; trap - RETURN; error "复制临时配置失败！"; return 1; }
    chmod 600 "$tmp_json" 2>/dev/null || true
    info "执行 Xray 配置文件检查..."
    if ! test_err=$("${XRAY_BIN}" -test -config "$tmp_json" 2>&1); then
        error "配置文件检查未通过！详细日志如下："
        echo -e "${yellow}${test_err}${plain}"
        rm -rf "$tmp_dir"
        trap - RETURN
        return 1
    fi
    if ! mv -f "$tmp_json" "${CONFIG_FILE}"; then
        error "无法原子替换服务端主配置文件 (${CONFIG_FILE})！"
        rm -rf "$tmp_dir"
        trap - RETURN
        return 1
    fi
    chmod 600 "${CONFIG_FILE}" 2>/dev/null || true
    rm -rf "$tmp_dir"
    trap - RETURN
    return 0
}

install_xray_core() {
    load_module sys
    local target_tag="$1"
    if [[ -z "$target_tag" ]]; then
        info "正在从 GitHub 获取 Xray-core 官方最新版本..."
        target_tag=$(curl -sSL --connect-timeout 8 --max-time 15 "https://api.github.com/repos/XTLS/Xray-core/releases/latest" 2>/dev/null | jq -r '.tag_name' 2>/dev/null)
        if [[ ! "$target_tag" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            target_tag="$XRAY_STABLE_VERSION"
            warn "获取最新版本号失败（可能触发 GitHub 频率限制），安全保底安装: ${target_tag}"
        else
            info "成功获取最新版本号: ${target_tag}"
        fi
    else
        info "正在从 GitHub 获取 Xray-core (${target_tag})..."
    fi
    [[ -z "${ARCH}" ]] && check_arch

    local download_url="https://github.com/XTLS/Xray-core/releases/download/${target_tag}/Xray-linux-${ARCH}.zip"
    info "下载地址: ${download_url}"

    local tmp_dir
    tmp_dir=$(mktemp -d) || return 1
    echo -e "${cyan}[下载 1/2]${plain} 正在从 Xray 官方发布地址下载核心（显示 curl 实际传输进度）..."
    if ! curl_with_progress "下载 Xray 核心" --connect-timeout 10 --max-time 300 --retry 2 --retry-delay 2 "${download_url}" -o "${tmp_dir}/xray.zip"; then
        error "官方核心包下载失败；已停止安装。"
        rm -rf "$tmp_dir"
        return 1
    fi
    echo -e "${cyan}[下载 2/2]${plain} 正在下载官方 SHA-256 校验文件..."
    if ! curl -fLsS --connect-timeout 10 --max-time 30 --retry 2 --retry-delay 2 "${download_url}.dgst" -o "${tmp_dir}/xray.zip.dgst"; then
        error "官方校验文件下载失败；已停止安装。"
        rm -rf "$tmp_dir"
        return 1
    fi
    local expected_sha actual_sha
    expected_sha=$(awk -F '= ' '/256=/ {print $2; exit}' "${tmp_dir}/xray.zip.dgst" | tr -d '\r ')
    if [[ ! "$expected_sha" =~ ^[[:xdigit:]]{64}$ ]]; then
        error "官方 SHA-256 文件格式无效；已停止安装。"
        rm -rf "$tmp_dir"
        return 1
    fi
    actual_sha=$(sha256sum "${tmp_dir}/xray.zip" | awk '{print $1}')
    if [[ "${actual_sha,,}" != "${expected_sha,,}" ]]; then
        error "Xray 核心包 SHA-256 校验失败；未替换现有核心。"
        rm -rf "$tmp_dir"
        return 1
    fi
    success "官方 SHA-256 校验通过。"

    if ! unzip -q -o "${tmp_dir}/xray.zip" -d "${tmp_dir}" || [[ ! -s "${tmp_dir}/xray" ]]; then
        error "解压 Xray 二进制失败！"
        rm -rf "${tmp_dir}"
        return 1
    fi
    if ! "${tmp_dir}/xray" version >/dev/null 2>&1; then
        error "下载的 Xray 二进制无法在本机运行（架构或文件格式不符）；未替换现有核心。"
        rm -rf "$tmp_dir"
        return 1
    fi

    mkdir -p "${CONFIG_DIR}"
    mkdir -p "${CONFIG_DIR}/certs"
    chmod 700 "${CONFIG_DIR}" "${CONFIG_DIR}/certs"
    if [[ -e "${XRAY_BIN}" && ! -f "${CONFIG_DIR}/xray_managed" && ! -f "${CONFIG_DIR}/xray.original" ]]; then
        cp -p "${XRAY_BIN}" "${CONFIG_DIR}/xray.original" || { error "无法备份已有的 ${XRAY_BIN}，为避免覆盖现有服务而中止。"; rm -rf "$tmp_dir"; return 1; }
    fi
    install -m 0755 "${tmp_dir}/xray" "${XRAY_BIN}.new" || { rm -rf "$tmp_dir"; return 1; }
    mv -f "${XRAY_BIN}.new" "${XRAY_BIN}" || { rm -f "${XRAY_BIN}.new"; rm -rf "$tmp_dir"; return 1; }
    touch "${CONFIG_DIR}/xray_managed"

    if [[ ! -d /usr/local/share/xray ]]; then
        mkdir -p /usr/local/share/xray
        touch "${CONFIG_DIR}/xray_share_dir_managed"
    fi
    if [[ -f "${tmp_dir}/geoip.dat" ]]; then
        install_managed_asset "${tmp_dir}/geoip.dat" /usr/local/share/xray/geoip.dat geoip_share || { rm -rf "$tmp_dir"; return 1; }
        install_managed_asset "${tmp_dir}/geoip.dat" /usr/local/bin/geoip.dat geoip_bin || { rm -rf "$tmp_dir"; return 1; }
    fi
    if [[ -f "${tmp_dir}/geosite.dat" ]]; then
        install_managed_asset "${tmp_dir}/geosite.dat" /usr/local/share/xray/geosite.dat geosite_share || { rm -rf "$tmp_dir"; return 1; }
        install_managed_asset "${tmp_dir}/geosite.dat" /usr/local/bin/geosite.dat geosite_bin || { rm -rf "$tmp_dir"; return 1; }
    fi

    rm -rf "${tmp_dir}"

    local installed_version
    installed_version=$("${XRAY_BIN}" version 2>/dev/null | head -n 1 | awk '{print $2}')
    success "Xray 官方内核已成功就绪: Version ${installed_version}"
}

install_managed_asset() {
    local source=$1 destination=$2 name=$3 backup_dir="${CONFIG_DIR}/originals"
    mkdir -p "$(dirname "$destination")" "$backup_dir"
    if [[ -e "$destination" && ! -f "${CONFIG_DIR}/${name}.managed" && ! -e "${backup_dir}/${name}" ]]; then
        cp -p "$destination" "${backup_dir}/${name}" || { error "无法备份现有文件：${destination}"; return 1; }
    fi
    cp -f "$source" "$destination" || return 1
    touch "${CONFIG_DIR}/${name}.managed"
}

restore_managed_asset() {
    local destination=$1 name=$2 backup
    backup="${CONFIG_DIR}/originals/${name}"
    if [[ -e "$backup" ]]; then
        cp -p "$backup" "$destination"
    elif [[ -f "${CONFIG_DIR}/${name}.managed" ]]; then
        rm -f "$destination"
    fi
}

generate_credentials() {
    local mode=${1:-"custom"} uuid_mode user_uuid
    if [[ "$mode" == "custom" ]]; then
        info "正在配置节点 UUID..."
        while true; do
            echo "  1. 自动生成 UUID（推荐）"
            echo "  2. 手动填写 UUID"
            read -rp "请选择 [默认: 1]: " uuid_mode || uuid_mode="1"
            uuid_mode=${uuid_mode:-1}
            case "$uuid_mode" in
                1)
                    UUID=$("${XRAY_BIN}" uuid 2>/dev/null || cat /proc/sys/kernel/random/uuid)
                    break
                    ;;
                2)
                    read -rp "请输入 UUID（格式 XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX）: " user_uuid || continue
                    if [[ "$user_uuid" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]; then
                        UUID=${user_uuid,,}
                        break
                    fi
                    warn "UUID 格式无效，请按标准 UUID 格式重新输入。"
                    ;;
                *) warn "选择无效，请输入 1 或 2。" ;;
            esac
        done
    else
        UUID=$("${XRAY_BIN}" uuid 2>/dev/null || cat /proc/sys/kernel/random/uuid)
    fi
    if [[ ! "$UUID" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]; then
        error "UUID 生成失败！"
        return 1
    fi

    info "正在生成 REALITY 密钥与 TLS 证书..."
    local key_pair
    key_pair=$("${XRAY_BIN}" x25519 2>/dev/null) || { error "调用 Xray 生成 REALITY 密钥失败！"; return 1; }
    REALITY_PRIVATE_KEY=$(echo "$key_pair" | grep -iE "Private" | head -n 1 | awk '{print $NF}')
    REALITY_PUBLIC_KEY=$(echo "$key_pair" | grep -iE "Public|Password" | head -n 1 | awk '{print $NF}')
    REALITY_SHORT_ID=$(openssl rand -hex 4 2>/dev/null)
    if [[ -z "$REALITY_PRIVATE_KEY" || -z "$REALITY_PUBLIC_KEY" || ! "$REALITY_SHORT_ID" =~ ^[[:xdigit:]]{8}$ ]]; then
        error "REALITY 密钥或 ShortId 生成异常！"
        return 1
    fi

    info "正在生成 ECC P-256 自签名安全证书 (符合标准 SAN，有效期 824 天)..."
    mkdir -p "${CONFIG_DIR}/certs"
    if ! openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
        -keyout "${CONFIG_DIR}/certs/ecc.key" \
        -out "${CONFIG_DIR}/certs/ecc.crt" \
        -subj "/CN=${TLS_SNI}" -days 824 \
        -addext "subjectAltName=DNS:${TLS_SNI}" >/dev/null 2>&1; then
        local ext_cfg
        ext_cfg=$(mktemp) || { error "创建临时 OpenSSL 配置失败！"; return 1; }
        cat > "$ext_cfg" <<EOF
[req]
distinguished_name = dn
x509_extensions = v3_req
prompt = no
[dn]
CN = ${TLS_SNI}
[v3_req]
subjectAltName = DNS:${TLS_SNI}
EOF
        if ! openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
            -keyout "${CONFIG_DIR}/certs/ecc.key" \
            -out "${CONFIG_DIR}/certs/ecc.crt" \
            -days 824 -config "$ext_cfg" >/dev/null 2>&1; then
            rm -f "$ext_cfg"
            error "自签名 ECC 证书生成失败！"
            return 1
        fi
        rm -f "$ext_cfg"
    fi
    chmod 600 "${CONFIG_DIR}/certs/ecc.key" "${CONFIG_DIR}/certs/ecc.crt"

    CERT_SHA256=$(openssl x509 -noout -fingerprint -sha256 -in "${CONFIG_DIR}/certs/ecc.crt" 2>/dev/null | cut -d'=' -f2 | tr -d ':' | tr '[:upper:]' '[:lower:]')
    if [[ ! "$CERT_SHA256" =~ ^[[:xdigit:]]{64}$ ]]; then
        error "计算自签名证书 SHA-256 指纹失败！"
        return 1
    fi

    if [[ "$mode" == "custom" ]]; then
        load_module cert
        configure_hy2_security
    else
        HY2_MODE=1
        HY2_DOMAIN=""
        HY2_PIN_SHA256="$CERT_SHA256"
    fi
    success "凭证与证书生成完毕。"
}

generate_server_config() {
    info "正在合成服务端主配置文件 (${CONFIG_FILE})..."
    local hy2_cert="${CONFIG_DIR}/certs/ecc.crt"
    local hy2_key="${CONFIG_DIR}/certs/ecc.key"
    if [[ "$HY2_MODE" == "2" && -f "${CONFIG_DIR}/certs/hy2.crt" && -f "${CONFIG_DIR}/certs/hy2.key" ]]; then
        hy2_cert="${CONFIG_DIR}/certs/hy2.crt"
        hy2_key="${CONFIG_DIR}/certs/hy2.key"
    fi
    local xhttp_cert="${CONFIG_DIR}/certs/ecc.crt"
    local xhttp_key="${CONFIG_DIR}/certs/ecc.key"
    if [[ "${XHTTP_REUSE_HY2_CERT:-0}" == "1" && "$HY2_MODE" == "2" && -f "${CONFIG_DIR}/certs/hy2.crt" && -f "${CONFIG_DIR}/certs/hy2.key" ]]; then
        xhttp_cert="${CONFIG_DIR}/certs/hy2.crt"
        xhttp_key="${CONFIG_DIR}/certs/hy2.key"
    fi
    local prev_warp_mode
    prev_warp_mode=$(get_warp_backend_mode)

    local cfg_tmp_dir cfg_tmp
    mkdir -p "${CONFIG_DIR}" 2>/dev/null || true
    cfg_tmp_dir=$(mktemp -d "${CONFIG_DIR}/cfg_tmp.XXXXXX") || { error "无法创建临时 Xray 配置目录！"; return 1; }
    chmod 700 "${cfg_tmp_dir}" 2>/dev/null || true
    cfg_tmp="${cfg_tmp_dir}/config.json"
    trap 'rm -rf "${cfg_tmp_dir}"' RETURN
    cat > "${cfg_tmp}" <<EOF
{
  "log": {
    "loglevel": "warning"
  },
  "inbounds": [
    {
      "tag": "vless-reality",
      "listen": "::",
      "port": ${PORT_REALITY},
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "${UUID}",
            "flow": "xtls-rprx-vision"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "${REALITY_SNI}:443",
          "xver": 0,
          "serverNames": [
            "${REALITY_SNI}"
          ],
          "privateKey": "${REALITY_PRIVATE_KEY}",
          "minClientVer": "0.0.0",
          "shortIds": [
            "${REALITY_SHORT_ID}"
          ],
          "spiderX": "/"
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls", "quic"],
        "routeOnly": true
      }
    },
    {
      "tag": "hysteria2",
      "listen": "::",
      "port": ${PORT_HY2},
      "protocol": "hysteria",
      "settings": {
        "version": 2,
        "clients": [
          {
            "auth": "${UUID}"
          }
        ]
      },
      "streamSettings": {
        "network": "hysteria",
        "security": "tls",
        "tlsSettings": {
          "alpn": ["h3"],
          "certificates": [
            {
              "certificateFile": "${hy2_cert}",
              "keyFile": "${hy2_key}"
            }
          ]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls", "quic"],
        "routeOnly": true
      }
    },
    {
      "tag": "vless-xhttp",
      "listen": "::",
      "port": ${PORT_XHTTP},
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "${UUID}"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "xhttp",
        "security": "tls",
        "xhttpSettings": {
          "path": "/xraybox-${UUID}",
          "mode": "auto"
        },
        "tlsSettings": {
          "alpn": ["h2", "http/1.1"],
          "certificates": [
            {
              "certificateFile": "${xhttp_cert}",
              "keyFile": "${xhttp_key}"
            }
          ]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls", "quic"],
        "routeOnly": true
      }
    }
  ],
  "outbounds": [
    {
      "tag": "direct",
      "protocol": "freedom",
      "settings": {
        "domainStrategy": "UseIP"
      }
    },
    {
      "tag": "block",
      "protocol": "blackhole",
      "settings": {
        "response": {
          "type": "none"
        }
      }
    }
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {
        "type": "field",
        "protocol": [
          "bittorrent"
        ],
        "outboundTag": "block"
      },
      {
        "type": "field",
        "ip": [
          "geoip:private"
        ],
        "outboundTag": "block"
      },
      {
        "type": "field",
        "inboundTag": [
          "vless-xhttp"
        ],
        "outboundTag": "direct"
      },
      {
        "type": "field",
        "outboundTag": "direct",
        "network": "tcp,udp"
      }
    ]
  }
}
EOF

    if [[ -n "${CF_CDN_DOMAIN:-}" ]]; then
        local cdn_p="${CF_CDN_PORT:-}"
        if [[ ! "$cdn_p" =~ ^[0-9]+$ ]] || (( cdn_p == PORT_XHTTP || cdn_p == PORT_REALITY || cdn_p == SUB_PORT )); then
            load_module cdn
            cdn_p=$(pick_free_cf_cdn_port)
            CF_CDN_PORT="$cdn_p"
        fi
        if ! apply_cf_cdn_inbound_to_config "${cfg_tmp}" 1 "${cdn_p}" "${UUID}" "${CONFIG_DIR}/certs"; then
            rm -rf "${cfg_tmp_dir}"
            trap - RETURN
            return 1
        fi
    fi

    if [[ "$prev_warp_mode" == "wg" && -f "${WARP_WG_FILE}" && -n "${CF_CDN_DOMAIN:-}" ]]; then
        load_module warp
        if ! apply_warp_outbound_to_config "${cfg_tmp}" "wg" "${WARP_STRATEGY:-ForceIPv4v6}"; then
            warn "未能自动挂载现有 WireGuard WARP 出站，节点 4 将暂用直连出站。"
        fi
    fi

    if ! commit_xray_config "${cfg_tmp}"; then
        rm -rf "${cfg_tmp_dir}"
        trap - RETURN
        return 1
    fi
    rm -rf "${cfg_tmp_dir}"
    trap - RETURN
    success "Xray 配置文件检查通过。"
}

apply_cf_cdn_inbound_to_config() {
    local cfg_path="$1"
    local enable_flag="${2:-1}"
    local cdn_port="${3:-2083}"
    local uuid="${4:-${UUID}}"
    local certs_dir="${5:-${CONFIG_DIR}/certs}"
    [[ -f "$cfg_path" ]] || return 1
    python3 - "$cfg_path" "$enable_flag" "$cdn_port" "$uuid" "$certs_dir" <<'PY'
import json, os, sys, tempfile

cfg_path, enable_flag, cdn_port_s, uuid, certs_dir = sys.argv[1:6]
enable = (enable_flag == '1')
cdn_port = int(cdn_port_s)

with open(cfg_path, 'r', encoding='utf-8') as f:
    cfg = json.load(f)

inbounds = [i for i in cfg.setdefault('inbounds', []) if i.get('tag') != 'cf-cdn-xhttp']
rules = cfg.setdefault('routing', {}).setdefault('rules', [])

prev_cdn_outbound = 'direct'
for r in rules:
    if isinstance(r.get('inboundTag'), list) and 'cf-cdn-xhttp' in r['inboundTag']:
        prev_cdn_outbound = r.get('outboundTag') or 'direct'
        break

rules = [r for r in rules if not (isinstance(r.get('inboundTag'), list) and 'cf-cdn-xhttp' in r['inboundTag'])]

if enable:
    inbounds.append({
        'tag': 'cf-cdn-xhttp',
        'listen': '::',
        'port': cdn_port,
        'protocol': 'vless',
        'settings': {
            'clients': [{'id': uuid}],
            'decryption': 'none'
        },
        'streamSettings': {
            'network': 'xhttp',
            'security': 'tls',
            'xhttpSettings': {
                'path': f'/xraybox-{uuid}',
                'mode': 'auto'
            },
            'tlsSettings': {
                'alpn': ['h2', 'http/1.1'],
                'certificates': [{
                    'certificateFile': f'{certs_dir}/ecc.crt',
                    'keyFile': f'{certs_dir}/ecc.key'
                }]
            }
        },
        'sniffing': {
            'enabled': True,
            'destOverride': ['http', 'tls', 'quic'],
            'routeOnly': True
        }
    })
    new_rule = {
        'type': 'field',
        'inboundTag': ['cf-cdn-xhttp'],
        'outboundTag': prev_cdn_outbound
    }
    insert_idx = len(rules)
    for idx, r in enumerate(rules):
        if r.get('outboundTag') == 'direct' and 'inboundTag' not in r:
            insert_idx = idx
            break
    rules.insert(insert_idx, new_rule)
else:
    cfg['outbounds'] = [o for o in cfg.get('outbounds', []) if o.get('tag') not in ('warp-wg', 'warp-out')]

cfg['inbounds'] = inbounds
cfg['routing']['rules'] = rules

cfg_dir = os.path.dirname(os.path.abspath(cfg_path)) or '.'
fd, tmp_path = tempfile.mkstemp(prefix='.cfg_cdn_', dir=cfg_dir)
try:
    try:
        orig_mode = os.stat(cfg_path).st_mode & 0o777
    except OSError:
        orig_mode = 0o600
    with os.fdopen(fd, 'w', encoding='utf-8') as f:
        json.dump(cfg, f, indent=2, ensure_ascii=False)
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp_path, orig_mode)
    os.replace(tmp_path, cfg_path)
except Exception:
    try:
        os.unlink(tmp_path)
    except OSError:
        pass
    raise
PY
}

sync_cf_cdn_inbound_to_config() {
    local enable_flag="${1:-1}"
    local cdn_port="${2:-${CF_CDN_PORT:-2083}}"
    [[ -f "${CONFIG_FILE}" ]] || return 1
    local tmp_dir tmp
    tmp_dir=$(mktemp -d "${CONFIG_DIR}/cdn_cfg.XXXXXX") || return 1
    chmod 700 "$tmp_dir" 2>/dev/null || true
    tmp="${tmp_dir}/config.json"
    trap 'rm -rf "$tmp_dir"' RETURN
    cp -f "${CONFIG_FILE}" "$tmp" || { rm -rf "$tmp_dir"; trap - RETURN; return 1; }
    apply_cf_cdn_inbound_to_config "$tmp" "$enable_flag" "$cdn_port" "${UUID}" "${CONFIG_DIR}/certs" || { rm -rf "$tmp_dir"; trap - RETURN; return 1; }
    if ! commit_xray_config "$tmp"; then
        rm -rf "$tmp_dir"
        trap - RETURN
        return 1
    fi
    rm -rf "$tmp_dir"
    trap - RETURN
    return 0
}

restore_xray_backup() {
    local backup_bin="$1"
    local backup_assets_dir="$2"
    shift 2
    if [[ -f "$backup_bin" ]]; then
        mv -f "$backup_bin" "$XRAY_BIN" || error "恢复 Xray 主程序失败！"
    fi
    local r_idx=0 r_path
    for r_path in "$@"; do
        if [[ -f "${backup_assets_dir}/${r_idx}.dat" ]]; then
            mkdir -p "$(dirname "$r_path")" 2>/dev/null || true
            mv -f "${backup_assets_dir}/${r_idx}.dat" "$r_path" || warn "恢复规则文件失败: ${r_path}"
        elif [[ -f "${backup_assets_dir}/${r_idx}.absent" ]]; then
            rm -f "$r_path" 2>/dev/null || true
        fi
        r_idx=$((r_idx + 1))
    done
    rm -rf "$backup_assets_dir"
}

switch_to_specific_xray_version() {
    load_module service
    local target_tag="$1"
    local display_name="$2"
    check_arch
    check_os
    local current_ver
    current_ver=$("${XRAY_BIN}" version 2>/dev/null | head -n 1 | awk '{print $2}')
    [[ -n "$current_ver" && "$current_ver" != v* ]] && current_ver="v${current_ver}"

    info "当前运行版本: ${current_ver:-未知} ➔ 目标版本: ${target_tag}"
    if [[ "${current_ver}" == "${target_tag}" ]]; then
        success "当前内核已是 ${display_name} (${current_ver})，无需重复切换！"
        local force_switch
        while true; do
            read -rp "是否强制重新拉取覆盖？[Y/n]: " force_switch || return 0
            case "${force_switch:-y}" in
                [yY]|[yY][eE][sS]) break ;;
                [nN]|[nN][oO])
                    read -n 1 -s -r -p "按任意键返回菜单..."
                    return 0
                    ;;
                *) warn "输入无效，请输入 y 强制拉取，或输入 n 取消！" ;;
            esac
        done
    fi

    local backup_bin="${CONFIG_DIR}/xray.upgrade-backup"
    local backup_assets_dir="${CONFIG_DIR}/xray-assets.upgrade-backup"
    local -a xray_asset_paths=(
        "/usr/local/share/xray/geoip.dat"
        "/usr/local/bin/geoip.dat"
        "/usr/local/share/xray/geosite.dat"
        "/usr/local/bin/geosite.dat"
    )
    if [[ -x "$XRAY_BIN" ]]; then cp -p "$XRAY_BIN" "$backup_bin" || { error "无法备份当前 Xray，已停止操作。"; return 1; }; fi
    rm -rf "$backup_assets_dir"
    mkdir -p "$backup_assets_dir" || { rm -f "$backup_bin"; error "无法创建备份目录，已停止操作。"; return 1; }
    local idx=0 asset_path
    for asset_path in "${xray_asset_paths[@]}"; do
        if [[ -f "$asset_path" ]]; then
            cp -p "$asset_path" "${backup_assets_dir}/${idx}.dat" || { rm -f "$backup_bin"; rm -rf "$backup_assets_dir"; error "备份规则文件失败: ${asset_path}"; return 1; }
        else
            touch "${backup_assets_dir}/${idx}.absent" 2>/dev/null || true
        fi
        idx=$((idx + 1))
    done

    if ! install_xray_core "$target_tag"; then
        error "新核心安装未完成，正在恢复原核心与规则库..."
        restore_xray_backup "$backup_bin" "$backup_assets_dir" "${xray_asset_paths[@]}"
        read -n 1 -s -r -p "按任意键返回菜单..."
        return 1
    fi

    if [[ -f "$CONFIG_FILE" ]] && ! "$XRAY_BIN" -test -config "$CONFIG_FILE"; then
        error "新核心配置检查失败，正在恢复原核心与规则库。"
        restore_xray_backup "$backup_bin" "$backup_assets_dir" "${xray_asset_paths[@]}"
        read -n 1 -s -r -p "按任意键返回菜单..."
        return 1
    fi

    if ! restart_service; then
        error "新核心启动失败，正在恢复原核心与规则库。"
        restore_xray_backup "$backup_bin" "$backup_assets_dir" "${xray_asset_paths[@]}"
        restart_service || true
        read -n 1 -s -r -p "按任意键返回菜单..."
        return 1
    fi

    rm -f "$backup_bin"
    rm -rf "$backup_assets_dir"
    success "Xray-core 已成功切换至 ${display_name}！"
    read -n 1 -s -r -p "按任意键返回菜单..."
}

upgrade_xray_core() {
    info "正在检测 Xray-core 官方最新版本..."
    check_arch
    check_os
    local release_api
    release_api=$(mktemp) || return 1
    trap 'rm -f "$release_api"' RETURN
    if ! curl -fLsS --connect-timeout 10 --max-time 60 "https://api.github.com/repos/XTLS/Xray-core/releases/latest" -o "$release_api"; then
        error "获取 GitHub 最新版本失败，请检查网络！"
        rm -f "$release_api"
        trap - RETURN
        read -n 1 -s -r -p "按任意键返回菜单..."
        return 1
    fi
    local latest_tag
    latest_tag=$(jq -er '.tag_name | select(test("^v[0-9]+\\.[0-9]+\\.[0-9]+$"))' "$release_api" 2>/dev/null) || latest_tag=""
    rm -f "$release_api"
    trap - RETURN
    if [[ -z "$latest_tag" ]]; then
        error "官方版本号缺失或格式异常，已停止升级。"
        read -n 1 -s -r -p "按任意键返回菜单..."
        return 1
    fi
    switch_to_specific_xray_version "$latest_tag" "官方最新版 ${latest_tag}"
}

check_xray_update_status() {
    local cache_file="${CONFIG_DIR}/.xray_update_check"
    local now
    now=$(date +%s)
    local last_ts=0 cached_ver="" has_update=0 current_ver
    current_ver=$("${XRAY_BIN}" version 2>/dev/null | head -n 1 | awk '{print $2}')
    current_ver=${current_ver#[vV]}

    if [[ -f "$cache_file" ]]; then
        last_ts=$(awk -F= '$1=="LAST_CHECK_TS"{print $2}' "$cache_file" 2>/dev/null || echo 0)
        cached_ver=$(awk -F= '$1=="LATEST_VER"{print $2}' "$cache_file" 2>/dev/null || echo "")
    fi

    [[ "$last_ts" =~ ^[0-9]+$ ]] || last_ts=0
    if (( now - last_ts > 86400 || last_ts == 0 )); then
        local latest_tag
        latest_tag=$(curl -sL --connect-timeout 3 --max-time 5 "https://api.github.com/repos/XTLS/Xray-core/releases/latest" 2>/dev/null | jq -r '.tag_name // empty' 2>/dev/null || echo "")
        if [[ "$latest_tag" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            cached_ver=${latest_tag#[vV]}
            last_ts=$now
        else
            last_ts=$(( now > 82800 ? now - 82800 : 1 ))
        fi
    fi

    if [[ -n "$cached_ver" && -n "$current_ver" ]] && is_newer_version "$current_ver" "$cached_ver"; then
        has_update=1
    else
        has_update=0
    fi

    mkdir -p "$CONFIG_DIR" 2>/dev/null || true
    local cache_tmp="${cache_file}.tmp.$$"
    cat > "$cache_tmp" 2>/dev/null <<EOF
LAST_CHECK_TS=${last_ts}
LATEST_VER=${cached_ver}
HAS_UPDATE=${has_update}
EOF
    mv -f "$cache_tmp" "$cache_file" 2>/dev/null || rm -f "$cache_tmp" 2>/dev/null || true
    echo "$has_update"
}

xray_kernel_management_menu() {
    while true; do
        clear
        show_logo
        local current_ver
        current_ver=$("${XRAY_BIN}" version 2>/dev/null | head -n 1 | awk '{print $2}')
        [[ -n "$current_ver" && "$current_ver" != v* ]] && current_ver="v${current_ver}"
        echo -e "${cyan}========================================================================${plain}"
        echo -e "                         ${bold}Xray 内核管理与切换${plain}【当前内核版本 : ${green}${bold}${current_ver:-未知}${plain}】"
        echo -e "${cyan}========================================================================${plain}"
        echo
        local update_flag
        update_flag=$(check_xray_update_status)
        if [[ "$update_flag" == "1" ]]; then
            echo -e "  ${green}1.${plain} 升级 Xray-core 至最新版 ${yellow}【有更新】${plain}"
        else
            echo -e "  ${green}1.${plain} 升级 Xray-core 至最新版"
        fi
        echo
        echo -e "  ${green}2.${plain} Xray v26.6.27（黄金稳定版）"
        echo
        echo -e "  ${green}0.${plain} 返回主菜单"
        echo
        echo -e "${cyan}------------------------------------------------------------------------${plain}"
        read -rp "请输入操作序号 [0-2]: " choice
        case "$choice" in
            1) upgrade_xray_core ;;
            2) switch_to_specific_xray_version "v26.6.27" "Xray v26.6.27 (黄金稳定版)" ;;
            0) return 0 ;;
            *) error "输入错误，请重新选择！"; sleep 1 ;;
        esac
    done
}
