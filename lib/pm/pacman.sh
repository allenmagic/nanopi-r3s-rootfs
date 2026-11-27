#!/bin/sh
# pm/pacman.sh

pm_install() {
    if is_dry_run; then
        log "[dry-run] pacman -S $*"
        return 0
    fi
    in_root pacman -S --noconfirm "$@"
}
