#!/bin/sh
# download.sh —— [dl@] / [fw@] 下载

dl_url() {
    _url_="$1"
    _bin_="$2"
    _dest_="${DESTDIR:-${ROOTFS}/usr/local/bin}"

    if is_dry_run; then
        log "[dry-run] dl ${_bin_} <- ${_url_}"
        return 0
    fi

    case "${_url_}" in
        "") die "空下载 URL" ;;
    esac
    mkdir -p "${_dest_}"
    _tmp_=$(mktemp -d "${TMPDIR:-/tmp}/rootfs-dl.XXXXXX")
    _asset_=$(basename "${_url_}")

    case "${_url_}" in
        http://*|https://*)
            # 显式超时 + 重试：git.kernel.org 等站点偶发连不上时，默认
            # connect timeout 会让 job 空等两分多钟（2026-12-11 ubuntu
            # 固件下载即如此）。
            curl -fsSL --connect-timeout 20 --retry 3 --retry-delay 2 --retry-all-errors \
                "${_url_}" -o "${_tmp_}/${_asset_}" || {
                rm -rf "${_tmp_}"
                die "下载失败: ${_url_}"
            }
            ;;
        *)
            # 仓库内路径（相对 $KIT_ROOT）：把易失的外部依赖固化进仓库，
            # 例如 files/firmware/rtl_nic/rtl8168h-2.fw。
            _src_="${KIT_ROOT}/${_url_#./}"
            [ -f "${_src_}" ] || { rm -rf "${_tmp_}"; die "仓库内文件不存在: ${_url_}"; }
            cp -f "${_src_}" "${_tmp_}/${_asset_}"
            ;;
    esac

    case "${_asset_}" in
        *.tar.gz|*.tgz)
            tar xzf "${_tmp_}/${_asset_}" -C "${_tmp_}"
            _found_=$(find "${_tmp_}" -type f -name "${_bin_}" | head -n1)
            [ -n "${_found_}" ] || { rm -rf "${_tmp_}"; die "压缩包中没有 ${_bin_}"; }
            install -m 0755 "${_found_}" "${_dest_}/${_bin_}"
            # tailscale 这类包同时提供 <bin>d（tailscaled）
            _daemon_=$(find "${_tmp_}" -type f -name "${_bin_}d" | head -n1)
            if [ -n "${_daemon_}" ]; then
                install -m 0755 "${_daemon_}" "${_dest_}/${_bin_}d"
                log "  已下载: ${_dest_}/${_bin_}d"
            fi
            ;;
        *)
            install -m 0755 "${_tmp_}/${_asset_}" "${_dest_}/${_bin_}"
            ;;
    esac
    rm -rf "${_tmp_}"
    log "  已下载: ${_dest_}/${_bin_}"
}

dl_install() { dl_url "$1" "$2"; }

fw_install() {
    # 变量前缀独立：循环已不在管道子 shell 里，通用名（_file_ 等）会
    # 覆盖调用方 pkglist_install 的同名变量。
    _fw_url_="$1"
    _fw_rel_="$2"
    _fw_dir_=$(dirname "${_fw_rel_}")
    _fw_file_=$(basename "${_fw_rel_}")
    [ "${_fw_dir_}" = "." ] && _fw_dir_=""
    DESTDIR="${ROOTFS}/lib/firmware/${_fw_dir_}" dl_url "${_fw_url_}" "${_fw_file_}"
}
