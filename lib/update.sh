# ToFu Release Self-Update (tar.gz + SHA-256 + Atomic Symlink Switch & Rollback)

write_tofu_update_cache() {
    local ts="$1" cached_tag="$2" has_update="$3"
    local cache_file="${CONFIG_DIR}/.tofu_update_check"
    mkdir -p "$CONFIG_DIR" 2>/dev/null || true
    local cache_tmp="${cache_file}.tmp.$$"
    cat > "$cache_tmp" 2>/dev/null <<EOF
LAST_CHECK_TS=${ts}
LATEST_TAG=${cached_tag}
HAS_UPDATE=${has_update}
EOF
    chmod 600 "$cache_tmp" 2>/dev/null || true
    mv -f "$cache_tmp" "$cache_file" 2>/dev/null || rm -f "$cache_tmp" 2>/dev/null || true
}

check_tofu_update_status() {
    local force="${1:-0}"
    local cache_file="${CONFIG_DIR}/.tofu_update_check"
    local now
    now=$(date +%s)
    local last_ts=0 cached_tag="" has_update=0

    if [[ -f "$cache_file" ]]; then
        last_ts=$(awk -F= '$1=="LAST_CHECK_TS"{print $2}' "$cache_file" 2>/dev/null || echo 0)
        cached_tag=$(awk -F= '$1=="LATEST_TAG"{print $2}' "$cache_file" 2>/dev/null || echo "")
    fi

    [[ "$last_ts" =~ ^[0-9]+$ ]] || last_ts=0
    if [[ "$force" == "1" ]] || (( now - last_ts > 86400 || last_ts == 0 )); then
        local resp http_code body latest_tag
        resp=$(curl -sSL --connect-timeout 3 --max-time 5 -w "\n%{http_code}" "https://api.github.com/repos/${TOFU_REPO}/releases/latest" 2>/dev/null || true)
        http_code=$(printf '%s\n' "$resp" | tail -n 1)
        body=$(printf '%s\n' "$resp" | sed '$d')
        if [[ "$http_code" == "200" && -n "$body" ]]; then
            latest_tag=$(printf '%s\n' "$body" | jq -r '.tag_name // empty' 2>/dev/null || echo "")
            if [[ "$latest_tag" =~ ^v?[0-9]+(\.[0-9]+){1,3}$ ]]; then
                cached_tag="$latest_tag"
                last_ts=$now
            else
                last_ts=$(( now > 82800 ? now - 82800 : 1 ))
            fi
        elif [[ "$http_code" == "404" ]]; then
            cached_tag=""
            last_ts=$now
        else
            last_ts=$(( now > 82800 ? now - 82800 : 1 ))
        fi
    fi

    if [[ -n "$cached_tag" ]] && is_newer_version "$TOFU_VERSION" "$cached_tag"; then
        has_update=1
    else
        has_update=0
    fi

    write_tofu_update_cache "$last_ts" "$cached_tag" "$has_update"
    echo "$has_update"
}

extract_tarball_sha256() {
    local sha_file="$1"
    local expected_name="$2"
    [[ -f "$sha_file" ]] || return 1
    python3 - "$sha_file" "$expected_name" <<'PY'
import re, sys
fname = sys.argv[2]
esc = re.escape(fname)
matches = set()
with open(sys.argv[1], 'r', encoding='utf-8', errors='replace') as f:
    for raw in f:
        line = raw.strip()
        if not line:
            continue
        m = re.match(r'^([0-9a-fA-F]{64})(?:\s+\*?(?:.*/)?' + esc + r')?$', line)
        if m:
            matches.add(m.group(1).lower())
            continue
        m2 = re.match(r'^(?:SHA256|SHA2-256)\s*\((?:.*/)?' + esc + r'\)\s*=\s*([0-9a-fA-F]{64})$', line, re.I)
        if m2:
            matches.add(m2.group(1).lower())
if len(matches) != 1:
    raise SystemExit(1)
print(next(iter(matches)))
PY
}

