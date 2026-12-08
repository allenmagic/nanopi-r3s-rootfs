#!/bin/sh
# distros/alpine/adapter.sh —— Alpine 适配器（dry-run 已通，真实构建待补）

ALPINE_MIRROR="${ALPINE_MIRROR:-https://dl-cdn.alpinelinux.org/alpine}"
HOSTNAME_VAL="${HOSTNAME_VAL:-nanopi-r3s-alpine}"
ROOT_PASSWORD="${ROOT_PASSWORD:-}"
SERIAL_DEV="${SERIAL_DEV:-ttyS2}"
SERIAL_BAUD="${SERIAL_BAUD:-1500000}"

adapter_bootstrap() {
    _url_base_="${ALPINE_MIRROR}/${DISTRO_SUITE}/releases/${ARCH}"
    if is_dry_run; then
        log "[dry-run] bootstrap: ${_url_base_}/latest-releases.yaml -> ${ROOTFS}"
        return 0
    fi

    # 安全护栏：只允许删 build 目录下的 rootfs
    case "${ROOTFS}" in
        ""|"/"|"${KIT_ROOT}") die "拒绝危险的 ROOTFS 路径: ${ROOTFS}" ;;
    esac
    _cache_="${BUILD_BASE}/${DISTRO}/cache"
    mkdir -p "${_cache_}" "${ROOTFS}"

    _ver_="${ALPINE_MINIROOTFS_VERSION:-}"
    if [ -n "${_ver_}" ]; then
        _file_="alpine-minirootfs-${_ver_}-${ARCH}.tar.gz"
    else
        _yaml_="${_cache_}/latest-releases.yaml"
        curl -fsSL "${_url_base_}/latest-releases.yaml" -o "${_yaml_}" || die "下载 Alpine 发布清单失败"
        _file_=$(awk -v arch="${ARCH}" '
            /^[[:space:]]*file:[[:space:]]*alpine-minirootfs-.*\.tar\.gz/ {
                if ($0 ~ ("-" arch "\\.tar\\.gz")) { sub(/^.*file:[[:space:]]*/, ""); print; exit }
            }' "${_yaml_}")
    fi
    [ -n "${_file_}" ] || die "未找到 ${ARCH} 的 Alpine minirootfs"

    _tar_="${_cache_}/${_file_}"
    [ -f "${_tar_}" ] || curl -fsSL "${_url_base_}/${_file_}" -o "${_tar_}"
    rm -rf "${ROOTFS:?}"
    mkdir -p "${ROOTFS}"
    tar xzf "${_tar_}" -C "${ROOTFS}"

    # apk 源（minirootfs 自带的源可能不可用）
    mkdir -p "${ROOTFS}/etc/apk"
    {
        echo "${ALPINE_MIRROR}/${DISTRO_SUITE}/main"
        echo "${ALPINE_MIRROR}/${DISTRO_SUITE}/community"
    } > "${ROOTFS}/etc/apk/repositories"

    log "Alpine rootfs 已解压: ${ROOTFS} (${_file_})"
}

