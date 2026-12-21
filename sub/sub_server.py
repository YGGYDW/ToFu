#!/usr/bin/env python3
# ToFu Modular Adaptive Subscription Server v2.0
import os, sys, json, base64, hmac, socket, ssl, subprocess, threading, urllib.parse
from http.server import HTTPServer, BaseHTTPRequestHandler
from socketserver import ThreadingMixIn

DATA_FILE = os.environ.get('TOFU_DATA_FILE', '/etc/tofu/node_info.env')

def _check_openssl_cert(cert_file, domain, require_trusted):
    try:
        chk_exp = subprocess.run(
            ['openssl', 'x509', '-in', cert_file, '-noout', '-checkend', '0'],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5
        )
        if chk_exp.returncode != 0:
            return False, 'expired'
    except Exception:
        return (False, 'check_failed') if require_trusted else (True, 'ok')

    if require_trusted:
        try:
            chk_id = subprocess.run(
                ['openssl', 'x509', '-in', cert_file, '-noout', '-subject', '-issuer'],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5, universal_newlines=True
            )
            if chk_id.returncode != 0:
                return False, 'check_failed'
            subj = ''
            iss = ''
            for line in chk_id.stdout.splitlines():
                if line.startswith('subject='):
                    subj = line[len('subject='):].strip()
                elif line.startswith('issuer='):
                    iss = line[len('issuer='):].strip()
            if subj and iss and subj == iss:
                return False, 'self_signed'
        except Exception:
            return False, 'check_failed'

        try:
            verify_cmd = ['openssl', 'verify', '-untrusted', cert_file, cert_file]
            chk_trust = subprocess.run(
                verify_cmd,
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5, universal_newlines=True
            )
            if chk_trust.returncode != 0:
                err_t = (chk_trust.stdout + chk_trust.stderr).lower()
                if 'self signed' in err_t or 'self-signed' in err_t:
                    return False, 'self_signed'
                return False, 'untrusted'
        except Exception:
            return False, 'check_failed'

        try:
            chk_host = subprocess.run(
                ['openssl', 'x509', '-in', cert_file, '-noout', '-checkhost', domain],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5, universal_newlines=True
            )
            out_h = (chk_host.stdout + chk_host.stderr).lower()
            if 'unknown option' not in out_h and 'unrecognized' not in out_h:
                if chk_host.returncode != 0 or 'does not match' in out_h or 'does match certificate' not in out_h:
                    return False, 'domain_mismatch'
        except Exception:
            return False, 'check_failed'

    return True, 'ok'

def resolve_tls_config(env):
    config_dir = os.path.dirname(DATA_FILE) or '/etc/tofu'
    certs_dir = os.path.join(config_dir, 'certs')
    sub_https = env.get('SUB_HTTPS', 'auto').strip().lower()
    if sub_https == '0':
        return {'enabled': False, 'domain': '', 'cert': '', 'key': '', 'source': '', 'reason': 'disabled'}

    sub_domain = env.get('SUB_DOMAIN', '').strip()
    hy2_mode = env.get('HY2_MODE', '1').strip()
    hy2_domain = env.get('HY2_DOMAIN', '').strip()

    sub_crt = os.path.join(certs_dir, 'sub.crt')
    sub_key = os.path.join(certs_dir, 'sub.key')
    hy2_crt = os.path.join(certs_dir, 'hy2.crt')
    hy2_key = os.path.join(certs_dir, 'hy2.key')

    domain = ''
    cert_file = ''
    key_file = ''
    source = ''

    if sub_domain:
        if os.path.isfile(sub_crt) and os.path.isfile(sub_key):
            domain, cert_file, key_file, source = sub_domain, sub_crt, sub_key, 'sub'
        else:
            return {'enabled': False, 'domain': sub_domain, 'cert': sub_crt, 'key': sub_key, 'source': 'sub', 'reason': 'cert_missing'}
    elif hy2_mode == '2' and hy2_domain and os.path.isfile(hy2_crt) and os.path.isfile(hy2_key):
        domain, cert_file, key_file, source = hy2_domain, hy2_crt, hy2_key, 'hy2'
    else:
        return {'enabled': False, 'domain': '', 'cert': '', 'key': '', 'source': '', 'reason': 'no_domain'}

    try:
        if os.path.getsize(cert_file) <= 0 or os.path.getsize(key_file) <= 0:
            return {'enabled': False, 'domain': domain, 'cert': cert_file, 'key': key_file, 'source': source, 'reason': 'cert_empty'}
    except OSError:
        return {'enabled': False, 'domain': domain, 'cert': cert_file, 'key': key_file, 'source': source, 'reason': 'cert_missing'}

    try:
        try:
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        except AttributeError:
            ctx = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
        ctx.load_cert_chain(certfile=cert_file, keyfile=key_file)
    except Exception:
        return {'enabled': False, 'domain': domain, 'cert': cert_file, 'key': key_file, 'source': source, 'reason': 'cert_invalid'}

    require_trusted = (sub_https != '1')
    ok, reason = _check_openssl_cert(cert_file, domain, require_trusted)
    if not ok:
        return {'enabled': False, 'domain': domain, 'cert': cert_file, 'key': key_file, 'source': source, 'reason': reason}

    return {'enabled': True, 'domain': domain, 'cert': cert_file, 'key': key_file, 'source': source, 'reason': 'ok'}

