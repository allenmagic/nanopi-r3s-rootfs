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
#   base：SERVICES_BASE（含 sing-box）+ 发行版适配器追加
#   yunshu：同上 + yunshu 容器（systemd/dinit 额外 vpn-routes）
services_base_for_infra() {
    for _svc_ in ${SERVICES_BASE:-}; do
        printf '%s\n' "${_svc_}"
    done
    if infra_is_yunshu; then
        printf '%s\n' yunshu
        case "${INIT:-}" in
            systemd|dinit)
                printf '%s\n' vpn-routes
                ;;
        esac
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
    if is_dry_run; then
        log "[dry-run] cp ${_src_}/* -> ${ROOTFS}/etc"
        log "[dry-run] install ${_src_}/init/${INIT}/*"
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
    mkdir -p "${ROOTFS}/etc/init.d" "${ROOTFS}/etc/systemd/system" "${ROOTFS}/etc/sv"
    case "${INIT}" in
        systemd)
            for _f_ in "${_init_src_}"/*; do
                cp -f "${_f_}" "${ROOTFS}/etc/systemd/system/"
            done
            ;;
        openrc|sysvinit)
            for _f_ in "${_init_src_}"/*; do
                cp -f "${_f_}" "${ROOTFS}/etc/init.d/"
            done
            chmod +x "${ROOTFS}"/etc/init.d/* 2>/dev/null || true
            ;;
        runit)
            for _d_ in "${_init_src_}"/*/; do
                [ -d "${_d_}" ] || continue
                cp -r "${_d_}" "${ROOTFS}/etc/sv/"
            done
            ;;
        dinit)
            mkdir -p "${ROOTFS}/etc/dinit.d"
            for _f_ in "${_init_src_}"/*; do
                [ -e "${_f_}" ] || continue
                cp -f "${_f_}" "${ROOTFS}/etc/dinit.d/"
            done
            ;;
        *)
            warn "未知 INIT=${INIT}，跳过 init 部署"
            ;;
    esac
}
