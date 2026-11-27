#!/bin/sh
# init/sysvinit.sh

init_enable() {
    _svc_="$1"
    if is_dry_run; then
        log "[dry-run] sysvinit enable ${_svc_}"
        return 0
    fi
    in_root update-rc.d "${_svc_}" defaults
}

init_is_enabled() {
    _svc_="$1"
    for _d_ in 2 3 4 5; do
        ls "${ROOTFS}/etc/rc${_d_}.d/"S*"${_svc_}" >/dev/null 2>&1 && return 0
    done
    return 1
}