def load_env():
    env = {}
    if not os.path.exists(DATA_FILE):
        return env
    try:
        with open(DATA_FILE, 'r', encoding='utf-8', errors='replace') as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith('#') or '=' not in line:
                    continue
                k, v = line.split('=', 1)
                k = k.strip()
                v = v.strip()
                if len(v) >= 2 and v[0] == v[-1] and v[0] in ('"', "'"):
                    v = v[1:-1]
                env[k] = v
    except Exception:
        pass
    return env

def _safe_int(val, default):
    s = str(val or '').strip()
    if s.isdigit():
        n = int(s)
        if 1 <= n <= 65535:
            return n
    return default

def _certificate_sha256_pin(value):
    fingerprint = str(value or '').replace(':', '').strip()
    if len(fingerprint) != 64 or any(c not in '0123456789abcdefABCDEF' for c in fingerprint):
        return ''
    return fingerprint.lower()

def _singbox_certificate_sha256(value):
    fingerprint = _certificate_sha256_pin(value)
    if not fingerprint:
        return ''
    return base64.b64encode(bytes.fromhex(fingerprint)).decode('ascii')

def _resolve_export_ip(env):
    ip_mode = str(env.get('IP_MODE', 'auto') or 'auto').strip().lower()
    v4 = str(env.get('IPV4', '') or '').strip()
    v6 = str(env.get('IPV6', '') or '').strip()
    base_ip = str(env.get('IP', '') or '').strip()
    if ip_mode == '4' and v4:
        return v4
    if ip_mode == '6' and v6:
        return v6
    if ip_mode == '4' and base_ip and ':' not in base_ip:
        return base_ip
    if ip_mode == '6' and base_ip and ':' in base_ip:
        return base_ip
    return base_ip or v4 or v6 or '127.0.0.1'

def _clean_prefix(env):
    raw = str(env.get('NODE_PREFIX', '') or '')
    cleaned = ''.join(
        ch for ch in raw
        if ord(ch) >= 0x20 and ord(ch) != 0x7f and ch not in ('\u2028', '\u2029', '"', "'", '\\', '$', '`', '#', '/', '?', '&')
    )
    return cleaned.strip()[:24].strip()

def _prefixed(name, env):
    prefix = _clean_prefix(env)
    return f'{prefix}-{name}' if prefix else name

