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

    curl -fsSL "${_url_}" -o "${_tmp_}/${_asset_}" || {
        rm -rf "${_tmp_}"
        die "下载失败: ${_url_}"
    }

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
    _url_="$1"
    _rel_="$2"
    _dir_=$(dirname "${_rel_}")
    _file_=$(basename "${_rel_}")
    [ "${_dir_}" = "." ] && _dir_=""
    DESTDIR="${ROOTFS}/lib/firmware/${_dir_}" dl_url "${_url_}" "${_file_}"
}
