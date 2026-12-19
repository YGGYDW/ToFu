import base64
import importlib.util
import json
import os
import pathlib
import re
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent
SUB_PY = ROOT / 'sub' / 'sub_server.py'

spec = importlib.util.spec_from_file_location('tofu_sub_server', str(SUB_PY))
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


def find_openssl():
    p = shutil.which('openssl')
    if p:
        return p
    git_bin = shutil.which('git')
    if git_bin:
        git_root = pathlib.Path(git_bin).resolve().parent.parent
        cand = git_root / 'mingw64' / 'bin' / 'openssl.exe'
        if cand.is_file():
            return str(cand)
    cand2 = pathlib.Path(r'C:\Program Files\Git\mingw64\bin\openssl.exe')
    if cand2.is_file():
        return str(cand2)
    raise RuntimeError('openssl not found')


base_env = {
    'IP': '2001:db8::10',
    'IPV4': '198.51.100.10',
    'IPV6': '2001:db8::10',
    'IP_MODE': '6',
    'NODE_PREFIX': 'US"LA/1?a#b',
    'UUID': '376b951e-18d2-45c5-9656-235672c749ae',
    'PORT_REALITY': '',
    'PORT_HY2': '8443',
    'PORT_HOP_PORTS': '20000:30000,35000-40000',
    'PORT_XHTTP': '2053',
    'REALITY_SNI': 'updates.cdn-apple.com',
    'REALITY_PUBLIC_KEY': 'testpubkey123',
    'REALITY_SHORT_ID': 'abcd1234',
    'CERT_SHA256': 'a' * 64,
    'HY2_PIN_SHA256': 'b' * 64,
    'HY2_MODE': '2',
    'HY2_DOMAIN': 'hy2.example.com',
    'CF_CDN_DOMAIN': 'cdn.example.com',
    'CF_CDN_PORT': '2053',
}

# 1. Single-source link bundle
bundle = mod.build_link_bundle(base_env)
assert bundle['export_ip'] == '2001:db8::10', bundle
assert '@[2001:db8::10]:443' in bundle['links']['reality']
assert '@hy2.example.com:8443' in bundle['links']['hy2']
assert '@[2001:db8::10]:2053' in bundle['links']['xhttp']
assert '@cdn.example.com:2053' in bundle['links']['cdn']
assert 'hpkp=' not in bundle['links']['xhttp']
assert 'USLA1ab-REALITY' in urllib.parse.unquote(bundle['links']['reality'])

# Empty optional params omitted cleanly
minimal_env = dict(base_env, CERT_SHA256='', HY2_PIN_SHA256='', PORT_HOP_PORTS='', HY2_MODE='1', HY2_DOMAIN='', IP_MODE='4')
_, lh_min, lx_min, _ = mod.generate_links(minimal_env)
assert 'pinSHA256=' not in lh_min and 'mport=' not in lh_min and 'pcs=' not in lx_min

# 2. Clash YAML generator
cy_def = mod.generate_clash_yaml(base_env)
assert 'server: "2001:db8::10"' in cy_def
assert 'ports: "20000-30000,35000-40000"' in cy_def
assert 'respect-rules: true' in cy_def
assert 'enhanced-mode: fake-ip' in cy_def
assert 'GEOSITE,cn,DIRECT' in cy_def
assert 'GEOIP,CN,DIRECT,no-resolve' in cy_def
assert '0.0.0.0:1053' not in cy_def
cy_lite = mod.generate_clash_yaml(base_env, profile='lite')
assert 'dns:' not in cy_lite and 'GEOIP,LAN,DIRECT,no-resolve' in cy_lite and 'GEOIP,CN,DIRECT,no-resolve' in cy_lite
cy_self_signed = mod.generate_clash_yaml(dict(base_env, HY2_MODE='1', HY2_DOMAIN=''))
assert 'skip-cert-verify: true' not in cy_self_signed
assert 'fingerprint: "' + ':'.join(['BB'] * 32) + '"' in cy_self_signed
assert 'fingerprint: "' + ':'.join(['AA'] * 32) + '"' in cy_self_signed
cy_unpinned = mod.generate_clash_yaml(dict(base_env, CERT_SHA256='', HY2_PIN_SHA256='', HY2_MODE='1', HY2_DOMAIN='', PORT_HOP_PORTS=''))
assert '    skip-cert-verify: false' in cy_unpinned and '    fingerprint:' not in cy_unpinned and '    ports:' not in cy_unpinned

# 3. Sing-box JSON generator (colon server_ports, official flavor, full profile)
sb_def = json.loads(mod.generate_singbox_json(base_env))
hy2_def = [o for o in sb_def['outbounds'] if o.get('type') == 'hysteria2'][0]
assert hy2_def['server_ports'] == ['20000:30000', '35000:40000'], hy2_def
assert 'hop_ports' not in hy2_def and 'server_port' not in hy2_def
assert hy2_def['tls']['insecure'] is False