adapter_setup_system() {
    if is_dry_run; then
        log "[dry-run] setup_system: root 密码 / hostname / 串口 getty / SSH"
        return 0
    fi

    # hostname
    echo "${HOSTNAME_VAL}" > "${ROOTFS}/etc/hostname"
    if ! grep -q "127.0.1.1[[:space:]]*${HOSTNAME_VAL}" "${ROOTFS}/etc/hosts" 2>/dev/null; then
        printf '127.0.1.1\t%s\n' "${HOSTNAME_VAL}" >> "${ROOTFS}/etc/hosts"
    fi

    # root 密码 / 锁定
    if [ -n "${ROOT_PASSWORD}" ]; then
        printf 'root:%s\n' "${ROOT_PASSWORD}" | in_root chpasswd
    else
        sed -i 's|^root:[^:]*:|root:!:|' "${ROOTFS}/etc/shadow"
    fi

    # SSH 允许密码登录（复用既有脚本）
    if [ -f "${KIT_ROOT}/scripts/enable-ssh-password.sh" ]; then
        install -m 0755 "${KIT_ROOT}/scripts/enable-ssh-password.sh" "${ROOTFS}/tmp/enable-ssh-password.sh"
        in_root /bin/sh /tmp/enable-ssh-password.sh
        rm -f "${ROOTFS}/tmp/enable-ssh-password.sh"
    fi

    # 串口控制台（busybox init / inittab）
    _line_="${SERIAL_DEV}::respawn:/sbin/agetty -L ${SERIAL_BAUD} ${SERIAL_DEV} vt100"
    grep -q "^${SERIAL_DEV}:" "${ROOTFS}/etc/inittab" 2>/dev/null || echo "${_line_}" >> "${ROOTFS}/etc/inittab"
    sed -i 's/^tty[1-6]:/#&/' "${ROOTFS}/etc/inittab" 2>/dev/null || true

    # 统一 C.UTF-8（与 gentoo 一致）：btop 等 TUI 需要 UTF-8。
    # Alpine 的 musl 内置 C.UTF-8，无需 locale-gen。
    mkdir -p "${ROOTFS}/etc/profile.d"
    printf 'export LANG=C.UTF-8\nexport LC_ALL=C.UTF-8\n' > "${ROOTFS}/etc/profile.d/locale.sh"
    chmod 0644 "${ROOTFS}/etc/profile.d/locale.sh"

    # syslogd 日志目标：mode/base/conf.d/syslog 由 deploy_overlay 复制过来，
    # 但 Alpine 的 /etc/init.d/syslog 读的是 /etc/conf.d/syslog；确保存在且指向 tmpfs。
    # 用 -O /run/messages，避免每行日志都写 SD 卡。
    mkdir -p "${ROOTFS}/etc/conf.d"
    if [ ! -f "${ROOTFS}/etc/conf.d/syslog" ]; then
        printf 'SYSLOGD_OPTS="-t -O /run/messages -s 1024"\n' > "${ROOTFS}/etc/conf.d/syslog"
    else
        sed -i 's|/var/log/messages|/run/messages|g' "${ROOTFS}/etc/conf.d/syslog" 2>/dev/null || true
    fi

    log "系统设置完成: hostname=${HOSTNAME_VAL}, serial=${SERIAL_DEV}@${SERIAL_BAUD}, syslog=/run/messages"
}