safe_extract_release_tar() {
    local tar_file="$1"
    local dest_dir="$2"
    python3 - "$tar_file" "$dest_dir" <<'PY'
import os, sys, tarfile
tar_path, dest = sys.argv[1], os.path.abspath(sys.argv[2])
os.makedirs(dest, exist_ok=True)
with tarfile.open(tar_path, 'r:gz') as tf:
    for m in tf.getmembers():
        if m.issym() or m.islnk() or m.isdev():
            raise SystemExit(f'Refusing unsafe tar entry: {m.name}')
        norm = os.path.normpath(os.path.join(dest, m.name))
        if not (norm == dest or norm.startswith(dest + os.sep)):
            raise SystemExit(f'Refusing path traversal entry: {m.name}')
    tf.extractall(dest)
PY
}

switch_tofu_current_link() {
    local target_dir="$1"
    local link_tmp="${TOFU_INSTALL_ROOT}/.current.tmp.$$"
    ln -sfn "$target_dir" "$link_tmp" || return 1
    mv -Tf "$link_tmp" "$TOFU_CURRENT_LINK" 2>/dev/null || {
        rm -f "$link_tmp"
        ln -sfn "$target_dir" "$TOFU_CURRENT_LINK" || return 1
    }
    ln -sfn "${TOFU_CURRENT_LINK}/tofu.sh" "$TOFU_BIN" || return 1
    return 0
}

sort_release_dirs_desc() {
    local rel_root="$1"
    [[ -d "$rel_root" ]] || return 0
    python3 - "$rel_root" <<'PY'
import os, re, sys
root = sys.argv[1]
items = []
for name in os.listdir(root):
    if '.staging' in name or '.prev.' in name:
        continue
    full = os.path.join(root, name)
    if not os.path.isdir(full):
        continue
    m = re.fullmatch(r'[vV]?(\d+(?:\.\d+){1,3})', name)
    key = tuple(int(x) for x in m.group(1).split('.')) if m else (0,)
    items.append((key, name, full))
items.sort(key=lambda x: (x[0], x[1]), reverse=True)
for _, _, full in items:
    print(full)
PY
}

prune_old_tofu_releases() {
    local keep_dir="$1"
    local prev_dir="${2:-}"
    local rel_root="${TOFU_INSTALL_ROOT}/releases"
    [[ -d "$rel_root" ]] || return 0
    local -a dirs=()
    mapfile -t dirs < <(sort_release_dirs_desc "$rel_root")
    local kept=0 d
    for d in "${dirs[@]}"; do
        if [[ "$d" == "$keep_dir" || ( -n "$prev_dir" && "$d" == "$prev_dir" ) ]]; then
            kept=$((kept + 1))
            continue
        fi
        if (( kept < 2 )); then
            kept=$((kept + 1))
            continue
        fi
        rm -rf "$d"
    done
}

run_post_update_sync() {
    local mode="${1:-menu}"
    load_module env sub
    [[ -f "${DATA_FILE}" ]] && load_env_data
    ensure_sub_server_up_to_date
    if [[ -f "${DATA_FILE}" && "${SUB_ENABLED:-1}" == "1" ]]; then
        setup_sub_system_service >/dev/null 2>&1 || restart_sub_service || true
    fi
    echo
    success "ToFu 模块化脚本已无损更新至 ${TOFU_VERSION}！"
    echo -e "  ├─ 节点配置与证书 : ${green}未修改（Xray 主服务保持运行未中断）${plain}"
    echo -e "  ├─ 订阅链接与密钥 : ${green}完整保留（订阅服务已指向新版目录）${plain}"
    echo -e "  └─ 回滚方式       : ${cyan}tofu rollback${plain}"
    if [[ "$mode" == "menu" ]]; then
        echo
        read -n 1 -s -r -p "按任意键进入新版主菜单..." || true
        load_module ui
        main_menu
    fi
    return 0
}