sb_off = json.loads(mod.generate_singbox_json(base_env, profile='full', include_xhttp=False))
assert not any(o.get('transport', {}).get('type') == 'xhttp' for o in sb_off['outbounds'])
assert sb_off['route']['rules'][0] == {'action': 'sniff'}
assert any(s.get('server') == '1.1.1.1' for s in sb_off['dns']['servers'])
assert not any(o.get('tag') == 'block' for o in sb_off['outbounds'])
sb_self_signed = json.loads(mod.generate_singbox_json(dict(base_env, HY2_MODE='1', HY2_DOMAIN='')))
sb_hy2 = [o for o in sb_self_signed['outbounds'] if o.get('type') == 'hysteria2'][0]
sb_xhttp = [o for o in sb_self_signed['outbounds'] if o.get('transport', {}).get('type') == 'xhttp'][0]
assert sb_hy2['tls']['insecure'] is False
assert sb_hy2['tls']['certificate_sha256'] == [base64.b64encode(bytes.fromhex('b' * 64)).decode('ascii')]
assert sb_xhttp['tls']['insecure'] is False
assert sb_xhttp['tls']['certificate_sha256'] == [base64.b64encode(bytes.fromhex('a' * 64)).decode('ascii')]
sb_unpinned = json.loads(mod.generate_singbox_json(dict(
    base_env, CERT_SHA256='', HY2_PIN_SHA256='', HY2_MODE='1', HY2_DOMAIN=''
)))
sb_unpinned_hy2 = [o for o in sb_unpinned['outbounds'] if o.get('type') == 'hysteria2'][0]
sb_unpinned_xhttp = [o for o in sb_unpinned['outbounds'] if o.get('transport', {}).get('type') == 'xhttp'][0]
assert sb_unpinned_hy2['tls']['insecure'] is False
assert 'certificate_sha256' not in sb_unpinned_hy2['tls']
assert sb_unpinned_xhttp['tls']['insecure'] is False
assert 'certificate_sha256' not in sb_unpinned_xhttp['tls']

http_server = mod._create_sub_server(0, mod.SubHandler, None)
try:
    assert http_server.server_address[0] in ('::', '0.0.0.0')
finally:
    http_server.server_close()
print('[SUB UNIT] certificate pins, public HTTP listener, Clash DNS/CN, Sing-box formats OK')