def generate_links(env):
    ip = _resolve_export_ip(env)
    host_ip = f'[{ip}]' if ':' in ip else ip
    uuid = env.get('UUID', '')
    p_reality = str(_safe_int(env.get('PORT_REALITY'), 443))
    p_hy2 = str(_safe_int(env.get('PORT_HY2'), 8443))
    p_hop = env.get('PORT_HOP_PORTS', '20000-50000')
    p_xhttp = str(_safe_int(env.get('PORT_XHTTP'), 2053))
    sni_reality = env.get('REALITY_SNI', 'itunes.apple.com')
    pbk_reality = env.get('REALITY_PUBLIC_KEY', '')
    sid_reality = env.get('REALITY_SHORT_ID', '')
    hy2_mode = env.get('HY2_MODE', '1')
    hy2_domain = env.get('HY2_DOMAIN', '')
    hy2_pin = env.get('HY2_PIN_SHA256', '')
    cert_sha = env.get('CERT_SHA256', '')
    tls_sni = env.get('TLS_SNI', sni_reality)

    frag_r = urllib.parse.quote(_prefixed('REALITY-VLESS+XTLS-Vision-（主力节点）', env), safe='-._~')
    frag_h = urllib.parse.quote(_prefixed('Hysteria 2-（UDP端口跳跃）', env), safe='-._~')
    frag_x = urllib.parse.quote(_prefixed('XHTTP-VLESS+TLS', env), safe='-._~')

    sni_r_q = urllib.parse.quote(sni_reality, safe='-._~')
    pbk_q = urllib.parse.quote(pbk_reality, safe='-._~')
    sid_q = urllib.parse.quote(sid_reality, safe='-._~')
    tls_sni_q = urllib.parse.quote(tls_sni, safe='-._~')
    link_reality = f'vless://{uuid}@{host_ip}:{p_reality}?encryption=none&flow=xtls-rprx-vision&security=reality&sni={sni_r_q}&fp=chrome&pbk={pbk_q}&sid={sid_q}&type=tcp#{frag_r}'

    hop_uri = p_hop.replace(':', '-') if p_hop else ''
    hop_esc = urllib.parse.quote(hop_uri, safe='-._~') if hop_uri else ''
    hop_params = f'mport={hop_esc}&ports={hop_esc}&' if hop_uri else ''
    if hy2_mode == '2' and hy2_domain:
        hy2_sni_q = urllib.parse.quote(hy2_domain, safe='-._~')
        hy2_host_q = urllib.parse.quote(hy2_domain, safe='.-_~')
        link_hy2 = f'hysteria2://{uuid}@{hy2_host_q}:{p_hy2}?{hop_params}security=tls&alpn=h3&sni={hy2_sni_q}#{frag_h}'
    else:
        pin_param = f'pinSHA256={hy2_pin}&' if hy2_pin else ''
        link_hy2 = f'hysteria2://{uuid}@{host_ip}:{p_hy2}?{hop_params}security=tls&alpn=h3&{pin_param}sni={tls_sni_q}#{frag_h}'

    xhttp_has_domain_cert = (env.get('XHTTP_REUSE_HY2_CERT', '0') == '1' and hy2_mode == '2' and bool(hy2_domain))
    if xhttp_has_domain_cert:
        xhttp_host_q = urllib.parse.quote(hy2_domain, safe='.-_~')
        xhttp_sni_q = urllib.parse.quote(hy2_domain, safe='-._~')
        link_xhttp = f'vless://{uuid}@{xhttp_host_q}:{p_xhttp}?encryption=none&security=tls&sni={xhttp_sni_q}&type=xhttp&path=%2Fxraybox-{uuid}&mode=auto#{frag_x}'
    else:
        pin_x_params = f'&pcs={cert_sha}&pinnedPeerCertSha256={cert_sha}' if cert_sha else ''
        link_xhttp = f'vless://{uuid}@{host_ip}:{p_xhttp}?encryption=none&security=tls&sni={tls_sni_q}&type=xhttp&path=%2Fxraybox-{uuid}&mode=auto{pin_x_params}#{frag_x}'

    cf_domain = env.get('CF_CDN_DOMAIN', '').strip()
    p_cdn = str(_safe_int(env.get('CF_CDN_PORT'), 2083))
    link_cdn = ""
    if cf_domain:
        cf_host_q = urllib.parse.quote(cf_domain, safe='.-_~')
        cf_sni_q = urllib.parse.quote(cf_domain, safe='-._~')
        frag_cdn = urllib.parse.quote(_prefixed('XHTTP-（CDN可换优选IP）', env), safe='-._~')
        link_cdn = f'vless://{uuid}@{cf_host_q}:{p_cdn}?encryption=none&security=tls&sni={cf_sni_q}&host={cf_sni_q}&alpn=h2%2Chttp%2F1.1&fp=chrome&type=xhttp&path=%2Fxraybox-{uuid}&mode=packet-up#{frag_cdn}'

    return link_reality, link_hy2, link_xhttp, link_cdn