adapter_configure_network() {
    _env_="${NETWORK_ENV:-${KIT_ROOT}/network.env}"
    # shellcheck disable=SC1090
    [ -f "${_env_}" ] && . "${_env_}"
    if is_dry_run; then
        log "[dry-run] configure_network: ${WAN_IFACE:-eth0} dhcp / ${LAN_IFACE:-eth1} ${LAN_IP:-192.168.8.1}"
        return 0
    fi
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
        log "[dry-run] enable openrc: sysinit/boot/default + router services: $(services_base_for_infra | tr '\n' ' ')"
        return 0
    fi
    for _s_ in sysfs devfs dev dmesg; do
        [ -f "${ROOTFS}/etc/init.d/${_s_}" ] && init_enable "${_s_}" sysinit
    done
    for _s_ in bootmisc loopback hostname hwdrivers cgroups sysctl; do
        [ -f "${ROOTFS}/etc/init.d/${_s_}" ] && init_enable "${_s_}" boot
    done
    for _s_ in syslog crond networking local; do
        [ -f "${ROOTFS}/etc/init.d/${_s_}" ] && init_enable "${_s_}" default
    done
    for _s_ in $(services_base_for_infra); do
        [ -f "${ROOTFS}/etc/init.d/${_s_}" ] && init_enable "${_s_}" default
    done
    # yunshu 模式的 Fake-IP 静态路由落在 /etc/local.d/*.start，靠 local 服务执行。
    # Alpine 的 deploy_overlay 不像 debian/ubuntu/void/gentoo 那样 chmod local.d，
    # 所以这里补一次，否则脚本不可执行 → 路由缺失 → 分流流量全被 forward drop。
    if infra_is_yunshu || infra_is_l3; then
        chmod +x "${ROOTFS}"/etc/local.d/*.start 2>/dev/null || true
    fi
    if infra_is_singbox || infra_is_l3; then
        for _s_ in ${SERVICES_SINGBOX}; do
            [ -f "${ROOTFS}/etc/init.d/${_s_}" ] && init_enable "${_s_}" default
        done
    fi
}

adapter_check() {
    if is_dry_run; then
        log "[dry-run] check"
        return 0
    fi
    checks_common
    for _b_ in bash sshd dnsmasq nft ip btop; do
        check_bin "${_b_}"
    done
    if grep -q 'LANG=C.UTF-8' "${ROOTFS}/etc/profile.d/locale.sh" 2>/dev/null; then
        check_ok "locale C.UTF-8"
    else
        check_fail "locale 未设置 C.UTF-8"
    fi
    if grep -q '/run/messages' "${ROOTFS}/etc/conf.d/syslog" 2>/dev/null; then
        check_ok "syslog → tmpfs /run/messages"
    else
        check_fail "syslog 未指向 /run/messages"
    fi
    for _s_ in sshd dnsmasq nftables local; do
        if init_is_enabled "${_s_}"; then check_ok "${_s_}"; else check_fail "${_s_} 未启用"; fi
    done
    if init_is_enabled sysctl boot; then check_ok "sysctl (boot)"; else check_fail "sysctl (boot) 未启用"; fi
    if infra_uses_singbox_stack; then
        if init_is_enabled cloudflared; then
            check_fail "sing-box/l3 模式不应启用独立 cloudflared"
        else
            check_ok "cloudflared 未启用（由 cf-in 接管）"
        fi
    fi

    if infra_is_singbox || infra_is_l3; then
            check_bin sing-box
            check_bin yunshu-domain
            check_file /etc/sing-box/config.json
            check_file /etc/sing-box/api.secret
            check_file /etc/sing-box/rules/yunshu-domains.srs
            check_file /etc/sing-box/rules/yunshu-domains.txt
            if [ -f "${ROOTFS}/etc/sing-box/api.secret" ]; then
                _mode_=$(stat -c '%a' "${ROOTFS}/etc/sing-box/api.secret" 2>/dev/null)
                if [ "${_mode_}" = "600" ]; then
                    check_ok "api.secret 0600"
                else
                    check_fail "api.secret 权限不是 600 (${_mode_})"
                fi
            fi
            if in_root /bin/sh -c "grep -q '__SINGBOX_API_SECRET__' /etc/sing-box/config.json" 2>/dev/null; then
                check_fail "sing-box API Secret 占位符未替换"
            else
                check_ok "sing-box API Secret 已替换"
            fi
            if in_root /usr/local/bin/sing-box check -c /etc/sing-box/config.json >/dev/null 2>&1; then
                check_ok "sing-box check"
            else
                check_fail "sing-box check 失败"
            fi
            if init_is_enabled sing-box; then check_ok "sing-box"; else check_fail "sing-box 未启用"; fi
    fi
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
        if init_is_enabled local; then check_ok "local（yunshu 路由脚本的执行者）"; else check_fail "local 未启用"; fi
    fi
    if infra_is_l3; then
        check_file /etc/local.d/20-l3-route.start
        if [ -f "${ROOTFS}/etc/local.d/20-l3-route.start" ]; then
            if grep -q '__[A-Z_]\+__' "${ROOTFS}/etc/local.d/20-l3-route.start"; then
                check_fail "l3 路由脚本有未替换占位符"
            else
                check_ok "l3 路由脚本占位符已替换"
            fi
            if [ -x "${ROOTFS}/etc/local.d/20-l3-route.start" ]; then
                check_ok "l3 路由脚本可执行"
            else
                check_fail "l3 路由脚本不可执行"
            fi
        fi
        check_file /etc/nftables.d/05-l3-vars.nft
        check_file /etc/nftables.d/30-l3-fakeip.nft
        if init_is_enabled local; then check_ok "local（l3 路由脚本的执行者）"; else check_fail "local 未启用"; fi
    fi
    check_summary
}
