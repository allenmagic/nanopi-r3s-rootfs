#!/bin/sh
# pm/dnf.sh

pm_install() {
    if is_dry_run; then
        log "[dry-run] dnf install $*"
        return 0
    fi
    in_root dnf install -y --setopt=install_weak_deps=False "$@"
}