def generate_clash_yaml(env, profile='default'):
    ip = _resolve_export_ip(env)
    uuid = env.get('UUID', '')
    p_reality = _safe_int(env.get('PORT_REALITY'), 443)
    p_hy2 = _safe_int(env.get('PORT_HY2'), 8443)
    p_hop = env.get('PORT_HOP_PORTS', '20000-50000')
    p_xhttp = _safe_int(env.get('PORT_XHTTP'), 2053)
    sni_reality = env.get('REALITY_SNI', 'itunes.apple.com')
    pbk_reality = env.get('REALITY_PUBLIC_KEY', '')
    sid_reality = env.get('REALITY_SHORT_ID', '')
    hy2_mode = env.get('HY2_MODE', '1')
    hy2_domain = env.get('HY2_DOMAIN', '')
    tls_sni = env.get('TLS_SNI', sni_reality)

    hy2_has_domain_cert = (hy2_mode == '2' and bool(hy2_domain))
    hy2_server = hy2_domain if hy2_has_domain_cert else ip
    hy2_sni = hy2_domain if hy2_has_domain_cert else tls_sni
    hy2_fingerprint = '' if hy2_has_domain_cert else _certificate_sha256_pin(env.get('HY2_PIN_SHA256'))
    yaml_ip = f'"{ip}"' if ':' in ip else ip
    yaml_hy2_server = f'"{hy2_server}"' if ':' in hy2_server else hy2_server

    n_reality = _prefixed('REALITY-主力节点', env)
    n_hy2 = _prefixed('Hy2-端口跳跃', env)
    n_xhttp = _prefixed('XHTTP', env)
    n_cdn = _prefixed('XHTTP-CDN优选', env)

    yaml_parts = [
        'port: 7890',
        'socks-port: 7891',
        'allow-lan: false',
        'mode: rule',
        'log-level: info',
        'unified-delay: true',
        '',
    ]

    if profile != 'lite':
        yaml_parts.extend([
            'dns:',
            '  enable: true',
            '  ipv6: true',
            '  respect-rules: true',
            '  enhanced-mode: fake-ip',
            '  fake-ip-range: 198.18.0.1/16',
            '  fake-ip-filter:',
            '    - "+.lan"',
            '    - "+.local"',
            '    - "+.msftconnecttest.com"',
            '    - "+.msftncsi.com"',
            '    - "pool.ntp.org"',
            '  default-nameserver:',
            '    - 223.5.5.5',
            '    - 119.29.29.29',
            '  proxy-server-nameserver:',
            '    - https://223.5.5.5/dns-query',
            '    - https://doh.pub/dns-query',
            '  direct-nameserver:',
            '    - https://223.5.5.5/dns-query',
            '    - https://doh.pub/dns-query',
            '  nameserver-policy:',
            '    "geosite:cn,private":',
            '      - https://223.5.5.5/dns-query',
            '      - https://doh.pub/dns-query',
            '  nameserver:',
            '    - https://1.1.1.1/dns-query',
            '    - https://8.8.8.8/dns-query',
            '',
        ])

    yaml_parts.extend([
        'proxies:',
        f'  - name: "{n_reality}"',
        '    type: vless',
        f'    server: {yaml_ip}',
        f'    port: {p_reality}',
        f'    uuid: {uuid}',
        '    network: tcp',
        '    tls: true',
        '    udp: true',
        '    flow: xtls-rprx-vision',
        f'    servername: {sni_reality}',
        '    reality-opts:',
        f'      public-key: "{pbk_reality}"',
        f'      short-id: "{sid_reality}"',
        '      support-x25519mlkem768: true',
        '    client-fingerprint: chrome',
        '',
        f'  - name: "{n_hy2}"',
        '    type: hysteria2',
        f'    server: {yaml_hy2_server}',
        f'    port: {p_hy2}',
    ])
    if p_hop:
        yaml_parts.append(f'    ports: "{p_hop.replace(":", "-")}"')
    yaml_parts.extend([
        f'    password: {uuid}',
        f'    sni: {hy2_sni}',
        '    skip-cert-verify: false',
    ])
    if hy2_fingerprint:
        yaml_parts.append(f'    fingerprint: "{":".join(hy2_fingerprint[i:i + 2] for i in range(0, 64, 2)).upper()}"')
    yaml_parts.append('')

    xhttp_has_domain_cert = (env.get('XHTTP_REUSE_HY2_CERT', '0') == '1' and hy2_has_domain_cert)
    xhttp_server = yaml_hy2_server if xhttp_has_domain_cert else yaml_ip
    xhttp_sni = hy2_domain if xhttp_has_domain_cert else tls_sni
    cert_fingerprint = '' if xhttp_has_domain_cert else _certificate_sha256_pin(env.get('CERT_SHA256'))
    yaml_parts.extend([
        f'  - name: "{n_xhttp}"',
        '    type: vless',
        f'    server: {xhttp_server}',
        f'    port: {p_xhttp}',
        f'    uuid: {uuid}',
        '    network: xhttp',
        '    tls: true',
        '    udp: true',
        f'    servername: {xhttp_sni}',
        '    xhttp-opts:',
        f'      path: /xraybox-{uuid}',
        '      mode: auto',
        '    skip-cert-verify: false',
    ])
    if cert_fingerprint:
        yaml_parts.append(f'    fingerprint: "{":".join(cert_fingerprint[i:i + 2] for i in range(0, 64, 2)).upper()}"')
    yaml_parts.append('')

    cf_domain = env.get('CF_CDN_DOMAIN', '').strip()
    p_cdn = _safe_int(env.get('CF_CDN_PORT'), 2053)
    if cf_domain:
        yaml_parts.extend([
            f'  - name: "{n_cdn}"',
            '    type: vless',
            f'    server: {cf_domain}',
            f'    port: {p_cdn}',
            f'    uuid: {uuid}',
            '    network: xhttp',
            '    tls: true',
            '    udp: true',
            f'    servername: {cf_domain}',
            '    alpn:',
            '      - h2',
            '      - http/1.1',
            '    client-fingerprint: chrome',
            '    xhttp-opts:',
            f'      host: {cf_domain}',
            f'      path: /xraybox-{uuid}',
            '      mode: packet-up',
            ''
        ])

    pg_proxies = ['      - "自动选择"', f'      - "{n_reality}"', f'      - "{n_hy2}"', f'      - "{n_xhttp}"']
    if cf_domain:
        pg_proxies.append(f'      - "{n_cdn}"')
    pg_proxies.append('      - "DIRECT"')

    auto_proxies = [f'      - "{n_reality}"', f'      - "{n_hy2}"', f'      - "{n_xhttp}"']
    if cf_domain:
        auto_proxies.append(f'      - "{n_cdn}"')

    rules_part = [
        'rules:',
        '  - GEOSITE,private,DIRECT',
        '  - GEOSITE,cn,DIRECT',
        '  - GEOIP,LAN,DIRECT,no-resolve',
        '  - GEOIP,CN,DIRECT,no-resolve',
        '  - MATCH,节点选择',
        ''
    ] if profile != 'lite' else [
        'rules:',
        '  - GEOIP,LAN,DIRECT,no-resolve',
        '  - GEOIP,CN,DIRECT,no-resolve',
        '  - MATCH,节点选择',
        ''
    ]

    yaml_parts.extend([
        'proxy-groups:',
        '  - name: "节点选择"',
        '    type: select',
        '    proxies:'
    ] + pg_proxies + [
        '',
        '  - name: "自动选择"',
        '    type: url-test',
        '    url: http://www.gstatic.com/generate_204',
        '    interval: 300',
        '    tolerance: 50',
        '    proxies:'
    ] + auto_proxies + [''] + rules_part)
    return '\n'.join(yaml_parts)

