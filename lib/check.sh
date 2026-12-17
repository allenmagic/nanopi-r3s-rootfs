#!/bin/sh
# check.sh —— 公共检查

CHECK_OK=0
CHECK_FAIL=0

check_ok()   { CHECK_OK=$((CHECK_OK + 1)); printf '  ✓ %s\n' "$*"; }
check_fail() { CHECK_FAIL=$((CHECK_FAIL + 1)); printf '  ✗ %s\n' "$*" >&2; }

check_file() {
    _p_="${ROOTFS}$1"
    if [ -e "${_p_}" ]; then check_ok "$1"; else check_fail "$1 缺失"; fi
}

check_bin() {
    _b_="$1"
    if is_dry_run; then log "[dry-run] check bin ${_b_}"; return 0; fi
    # command 是 shell 内建，必须显式起一个 shell；直接 chroot 会 ENOENT
    if in_root /bin/sh -c "command -v '${_b_}'" >/dev/null 2>&1; then
        check_ok "${_b_}"
    else
        check_fail "${_b_} 缺失"
    fi
}

check_no_placeholder() {
    _f_="${ROOTFS}$1"
    if [ ! -f "${_f_}" ]; then check_fail "$1 不存在"; return; fi
    if grep -q '__[A-Z_]\+__' "${_f_}" 2>/dev/null; then
        check_fail "$1 有未替换占位符"
    else
        check_ok "$1"
    fi
}

