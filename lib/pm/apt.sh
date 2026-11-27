#!/bin/sh
# pm/apt.sh

pm_install() {
    if is_dry_run; then
        log "[dry-run] apt install $*"
        return 0
    fi
    in_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$@"
}
