#!/bin/sh
# distros/ubuntu/adapter.sh —— Ubuntu LTS (systemd/ifupdown) 适配器

ROOT_PASSWORD="${ROOT_PASSWORD:-}"
HOSTNAME_VAL="${HOSTNAME_VAL:-nanopi-r3s-ubuntu}"
SERIAL_DEV="${SERIAL_DEV:-ttyS2}"
SERIAL_BAUD="${SERIAL_BAUD:-1500000}"
UBUNTU_MIRROR="${UBUNTU_MIRROR:-}"
UBUNTU_COMPONENTS="${UBUNTU_COMPONENTS:-main,universe}"
UBUNTU_KEYRING="${UBUNTU_KEYRING:-/usr/share/keyrings/ubuntu-archive-keyring.gpg}"

_ubuntu_arch() {
    case "${ARCH}" in
        aarch64|arm64) echo arm64 ;;
        x86_64|amd64)  echo amd64 ;;
        *)             echo "${ARCH}" ;;
    esac
}

_ubuntu_mirror() {
    if [ -n "${UBUNTU_MIRROR}" ]; then
        echo "${UBUNTU_MIRROR}"
        return 0
    fi
    case "$(_ubuntu_arch)" in
        arm64) echo "http://ports.ubuntu.com/ubuntu-ports" ;;
        *)     echo "http://archive.ubuntu.com/ubuntu" ;;
    esac
}

adapter_bootstrap() {
    _arch_=$(_ubuntu_arch)
    _mirror_=$(_ubuntu_mirror)
    if is_dry_run; then
        log "[dry-run] mmdebstrap --variant=minbase --arch=${_arch_} --components=${UBUNTU_COMPONENTS} --keyring=${UBUNTU_KEYRING} ${DISTRO_SUITE} ${ROOTFS} ${_mirror_}"
        return 0
    fi
    command -v mmdebstrap >/dev/null 2>&1 || die "缺少 mmdebstrap"
    [ -f "${UBUNTU_KEYRING}" ] || die "缺少 Ubuntu archive keyring: ${UBUNTU_KEYRING}"
    case "${ROOTFS}" in
        ""|"/"|"${KIT_ROOT}") die "拒绝危险的 ROOTFS 路径: ${ROOTFS}" ;;
    esac
    rm -rf "${ROOTFS:?}"
    mkdir -p "${ROOTFS}"
    mmdebstrap \
        --variant=minbase \
        --arch="${_arch_}" \
        --components="${UBUNTU_COMPONENTS}" \
        --keyring="${UBUNTU_KEYRING}" \
        "${DISTRO_SUITE}" "${ROOTFS}" "${_mirror_}"
    log "Ubuntu rootfs 完成: ${ROOTFS}"
}

adapter_install_packages() {
    [ -f "${DISTRO_DIR}/package.list" ] || return 0
    if is_dry_run; then
        log "[dry-run] apt-get update"
        pkglist_install "${DISTRO_DIR}/package.list"
        return 0
    fi
    in_root apt-get update
    pkglist_install "${DISTRO_DIR}/package.list"
}

