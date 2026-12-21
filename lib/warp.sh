# ToFu Xray Native WireGuard WARP Module (Legacy warp-cli removed)

show_warp_success_card() {
    local frame
    frame=$(python3 <<'PY'
import sys, re, unicodedata
lines = ["节点 4 XHTTP-CDN 节点", "✅已成功配置 WARP 出站✅"]
def visible_width(s):
    clean = re.sub(r'\x1b\[[0-9;]*[a-zA-Z]', '', s)
    return sum(0 if unicodedata.category(c) in ("Mn", "Cf") else 2 if unicodedata.east_asian_width(c) in ("W", "F") else 1 for c in clean)
w = max(visible_width(s) for s in lines)
def row(s):
    padding = w - visible_width(s)
    left = padding // 2
    right = padding - left
    print("│ " + " " * left + s + " " * right + " │")
print("╭" + "─" * (w + 2) + "╮")
row(lines[0])
print("├" + "─" * (w + 2) + "┤")
row(lines[1])
print("╰" + "─" * (w + 2) + "╯")
PY
)
    echo -e "${green}${frame}${plain}"
}

apply_warp_outbound_to_config() {
    local cfg_path="$1"
    local mode="$2"
    local strategy="${3:-ForceIPv4v6}"
    local wg_override="${4:-${WARP_WG_FILE}}"
    [[ -f "$cfg_path" ]] || return 1
    python3 - "$cfg_path" "$mode" "$strategy" "$wg_override" <<'PY'
import json, os, sys, tempfile

cfg_path, mode, strategy, wg_path = sys.argv[1:5]
if mode == 'on':
    mode = 'wg'
if strategy not in ('ForceIPv4v6', 'ForceIPv4', 'ForceIPv6'):
    strategy = 'ForceIPv4v6'

with open(cfg_path, 'r', encoding='utf-8') as f:
    cfg = json.load(f)

rules = cfg.setdefault('routing', {}).setdefault('rules', [])
found = False
for rule in rules:
    inbound_tags = rule.get('inboundTag', [])
    if isinstance(inbound_tags, list) and any(t == 'cf-cdn-xhttp' for t in inbound_tags):
        if mode == 'wg':
            rule['outboundTag'] = 'warp-out'
        else:
            rule['outboundTag'] = 'direct'
        found = True

if not found:
    raise SystemExit('Node 4 (cf-cdn-xhttp) inbound route was not found')

outbounds = [o for o in cfg.setdefault('outbounds', []) if o.get('tag') not in ('warp-wg', 'warp-out')]
if mode == 'wg':
    with open(wg_path, 'r', encoding='utf-8') as wf:
        wg = json.load(wf)
    priv = str(wg.get('private_key', '')).strip()
    peer_pub = str(wg.get('peer_public_key', '')).strip()
    endpoint = str(wg.get('endpoint', 'engage.cloudflareclient.com:2408')).strip()
    reserved = wg.get('reserved')
    mtu = int(wg.get('mtu', 1280) or 1280)
    addresses = []
    if wg.get('v4'):
        v4 = str(wg['v4']).strip()
        addresses.append(v4 if '/' in v4 else f'{v4}/32')
    if wg.get('v6'):
        v6 = str(wg['v6']).strip()
        addresses.append(v6 if '/' in v6 else f'{v6}/128')
    if not priv or not peer_pub or not addresses or not isinstance(reserved, list) or len(reserved) != 3:
        raise SystemExit('Invalid warp_wg.json parameters')
    reserved_ints = [int(x) for x in reserved]
    if any(x < 0 or x > 255 for x in reserved_ints):
        raise SystemExit('Invalid reserved bytes')
    outbounds.extend([
        {
            'tag': 'warp-wg',
            'protocol': 'wireguard',
            'settings': {
                'secretKey': priv,
                'address': addresses,
                'peers': [
                    {
                        'publicKey': peer_pub,
                        'allowedIPs': ['0.0.0.0/0', '::/0'],
                        'endpoint': endpoint
                    }
                ],
                'noKernelTun': True,
                'mtu': mtu,
                'reserved': reserved_ints
            }
        },
        {
            'tag': 'warp-out',
            'protocol': 'freedom',
            'streamSettings': {
                'sockopt': {
                    'domainStrategy': strategy,
                    'dialerProxy': 'warp-wg'
                }
            }
        }
    ])
cfg['outbounds'] = outbounds

cfg_dir = os.path.dirname(os.path.abspath(cfg_path)) or '.'
fd, tmp_path = tempfile.mkstemp(prefix='.cfg_warp_', dir=cfg_dir)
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

generate_x25519_wg_keypair() {
    python3 - <<'PY'
import base64, subprocess, sys

try:
    gen = subprocess.run(
        ['openssl', 'genpkey', '-algorithm', 'X25519', '-outform', 'DER'],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True
    )
except subprocess.CalledProcessError as exc:
    sys.stderr.write((exc.stderr or b'').decode('utf-8', errors='replace') + '\n')
    raise SystemExit(1)
priv_der = gen.stdout
if len(priv_der) != 48 or b'\x06\x03\x2b\x65\x6e' not in priv_der[:16] or priv_der[-34:-32] != b'\x04\x20':
    raise SystemExit('Unexpected X25519 PKCS#8 DER layout')
priv_raw = priv_der[-32:]

pub = subprocess.run(
    ['openssl', 'pkey', '-inform', 'DER', '-pubout', '-outform', 'DER'],
    input=priv_der, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True
)
pub_der = pub.stdout
if len(pub_der) != 44 or b'\x06\x03\x2b\x65\x6e' not in pub_der[:12] or pub_der[-33:-32] != b'\x00':
    raise SystemExit('Unexpected X25519 SPKI DER layout')
pub_raw = pub_der[-32:]

print(base64.b64encode(priv_raw).decode('ascii'))
print(base64.b64encode(pub_raw).decode('ascii'))
PY
}

register_warp_wireguard() {
    local out_path="${1:-${WARP_WG_FILE}}"
    local use_v6_endpoint=0 has_v6_route=0
    if ip -6 route get 2606:4700:d0::a29f:c001 >/dev/null 2>&1; then
        has_v6_route=1
    fi
    if [[ -z "$IPV4" ]] && ip -6 route get 2001:4860:4860::8888 >/dev/null 2>&1; then
        if ! curl -fs4m3 "https://api.ipify.org" >/dev/null 2>&1; then
            use_v6_endpoint=1
        fi
    fi
    local wg_endpoint="162.159.192.1:2408"
    if [[ $use_v6_endpoint -eq 1 ]]; then
        wg_endpoint="[2606:4700:d0::a29f:c001]:2408"
    elif [[ $has_v6_route -eq 1 ]]; then
        wg_endpoint="engage.cloudflareclient.com:2408"
    fi

    if ! command -v openssl >/dev/null 2>&1; then
        error "缺少 openssl，无法生成 WireGuard X25519 密钥对。"
        return 1
    fi

    info "正在本地生成独立 X25519 密钥并向 Cloudflare 官方 API 注册..."
    local kp_out priv_key pub_key
    kp_out=$(generate_x25519_wg_keypair) || {
        error "本地生成 X25519 WireGuard 密钥失败（需要 OpenSSL 1.1.1+ 支持 X25519）。"
        return 1
    }
    priv_key=$(printf '%s\n' "$kp_out" | sed -n '1p')
    pub_key=$(printf '%s\n' "$kp_out" | sed -n '2p')
    if [[ -z "$priv_key" || -z "$pub_key" ]]; then
        error "生成的密钥为空。"
        return 1
    fi

    mkdir -p "${CONFIG_DIR}" 2>/dev/null || true
    local reg_py reg_rc=0
    reg_py=$(mktemp) || { error "创建临时注册脚本失败。"; return 1; }
    cat > "$reg_py" <<'PY'
import base64, datetime, json, os, secrets, string, sys, urllib.error, urllib.request

lines = sys.stdin.read().splitlines()
if len(lines) < 4:
    raise SystemExit('Missing registration input')
priv_key, pub_key, endpoint, out_path = lines[0], lines[1], (lines[2].strip() or '162.159.192.1:2408'), lines[3]
alphabet = string.ascii_letters + string.digits
install_id = ''.join(secrets.choice(alphabet) for _ in range(22))
fcm_suffix = ''.join(secrets.choice(alphabet + '-_') for _ in range(134))
tos = datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.000Z')
payload = json.dumps({
    'key': pub_key,
    'install_id': install_id,
    'fcm_token': f'{install_id}:APA91b{fcm_suffix}',
    'tos': tos,
    'model': 'PC',
    'serial_number': install_id,
    'locale': 'en_US',
}).encode('utf-8')

endpoints = [
    ('https://api.cloudflareclient.com/v0a2158/reg', 'a-6.33-2158'),
    ('https://api.cloudflareclient.com/v0a2483/reg', 'a-6.33-2483'),
]

resp_json = None
last_err = ''
for url, cf_ver in endpoints:
    headers = {
        'Content-Type': 'application/json; charset=UTF-8',
        'User-Agent': 'okhttp/3.12.1',
        'CF-Client-Version': cf_ver,
    }
    req = urllib.request.Request(url, data=payload, headers=headers, method='POST')
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            resp_json = json.loads(r.read().decode('utf-8'))
            break
    except urllib.error.HTTPError as e:
        last_err = f'HTTP {e.code}'
        if e.code in (403, 404, 410, 500, 502, 503):
            continue
        break
    except Exception as e:
        last_err = str(e)
        continue

if not resp_json:
    sys.stderr.write(f'Cloudflare register API failed: {last_err}\n')
    raise SystemExit(1)

cfg = resp_json.get('config') or {}
client_id = str(cfg.get('client_id') or '').strip()
try:
    raw_cid = base64.b64decode(client_id)
except Exception:
    raise SystemExit('Invalid client_id base64 from Cloudflare')
if len(raw_cid) != 3:
    raise SystemExit('Unexpected client_id length from Cloudflare')
reserved = list(raw_cid)

iface_addrs = (cfg.get('interface') or {}).get('addresses') or {}
v4 = str(iface_addrs.get('v4') or '172.16.0.2').strip()
v6 = str(iface_addrs.get('v6') or '').strip()
if v4 and '/' not in v4:
    v4 = f'{v4}/32'
if v6 and '/' not in v6:
    v6 = f'{v6}/128'

peers = cfg.get('peers') or []
peer_pub = str((peers[0] if peers else {}).get('public_key') or 'bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=').strip()

wg_cfg = {
    'private_key': priv_key,
    'v4': v4,
    'v6': v6,
    'peer_public_key': peer_pub,
    'endpoint': endpoint,
    'reserved': reserved,
    'mtu': 1280,
}

tmp_path = out_path + '.tmp'
try:
    with open(tmp_path, 'w', encoding='utf-8') as f:
        json.dump(wg_cfg, f, indent=2)
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp_path, 0o600)
    os.replace(tmp_path, out_path)
except Exception:
    try:
        os.unlink(tmp_path)
    except OSError:
        pass
    raise
PY
    printf '%s\n%s\n%s\n%s\n' "$priv_key" "$pub_key" "$wg_endpoint" "$out_path" | python3 "$reg_py" || reg_rc=$?
    rm -f "$reg_py"
    if [[ $reg_rc -ne 0 ]]; then
        error "向 Cloudflare 官方 API 注册 WireGuard 密钥失败（可能触发限流 429 或网络受阻）。"
        echo -e "${yellow}请检查网络连通性或稍后重试。${plain}"
        return 1
    fi
    chmod 600 "$out_path" 2>/dev/null || true
    success "Cloudflare 官方 WireGuard 独立密钥注册成功！"
    return 0
}

