#!/bin/sh
# common.sh —— 流水线公共函数

log()  { printf '[%s] %s\n' "${DISTRO:-kit}" "$*"; }
warn() { printf '[%s] WARN: %s\n' "${DISTRO:-kit}" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "${DISTRO:-kit}" "$*" >&2; exit 1; }

is_dry_run() { [ "${DRY_RUN:-0}" = "1" ]; }

infra_is_singbox() {
    case ",${INFRA:-base}," in
        *",sing-box,"*) return 0 ;;
        *) return 1 ;;
    esac
}

# infra_is_vpn
#   vpn 变体：R3S 不跑代理进程。dnsmasq 按域名把分流域名转给 LAN 内的 VPN
#   容器拿 Fake-IP，nftables Hairpin SNAT + 静态路由把该网段导给容器。
#   代理协议计算全部在容器侧，R3S 保持纯内核转发。
#   与 sing-box 变体的区别：不需要 singtun0 / auto_redirect，也不接管 LAN 全量流量。
infra_is_vpn() {
    case ",${INFRA:-base}," in
        *",vpn,"*) return 0 ;;
        *) return 1 ;;
    esac
}

# infra_is_l3
#   瘦身分流变体：sing-box 只保留 DNS 决策 + Tailscale endpoint，数据面完全
#   交给内核（Fake-IP 静态路由 + SNAT → VPN 容器的 tun0）。与 sing-box 变体
#   相互独立：不启用 tun-in / auto_redirect / nas-proxy。
infra_is_l3() {
    case ",${INFRA:-base}," in
        *",l3,"*) return 0 ;;
        *) return 1 ;;
    esac
}

# services_base_for_infra
#   当前 INFRA 需要启用的 base 服务列表。
#   sing-box 模式下 Cloudflare Tunnel 由内嵌 cf-in 接管，不再启用独立 cloudflared。
#   vpn 模式保留 cloudflared：VPN 分流与 Cloudflare Tunnel 是互不相干的两层能力。
services_base_for_infra() {
    for _svc_ in ${SERVICES_BASE:-}; do
        if [ "${_svc_}" = "cloudflared" ] && infra_is_singbox; then
            continue
        fi
        printf '%s\n' "${_svc_}"
    done
}

in_root() {
    if is_dry_run; then
        log "[dry-run] root: $*"
        return 0
    fi
    chroot "${ROOTFS}" "$@"
}

# chroot_prepare / chroot_cleanup
#   - 跨架构时把 qemu 注入 rootfs
#   - 准备 resolv.conf 与 /dev /proc /sys bind mount
CHROOT_PREPARED=${CHROOT_PREPARED:-0}

chroot_prepare() {
    is_dry_run && return 0
    [ "${CHROOT_PREPARED}" = "1" ] && return 0

    _host_=$(uname -m)
    if [ "${_host_}" != "${ARCH}" ]; then
        case "${ARCH}" in
            aarch64|arm64)
                _q_=$(command -v qemu-aarch64-static || true)
                [ -n "${_q_}" ] || die "缺少 qemu-aarch64-static（或在 aarch64 主机上构建）"
                install -m 0755 "${_q_}" "${ROOTFS}/usr/bin/qemu-aarch64-static"
                ;;
            *)
                die "不支持的交叉架构: host=${_host_} target=${ARCH}"
                ;;
        esac
    fi

    mkdir -p "${ROOTFS}/etc" "${ROOTFS}/dev" "${ROOTFS}/proc" "${ROOTFS}/sys" "${ROOTFS}/tmp"
    if [ ! -s "${ROOTFS}/etc/resolv.conf" ]; then
        cp /etc/resolv.conf "${ROOTFS}/etc/resolv.conf"
    fi
    for _m_ in dev proc sys; do
        if ! mountpoint -q "${ROOTFS}/${_m_}"; then
            mount --bind "/${_m_}" "${ROOTFS}/${_m_}"
        fi
    done
    # apt 需要 /dev/pts，否则会刷 "Can not write log"
    mkdir -p "${ROOTFS}/dev/pts"
    if ! mountpoint -q "${ROOTFS}/dev/pts"; then
        mount --bind /dev/pts "${ROOTFS}/dev/pts"
    fi
    CHROOT_PREPARED=1
    export CHROOT_PREPARED
}

chroot_cleanup() {
    [ "${CHROOT_PREPARED}" = "1" ] || return 0
    for _m_ in dev/pts sys proc dev; do
        if mountpoint -q "${ROOTFS}/${_m_}" 2>/dev/null; then
            umount "${ROOTFS}/${_m_}" 2>/dev/null || umount -l "${ROOTFS}/${_m_}" 2>/dev/null || true
        fi
    done
    CHROOT_PREPARED=0
    export CHROOT_PREPARED
}

# deploy_overlay <base|sing-box|...>
#   把发行版无关配置复制到 $ROOTFS/etc，并按 INIT 安装 init 文件
deploy_overlay() {
    _src_="${KIT_ROOT}/$1"
    [ -d "${_src_}" ] || return 0
    log "部署 overlay: $1"
    # sing-box 模式不安装独立 cloudflared：连 init 单元也不部署，避免 watchdog
    # 或 service 检查看到残留的 cloudflared 服务。
    _skip_cf_=0
    if [ "$1" = "base" ] && infra_is_singbox; then _skip_cf_=1; fi
    if is_dry_run; then
        log "[dry-run] cp ${_src_}/* -> ${ROOTFS}/etc"
        log "[dry-run] install ${_src_}/init/${INIT}/*"
        if [ "${_skip_cf_}" = "1" ]; then
            log "[dry-run] 跳过 cloudflared init（cf-in 接管）"
        fi
        return 0
    fi
    for _f_ in "${_src_}"/*; do
        [ -e "${_f_}" ] || continue
        _base_=$(basename "${_f_}")
        [ "${_base_}" = "init" ] && continue
        cp -r "${_f_}" "${ROOTFS}/etc/"
    done
    _init_src_="${_src_}/init/${INIT}"
    [ -d "${_init_src_}" ] || return 0
    case "${INIT}" in
        systemd)
            mkdir -p "${ROOTFS}/etc/systemd/system"
            for _f_ in "${_init_src_}"/*; do
                if [ "${_skip_cf_}" = "1" ]; then
                    case "$(basename "${_f_}")" in cloudflared*) continue ;; esac
                fi
                cp -f "${_f_}" "${ROOTFS}/etc/systemd/system/"
            done
            ;;
        openrc|sysvinit)
            mkdir -p "${ROOTFS}/etc/init.d"
            for _f_ in "${_init_src_}"/*; do
                if [ "${_skip_cf_}" = "1" ]; then
                    case "$(basename "${_f_}")" in cloudflared*) continue ;; esac
                fi
                cp -f "${_f_}" "${ROOTFS}/etc/init.d/"
            done
            chmod +x "${ROOTFS}"/etc/init.d/* 2>/dev/null || true
            ;;
        runit)
            for _d_ in "${_init_src_}"/*/; do
                [ -d "${_d_}" ] || continue
                if [ "${_skip_cf_}" = "1" ]; then
                    case "$(basename "${_d_%/}")" in cloudflared) continue ;; esac
                fi
                mkdir -p "${ROOTFS}/etc/sv"
                cp -r "${_d_}" "${ROOTFS}/etc/sv/"
            done
            ;;
        *)
            warn "未知 INIT=${INIT}，跳过 init 部署"
            ;;
    esac
}
