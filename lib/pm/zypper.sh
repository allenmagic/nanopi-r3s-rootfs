#!/bin/sh
# pm/zypper.sh
#
# --gpg-auto-import-keys：dnf --installroot 引导出的 rootfs 里
# /usr/lib/rpm/gnupg/keys 的发行版公钥可能与仓库签名轮换不同步，
# 非交互构建下不能停在密钥确认提示。
pm_install() {
    if is_dry_run; then
        log "[dry-run] zypper install $*"
        return 0
    fi
    in_root zypper --non-interactive --gpg-auto-import-keys \
        install --no-recommends "$@"
}
