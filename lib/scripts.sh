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
    _install_one irq-tune.sh        usr/local/bin/irq-tune
    _install_one wan-mgmt.sh        usr/local/bin/wan-mgmt
    _install_one lan-mac.sh         usr/local/bin/lan-mac
    _install_one rootfs-resize.sh   usr/local/bin/rootfs-resize
    _install_one modules-load.sh    usr/bin/modules-load
    # yunshu 相关脚本（vpn-routes / gen-vpn-domains / yunshu-domain）由 img 阶段部署
}