rollback_tofu_release() {
    local rel_root="${TOFU_INSTALL_ROOT}/releases"
    local cur_real=""
    [[ -L "${TOFU_CURRENT_LINK}" ]] && cur_real=$(readlink -f "${TOFU_CURRENT_LINK}" 2>/dev/null || echo "")
    local target="" d
    while IFS= read -r d; do
        [[ -n "$d" ]] || continue
        if [[ "$d" != "$cur_real" && -f "$d/tofu.sh" && -f "$d/lib/core.sh" ]]; then
            target="$d"
            break
        fi
    done < <(sort_release_dirs_desc "$rel_root")
    if [[ -z "$target" ]]; then
        error "未找到可回滚的历史版本目录！"
        return 1
    fi
    info "正在回滚至: $(basename "$target") ..."
    switch_tofu_current_link "$target" || { error "切换软链失败！"; return 1; }
    "${TOFU_BIN}" post-update cli >/dev/null 2>&1 || {
        load_module env sub
        [[ -f "${DATA_FILE}" ]] && load_env_data && restart_sub_service || true
    }
    success "已回滚至 $(basename "$target")！"
}

self_update_tofu() {
    local mode="${1:-menu}"
    load_module sys
    clear
    show_logo
    echo -e "${cyan}========================================================================${plain}"
    echo -e "                  ${bold}${yellow}更新 ToFu 模块化脚本 (GitHub Release)${plain}"
    echo -e "${cyan}========================================================================${plain}"
    echo -e "  当前脚本版本 : ${green}${TOFU_VERSION}${plain}"
    echo -e "  官方仓库地址 : ${cyan}https://github.com/${TOFU_REPO}${plain}"
    echo -e "  安装目录     : ${cyan}${TOFU_CURRENT_LINK}${plain}"
    echo -e "  无损更新说明 : 切换版本软链，${green}不修改 /etc/tofu/ 配置与证书${plain}，支持 ${cyan}tofu rollback${plain}。"
    echo -e "${cyan}────────────────────────────────────────────────────────────────────────${plain}"

    local cmd
    for cmd in curl jq sha256sum bash python3 tar; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            error "缺少必要命令: ${cmd}，无法执行 Release 校验更新！"
            [[ "$mode" == "menu" ]] && read -n 1 -s -r -p "按任意键返回主菜单..." || true
            return 1
        fi
    done

    local tmp_dir=""
    mkdir -p "${CONFIG_DIR}" "${TOFU_INSTALL_ROOT}/releases" 2>/dev/null || true
    tmp_dir=$(mktemp -d "${CONFIG_DIR}/self_update.XXXXXX" 2>/dev/null || mktemp -d) || {
        error "无法创建临时更新目录！"
        return 1
    }
    trap '[[ -n "${tmp_dir:-}" ]] && rm -rf "$tmp_dir"' RETURN INT TERM

    info "正在检查 GitHub 最新正式 Release..."
    local http_code rc=0
    http_code=$(curl -sSL --connect-timeout 10 --max-time 30 -w "%{http_code}" \
        -o "${tmp_dir}/release.json" \
        "https://api.github.com/repos/${TOFU_REPO}/releases/latest" 2>/dev/null) || rc=$?
    [[ $rc -ne 0 || -z "$http_code" ]] && http_code="000"

    local now
    now=$(date +%s)
    if [[ "$http_code" == "404" ]]; then
        write_tofu_update_cache "$now" "" "0"
        warn "仓库 ${TOFU_REPO} 尚未发布正式 GitHub Release。"
        rm -rf "$tmp_dir"; tmp_dir=""; trap - RETURN
        [[ "$mode" == "menu" ]] && read -n 1 -s -r -p "按任意键返回主菜单..." || true
        [[ "$mode" == "cli" ]] && return 1
        return 0
    elif [[ "$http_code" != "200" || ! -s "${tmp_dir}/release.json" ]]; then
        error "获取 GitHub 最新 Release 失败 (HTTP ${http_code})。"
        rm -rf "$tmp_dir"; tmp_dir=""; trap - RETURN
        return 1
    fi

    local latest_tag pkg_name sha_name url_prefix pkg_url sha_url
    latest_tag=$(jq -er '.tag_name // empty' "${tmp_dir}/release.json" 2>/dev/null) || latest_tag=""
    if [[ ! "$latest_tag" =~ ^v?[0-9]+(\.[0-9]+){1,3}$ ]]; then
        error "Release 版本号异常 (${latest_tag:-空})。"
        rm -rf "$tmp_dir"; tmp_dir=""; trap - RETURN
        return 1
    fi

    pkg_name="tofu-${latest_tag}.tar.gz"
    sha_name="${pkg_name}.sha256"
    url_prefix="https://github.com/${TOFU_REPO}/releases/download/${latest_tag}/"
    pkg_url=$(jq -r --arg n "$pkg_name" '.assets[]? | select(.name == $n) | .browser_download_url' "${tmp_dir}/release.json" 2>/dev/null | head -n 1)
    sha_url=$(jq -r --arg n "$sha_name" '.assets[]? | select(.name == $n) | .browser_download_url' "${tmp_dir}/release.json" 2>/dev/null | head -n 1)
    if [[ "$pkg_url" != "${url_prefix}${pkg_name}" || "$sha_url" != "${url_prefix}${sha_name}" ]]; then
        error "Release ${latest_tag} 缺少有效的 ${pkg_name} 或 ${sha_name} 官方附件！"
        rm -rf "$tmp_dir"; tmp_dir=""; trap - RETURN
        return 1
    fi

    local confirm_default="y" prompt_label="确认无损更新至 ${latest_tag}？[Y/n]: "
    if is_newer_version "$TOFU_VERSION" "$latest_tag"; then
        write_tofu_update_cache "$now" "$latest_tag" "1"
        info "发现新版本：${TOFU_VERSION} ➔ ${latest_tag}"
    else
        write_tofu_update_cache "$now" "$latest_tag" "0"
        if is_newer_version "$latest_tag" "$TOFU_VERSION"; then
            warn "当前版本 (${TOFU_VERSION}) 高于 Release (${latest_tag})。"
            prompt_label="仍要强制替换为 ${latest_tag}？[y/N]: "
        else
            success "当前脚本已是最新正式版 (${TOFU_VERSION})！"
            prompt_label="是否强制重新拉取校验覆盖？[y/N]: "
        fi
        confirm_default="n"
    fi

    local confirm_upd
    while true; do
        if ! read -rp "$prompt_label" confirm_upd; then
            info "未检测到输入，已取消更新。"
            rm -rf "$tmp_dir"; tmp_dir=""; trap - RETURN
            return 0
        fi
        confirm_upd="${confirm_upd%$'\r'}"
        case "${confirm_upd:-$confirm_default}" in
            [yY]|[yY][eE][sS]) break ;;
            [nN]|[nN][oO])
                info "已取消更新。"
                rm -rf "$tmp_dir"; tmp_dir=""; trap - RETURN
                return 0
                ;;
            *) warn "输入无效，请输入 y 确认，或输入 n 取消！" ;;
        esac
    done

    echo -e "${cyan}[下载 1/2]${plain} 正在下载 ${pkg_name}..."
    if ! curl_with_progress "下载 ToFu ${latest_tag}" --connect-timeout 10 --max-time 120 --retry 2 --retry-delay 2 "$pkg_url" -o "${tmp_dir}/${pkg_name}"; then
        error "下载 ${pkg_name} 失败。"
        rm -rf "$tmp_dir"; tmp_dir=""; trap - RETURN
        return 1
    fi
    echo -e "${cyan}[下载 2/2]${plain} 正在下载 ${sha_name}..."
    if ! curl -fLsS --connect-timeout 10 --max-time 30 --retry 2 --retry-delay 2 "$sha_url" -o "${tmp_dir}/${sha_name}"; then
        error "下载 ${sha_name} 失败。"
        rm -rf "$tmp_dir"; tmp_dir=""; trap - RETURN
        return 1
    fi

    local expected_sha actual_sha
    expected_sha=$(extract_tarball_sha256 "${tmp_dir}/${sha_name}" "$pkg_name") || expected_sha=""
    actual_sha=$(sha256sum "${tmp_dir}/${pkg_name}" | awk '{print $1}')
    if [[ ! "$expected_sha" =~ ^[[:xdigit:]]{64}$ || "${actual_sha,,}" != "${expected_sha,,}" ]]; then
        error "SHA-256 校验失败，已拒绝安装！"
        rm -rf "$tmp_dir"; tmp_dir=""; trap - RETURN
        return 1
    fi
    success "SHA-256 校验通过。"

    local stage_dir="${TOFU_INSTALL_ROOT}/releases/${latest_tag}.staging.$$"
    local final_dir="${TOFU_INSTALL_ROOT}/releases/${latest_tag}"
    local prev_real=""
    [[ -L "${TOFU_CURRENT_LINK}" ]] && prev_real=$(readlink -f "${TOFU_CURRENT_LINK}" 2>/dev/null || echo "")

    if ! safe_extract_release_tar "${tmp_dir}/${pkg_name}" "$stage_dir"; then
        rm -rf "$stage_dir" "$tmp_dir"; tmp_dir=""; trap - RETURN
        error "解压 Release 归档失败或检测到不安全条目！"
        return 1
    fi
    if [[ ! -f "${stage_dir}/tofu.sh" || ! -f "${stage_dir}/lib/core.sh" || ! -f "${stage_dir}/sub/sub_server.py" ]]; then
        rm -rf "$stage_dir" "$tmp_dir"; tmp_dir=""; trap - RETURN
        error "Release 包结构不完整（缺少 tofu.sh / lib/core.sh / sub/sub_server.py）。"
        return 1
    fi
    local sf
    for sf in "${stage_dir}/tofu.sh" "${stage_dir}"/lib/*.sh "${stage_dir}"/scripts/*.sh; do
        [[ -f "$sf" ]] || continue
        if ! bash -n "$sf"; then
            rm -rf "$stage_dir" "$tmp_dir"; tmp_dir=""; trap - RETURN
            error "语法检查未通过: ${sf}"
            return 1
        fi
    done
    chmod 755 "${TOFU_INSTALL_ROOT}" "${TOFU_INSTALL_ROOT}/releases" "${stage_dir}" "${stage_dir}/lib" "${stage_dir}/sub" "${stage_dir}/scripts" 2>/dev/null || true
    chmod 644 "${stage_dir}"/lib/*.sh 2>/dev/null || true
    chmod 755 "${stage_dir}/tofu.sh" 2>/dev/null || true
    chmod 700 "${stage_dir}/sub/sub_server.py" 2>/dev/null || true
    chmod 700 "${stage_dir}/scripts/hy2-redirect.sh" 2>/dev/null || true

    local old_bak=""
    if [[ -d "$final_dir" ]]; then
        old_bak="${final_dir}.prev.$$"
        rm -rf "$old_bak"
        mv -f "$final_dir" "$old_bak" || { rm -rf "$stage_dir" "$tmp_dir"; tmp_dir=""; trap - RETURN INT TERM; error "备份旧版本目录失败！"; return 1; }
    fi
    if ! mv -f "$stage_dir" "$final_dir"; then
        [[ -n "$old_bak" && -d "$old_bak" ]] && mv -f "$old_bak" "$final_dir" 2>/dev/null || true
        rm -rf "$stage_dir" "$tmp_dir"; tmp_dir=""; trap - RETURN INT TERM
        error "写入新版本目录失败！"
        return 1
    fi
    if ! switch_tofu_current_link "$final_dir"; then
        rm -rf "$final_dir"
        [[ -n "$old_bak" && -d "$old_bak" ]] && mv -f "$old_bak" "$final_dir" 2>/dev/null || true
        [[ -n "$prev_real" && -d "$prev_real" ]] && switch_tofu_current_link "$prev_real" || true
        rm -rf "$tmp_dir"; tmp_dir=""; trap - RETURN INT TERM
        error "切换版本软链失败，已保持原版本。"
        return 1
    fi
    [[ -n "$old_bak" ]] && rm -rf "$old_bak"
    prune_old_tofu_releases "$final_dir" "$prev_real"
    write_tofu_update_cache "$now" "$latest_tag" "0"
    rm -rf "$tmp_dir"; tmp_dir=""; trap - RETURN INT TERM
    info "新版本目录已就绪，正在同步订阅服务..."
    exec "${TOFU_BIN}" post-update "$mode" || {
        error "启动新版失败，可运行 'tofu rollback' 秒级回滚！"
        return 1
    }
}
