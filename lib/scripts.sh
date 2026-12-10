#!/bin/sh
# scripts.sh —— 运行时脚本安装

install_runtime_scripts() {
    _root_="$1"
    _src_="$2"
    [ -d "${_src_}" ] || return 0

    if is_dry_run; then
        log "[dry-run] install runtime scripts -> ${_root_}/usr/local/bin"
        return 0
    fi

    mkdir -p "${_root_}/usr/local/bin"

    _install_one() {
        _name_="$1"
        _dst_="$2"
        [ -f "${_src_}/${_name_}" ] || return 0
        install -m 0755 "${_src_}/${_name_}" "${_root_}/${_dst_}"
        log "  已安装: ${_dst_}"
    }

    _install_one network-watchdog.sh usr/local/bin/network-watchdog
    _install_one wan-mgmt.sh        usr/local/bin/wan-mgmt
    _install_one lan-mac.sh         usr/local/bin/lan-mac
    _install_one rootfs-resize.sh   usr/local/bin/rootfs-resize
    _install_one singbox-yunshu.sh  usr/local/bin/yunshu-domain
    _install_one gen-vpn-domains.sh usr/local/bin/gen-vpn-domains
    # yunshu 的 tun0 路由守护脚本；其他模式不安装
    if infra_is_yunshu; then
        _install_one vpn-routes.sh usr/local/bin/vpn-routes
    fi
    _install_one modules-load.sh    usr/bin/modules-load
}
