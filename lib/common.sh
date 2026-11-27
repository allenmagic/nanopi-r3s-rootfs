#!/bin/sh
# common.sh —— 流水线公共函数

log()  { printf '[%s] %s\n' "${DISTRO:-kit}" "$*"; }
warn() { printf '[%s] WARN: %s\n' "${DISTRO:-kit}" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "${DISTRO:-kit}" "$*" >&2; exit 1; }

is_dry_run() { [ "${DRY_RUN:-0}" = "1" ]; }

in_root() {
    if is_dry_run; then
        log "[dry-run] root: $*"
        return 0
    fi
    chroot "${ROOTFS}" "$@"
}

# deploy_overlay <base|sing-box|...>
#   把发行版无关配置复制到 $ROOTFS/etc，并按 INIT 安装 init 文件
deploy_overlay() {
    _src_="${KIT_ROOT}/$1"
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
    case "${INIT}" in
        systemd)
            mkdir -p "${ROOTFS}/etc/systemd/system"
            cp -f "${_init_src_}"/* "${ROOTFS}/etc/systemd/system/"
            ;;
        openrc|sysvinit)
            mkdir -p "${ROOTFS}/etc/init.d"
            cp -f "${_init_src_}"/* "${ROOTFS}/etc/init.d/"
            chmod +x "${ROOTFS}"/etc/init.d/* 2>/dev/null || true
            ;;
        runit)
            for _d_ in "${_init_src_}"/*/; do
                [ -d "${_d_}" ] || continue
                mkdir -p "${ROOTFS}/etc/sv"
                cp -r "${_d_}" "${ROOTFS}/etc/sv/"
            done
            ;;
        *)
            warn "未知 INIT=${INIT}，跳过 init 部署"
            ;;
    esac
}
