#!/bin/sh
# common.sh —— 流水线公共函数

log()  { printf '[%s] %s\n' "${DISTRO:-rootfs}" "$*"; }
warn() { printf '[%s] WARN: %s\n' "${DISTRO:-rootfs}" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "${DISTRO:-rootfs}" "$*" >&2; exit 1; }

is_dry_run() { [ "${DRY_RUN:-0}" = "1" ]; }

infra_is_yunshu() {
    case ",${INFRA:-base}," in
        *",yunshu,"*) return 0 ;;
        *) return 1 ;;
    esac
}

# services_base_for_infra
#   当前 INFRA 需要启用的 base 服务列表。
#   yunshu：只跑本地 YunShu 容器，不安装/启用 tailscale、cloudflared。
#   base：保留 cloudflared 与 tailscale。
services_base_for_infra() {
    for _svc_ in ${SERVICES_BASE:-}; do
        if [ "${_svc_}" = "cloudflared" ] || [ "${_svc_}" = "tailscale" ] || [ "${_svc_}" = "tailscaled" ]; then
            if infra_is_yunshu; then
                continue
            fi
        fi
        printf '%s\n' "${_svc_}"
    done
    # yunshu：本机 podman 容器 + sing-box（只保留 Tailscale/Cloudflare 能力）。
    # systemd 用独立单元维护 tun0 路由；openrc/runit/sysvinit 由 yunshu 服务
    # 自己拉起 vpn-routes。
    if infra_is_yunshu; then
        printf '%s\n' sing-box
        printf '%s\n' yunshu
        if [ "${INIT:-}" = "systemd" ]; then
            printf '%s\n' vpn-routes
        fi
    fi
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

# deploy_overlay <base|yunshu|...>
#   把发行版无关配置复制到 $ROOTFS/etc，并按 INIT 安装 init 文件
deploy_overlay() {
    _src_="${KIT_ROOT}/mode/$1"
    [ -d "${_src_}" ] || return 0
    log "部署 overlay: $1"
    # yunshu 不安装独立的 tailscaled / cloudflared init 单元
    _skip_cf_=0
    _skip_ts_=0
    if [ "$1" = "base" ] && infra_is_yunshu; then
        _skip_cf_=1
        _skip_ts_=1
    fi
    if is_dry_run; then
        log "[dry-run] cp ${_src_}/* -> ${ROOTFS}/etc"
        log "[dry-run] install ${_src_}/init/${INIT}/*"
        if [ "${_skip_cf_}" = "1" ] || [ "${_skip_ts_}" = "1" ]; then
            log "[dry-run] 跳过 cloudflared/tailscale init（yunshu 不使用）"
        fi
        return 0
    fi
    for _f_ in "${_src_}"/*; do
        [ -e "${_f_}" ] || continue
        _base_=$(basename "${_f_}")
        [ "${_base_}" = "init" ] && continue
        cp -r "${_f_}" "${ROOTFS}/etc/"
    done
    # 跳过 init 时也清理对应配置，避免留下没有软件包/服务的残留目录
    if [ "${_skip_ts_}" = "1" ]; then
        rm -rf "${ROOTFS}/etc/tailscale" "${ROOTFS}/etc/conf.d/tailscale"
    fi
    if [ "${_skip_cf_}" = "1" ]; then
        rm -rf "${ROOTFS}/etc/cloudflared"
    fi
    _init_src_="${_src_}/init/${INIT}"
    [ -d "${_init_src_}" ] || return 0
    case "${INIT}" in
        systemd)
            mkdir -p "${ROOTFS}/etc/systemd/system"
            for _f_ in "${_init_src_}"/*; do
                _bn_=$(basename "${_f_}")
                case "${_bn_}" in
                    cloudflared*) [ "${_skip_cf_:-0}" = "1" ] && continue ;;
                    tailscale*)   [ "${_skip_ts_:-0}" = "1" ] && continue ;;
                esac
                cp -f "${_f_}" "${ROOTFS}/etc/systemd/system/"
            done
            ;;
        openrc|sysvinit)
            mkdir -p "${ROOTFS}/etc/init.d"
            for _f_ in "${_init_src_}"/*; do
                _bn_=$(basename "${_f_}")
                case "${_bn_}" in
                    cloudflared*) [ "${_skip_cf_:-0}" = "1" ] && continue ;;
                    tailscale*)   [ "${_skip_ts_:-0}" = "1" ] && continue ;;
                esac
                cp -f "${_f_}" "${ROOTFS}/etc/init.d/"
            done
            chmod +x "${ROOTFS}"/etc/init.d/* 2>/dev/null || true
            ;;
        runit)
            for _d_ in "${_init_src_}"/*/; do
                [ -d "${_d_}" ] || continue
                _bn_=$(basename "${_d_%/}")
                case "${_bn_}" in
                    cloudflared*) [ "${_skip_cf_:-0}" = "1" ] && continue ;;
                    tailscale*)   [ "${_skip_ts_:-0}" = "1" ] && continue ;;
                esac
                mkdir -p "${ROOTFS}/etc/sv"
                cp -r "${_d_}" "${ROOTFS}/etc/sv/"
            done
            ;;
        *)
            warn "未知 INIT=${INIT}，跳过 init 部署"
            ;;
    esac
}