checks_yunshu() {
    infra_is_yunshu || return 0
    log "[check] yunshu"
    for _b_ in podman sing-box dnsmasq nft ip; do
        check_bin "${_b_}"
    done
    check_bin vpn-routes
    check_file /etc/yunshu/run-container.sh
    check_file /etc/sing-box/config.json
    check_file /etc/yunshu/yunshu.env
    check_file /etc/yunshu/resolv.conf
    check_file /etc/yunshu/machine-id
    check_file /etc/yunshu/yunshu-domains.txt
    check_file /etc/containers/containers.conf.d/50-netavark-nftables.conf
    # 构建期固化的容器镜像：归档存在、ref 记录 digest、sha256 一致
    check_file /usr/lib/yunshu/image.tar
    check_file /usr/lib/yunshu/image.ref
    check_file /usr/lib/yunshu/image.sha256
    if [ -f "${ROOTFS}/usr/lib/yunshu/image.tar" ] && \
       ( cd "${ROOTFS}/usr/lib/yunshu" && sha256sum -c image.sha256 >/dev/null 2>&1 ); then
        check_ok "yunshu 镜像归档 sha256 一致"
    else
        check_fail "yunshu 镜像归档缺失或 sha256 不一致"
    fi
    if grep -Eq '^digest=sha256:[0-9a-f]{64}$' \
        "${ROOTFS}/usr/lib/yunshu/image.ref" 2>/dev/null; then
        check_ok "yunshu 镜像按 digest 固定"
    else
        check_fail "yunshu 镜像未记录 digest（image.ref）"
    fi
    # 归档的 RepoTags 必须能对上 yunshu.env 的 YUNSHU_IMAGE：podman load
    # 后按名字查找镜像，名字缺失时 podman image exists 永假，--pull=never
    # 首启就会失败（vendor-image.sh 的 docker-archive 目标要带 <repo>:<tag>）。
    # 带 tag 的引用要精确匹配；@digest 或无 tag 的引用，归档里存的是
    # <repo>:<tag>，只要求仓库名一致（podman 按 digest 也能找到）。
    _img_=$(sed -n 's/^YUNSHU_IMAGE=//p' "${ROOTFS}/etc/yunshu/yunshu.env" 2>/dev/null | head -n 1)
    case "${_img_}" in
        *@*) _img_key_="\"${_img_%%@*}:" ;;
        *)   case "${_img_##*/}" in
                 *:*) _img_key_="\"${_img_}\"" ;;
                 *)   _img_key_="\"${_img_}:" ;;
             esac ;;
    esac
    if [ -n "${_img_}" ] && \
       tar -xOf "${ROOTFS}/usr/lib/yunshu/image.tar" manifest.json 2>/dev/null \
         | grep -qF "${_img_key_}"; then
        check_ok "yunshu 镜像归档 RepoTags 匹配 ${_img_}"
    else
        check_fail "yunshu 镜像归档 RepoTags 不含 ${_img_:-YUNSHU_IMAGE}（podman load 后镜像无名字）"
    fi
    # yunshu 用同名文件覆盖 base 的 90-forward.nft，最终只应存在一份
    check_file /etc/nftables.d/90-forward.nft
    if grep -Eq 'iifname @lan_interfaces oifname @wan_interfaces (meta nfproto ipv[46] )?accept;?' \
        "${ROOTFS}/etc/nftables.d/90-forward.nft" 2>/dev/null; then
        check_ok "yunshu LAN -> WAN 放行"
    else
        check_fail "yunshu 未放行 LAN -> WAN"
    fi
    check_file /etc/dnsmasq.d/30-vpn-fakeip.conf
    check_file /etc/dnsmasq.d/31-vpn-fakeip-aaaa.conf
    if grep -q '^server=/' "${ROOTFS}/etc/dnsmasq.d/30-vpn-fakeip.conf" 2>/dev/null; then
        check_ok "yunshu 分流域名 DNS 配置非空"
    else
        check_fail "yunshu 分流域名 DNS 配置为空（gen-vpn-domains 可能未运行）"
    fi
    if in_root /bin/sh -c 'dnsmasq --test' >/dev/null 2>&1; then
        check_ok "dnsmasq 配置语法"
    else
        check_fail "dnsmasq 配置语法错误"
    fi
    # 固定设备身份：hostname + machine-id（所有 distro 共用同一个 YunShu 设备）
    if grep -qx 'YUNSHU_HOSTNAME=nanopi-r3s-yunshu' \
        "${ROOTFS}/etc/yunshu/yunshu.env" 2>/dev/null; then
        check_ok "yunshu 固定 hostname"
    else
        check_fail "yunshu 未固定 hostname"
    fi
    if grep -Eq '^[0-9a-f]{32}$' "${ROOTFS}/etc/yunshu/machine-id" 2>/dev/null; then
        check_ok "yunshu 固定 machine-id"
    else
        check_fail "yunshu machine-id 格式不正确"
    fi
    if grep -q 'firewall_driver = "nftables"' \
        "${ROOTFS}/etc/containers/containers.conf.d/50-netavark-nftables.conf" 2>/dev/null; then
        check_ok "netavark 使用 nftables"
    else
        check_fail "netavark 未固定 nftables"
    fi
    if init_is_enabled yunshu; then
        check_ok "yunshu 服务已启用"
    else
        check_fail "yunshu 服务未启用"
    fi
    if init_is_enabled sing-box; then
        check_ok "sing-box 服务已启用"
    else
        check_fail "sing-box 服务未启用"
    fi
    case "${INIT:-}" in
        systemd|dinit)
            if init_is_enabled vpn-routes; then
                check_ok "vpn-routes 服务已启用"
            else
                check_fail "vpn-routes 服务未启用"
            fi
            ;;
    esac
}

checks_common() {
    log "[check] 公共检查"
    check_file /etc/passwd
    check_file /etc/hostname
    # local.d 由 render_placeholders 一起替换（yunshu 的 Fake-IP 路由脚本），
    # 不纳入扫描的话漏替要到开机才暴露。
    for _f_ in /etc/dnsmasq.d/*.conf /etc/nftables.d/*.nft /etc/local.d/*.start; do
        _p_="${ROOTFS}${_f_}"
        [ -f "${_p_}" ] && check_no_placeholder "${_f_}"
    done
    checks_yunshu
}

check_summary() {
    _total_=$((CHECK_OK + CHECK_FAIL))
    log "[check] ${CHECK_OK}/${_total_} 通过"
    [ "${CHECK_FAIL}" -eq 0 ] || die "构建检查失败"
}
