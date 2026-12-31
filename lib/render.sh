#!/bin/sh
# render.sh —— 网络占位符替换 + sing-box Dashboard API Secret

render_placeholders() {
    _root_="$1"
    _env_="${NETWORK_ENV:-${KIT_ROOT}/network.env}"
    if [ -f "${_env_}" ]; then
        # shellcheck disable=SC1090
        . "${_env_}"
    fi

    if is_dry_run; then
        log "[dry-run] render placeholders -> ${_root_}"
        return 0
    fi

    [ -d "${_root_}" ] || die "rootfs 不存在: ${_root_}"

    # dnsmasq
    for _f_ in "${_root_}/etc/dnsmasq.d/"*.conf; do
        [ -f "${_f_}" ] || continue
        sed -i \
            -e "s|__LAN_IFACE__|${LAN_IFACE:-eth1}|g" \
            -e "s|__LAN_IP__|${LAN_IP:-192.168.8.1}|g" \
            -e "s|__DHCP_RANGE_START__|${DHCP_RANGE_START:-192.168.8.100}|g" \
            -e "s|__DHCP_RANGE_END__|${DHCP_RANGE_END:-192.168.8.200}|g" \
            -e "s|__DHCP_LEASE_TIME__|${DHCP_LEASE_TIME:-12h}|g" \
            -e "s|__LAN_NETMASK__|${LAN_NETMASK:-255.255.255.0}|g" \
            -e "s|__LAN_NETWORK__|${LAN_NETWORK:-192.168.8.0/24}|g" \
            "${_f_}"
    done

    # nftables
    for _f_ in "${_root_}/etc/nftables.d/"*.nft; do
        [ -f "${_f_}" ] || continue
        sed -i \
            -e "s|__WAN_IFACE__|${WAN_IFACE:-eth0}|g" \
            -e "s|__LAN_IFACE__|${LAN_IFACE:-eth1}|g" \
            -e "s|__ROUTER_LAN_IP__|${LAN_IP:-192.168.8.1}|g" \
            -e "s|__LAN_NET__|${LAN_NETWORK:-192.168.8.0/24}|g" \
            -e "s|__VPN_ROUTER_IP__|${VPN_ROUTER_IP:-192.168.10.10}|g" \
            -e "s|__VPN_FAKEIP_NET__|${VPN_FAKEIP_NET:-198.18.0.0/15}|g" \
            -e "s|__VPN_ROUTE_IFACE__|${VPN_ROUTE_IFACE:-${WAN_IFACE:-eth0}}|g" \
            -e "s|__VPN_MSS__|${VPN_MSS:-1360}|g" \
            "${_f_}"
    done

    # local.d：yunshu/l3 模式的 Fake-IP 静态路由脚本。
    # 不能只靠上面两个目录——local.d 是 base 既有的开机任务约定，
    # 为了占位符替换而改名会破坏它。
    for _f_ in "${_root_}/etc/local.d/"*.start; do
        [ -f "${_f_}" ] || continue
        sed -i \
            -e "s|__WAN_IFACE__|${WAN_IFACE:-eth0}|g" \
            -e "s|__LAN_IFACE__|${LAN_IFACE:-eth1}|g" \
            -e "s|__VPN_ROUTER_IP__|${VPN_ROUTER_IP:-192.168.10.10}|g" \
            -e "s|__VPN_FAKEIP_NET__|${VPN_FAKEIP_NET:-198.18.0.0/15}|g" \
            -e "s|__VPN_ROUTE_IFACE__|${VPN_ROUTE_IFACE:-${WAN_IFACE:-eth0}}|g" \
            "${_f_}"
    done

    # sing-box 模板 / 机场增量模板 / rules（build 期占位符）
    # 运行期由 router-env apply 根据 router.env 重新渲染 config.json / config-airport.json；
    # __ROUTER_*__ / __SINGBOX_API_SECRET__ 这类设备级占位符不在这里处理。
    for _f_ in "${_root_}/etc/sing-box/config.template.json" \
                "${_root_}/etc/sing-box/config-airport.fragment.json" \
                "${_root_}/etc/sing-box/config.json" \
                "${_root_}/etc/sing-box/rules/"*.json; do
        [ -f "${_f_}" ] || continue
        sed -i \
            -e "s|__LAN_IP__|${LAN_IP:-192.168.8.1}|g" \
            -e "s|__LAN_NET__|${LAN_NETWORK:-192.168.8.0/24}|g" \
            -e "s|__LAN_IFACE__|${LAN_IFACE:-eth1}|g" \
            -e "s|__VPN_ROUTER_IP__|${VPN_ROUTER_IP:-192.168.10.10}|g" \
            -e "s|__VPN_FAKEIP_NET__|${VPN_FAKEIP_NET:-198.18.0.0/15}|g" \
            -e "s|__HEADSCALE_IP_PREFIX__|${HEADSCALE_IP_PREFIX:-100.64.0.0/10}|g" \
            "${_f_}"
    done

    # 默认 config.json：由模板复制并填入构建期随机 API Secret
    # （设备有 router.env 时由 router-env apply 重新渲染并复用持久化的 api.secret）
    _sb_tpl_="${_root_}/etc/sing-box/config.template.json"
    _sb_conf_="${_root_}/etc/sing-box/config.json"
    if [ -f "${_sb_tpl_}" ]; then
        cp -f "${_sb_tpl_}" "${_sb_conf_}"
    fi
    if [ -f "${_sb_conf_}" ] && grep -q '__SINGBOX_API_SECRET__' "${_sb_conf_}"; then
        _secret_=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
        sed -i "s|__SINGBOX_API_SECRET__|${_secret_}|g" "${_sb_conf_}"
        mkdir -p "${_root_}/etc/sing-box"
        printf '%s\n' "${_secret_}" > "${_root_}/etc/sing-box/api.secret"
        chmod 600 "${_root_}/etc/sing-box/api.secret"
        log "已生成 sing-box API Secret"
    fi
}
