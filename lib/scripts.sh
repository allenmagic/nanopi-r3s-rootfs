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
    # 代理运行期组件（yunshu 数据面脚本仍由 img 阶段部署）
    _install_one router-env.sh        usr/local/bin/router-env
    _install_one sing-box-run.sh      usr/local/bin/sing-box-run
    _install_one gen-proxy-domains.sh usr/local/bin/gen-proxy-domains
    _install_one proxy-method.sh      usr/local/bin/proxy-method
    _install_one airport-update.sh    usr/local/bin/airport-update
    _install_one router.sh            usr/local/bin/router
}
