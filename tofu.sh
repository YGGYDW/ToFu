#!/usr/bin/env bash

umask 077
export LANG=en_US.UTF-8
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

TOFU_REPO="YGGYDW/ToFu"
TOFU_VERSION="v2.0.1"
TOFU_INSTALL_ROOT="/usr/local/lib/tofu"
TOFU_CURRENT_LINK="${TOFU_INSTALL_ROOT}/current"
TOFU_BIN="/usr/local/bin/tofu"

show_tofu_help() {
    cat <<EOF
ToFu ${TOFU_VERSION} (Modular) - 节点部署与管理脚本
用法: tofu [命令]
  (无参数)        已安装则打开管理菜单，未安装则启动部署
  install         部署 ToFu 节点
  info            查看节点信息与订阅链接
  sub             打开订阅管理设置
  sub-restart     仅重启订阅 Web 服务
  cdn             Cloudflare CDN + WARP 设置
  port | ports    修改节点端口
  doctor | status 系统 / 节点 / 订阅 / 证书状态查询
  domain | dns    涉及域名的注意事项
  update | kernel Xray 内核管理与切换
  self-update     通过 GitHub Release 无损更新 ToFu 模块包
  rollback        回滚至上一版本 ToFu 模块包
  start|stop|restart 服务启停与重启
  uninstall       完整卸载 ToFu
  version | -v    显示脚本版本号
  help | -h       显示本帮助信息
EOF
}

