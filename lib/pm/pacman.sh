#!/bin/sh
# pm/pacman.sh

pm_install() {
    if is_dry_run; then
        log "[dry-run] pacman -S $*"
        return 0
    fi
    # --needed：已安装的依赖不重复下载；失败必须终止构建（否则要到 check
    # 阶段才暴露，日志里看不出是哪次安装失败）
    in_root pacman -S --needed --noconfirm "$@" || die "pacman -S 失败: $*"
}
