#!/bin/sh
# distros/void/adapter.sh —— Void Linux (runit/dhcpcd) 适配器

ROOT_PASSWORD="${ROOT_PASSWORD:-}"
HOSTNAME_VAL="${HOSTNAME_VAL:-nanopi-r3s-void}"
SERIAL_DEV="${SERIAL_DEV:-ttyS2}"
SERIAL_BAUD="${SERIAL_BAUD:-1500000}"

VOID_MIRROR="${VOID_MIRROR:-https://repo-default.voidlinux.org}"
VOID_REPO="${VOID_REPO:-${VOID_MIRROR}/current/${ARCH}}"
VOID_XBPS_STATIC_URL="${VOID_XBPS_STATIC_URL:-${VOID_MIRROR}/static/xbps-static-latest.${ARCH}-musl.tar.xz}"

adapter_bootstrap() {
    if is_dry_run; then
        log "[dry-run] xbps-static ${VOID_XBPS_STATIC_URL} -> ${ROOTFS} (repo=${VOID_REPO})"
        return 0
    fi
    [ "$(uname -m)" = "${ARCH}" ] || die "Void 适配器暂只支持同架构构建（host=$(uname -m) target=${ARCH}）"
    command -v curl >/dev/null 2>&1 || die "缺少 curl"

    case "${ROOTFS}" in
        ""|"/"|"${KIT_ROOT}") die "拒绝危险的 ROOTFS 路径: ${ROOTFS}" ;;
    esac
    _cache_="${BUILD_BASE}/void/cache"
    _xbdir_="${BUILD_BASE}/void/xbps-static"
    mkdir -p "${_cache_}" "${_xbdir_}" "${ROOTFS}"

    _tar_="${_cache_}/xbps-static.tar.xz"
    [ -f "${_tar_}" ] || curl -fsSL "${VOID_XBPS_STATIC_URL}" -o "${_tar_}" || die "下载 xbps-static 失败"
    tar xf "${_tar_}" -C "${_xbdir_}" 2>/dev/null || true
    _xb_="${_xbdir_}/usr/bin/xbps-install"
    [ -x "${_xb_}" ] || die "xbps-static 中没有 xbps-install"

    rm -rf "${ROOTFS:?}"
    mkdir -p "${ROOTFS}/var/db/xbps/keys"
    cp -a "${_xbdir_}/var/db/xbps/keys/." "${ROOTFS}/var/db/xbps/keys/" 2>/dev/null || true

    env XBPS_ARCH="${ARCH}" "${_xb_}" \
        --yes -S -r "${ROOTFS}" -R "${VOID_REPO}" base-minimal || die "xbps base-minimal 失败"

    mkdir -p "${ROOTFS}/etc/xbps.d"
    echo "repository=${VOID_REPO}" > "${ROOTFS}/etc/xbps.d/00-repository-main.conf"
    log "Void base-minimal 完成: ${ROOTFS}"
}