configure_warp_wg_manual() {
    local out_path="${1:-${WARP_WG_FILE}}"
    echo
    info "请输入您的 WireGuard / WARP 参数（输入 0 取消）："
    local m_priv m_v6 m_v4 m_res m_pub m_ep
    read -rp "1) 私钥 (private_key, Base64): " m_priv || return 1
    [[ "$m_priv" == "0" ]] && return 1
    read -rp "2) 分配的 IPv6 地址 (如 2606:4700:110::xxxx，可留空): " m_v6 || return 1
    [[ "$m_v6" == "0" ]] && return 1
    read -rp "3) 分配的 IPv4 地址 [默认: 172.16.0.2/32]: " m_v4 || return 1
    [[ "$m_v4" == "0" ]] && return 1
    m_v4=${m_v4:-172.16.0.2/32}
    read -rp "4) reserved (如 [123,45,67] / 123,45,67 / Base64 client_id): " m_res || return 1
    [[ "$m_res" == "0" ]] && return 1
    read -rp "5) 对端公钥 [默认: bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=]: " m_pub || return 1
    [[ "$m_pub" == "0" ]] && return 1
    m_pub=${m_pub:-bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=}
    read -rp "6) Endpoint [默认: engage.cloudflareclient.com:2408]: " m_ep || return 1
    [[ "$m_ep" == "0" ]] && return 1
    m_ep=${m_ep:-engage.cloudflareclient.com:2408}

    mkdir -p "${CONFIG_DIR}" 2>/dev/null || true
    local man_py man_rc=0
    man_py=$(mktemp) || { error "创建临时校验脚本失败。"; return 1; }
    cat > "$man_py" <<'PY'
import base64, ipaddress, json, os, re, sys

parts = sys.stdin.read().splitlines()
while len(parts) < 7:
    parts.append('')
priv, v4, v6, res_raw, pub, ep, out_path = [x.strip() for x in parts[:7]]

try:
    if len(base64.b64decode(priv.encode('ascii'), validate=True)) != 32:
        raise ValueError
except Exception:
    raise SystemExit('私钥必须为解码后 32 字节的标准 Base64！')

try:
    if len(base64.b64decode(pub.encode('ascii'), validate=True)) != 32:
        raise ValueError
except Exception:
    raise SystemExit('对端公钥必须为解码后 32 字节的标准 Base64！')

if not v4 and not v6:
    raise SystemExit('IPv4 与 IPv6 地址至少需要填写一项！')
if v4:
    v4 = v4 if '/' in v4 else f'{v4}/32'
    try:
        ipaddress.IPv4Interface(v4)
    except Exception:
        raise SystemExit('IPv4 地址格式无效！')
if v6:
    v6 = v6 if '/' in v6 else f'{v6}/128'
    try:
        ipaddress.IPv6Interface(v6)
    except Exception:
        raise SystemExit('IPv6 地址格式无效！')

ep_ok = False
m_ep6 = re.fullmatch(r'\[([0-9A-Fa-f:]+)\]:(\d{1,5})', ep)
m_ep4 = re.fullmatch(r'([A-Za-z0-9.-]+):(\d{1,5})', ep)
if m_ep6 and 1 <= int(m_ep6.group(2)) <= 65535:
    try:
        ipaddress.IPv6Address(m_ep6.group(1))
        ep_ok = True
    except Exception:
        pass
elif m_ep4 and 1 <= int(m_ep4.group(2)) <= 65535:
    ep_ok = True
if not ep_ok:
    raise SystemExit('Endpoint 格式无效！应为 host:port 或 [ipv6]:port。')

cleaned = res_raw.strip().strip('[]').strip()
if re.fullmatch(r'\d{1,3}\s*,\s*\d{1,3}\s*,\s*\d{1,3}', cleaned):
    reserved = [int(x.strip()) for x in cleaned.split(',')]
else:
    try:
        raw_cid = base64.b64decode(res_raw.strip().encode('ascii'), validate=True)
        if len(raw_cid) != 3:
            raise ValueError
        reserved = list(raw_cid)
    except Exception:
        raise SystemExit('reserved 格式无效！请填写如 [123,45,67]、123,45,67 或 3 字节 Base64 client_id。')

if any(x < 0 or x > 255 for x in reserved):
    raise SystemExit('reserved 数值必须在 0-255 之间！')

wg_cfg = {
    'private_key': priv,
    'v4': v4,
    'v6': v6,
    'peer_public_key': pub,
    'endpoint': ep,
    'reserved': reserved,
    'mtu': 1280,
}

tmp_path = out_path + '.tmp'
try:
    with open(tmp_path, 'w', encoding='utf-8') as f:
        json.dump(wg_cfg, f, indent=2)
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp_path, 0o600)
    os.replace(tmp_path, out_path)
