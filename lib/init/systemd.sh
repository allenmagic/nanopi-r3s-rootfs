#!/bin/sh
# init/systemd.sh

init_enable() {
    _svc_="$1"
    if is_dry_run; then
        log "[dry-run] systemd enable ${_svc_}"
        return 0
    fi
    systemctl --root="${ROOTFS}" enable "${_svc_}"
}

init_is_enabled() {
    _svc_="$1"
    for _d_ in multi-user.target.wants graphical.target.wants sysinit.target.wants; do
        [ -L "${ROOTFS}/etc/systemd/system/${_d_}/${_svc_}.service" ] && return 0
        [ -L "${ROOTFS}/etc/systemd/system/${_d_}/${_svc_}" ] && return 0
    done
    return 1
}