def generate_singbox_json(env, profile='default', include_xhttp=True):
    ip = _resolve_export_ip(env)
    uuid = env.get('UUID', '')
    p_reality = _safe_int(env.get('PORT_REALITY'), 443)
    p_hy2 = _safe_int(env.get('PORT_HY2'), 8443)
    p_hop = env.get('PORT_HOP_PORTS', '20000-50000')
    p_xhttp = _safe_int(env.get('PORT_XHTTP'), 2053)
    sni_reality = env.get('REALITY_SNI', 'itunes.apple.com')
    pbk_reality = env.get('REALITY_PUBLIC_KEY', '')
    sid_reality = env.get('REALITY_SHORT_ID', '')
    hy2_mode = env.get('HY2_MODE', '1')
    hy2_domain = env.get('HY2_DOMAIN', '')
    tls_sni = env.get('TLS_SNI', sni_reality)

    hy2_has_domain_cert = (hy2_mode == '2' and bool(hy2_domain))
    hy2_server = hy2_domain if hy2_has_domain_cert else ip
    hy2_sni = hy2_domain if hy2_has_domain_cert else tls_sni
    hy2_pin = '' if hy2_has_domain_cert else _singbox_certificate_sha256(env.get('HY2_PIN_SHA256'))

    n_reality = _prefixed('REALITY-主力节点', env)
    n_hy2 = _prefixed('Hy2-端口跳跃', env)
    n_xhttp = _prefixed('XHTTP', env)
    n_cdn = _prefixed('XHTTP-CDN优选', env)

    hop_list = [p.strip().replace('-', ':') for p in p_hop.split(',') if p.strip()]
    cf_domain = env.get('CF_CDN_DOMAIN', '').strip()
    p_cdn = _safe_int(env.get('CF_CDN_PORT'), 2053)

    sel_outbounds = ['自动选择', n_reality, n_hy2]
    test_outbounds = [n_reality, n_hy2]
    if include_xhttp:
        sel_outbounds.append(n_xhttp)
        test_outbounds.append(n_xhttp)
        if cf_domain:
            sel_outbounds.append(n_cdn)
            test_outbounds.append(n_cdn)
    sel_outbounds.append('direct')

    hy2_outbound = {
        'type': 'hysteria2',
        'tag': n_hy2,
        'server': hy2_server,
        'password': uuid,
        'tls': {
            'enabled': True,
            'server_name': hy2_sni,
            'insecure': False
        }
    }
    if hy2_pin:
        hy2_outbound['tls']['certificate_sha256'] = [hy2_pin]
    if hop_list:
        hy2_outbound['server_ports'] = hop_list
        hy2_outbound['hop_interval'] = '30s'
    else:
        hy2_outbound['server_port'] = p_hy2

    outbounds = [
        {
            'type': 'selector',
            'tag': '节点选择',
            'outbounds': sel_outbounds
        },
        {
            'type': 'urltest',
            'tag': '自动选择',
            'outbounds': test_outbounds,
            'url': 'http://www.gstatic.com/generate_204',
            'interval': '3m'
        },
        {
            'type': 'vless',
            'tag': n_reality,
            'server': ip,
            'server_port': p_reality,
            'uuid': uuid,
            'flow': 'xtls-rprx-vision',
            'tls': {
                'enabled': True,
                'server_name': sni_reality,
                'utls': {'enabled': True, 'fingerprint': 'chrome'},
                'reality': {
                    'enabled': True,
                    'public_key': pbk_reality,
                    'short_id': sid_reality
                }
            }
        },
        hy2_outbound,
    ]

    if include_xhttp:
        xhttp_has_domain_cert = (env.get('XHTTP_REUSE_HY2_CERT', '0') == '1' and hy2_has_domain_cert)
        xhttp_server = hy2_domain if xhttp_has_domain_cert else ip
        xhttp_sni = hy2_domain if xhttp_has_domain_cert else tls_sni
        xhttp_tls = {
            'enabled': True,
            'server_name': xhttp_sni,
            'insecure': False
        }
        xhttp_pin = '' if xhttp_has_domain_cert else _singbox_certificate_sha256(env.get('CERT_SHA256'))
        if xhttp_pin:
            xhttp_tls['certificate_sha256'] = [xhttp_pin]
        outbounds.append({
            'type': 'vless',
            'tag': n_xhttp,
            'server': xhttp_server,
            'server_port': p_xhttp,
            'uuid': uuid,
            'transport': {
                'type': 'xhttp',
                'path': f'/xraybox-{uuid}',
                'mode': 'auto'
            },
            'tls': xhttp_tls
        })
        if cf_domain:
            outbounds.append({
                'type': 'vless',
                'tag': n_cdn,
                'server': cf_domain,
                'server_port': p_cdn,
                'uuid': uuid,
                'transport': {
                    'type': 'xhttp',
                    'host': cf_domain,
                    'path': f'/xraybox-{uuid}',
                    'mode': 'packet-up'
                },
                'tls': {
                    'enabled': True,
                    'server_name': cf_domain,
                    'alpn': ['h2', 'http/1.1'],
                    'utls': {'enabled': True, 'fingerprint': 'chrome'}
                }
            })

    outbounds.append({'type': 'direct', 'tag': 'direct'})

    cfg = {
        'outbounds': outbounds,
        'route': {
            'final': '节点选择',
            'auto_detect_interface': True
        }
    }
    if profile == 'full':
        cfg['dns'] = {
            'servers': [
                {
                    'tag': 'dns-cn',
                    'type': 'udp',
                    'server': '223.5.5.5',
                    'server_port': 53
                },
                {
                    'tag': 'dns-proxy',
                    'type': 'https',
                    'server': '1.1.1.1',
                    'detour': '节点选择'
                },
                {
                    'tag': 'fakeip',
                    'type': 'fakeip',
                    'inet4_range': '198.18.0.0/15',
                    'inet6_range': 'fc00::/18'
                }
            ],
            'rules': [
                {'rule_set': ['geosite-cn'], 'action': 'route', 'server': 'dns-cn'},
                {'query_type': ['A', 'AAAA'], 'action': 'route', 'server': 'fakeip'}
            ],
            'final': 'dns-proxy',
            'strategy': 'prefer_ipv4'
        }
        cfg['route'] = {
            'default_domain_resolver': 'dns-cn',
            'auto_detect_interface': True,
            'rule_set': [
                {
                    'tag': 'geosite-cn',
                    'type': 'remote',
                    'format': 'binary',
                    'url': 'https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geosite/cn.srs'
                },
                {
                    'tag': 'geoip-cn',
                    'type': 'remote',
                    'format': 'binary',
                    'url': 'https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geoip/cn.srs'
                }
            ],
            'rules': [
                {'action': 'sniff'},
                {'protocol': ['dns'], 'action': 'hijack-dns'},
                {'ip_is_private': True, 'action': 'route', 'outbound': 'direct'},
                {'rule_set': ['geosite-cn'], 'action': 'route', 'outbound': 'direct'},
                {'rule_set': ['geoip-cn'], 'action': 'route', 'outbound': 'direct'}
            ],
            'final': '节点选择'
        }
    return json.dumps(cfg, indent=2, ensure_ascii=False)