except Exception:
    try:
        os.unlink(tmp_path)
    except OSError:
        pass
    raise
PY
    printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n' "$m_priv" "$m_v4" "$m_v6" "$m_res" "$m_pub" "$m_ep" "$out_path" | python3 "$man_py" || man_rc=$?
    rm -f "$man_py"
    if [[ $man_rc -ne 0 ]]; then
        error "参数校验未通过，未保存 WireGuard 配置。"
        return 1
    fi
    chmod 600 "$out_path" 2>/dev/null || true
    success "手动 WireGuard WARP 参数已校验暂存！"
    return 0
}

prompt_warp_strategy() {
    WARP_SELECTED_STRATEGY=""
    echo -e "\n请选择 WARP 出站 IP 协议栈策略："
    echo -e "  ${green}1.${plain} IPv4+IPv6 双栈出口(优先 IPv4)"
    echo -e "  ${green}2.${plain} 仅 IPv4 出口"
    echo -e "  ${green}3.${plain} 仅 IPv6 出口"
    local s_opt
    while true; do
        read -rp "请输入选项 [默认: 1, 按 0 取消]: " s_opt || return 1
        s_opt=${s_opt:-1}
        case "$s_opt" in
            1) WARP_SELECTED_STRATEGY="ForceIPv4v6"; return 0 ;;
            2) WARP_SELECTED_STRATEGY="ForceIPv4"; return 0 ;;
            3) WARP_SELECTED_STRATEGY="ForceIPv6"; return 0 ;;
            0) return 1 ;;
            *) warn "输入无效，请输入 0-3！" ;;
        esac
    done
}

