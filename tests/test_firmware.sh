#!/bin/sh
# 内置 rtl_nic 固件：存在、哈希正确、可通过仓库相对路径安装
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"

_fw_dir_="${KIT_ROOT}/files/firmware/rtl_nic"
_fw_="${_fw_dir_}/rtl8168h-2.fw"

assert_eq "固件已内置" "yes" "$([ -s "${_fw_}" ] && echo yes || echo no)"
assert_eq "固件 SHA256" \
    "0b4beab008e308f28296c13188ee23edfeff7d865e398a7ade170495c8cec7e6" \
    "$(sha256sum "${_fw_}" 2>/dev/null | awk '{print $1}')"
assert_eq "固件许可文件" "yes" \
    "$([ -s "${_fw_dir_}/LICENCE.rtlwifi-firmware.txt" ] && echo yes || echo no)"

# dl_url 对仓库相对路径走本地复制（不依赖网络）
. "${KIT_ROOT}/lib/common.sh"
. "${KIT_ROOT}/lib/download.sh"
_tmp_=$(mktemp -d "${TMPDIR:-/tmp}/fw-test.XXXXXX")
trap 'rm -rf "${_tmp_}"' EXIT
DISTRO=test
DRY_RUN=0
ROOTFS="${_tmp_}/rootfs"
mkdir -p "${ROOTFS}"
fw_install files/firmware/rtl_nic/rtl8168h-2.fw rtl_nic/rtl8168h-2.fw
assert_eq "fw_install 安装内置固件" "yes" \
    "$([ -f "${ROOTFS}/lib/firmware/rtl_nic/rtl8168h-2.fw" ] && echo yes || echo no)"
assert_eq "安装后 SHA256" \
    "0b4beab008e308f28296c13188ee23edfeff7d865e398a7ade170495c8cec7e6" \
    "$(sha256sum "${ROOTFS}/lib/firmware/rtl_nic/rtl8168h-2.fw" 2>/dev/null | awk '{print $1}')"

finish