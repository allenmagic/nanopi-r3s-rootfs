#!/bin/sh
# pm/emerge.sh
#
# Gentoo 的包安装是 stage3 内 `ROOT=<target> emerge`，不是 chroot 内跑 emerge。
# 这里保留默认失败，由 distros/gentoo/adapter.sh 覆盖 pm_install。

pm_install() {
    is_dry_run && { log "[dry-run] emerge $*"; return 0; }
    die "Gentoo 适配器需要覆盖 pm_install（ROOT= emerge）"
}
