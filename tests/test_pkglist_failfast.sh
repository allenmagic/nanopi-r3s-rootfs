#!/bin/sh
# 回归：package.list 中 dl/fw 失败必须中止构建，不能被管道子 shell 吞掉
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"
. "${KIT_ROOT}/lib/common.sh"
. "${KIT_ROOT}/lib/pkglists.sh"

_tmp_=$(mktemp -d "${TMPDIR:-/tmp}/pkglist-test.XXXXXX")
trap 'rm -rf "${_tmp_}"' EXIT

cat > "${_tmp_}/package.list" <<'EOF'
# ========== base ==========
[pm] fake-pm-package
[dl@https://invalid.example/not-used] fake-bin
# ========== later ==========
[pm] later-section-package
EOF

# 在子 shell 中安装，避免 die 直接退掉测试进程
_out_=$(
    set -eu
    DISTRO=test
    ROOTFS="${_tmp_}/rootfs"
    DRY_RUN=0
    pm_install() { :; }
    dl_install() { die "模拟下载失败"; }
    fw_install() { die "模拟固件失败"; }
    pkglist_install "${_tmp_}/package.list"
    echo REACHED_END
) 2>&1
_rc_=$?

assert_eq "下载失败时构建中止" "1" "${_rc_}"
case "${_out_}" in
    *REACHED_END*) assert_eq "失败后不再执行后续 section" "no" "yes" ;;
    *)             assert_eq "失败后不再执行后续 section" "no" "no" ;;
esac

finish