set_xhttp_warp_egress() {
    local mode="$1"
    local strategy="${2:-${WARP_STRATEGY:-ForceIPv4v6}}"
    local wg_stage="${3:-}"
    local wg_src="${wg_stage:-${WARP_WG_FILE}}"
    local tmp_dir tmp backup
    if [[ ! -x "$XRAY_BIN" ]]; then
        error "未检测到可执行的 Xray 内核 (${XRAY_BIN})，无法切换路由！"
        return 1
    fi
    load_module xray service
    tmp_dir=$(mktemp -d "${CONFIG_DIR}/warp_cfg.XXXXXX") || return 1
    chmod 700 "$tmp_dir" 2>/dev/null || true
    tmp="${tmp_dir}/config.json"
    backup=$(mktemp "${CONFIG_FILE}.bak.XXXXXX") || { rm -rf "$tmp_dir"; return 1; }
    trap 'rm -rf "$tmp_dir"; rm -f "$backup"' RETURN
    cp -p "$CONFIG_FILE" "$backup" || { rm -rf "$tmp_dir"; rm -f "$backup"; trap - RETURN; return 1; }
    cp -f "$CONFIG_FILE" "$tmp" || { rm -rf "$tmp_dir"; rm -f "$backup"; trap - RETURN; return 1; }
    if ! apply_warp_outbound_to_config "$tmp" "$mode" "$strategy" "$wg_src"; then
        error "修改 Xray 路由配置失败，原配置未变更。"
        rm -rf "$tmp_dir" "$backup"; trap - RETURN
        return 1
    fi
    if ! commit_xray_config "$tmp"; then
        rm -rf "$tmp_dir" "$backup"; trap - RETURN
        return 1
    fi
    if ! restart_service "xray-only"; then
        error "服务未能使用新路由启动，正在恢复旧配置。"
        mv -f "$backup" "$CONFIG_FILE" 2>/dev/null || true
        restart_service "xray-only" || true
        rm -rf "$tmp_dir" "$backup"; trap - RETURN
        return 1
    fi
    if [[ "$mode" == "wg" && -n "$wg_stage" && -f "$wg_stage" ]]; then
        chmod 600 "$wg_stage" 2>/dev/null || true
        mv -f "$wg_stage" "$WARP_WG_FILE" || warn "Xray 已生效，但持久化 WireGuard 凭据文件失败。"
    fi
    rm -rf "$tmp_dir" "$backup"
    trap - RETURN
    return 0
}

