#!/bin/sh
# init/runit.sh

init_enable() {
    _svc_="$1"
    if is_dry_run; then
        log "[dry-run] runit enable ${_svc_}"
        return 0
    fi
    if [ ! -d "${ROOTFS}/etc/sv/${_svc_}" ]; then
        warn "runit 服务不存在: ${_svc_}"
        return 0
    fi
    mkdir -p "${ROOTFS}/etc/runit/runsvdir/default"
    rm -f "${ROOTFS}/etc/runit/runsvdir/default/${_svc_}"
    ln -s "/etc/sv/${_svc_}" "${ROOTFS}/etc/runit/runsvdir/default/${_svc_}"
}

init_is_enabled() {
    _svc_="$1"
    [ -L "${ROOTFS}/etc/runit/runsvdir/default/${_svc_}" ]
}