def _create_sub_server(port, handler, ssl_ctx):
    conn_sem = threading.BoundedSemaphore(64)

    class ToFuSubMixin(ThreadingMixIn):
        daemon_threads = True
        def handle_error(self, request, client_address):
            pass
        def process_request_thread(self, request, client_address):
            if not conn_sem.acquire(blocking=False):
                try:
                    self.shutdown_request(request)
                except Exception:
                    pass
                return
            try:
                super().process_request_thread(request, client_address)
            finally:
                conn_sem.release()
        def finish_request(self, request, client_address):
            try:
                request.settimeout(10.0)
            except Exception:
                pass
            if ssl_ctx is not None:
                try:
                    conn = ssl_ctx.wrap_socket(request, server_side=True)
                except Exception:
                    return
                raw_sock = None
                try:
                    self.RequestHandlerClass(conn, client_address, self)
                finally:
                    try:
                        conn.settimeout(0.25)
                        raw_sock = conn.unwrap()
                    except Exception:
                        pass
                    try:
                        conn.close()
                    except Exception:
                        pass
                    if raw_sock is not None:
                        try:
                            raw_sock.close()
                        except Exception:
                            pass
            else:
                super().finish_request(request, client_address)

    try:
        class DualStackServer(ToFuSubMixin, HTTPServer):
            address_family = socket.AF_INET6
            def server_bind(self):
                self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
                super().server_bind()
        return DualStackServer(('::', port), handler)
    except OSError:
        class FallbackThreadedServer(ToFuSubMixin, HTTPServer):
            pass
        return FallbackThreadedServer(('0.0.0.0', port), handler)