toggle_cf_egress() {
    load_module env
    load_env_data
    clear
    show_logo
    echo -e "${cyan}========================================================================${plain}"
    echo -e "                  切换节点 4 出口分流模式 (WireGuard WARP)"
    echo -e "${cyan}========================================================================${plain}"

    if [[ -z "${CF_CDN_DOMAIN:-}" ]]; then
        warn "当前尚未配置节点 4 (入站 CDN)！"
        echo -e "请先在上一级菜单选择「1. 入站 CDN 设置」创建节点 4，再为节点 4 开启 WARP 出站。\n"
        read -n 1 -s -r -p "按任意键返回 Cloudflare CDN + WARP..." || true
        return 0
    fi

    local backend
    backend=$(get_warp_backend_mode)

    if [[ "$backend" == "wg" ]]; then
        echo -e "当前状态 : ${green}【● Cloudflare WARP 出口】${plain} (Xray 原生 WireGuard，策略: ${WARP_STRATEGY:-ForceIPv4v6})\n"
        echo -e "  ${green}1.${plain} 关闭 WARP，切换为【○ 原生 VPS 直连出口】"
        echo -e "  ${green}2.${plain} 调整 WARP 出站 IP 协议栈 (ForceIPv4v6 / ForceIPv4 / ForceIPv6)"
        echo -e "  ${green}3.${plain} 重新注册 / 更换 WireGuard 密钥"
        echo -e "  ${green}0.${plain} 取消返回"
        echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"
        local off_choice
        read -rp "请输入选项 [默认: 1]: " off_choice || return 0
        off_choice=${off_choice:-1}
        case "$off_choice" in
            1)
                info "正在更新 Xray 路由规则至原生直连..."
                set_xhttp_warp_egress off || { read -n 1 -s -r -p "按任意键返回 Cloudflare CDN + WARP..."; return 1; }
                success "已成功切换为【○ 原生 VPS 直连出口模式】！"
                echo -e "✅ 此时为 VPS 原生出站。\n"
                read -n 1 -s -r -p "按任意键返回 Cloudflare CDN + WARP..."
                ;;
            2)
                prompt_warp_strategy || return 0
                if set_xhttp_warp_egress wg "$WARP_SELECTED_STRATEGY"; then
                    WARP_STRATEGY="$WARP_SELECTED_STRATEGY"
                    save_env_data
                    success "WARP 出站 IP 协议栈已切换为: ${WARP_STRATEGY}！"
                fi
                read -n 1 -s -r -p "按任意键返回 Cloudflare CDN + WARP..."
                ;;
            3)
                local wg_stage="${WARP_WG_FILE}.stage"
                register_warp_wireguard "$wg_stage" || { rm -f "$wg_stage"; read -n 1 -s -r -p "按任意键返回 Cloudflare CDN + WARP..."; return 1; }
                if set_xhttp_warp_egress wg "${WARP_STRATEGY:-ForceIPv4v6}" "$wg_stage"; then
                    success "WireGuard 密钥已重新注册并生效！"
                else
                    rm -f "$wg_stage"
                fi
                read -n 1 -s -r -p "按任意键返回 Cloudflare CDN + WARP..."
                ;;
            0) return 0 ;;
            *) warn "输入无效！"; sleep 1 ;;
        esac
        return 0
    fi

    echo -e "当前状态 : ${yellow}【○ 原生 VPS 直连出口模式】${plain}\n"
    local need_reg=1 wg_stage=""
    if [[ -f "${WARP_WG_FILE}" ]]; then
        local reuse_ans
        read -rp "检测到已有 WireGuard 密钥配置，是否直接复用？[Y/n]: " reuse_ans || return 0
        case "${reuse_ans:-y}" in
            [yY]|[yY][eE][sS]) need_reg=0 ;;
        esac
    fi
    if [[ $need_reg -eq 1 ]]; then
        wg_stage="${WARP_WG_FILE}.stage"
        register_warp_wireguard "$wg_stage" || { rm -f "$wg_stage"; read -n 1 -s -r -p "按任意键返回 Cloudflare CDN + WARP..."; return 1; }
    fi
    prompt_warp_strategy || { [[ -n "$wg_stage" ]] && rm -f "$wg_stage"; return 0; }
    info "正在校验并应用 Xray 原生 WireGuard WARP 出站..."
    if ! set_xhttp_warp_egress wg "$WARP_SELECTED_STRATEGY" "$wg_stage"; then
        [[ -n "$wg_stage" ]] && rm -f "$wg_stage"
        read -n 1 -s -r -p "按任意键返回 Cloudflare CDN + WARP..."
        return 1
    fi
    WARP_STRATEGY="$WARP_SELECTED_STRATEGY"
    save_env_data
    success "已成功切换为【● Cloudflare WARP (Xray 原生 WireGuard)】出口模式！"
    info "当前策略: ${WARP_STRATEGY}（纯用户态 noKernelTun，无额外守护进程，请确保 VPS 允许出站 UDP 2408）。"
    echo
    show_warp_success_card
    echo
    read -n 1 -s -r -p "按任意键返回 Cloudflare CDN + WARP..."
}