# 4. Live HTTPS loopback + --print-links CLI + --print-url CLI
openssl_bin = find_openssl()
with tempfile.TemporaryDirectory() as tmpdir:
    certs_dir = pathlib.Path(tmpdir) / 'certs'
    certs_dir.mkdir()
    ca_key = str(certs_dir / 'ca.key')
    ca_crt = str(certs_dir / 'ca.crt')
    leaf_csr = str(certs_dir / 'leaf.csr')
    ext_cnf = str(certs_dir / 'ext.cnf')
    hy2_crt = str(certs_dir / 'hy2.crt')
    hy2_key = str(certs_dir / 'hy2.key')

    subprocess.run([
        openssl_bin, 'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1',
        '-nodes', '-keyout', ca_key, '-out', ca_crt, '-subj', '/CN=ToFu-Test-CA', '-days', '30',
        '-addext', 'basicConstraints=critical,CA:TRUE',
        '-addext', 'keyUsage=critical,keyCertSign,cRLSign',
    ], check=True, capture_output=True)
    pathlib.Path(ext_cnf).write_text(
        'basicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\n'
        'extendedKeyUsage=serverAuth\nsubjectAltName=DNS:hy2.example.com,IP:127.0.0.1\n',
        encoding='utf-8',
    )
    subprocess.run([
        openssl_bin, 'req', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1',
        '-nodes', '-keyout', hy2_key, '-out', leaf_csr, '-subj', '/CN=hy2.example.com',
    ], check=True, capture_output=True)
    subprocess.run([
        openssl_bin, 'x509', '-req', '-in', leaf_csr, '-CA', ca_crt, '-CAkey', ca_key,
        '-CAcreateserial', '-out', hy2_crt, '-days', '30', '-extfile', ext_cnf,
    ], check=True, capture_output=True)

    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        port = s.getsockname()[1]

    env_file = pathlib.Path(tmpdir) / 'node_info.env'
    kv = dict(base_env, IP='198.51.100.10', PORT_REALITY='443', SUB_PORT=str(port),
              SUB_TOKEN='tokmodtest123', SUB_ENABLED='1', SUB_DOMAIN='', SUB_HTTPS='auto')
    env_file.write_text(''.join(f'{k}="{v}"\n' for k, v in kv.items()), encoding='utf-8', newline='\n')

    child_env = os.environ.copy()
    child_env['TOFU_DATA_FILE'] = str(env_file)
    child_env['SSL_CERT_FILE'] = ca_crt
    child_env['PATH'] = str(pathlib.Path(openssl_bin).parent) + os.pathsep + child_env.get('PATH', '')

    http_env_file = pathlib.Path(tmpdir) / 'http_node_info.env'
    http_env_file.write_text('IP="198.51.100.10"\nSUB_PORT="54329"\nSUB_TOKEN="localtest"\nSUB_HTTPS="0"\n', encoding='utf-8', newline='\n')
    http_env = os.environ.copy()
    http_env['TOFU_DATA_FILE'] = str(http_env_file)
    http_url = json.loads(subprocess.check_output([sys.executable, str(SUB_PY), '--print-url'], env=http_env, text=True))
    assert http_url['proto'] == 'http' and http_url['host'] == '198.51.100.10'
    assert http_url['url'] == 'http://198.51.100.10:54329/sub/localtest'

    pu = json.loads(subprocess.check_output([sys.executable, str(SUB_PY), '--print-url'], env=child_env, text=True))
    assert pu['proto'] == 'https' and pu['domain'] == 'hy2.example.com', pu

    # Missing SUB_DOMAIN cert must NOT silently fall back to hy2.crt
    sub_miss_file = pathlib.Path(tmpdir) / 'sub_missing_node_info.env'
    sub_miss_kv = dict(kv, SUB_DOMAIN='sub.missing.example.com')
    sub_miss_file.write_text(''.join(f'{k}="{v}"\n' for k, v in sub_miss_kv.items()), encoding='utf-8', newline='\n')
    sub_miss_env = dict(child_env, TOFU_DATA_FILE=str(sub_miss_file))
    pu_miss = json.loads(subprocess.check_output([sys.executable, str(SUB_PY), '--print-url'], env=sub_miss_env, text=True))
    assert pu_miss['proto'] == 'http' and pu_miss['reason'] == 'cert_missing', pu_miss
    assert pu_miss['host'] == '[2001:db8::10]', pu_miss
    lb = json.loads(subprocess.check_output([sys.executable, str(SUB_PY), '--print-links'], env=child_env, text=True))
    assert lb['links']['reality'].startswith('vless://') and lb['links']['hy2'].startswith('hysteria2://')

    proc = subprocess.Popen([sys.executable, str(SUB_PY)], env=child_env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        for _ in range(30):
            try:
                with socket.create_connection(('127.0.0.1', port), timeout=0.5):
                    break
            except OSError:
                time.sleep(0.1)

        ctx = ssl.create_default_context(cafile=ca_crt)

        def req(method, path, ua):
            raw_s = socket.create_connection(('127.0.0.1', port), timeout=5.0)
            ss = ctx.wrap_socket(raw_s, server_hostname='127.0.0.1')
            ss.settimeout(5.0)
            ss.sendall(f'{method} {path} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nUser-Agent: {ua}\r\nConnection: close\r\n\r\n'.encode())
            buf = []
            while True:
                chunk = ss.recv(4096)
                if not chunk:
                    break
                buf.append(chunk)
            ss.unwrap().close()
            h_b, b_b = b''.join(buf).split(b'\r\n\r\n', 1)
            return h_b.decode('utf-8'), b_b.decode('utf-8')

        h, b = req('GET', '/sub/tokmodtest123', 'clash-verge/v2.5.10')
        assert '200 OK' in h and 'respect-rules: true' in b and 'skip-cert-verify: false' in b
        h, b = req('GET', '/sub/tokmodtest123/singbox.json?flavor=official', 'curl/8.0')
        assert '200 OK' in h and 'XHTTP' not in b
        h, b = req('GET', '/sub/tokmodtest123', 'Karing/1.2.28.3100 sing-box/1.10.0 clash-meta')
        karing_links = base64.b64decode(b).decode('utf-8').strip().splitlines()
        assert '200 OK' in h and len(karing_links) == 4 and any('pcs=' in ln for ln in karing_links)
        h, b = req('GET', '/sub/tokmodtest123?target=v2ray', 'clash-verge/v2.5.10')
        assert '200 OK' in h and 'hpkp=' not in base64.b64decode(b).decode('utf-8')
        h, b = req('HEAD', '/sub/tokmodtest123', 'v2rayN/8.0.1')
        assert '200 OK' in h and b == '' and 'Content-Length:' in h
        h, _ = req('GET', '/sub/tokmodtest123?target=invalid', 'curl/8.0')
        assert '400 Bad Request' in h
        h, _ = req('GET', '/sub/tokmodtest123/nope.yaml', 'curl/8.0')
        assert '404' in h
        print('[SUB HTTPS] Clash, Sing-box official, Karing, Base64, HEAD, 400, 404, TLS close_notify OK')
    finally:
        proc.terminate()
        proc.wait(timeout=5)

print('ALL SUB_SERVER TESTS PASSED!')