class SubHandler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, format, *args):
        pass

    def _send_text_response(self, content, content_type, disposition=None, include_sub_info=True, head_only=False):
        body = content.encode('utf-8')
        self.send_response(200)
        self.send_header('Content-Type', content_type)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Connection', 'close')
        if disposition:
            self.send_header('Content-Disposition', disposition)
        if include_sub_info:
            self.send_header('Subscription-Userinfo', 'upload=0; download=0; total=0')
        self.end_headers()
        if not head_only:
            self.wfile.write(body)
        self.wfile.flush()
        self.close_connection = True

    def _send_error_close(self, code, message, head_only=False):
        body = message.encode('utf-8')
        self.send_response(code)
        self.send_header('Content-Type', 'text/plain; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Connection', 'close')
        self.end_headers()
        if not head_only:
            self.wfile.write(body)
        self.wfile.flush()
        self.close_connection = True

    def do_HEAD(self):
        self._handle_request(head_only=True)

    def do_GET(self):
        self._handle_request(head_only=False)

    def _handle_request(self, head_only=False):
        env = load_env()
        token = env.get('SUB_TOKEN', '')
        enabled = env.get('SUB_ENABLED', '1')

        if enabled != '1' or not token:
            self._send_error_close(404, 'Subscription Disabled', head_only=head_only)
            return

        parsed = urllib.parse.urlparse(self.path)
        req_path = parsed.path.rstrip('/')
        suffix = ''
        token_ok = False
        if req_path.startswith('/sub/'):
            rest = req_path[5:]
            if '/' in rest:
                cand_tok, suffix = rest.split('/', 1)
                suffix = '/' + suffix
            else:
                cand_tok = rest
            token_ok = hmac.compare_digest(cand_tok, token)

        suffix_target_map = {
            '': '',
            '/clash.yaml': 'clash',
            '/singbox.json': 'singbox',
            '/nodes.txt': 'v2ray',
        }
        if not token_ok or suffix not in suffix_target_map:
            self._send_error_close(404, 'Not Found', head_only=head_only)
            return

        query = urllib.parse.parse_qs(parsed.query)
        q_target = (query.get('target', [''])[0] or query.get('type', [''])[0]).strip().lower()
        p_target = suffix_target_map[suffix]
        if q_target and q_target not in ('clash', 'singbox', 'sing-box', 'v2ray', 'base64', 'links'):
            self._send_error_close(400, 'Invalid target format', head_only=head_only)
            return
        req_type = p_target or q_target
        req_profile = (query.get('profile', ['default'])[0] or 'default').strip().lower()
        req_flavor = (query.get('flavor', [''])[0] or '').strip().lower()
        req_xhttp = (query.get('xhttp', [''])[0] or '').strip().lower()
        include_xhttp = not (req_flavor in ('official', 'upstream') or req_xhttp == '0')
        ua = self.headers.get('User-Agent', '').lower()

        link_r, link_h, link_x, link_cdn = generate_links(env)

        if req_type in ('v2ray', 'base64', 'links') or (not req_type and 'karing' in ua):
            all_links = f'{link_r}\n{link_h}\n{link_x}\n'
            if link_cdn:
                all_links += f'{link_cdn}\n'
            b64_data = base64.b64encode(all_links.encode('utf-8')).decode('utf-8')
            self._send_text_response(
                b64_data,
                'text/plain; charset=utf-8',
                include_sub_info=True,
                head_only=head_only
            )
            return

        if req_type == 'clash' or (not req_type and any(k in ua for k in ['clash', 'mihomo', 'stash', 'verge'])):
            self._send_text_response(
                generate_clash_yaml(env, profile=req_profile),
                'text/yaml; charset=utf-8',
                disposition='attachment; filename="tofu_clash.yaml"',
                include_sub_info=True,
                head_only=head_only
            )
            return

        if req_type in ['singbox', 'sing-box'] or (not req_type and any(k in ua for k in ['sing-box', 'singbox', 'nekobox'])):
            self._send_text_response(
                generate_singbox_json(env, profile=req_profile, include_xhttp=include_xhttp),
                'application/json; charset=utf-8',
                disposition='attachment; filename="tofu_singbox.json"',
                include_sub_info=False,
                head_only=head_only
            )
            return

        all_links = f'{link_r}\n{link_h}\n{link_x}\n'
        if link_cdn:
            all_links += f'{link_cdn}\n'
        b64_data = base64.b64encode(all_links.encode('utf-8')).decode('utf-8')
        self._send_text_response(
            b64_data,
            'text/plain; charset=utf-8',
            include_sub_info=True,
            head_only=head_only
        )

