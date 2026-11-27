#!/bin/sh
# pm/apk.sh

pm_install() {
    if is_dry_run; then
        log "[dry-run] apk add $*"
        return 0
    fi
    in_root apk add --no-cache "$@"
}