bootstrap_tofu_release() {
    if [[ $EUID -ne 0 ]]; then
        echo "[错误] 首次在线安装必须以 root 权限运行！请使用 sudo 或 root 用户执行。" >&2
        exit 1
    fi
    local cmd
    for cmd in curl tar sha256sum python3; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            echo "[错误] 缺少基础命令: ${cmd}，请先安装后再运行。" >&2
            exit 1
        fi
    done
    local tmp_dir
    tmp_dir=$(mktemp -d) || exit 1
    trap 'rm -rf "$tmp_dir"' EXIT

    echo "[信息] 正在获取 ToFu (${TOFU_REPO}) 最新正式 Release..."
    local http_code
    http_code=$(curl -sSL --connect-timeout 10 --max-time 30 -w "%{http_code}" \
        -o "${tmp_dir}/release.json" \
        "https://api.github.com/repos/${TOFU_REPO}/releases/latest" 2>/dev/null || echo "000")
    if [[ "$http_code" != "200" || ! -s "${tmp_dir}/release.json" ]]; then
        echo "[错误] 获取 GitHub Release 失败 (HTTP ${http_code})，请确认仓库已发布模块化 Release。" >&2
        exit 1
    fi

    local tag pkg_name sha_name url_prefix pkg_url sha_url
    read -r tag pkg_url sha_url < <(python3 - "${tmp_dir}/release.json" "$TOFU_REPO" <<'PY'
import json, re, sys
with open(sys.argv[1], 'r', encoding='utf-8') as f:
    d = json.load(f)
tag = str(d.get('tag_name') or '').strip()
repo = sys.argv[2]
if not re.fullmatch(r'v?\d+(?:\.\d+){1,3}', tag):
    raise SystemExit(1)
pkg = f'tofu-{tag}.tar.gz'
sha = f'{pkg}.sha256'
prefix = f'https://github.com/{repo}/releases/download/{tag}/'
assets = {a.get('name'): a.get('browser_download_url') for a in d.get('assets', [])}
if assets.get(pkg) != prefix + pkg or assets.get(sha) != prefix + sha:
    raise SystemExit(2)
print(tag, assets[pkg], assets[sha])
PY
    ) || {
        echo "[错误] Release 缺少有效的 tofu-<ver>.tar.gz 或 .sha256 官方附件！" >&2
        exit 1
    }

    pkg_name="tofu-${tag}.tar.gz"
    sha_name="${pkg_name}.sha256"
    echo "[信息] 正在下载 ${pkg_name} 与校验文件..."
    curl -fLsS --connect-timeout 10 --max-time 120 "$pkg_url" -o "${tmp_dir}/${pkg_name}" || { echo "[错误] 下载模块包失败！" >&2; exit 1; }
    curl -fLsS --connect-timeout 10 --max-time 30 "$sha_url" -o "${tmp_dir}/${sha_name}" || { echo "[错误] 下载校验文件失败！" >&2; exit 1; }

    local expected actual
    expected=$(python3 - "${tmp_dir}/${sha_name}" "$pkg_name" <<'PY'
import re, sys
esc = re.escape(sys.argv[2])
ms = set()
with open(sys.argv[1], 'r', encoding='utf-8', errors='replace') as f:
    for line in f:
        s = line.strip()
        m = re.match(r'^([0-9a-fA-F]{64})(?:\s+\*?(?:.*/)?' + esc + r')?$', s) or \
            re.match(r'^(?:SHA256|SHA2-256)\s*\((?:.*/)?' + esc + r'\)\s*=\s*([0-9a-fA-F]{64})$', s, re.I)
        if m:
            ms.add(m.group(1).lower())
if len(ms) != 1:
    raise SystemExit(1)
print(next(iter(ms)))
PY
    ) || { echo "[错误] SHA-256 文件格式无效！" >&2; exit 1; }
    actual=$(sha256sum "${tmp_dir}/${pkg_name}" | awk '{print $1}')
    if [[ "${actual,,}" != "${expected,,}" ]]; then
        echo "[错误] SHA-256 校验失败，已中止安装！" >&2
        exit 1
    fi

    local stage_dir="${TOFU_INSTALL_ROOT}/releases/${tag}.staging.$$"
    local final_dir="${TOFU_INSTALL_ROOT}/releases/${tag}"
    mkdir -p "${TOFU_INSTALL_ROOT}/releases" || exit 1
    python3 - "${tmp_dir}/${pkg_name}" "$stage_dir" <<'PY' || { rm -rf "$stage_dir"; echo "[错误] 解压归档失败或不安全！" >&2; exit 1; }
import os, sys, tarfile
tar_path, dest = sys.argv[1], os.path.abspath(sys.argv[2])
os.makedirs(dest, exist_ok=True)
with tarfile.open(tar_path, 'r:gz') as tf:
    for m in tf.getmembers():
        if m.issym() or m.islnk() or m.isdev():
            raise SystemExit(1)
        norm = os.path.normpath(os.path.join(dest, m.name))
        if not (norm == dest or norm.startswith(dest + os.sep)):
            raise SystemExit(1)
    tf.extractall(dest)
PY
    [[ -f "${stage_dir}/tofu.sh" && -f "${stage_dir}/lib/core.sh" && -f "${stage_dir}/sub/sub_server.py" ]] || {
        rm -rf "$stage_dir"
        echo "[错误] 模块包内容不完整！" >&2
        exit 1
    }
    chmod 755 "${TOFU_INSTALL_ROOT}" "${TOFU_INSTALL_ROOT}/releases" "${stage_dir}" "${stage_dir}/lib" "${stage_dir}/sub" "${stage_dir}/scripts" 2>/dev/null || true
    chmod 644 "${stage_dir}"/lib/*.sh 2>/dev/null || true
    chmod 755 "${stage_dir}/tofu.sh"
    chmod 700 "${stage_dir}/sub/sub_server.py" "${stage_dir}/scripts/hy2-redirect.sh" 2>/dev/null || true
    rm -rf "$final_dir"
    mv -f "$stage_dir" "$final_dir" || exit 1
    ln -sfn "$final_dir" "${TOFU_CURRENT_LINK}" || exit 1
    ln -sfn "${TOFU_CURRENT_LINK}/tofu.sh" "${TOFU_BIN}" || exit 1
    rm -rf "$tmp_dir"
    trap - EXIT
    echo "[成功] ToFu ${tag} 模块包已安装至 ${final_dir}。"
    if [[ ! -t 0 && -r /dev/tty ]]; then
        exec "${TOFU_BIN}" "$@" < /dev/tty
    fi
    exec "${TOFU_BIN}" "$@"
}

# Handle zero-dependency commands before sourcing any module
case "${1:-}" in
    help|-h|--help)
        show_tofu_help
        exit 0
        ;;
    version|-v|--version)
        echo "ToFu ${TOFU_VERSION}"
        exit 0
        ;;
esac

# Resolve TOFU_HOME: (1) local repo / symlink dir -> (2) installed /usr/local/lib/tofu/current -> (3) online bootstrap
_tofu_src="${BASH_SOURCE[0]:-}"
if [[ -n "$_tofu_src" && -f "$_tofu_src" ]]; then
    _tofu_real=$(readlink -f "$_tofu_src" 2>/dev/null || printf '%s' "$_tofu_src")
    _tofu_dir=$(cd "$(dirname "$_tofu_real")" 2>/dev/null && pwd || echo "")
else
    _tofu_dir=""
fi

if [[ -n "$_tofu_dir" && -f "${_tofu_dir}/lib/core.sh" && -f "${_tofu_dir}/sub/sub_server.py" ]]; then
    TOFU_HOME="$_tofu_dir"
elif [[ -f "${TOFU_CURRENT_LINK}/lib/core.sh" && -f "${TOFU_CURRENT_LINK}/sub/sub_server.py" ]]; then
    TOFU_HOME="${TOFU_CURRENT_LINK}"
else
    bootstrap_tofu_release "$@"
fi
export TOFU_HOME

# shellcheck source=lib/core.sh
source "${TOFU_HOME}/lib/core.sh" || exit 1

require_tofu_installed() {
    if [[ ! -f "${CONFIG_FILE}" || ! -f "${DATA_FILE}" ]]; then
        error "未检测到 ToFu 节点配置，请先运行 'tofu install' 完成部署！"
        exit 1
    fi
}

check_arch
check_os

case "${1:-}" in
    "")
        check_root
        if [[ -f "${DATA_FILE}" && -f "${CONFIG_FILE}" ]]; then
            load_module ui && main_menu
        else
            load_module deploy
            if install_all; then
                load_module ui && main_menu
            fi
        fi
        ;;
    install)
        check_root
        load_module deploy
        if install_all; then
            load_module ui && main_menu
        else
            exit $?
        fi
        ;;
    uninstall)
        check_root
        load_module deploy && uninstall_all
        ;;
    info)
        check_root
        require_tofu_installed
        load_module env sub && show_node_info
        ;;
    sub)
        check_root
        require_tofu_installed
        load_module env sub && subscription_management_menu
        ;;
    sub-restart)
        check_root
        require_tofu_installed
        load_module env sub && load_env_data && restart_sub_service
        ;;
    restart)
        check_root
        require_tofu_installed
        load_module env service sub && restart_service
        ;;
    start)
        check_root
        require_tofu_installed
        load_module env service sub && start_service
        ;;
    stop)
        check_root
        load_module env service sub && stop_service
        ;;
    cdn)
        check_root
        require_tofu_installed
        load_module cdn && cloudflare_cdn_menu
        ;;
    domain|dns)
        load_module cert && show_domain_notice
        ;;
    port|ports)
        check_root
        require_tofu_installed
        load_module port && node_port_management_menu
        ;;
    update|upgrade|kernel)
        check_root
        require_tofu_installed
        load_module env xray && xray_kernel_management_menu
        ;;
    self-update)
        check_root
        load_module update && self_update_tofu "cli"
        ;;
    post-update)
        check_root
        load_module update && run_post_update_sync "${2:-menu}"
        ;;
    rollback)
        check_root
        load_module update && rollback_tofu_release
        ;;
    doctor|check|status)
        check_root
        require_tofu_installed
        load_module doctor && run_tofu_doctor "cli"
        ;;
    *)
        error "未知参数: $1"
        show_tofu_help >&2
        exit 1
        ;;
esac