def build_link_bundle(env):
    l_r, l_h, l_x, l_c = generate_links(env)
    return {
        'export_ip': _resolve_export_ip(env),
        'labels': {
            'reality': _prefixed('REALITY-VLESS+XTLS-Vision-（主力节点）', env),
            'hy2': _prefixed('Hysteria 2-（UDP端口跳跃）', env),
            'xhttp': _prefixed('XHTTP-VLESS+TLS', env),
            'cdn': _prefixed('XHTTP-（CDN可换优选IP）', env) if l_c else '',
        },
        'links': {
            'reality': l_r,
            'hy2': l_h,
            'xhttp': l_x,
            'cdn': l_c,
        },
    }

def main():
    env = load_env()
    if '--print-links' in sys.argv:
        print(json.dumps(build_link_bundle(env), ensure_ascii=False))
        return
    if '--print-url' in sys.argv:
        ip = _resolve_export_ip(env) or '127.0.0.1'
        host_ip = f'[{ip}]' if ':' in ip else ip
        port = str(_safe_int(env.get('SUB_PORT'), 54328))
        token = env.get('SUB_TOKEN', '')
        tls = resolve_tls_config(env)
        proto = 'https' if tls['enabled'] else 'http'
        host = tls['domain'] if tls['enabled'] else host_ip
        url = f'{proto}://{host}:{port}/sub/{token}'
        print(json.dumps({
            'proto': proto,
            'host': host,
            'port': port,
            'url': url,
            'enabled': tls['enabled'],
            'domain': tls['domain'],
            'source': tls['source'],
            'reason': tls['reason'],
        }, ensure_ascii=False))
        return

    port = _safe_int(env.get('SUB_PORT'), 54328)
    tls = resolve_tls_config(env)
    ssl_ctx = None
    if tls['enabled']:
        try:
            try:
                ssl_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            except AttributeError:
                ssl_ctx = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
            if hasattr(ssl, 'TLSVersion') and hasattr(ssl_ctx, 'minimum_version'):
                ssl_ctx.minimum_version = ssl.TLSVersion.TLSv1_2
            else:
                if hasattr(ssl, 'OP_NO_TLSv1'):
                    ssl_ctx.options |= ssl.OP_NO_TLSv1
                if hasattr(ssl, 'OP_NO_TLSv1_1'):
                    ssl_ctx.options |= ssl.OP_NO_TLSv1_1
            ssl_ctx.load_cert_chain(certfile=tls['cert'], keyfile=tls['key'])
        except Exception as exc:
            sys.stderr.write(f'ToFu sub server TLS init failed: {exc}\n')
            sys.exit(1)

    try:
        server = _create_sub_server(port, SubHandler, ssl_ctx)
    except OSError as exc:
        sys.stderr.write(f'ToFu sub server bind failed: {exc}\n')
        sys.exit(1)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    server.server_close()

if __name__ == '__main__':
    main()