adapter_setup_system() {
    if is_dry_run; then
        log "[dry-run] Ubuntu 系统设置（密码/SSH/hostname/串口/journald/nftables）"
        return 0
    fi

    sed -i 's/^[[:space:]]*-//' "${ROOTFS}"/etc/sysctl.d/*.conf 2>/dev/null || true
    chmod +x "${ROOTFS}"/etc/local.d/*.start 2>/dev/null || true
    find "${ROOTFS}/etc" \( -name '*.md' -o -name '*.example' \) \
        -exec rm -f {} + 2>/dev/null || true

    if [ -n "${ROOT_PASSWORD}" ]; then
        printf 'root:%s\n' "${ROOT_PASSWORD}" | in_root /usr/sbin/chpasswd
    else
        sed -i 's|^root:[^:]*:|root:!:|' "${ROOTFS}/etc/shadow"
    fi

    if [ -f "${KIT_ROOT}/scripts/enable-ssh-password.sh" ]; then
        install -m 0755 "${KIT_ROOT}/scripts/enable-ssh-password.sh" \
            "${ROOTFS}/tmp/enable-ssh-password.sh"
        in_root /bin/sh /tmp/enable-ssh-password.sh
        rm -f "${ROOTFS}/tmp/enable-ssh-password.sh"
    fi

    grep -qx '/bin/bash' "${ROOTFS}/etc/shells" 2>/dev/null || \
        echo '/bin/bash' >> "${ROOTFS}/etc/shells"
    sed -i '/^root:/ s|:[^:]*$|:/bin/bash|' "${ROOTFS}/etc/passwd"

    echo "${HOSTNAME_VAL}" > "${ROOTFS}/etc/hostname"
    grep -q "127.0.1.1[[:space:]]*${HOSTNAME_VAL}" "${ROOTFS}/etc/hosts" 2>/dev/null || \
        printf '127.0.1.1\t%s\n' "${HOSTNAME_VAL}" >> "${ROOTFS}/etc/hosts"

    # 用完整 unit 覆盖模板：模板的 BindsTo/After=dev-%i.device 在 R3S 上
    # 会因 dev-ttyS2.device 不激活而超时，getty 永远起不来。
    cat > "${ROOTFS}/etc/systemd/system/serial-getty@${SERIAL_DEV}.service" <<EOF
[Unit]
Description=Serial Getty on ${SERIAL_DEV}
After=systemd-user-sessions.service
Before=getty.target
IgnoreOnIsolate=yes
Conflicts=rescue.service
Before=rescue.service

[Service]
ExecStart=-/sbin/agetty -L ${SERIAL_DEV} ${SERIAL_BAUD} vt100
Type=idle
Restart=always
UtmpIdentifier=${SERIAL_DEV}
StandardInput=tty
StandardOutput=tty
TTYPath=/dev/${SERIAL_DEV}
TTYReset=yes
TTYVHangup=yes
IgnoreSIGPIPE=no
SendSIGHUP=yes

[Install]
WantedBy=getty.target
EOF

    mkdir -p "${ROOTFS}/etc/systemd/journald.conf.d"
    cat > "${ROOTFS}/etc/systemd/journald.conf.d/99-router.conf" <<'EOF'
[Journal]
Storage=volatile
RuntimeMaxUse=64M
RuntimeKeepFree=16M
EOF

    # 统一 C.UTF-8（与 gentoo 一致）：btop 等 TUI 需要 UTF-8；
    # Ubuntu 的 C.utf8 可直接用，无需 locale-gen。
    printf 'LANG="C.UTF-8"\nLC_ALL="C.UTF-8"\n' > "${ROOTFS}/etc/default/locale"
    grep -qx 'LANG=C.UTF-8' "${ROOTFS}/etc/environment" 2>/dev/null || \
        printf 'LANG=C.UTF-8\n' >> "${ROOTFS}/etc/environment"

    if [ -f "${ROOTFS}/etc/nftables.nft" ]; then
        printf 'include "/etc/nftables.nft"\n' > "${ROOTFS}/etc/nftables.conf"
    fi

    log "Ubuntu 系统设置完成"
}

adapter_configure_network() {
    _env_="${NETWORK_ENV:-${KIT_ROOT}/network.env}"
    # shellcheck disable=SC1090
    [ -f "${_env_}" ] && . "${_env_}"
    if is_dry_run; then
        log "[dry-run] Ubuntu ifupdown: ${WAN_IFACE:-eth0} dhcp / ${LAN_IFACE:-eth1} ${LAN_IP:-192.168.8.1}"
        return 0
    fi
    mkdir -p "${ROOTFS}/etc/network"
    cat > "${ROOTFS}/etc/network/interfaces" <<EOF
auto lo
iface lo inet loopback

auto ${WAN_IFACE:-eth0}
iface ${WAN_IFACE:-eth0} inet dhcp

auto ${LAN_IFACE:-eth1}
iface ${LAN_IFACE:-eth1} inet static
    pre-up /usr/local/bin/lan-mac
    address ${LAN_IP:-192.168.8.1}
    netmask ${LAN_NETMASK:-255.255.255.0}
EOF
    log "网络配置写入 /etc/network/interfaces"
}

adapter_enable_services() {
    if is_dry_run; then
        log "[dry-run] systemd enable: $(services_base_for_infra | tr '\n' ' ')+ serial-getty@${SERIAL_DEV}"
        return 0
    fi
    for _s_ in $(services_base_for_infra); do
        init_enable "${_s_}"
    done
    init_enable "serial-getty@${SERIAL_DEV}.service"
    if infra_is_singbox || infra_is_l3; then
        for _s_ in ${SERVICES_SINGBOX}; do
            init_enable "${_s_}"
        done
    fi
}

adapter_check() {
    if is_dry_run; then
        log "[dry-run] Ubuntu check"
        return 0
    fi

    checks_common

    for _b_ in bash sshd chronyd dnsmasq nft ip \
                network-watchdog dhclient btop lan-mac rootfs-resize \
                wan-mgmt growpart resize2fs; do
        check_bin "${_b_}"
    done
    # sing-box/l3 用内建 tailscale endpoint，不安装独立 tailscaled
    if ! infra_uses_singbox_stack; then check_bin tailscaled; fi

    for _u_ in $(services_base_for_infra); do
        if init_is_enabled "${_u_}"; then check_ok "${_u_}"; else check_fail "${_u_} 未启用"; fi
    done
    if infra_uses_singbox_stack; then
        if init_is_enabled cloudflared; then
            check_fail "sing-box/l3 模式不应启用独立 cloudflared"
        else
            check_ok "cloudflared 未启用（由 cf-in 接管）"
        fi
    else
        check_bin cloudflared
    fi

    check_file /lib/firmware/rtl_nic/rtl8168h-2.fw
    check_file /etc/systemd/journald.conf.d/99-router.conf
    check_file /etc/local.d/10-rootfs-resize.start
    check_file /etc/nftables.conf
    check_file /etc/network/interfaces

    if [ -x "${ROOTFS}/etc/local.d/10-rootfs-resize.start" ]; then
        check_ok "local.d rootfs-resize 可执行"
    else
        check_fail "local.d rootfs-resize 不可执行"
    fi
    if grep -q 'include "/etc/nftables.nft"' "${ROOTFS}/etc/nftables.conf" 2>/dev/null; then
        check_ok "nftables.conf include /etc/nftables.nft"
    else
        check_fail "nftables.conf 未指向 /etc/nftables.nft"
    fi
    if grep -q '^Storage=volatile' \
        "${ROOTFS}/etc/systemd/journald.conf.d/99-router.conf" 2>/dev/null; then
        check_ok "journald volatile"
    else
        check_fail "journald 未设置 volatile"
    fi
    if grep -q 'LANG="C.UTF-8"' "${ROOTFS}/etc/default/locale" 2>/dev/null; then
        check_ok "locale C.UTF-8"
    else
        check_fail "locale 未设置 C.UTF-8"
    fi

    if grep -qE '^[[:space:]]*PasswordAuthentication[[:space:]]+yes' \
            "${ROOTFS}/etc/ssh/sshd_config" 2>/dev/null && \
       grep -qE '^[[:space:]]*PermitRootLogin[[:space:]]+yes' \
            "${ROOTFS}/etc/ssh/sshd_config" 2>/dev/null; then
        check_ok "sshd 允许密码登录"
    else
        check_fail "sshd 未允许密码登录"
    fi
    if [ -z "${ROOT_PASSWORD}" ]; then
        if grep -q '^root:!:' "${ROOTFS}/etc/shadow" 2>/dev/null; then
            check_ok "root 已锁定"
        else
            check_fail "root 密码未锁定"
        fi
    else
        check_ok "(ROOT_PASSWORD 已提供，跳过 root 锁定检查)"
    fi

    case ",${INFRA}," in
        *",sing-box,"*)
            check_bin sing-box
            check_bin yunshu-domain
            check_file /etc/sing-box/config.json
            check_file /etc/sing-box/api.secret
            check_file /etc/sing-box/rules/yunshu-domains.srs
            check_file /etc/sing-box/rules/yunshu-domains.txt
            check_file /etc/sing-box/rules/bypass-cidrs.json

            if [ -f "${ROOTFS}/etc/sing-box/api.secret" ]; then
                _mode_=$(stat -c '%a' "${ROOTFS}/etc/sing-box/api.secret" 2>/dev/null)
                if [ "${_mode_}" = "600" ]; then check_ok "api.secret 0600"; else check_fail "api.secret 权限不是 600"; fi
            fi
            if grep -q '__SINGBOX_API_SECRET__' "${ROOTFS}/etc/sing-box/config.json" 2>/dev/null; then
                check_fail "sing-box API Secret 占位符未替换"
            else
                check_ok "sing-box API Secret 已替换"
            fi
            if grep -q '^port=0' "${ROOTFS}/etc/dnsmasq.d/99-disable-dns-server.conf" 2>/dev/null; then
                check_ok "dnsmasq port=0"
            else
                check_fail "dnsmasq 未关闭 DNS（port=0）"
            fi
            if grep -q '"interface_name": "singtun0"' "${ROOTFS}/etc/sing-box/config.json" 2>/dev/null; then
                check_ok "sing-box TUN = singtun0"
            else
                check_fail "sing-box TUN 未使用 singtun0"
            fi
            if grep -q "\"hostname\": \"${HOSTNAME_VAL}\"" "${ROOTFS}/etc/sing-box/config.json" 2>/dev/null; then
                check_ok "sing-box hostname = ${HOSTNAME_VAL}"
            else
                check_fail "sing-box hostname 与 HOSTNAME_VAL 不一致"
            fi
            if grep -q '"type": "http"' "${ROOTFS}/etc/sing-box/config.json" 2>/dev/null; then
                check_ok "nas-proxy outbound"
            else
                check_fail "缺少 nas-proxy outbound"
            fi
            if grep -q '"level": "error"' "${ROOTFS}/etc/sing-box/config.json" 2>/dev/null && \
               grep -q '"output": "/dev/null"' "${ROOTFS}/etc/sing-box/config.json" 2>/dev/null && \
               ! grep -q '"experimental"' "${ROOTFS}/etc/sing-box/config.json" 2>/dev/null; then
                check_ok "sing-box 日志 error + /dev/null，无 cache_file"
            else
                check_fail "sing-box 日志/缓存配置不符合预期"
            fi
            if in_root /usr/local/bin/sing-box check -c /etc/sing-box/config.json >/dev/null 2>&1; then
                check_ok "sing-box check"
            else
                check_fail "sing-box check 失败"
            fi
            if init_is_enabled sing-box; then check_ok "sing-box"; else check_fail "sing-box 未启用"; fi
            ;;
    esac

    # 精简检查：Ubuntu 路由 rootfs 不应出现 snap / cloud-init / netplan / ua
    for _p_ in snapd cloud-init netplan.io ubuntu-advantage-tools; do
        if in_root dpkg-query -W -f='${Status}' "${_p_}" 2>/dev/null | grep -q 'install ok installed'; then
            check_fail "${_p_} 已安装（Ubuntu 精简构建不应安装）"
        else
            check_ok "无 ${_p_}"
        fi
    done

    if infra_is_yunshu; then
        check_file /etc/local.d/20-vpn-fakeip-route.start
        if [ -f "${ROOTFS}/etc/local.d/20-vpn-fakeip-route.start" ]; then
            if grep -q '__[A-Z_]\+__' "${ROOTFS}/etc/local.d/20-vpn-fakeip-route.start"; then
                check_fail "yunshu 路由脚本有未替换占位符"
            else
                check_ok "yunshu 路由脚本占位符已替换"
            fi
            if [ -x "${ROOTFS}/etc/local.d/20-vpn-fakeip-route.start" ]; then
                check_ok "yunshu 路由脚本可执行"
            else
                check_fail "yunshu 路由脚本不可执行"
            fi
        fi
        check_file /etc/dnsmasq.d/30-vpn-fakeip.conf
        check_file /etc/dnsmasq.d/31-vpn-fakeip-aaaa.conf
        if [ -f "${ROOTFS}/etc/dnsmasq.d/30-vpn-fakeip.conf" ]; then
            if grep -q '^server=/' "${ROOTFS}/etc/dnsmasq.d/30-vpn-fakeip.conf"; then
                check_ok "yunshu 分流域名配置非空"
            else
                check_fail "yunshu 分流域名配置为空（gen-vpn-domains 可能未运行）"
            fi
        fi
    fi
    check_summary
}
