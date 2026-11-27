#!/bin/sh
# pm/xbps.sh

pm_install() {
    if is_dry_run; then
        log "[dry-run] xbps-install $*"
        return 0
    fi
    in_root xbps-install -y -S "$@"
}