adapter_setup_system() {
    if is_dry_run; then
        log "[dry-run] Void 系统设置（xbps-reconfigure / root / SSH / 串口 / rsyslog）"
        return 0
    fi

    sed -i 's/^[[:space:]]*-//' "${ROOTFS}"/etc/sysctl.d/*.conf 2>/dev/null || true
    chmod +x "${ROOTFS}"/etc/local.d/*.start 2>/dev/null || true
    find "${ROOTFS}/etc" \( -name '*.md' -o -name '*.example' \) \
        -exec rm -f {} + 2>/dev/null || true

    in_root xbps-reconfigure -a

    if [ -n "${ROOT_PASSWORD}" ]; then
        printf 'root:%s\n' "${ROOT_PASSWORD}" | in_root chpasswd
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

    _svc_dir_="${ROOTFS}/etc/sv/agetty-${SERIAL_DEV}"
    mkdir -p "${_svc_dir_}"
    cat > "${_svc_dir_}/run" <<EOF
#!/bin/sh
exec 2>&1
[ -r conf ] && . ./conf
exec setsid /sbin/agetty --keep-baud "${SERIAL_DEV}" "\${baud_rate:-${SERIAL_BAUD}}" "\${term:-linux}"
EOF
    chmod +x "${_svc_dir_}/run"
    cat > "${_svc_dir_}/conf" <<EOF
baud_rate=${SERIAL_BAUD}
term=linux
EOF

    mkdir -p "${ROOTFS}/etc/rsyslog.d"
    cat > "${ROOTFS}/etc/rsyslog.d/99-router.conf" <<'EOF'
*.* /run/messages
& stop
EOF

    if [ -f "${ROOTFS}/etc/nftables.nft" ]; then
        printf 'include "/etc/nftables.nft"\n' > "${ROOTFS}/etc/nftables.conf"
    fi

    touch "${ROOTFS}/var/log/btmp"
    chmod 600 "${ROOTFS}/var/log/btmp"

    # 统一 C.UTF-8（与 gentoo 一致）：btop 等 TUI 需要 UTF-8。
    mkdir -p "${ROOTFS}/etc/profile.d"
    printf 'export LANG=C.UTF-8\nexport LC_ALL=C.UTF-8\n' > "${ROOTFS}/etc/profile.d/locale.sh"
    chmod 0644 "${ROOTFS}/etc/profile.d/locale.sh"

    log "Void 系统设置完成"
}

adapter_configure_network() {
    _env_="${NETWORK_ENV:-${KIT_ROOT}/network.env}"
    # shellcheck disable=SC1090
    [ -f "${_env_}" ] && . "${_env_}"
    if is_dry_run; then
        log "[dry-run] Void dhcpcd: ${WAN_IFACE:-eth0} dhcp / ${LAN_IFACE:-eth1} ${LAN_IP:-192.168.8.1}"
        return 0
    fi

    cat >> "${ROOTFS}/etc/dhcpcd.conf" <<EOF

interface ${LAN_IFACE:-eth1}
static ip_address=${LAN_IP:-192.168.8.1}/${LAN_CIDR:-24}
nodhcp
nogateway
EOF

    if [ -d "${ROOTFS}/etc/sv/dhcpcd" ]; then
        cat > "${ROOTFS}/etc/sv/dhcpcd/run" <<EOF
#!/bin/sh
exec 2>&1
[ -r conf ] && . ./conf
[ -x /usr/local/bin/lan-mac ] && LAN_IFACE=${LAN_IFACE:-eth1} /usr/local/bin/lan-mac
exec dhcpcd -B \${OPTS:--M -q} 1>&2
EOF
        chmod +x "${ROOTFS}/etc/sv/dhcpcd/run"
    fi
    log "Void 网络配置完成"
}

adapter_enable_services() {
    if is_dry_run; then
        log "[dry-run] runit enable: $(services_base_for_infra | tr '\n' ' ')+ agetty-${SERIAL_DEV}"
        return 0
    fi
    for _s_ in $(services_base_for_infra); do
        init_enable "${_s_}"
    done
    init_enable "agetty-${SERIAL_DEV}"
    if infra_is_singbox || infra_is_l3; then
        for _s_ in ${SERVICES_SINGBOX}; do
            init_enable "${_s_}"
        done
    fi
}

adapter_check() {
    if is_dry_run; then
        log "[dry-run] Void check"
        return 0
    fi

    checks_common

    for _b_ in bash sshd chronyd dnsmasq nft ip \
                network-watchdog dhcpcd rsyslogd modules-load btop lan-mac \
                rootfs-resize wan-mgmt growpart resize2fs; do
        check_bin "${_b_}"
    done
    # sing-box/l3 用内建 tailscale endpoint，不安装独立 tailscaled
    if ! infra_uses_singbox_stack; then check_bin tailscaled; fi
    if grep -q 'LANG=C.UTF-8' "${ROOTFS}/etc/profile.d/locale.sh" 2>/dev/null; then
        check_ok "locale C.UTF-8"
    else
        check_fail "locale 未设置 C.UTF-8"
    fi

    for _s_ in $(services_base_for_infra) "agetty-${SERIAL_DEV}"; do
        if init_is_enabled "${_s_}"; then check_ok "${_s_}"; else check_fail "${_s_} 未启用"; fi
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
    check_file /etc/rsyslog.d/99-router.conf
    check_file /etc/nftables.conf
    check_file /etc/local.d/10-rootfs-resize.start
    check_file /etc/dhcpcd.conf
    check_file /var/log/btmp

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
    if grep -q '/run/messages' "${ROOTFS}/etc/rsyslog.d/99-router.conf" 2>/dev/null; then
        check_ok "rsyslog 写 tmpfs /run/messages"
    else
        check_fail "rsyslog 未指向 /run/messages"
    fi
    if grep -q 'lan-mac' "${ROOTFS}/etc/sv/dhcpcd/run" 2>/dev/null; then
        check_ok "dhcpcd 启动前固定 LAN MAC"
    else
        check_fail "dhcpcd 未调用 lan-mac"
    fi
    if grep -q "static ip_address=${LAN_IP:-192.168.8.1}/${LAN_CIDR:-24}" "${ROOTFS}/etc/dhcpcd.conf" 2>/dev/null; then
        check_ok "dhcpcd.conf LAN 静态地址"
    else
        check_fail "dhcpcd.conf 缺 LAN 静态地址"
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
