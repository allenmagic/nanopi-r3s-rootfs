#!/bin/sh
# vendor-image.sh 纯函数/干跑测试（不联网）
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"
. "${KIT_ROOT}/lib/common.sh"
. "${KIT_ROOT}/lib/vendor-image.sh"

# 引用解析：仓库地址（去掉 :tag / @digest）
assert_eq "repo 带 tag" \
    "ghcr.io/allenmagic/yunshu" \
    "$(_img_repo ghcr.io/allenmagic/yunshu:arm64)"
assert_eq "repo 带端口" \
    "reg:5000/a/b" "$(_img_repo reg:5000/a/b)"
assert_eq "repo 无 tag" \
    "alpine" "$(_img_repo alpine)"
assert_eq "repo 去 digest" \
    "ghcr.io/allenmagic/yunshu" \
    "$(_img_repo 'ghcr.io/allenmagic/yunshu@sha256:abc')"

# tag 解析
assert_eq "tag 显式" "arm64" "$(_img_tag ghcr.io/allenmagic/yunshu:arm64)"
assert_eq "tag 缺省 latest" "latest" "$(_img_tag alpine)"
assert_eq "tag digest 回退 latest" "latest" "$(_img_tag 'x/y@sha256:abc')"

# 干跑：dry-run 只打印、不落盘
DISTRO=t
DRY_RUN=1
_out_=$(vendor_image "ghcr.io/allenmagic/yunshu:arm64" "/tmp/vi-dry" 2>&1)
assert_eq "dry-run exit code" "0" "$?"
assert_contains "dry-run 打印 vendor" "vendor yunshu image" "${_out_}"
# 归档目标必须带 <repo>:<tag>，否则 manifest.json 的 RepoTags 为空，
# podman load 后镜像没有名字（--pull=never 首启失败）。
assert_contains "dry-run 目标带镜像名" \
    "docker-archive:/tmp/vi-dry/image.tar:ghcr.io/allenmagic/yunshu:arm64" "${_out_}"
if [ -e "/tmp/vi-dry/image.tar" ]; then
    assert_eq "dry-run 不落盘" "absent" "present"
else
    assert_eq "dry-run 不落盘" "absent" "absent"
fi
rm -rf /tmp/vi-dry 2>/dev/null || true

finish
