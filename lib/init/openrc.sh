#!/bin/sh
# init/openrc.sh

init_enable() {
    _svc_="$1"
    _rl_="${2:-default}"
    if is_dry_run; then
        log "[dry-run] openrc enable ${_svc_} (${_rl_})"
        return 0
    fi
    in_root rc-update add "${_svc_}" "${_rl_}"
}

init_is_enabled() {
    _svc_="$1"
    _rl_="${2:-default}"
    [ -L "${ROOTFS}/etc/runlevels/${_rl_}/${_svc_}" ]
}
