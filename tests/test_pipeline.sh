#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"

_out_=$(sh "${KIT_ROOT}/build.sh" alpine --dry-run 2>&1)
_rc_=$?
assert_eq "dry-run exit code" "0" "${_rc_}"

_stages_=$(printf '%s\n' "${_out_}" | sed -n 's/^\[alpine\] ==> //p' | tr '\n' ' ')
assert_eq "stage order" "bootstrap prepare packages deploy render scripts vendor system network services secrets check " "${_stages_}"
assert_contains "apk install runs" "apk add openssh" "${_out_}"
assert_contains "network stage" "configure_network" "${_out_}"
assert_contains "bootstrap stage" "bootstrap:" "${_out_}"
assert_contains "check stage" "[dry-run] check" "${_out_}"

# 统一镜像：base 安装 podman，不再部署 yunshu overlay / 不再 rootfs vendor 镜像
assert_contains "base 安装 podman" "apk add podman" "${_out_}"
assert_not_contains "不再部署 yunshu overlay" "部署 overlay: yunshu" "${_out_}"
assert_not_contains "rootfs 不再 vendor 镜像" "vendor yunshu image" "${_out_}"
assert_contains "安装 sing-box" "dl sing-box" "${_out_}"

# Chimera（apk v3 + dinit）：bootstrap/包列表/overlay/dinit enable 都要命中
_chimera_=$(sh "${KIT_ROOT}/build.sh" chimera --dry-run 2>&1)
assert_eq "chimera dry-run exit code" "0" "$?"
_chimera_stages_=$(printf '%s\n' "${_chimera_}" | sed -n 's/^\[chimera\] ==> //p' | tr '\n' ' ')
assert_eq "chimera stage order" "bootstrap prepare packages deploy render scripts vendor system network services secrets check " "${_chimera_stages_}"
assert_contains "chimera bootstrap" "bootstrap: https://repo.chimera-linux.org/live/latest/chimera-linux-aarch64-ROOTFS" "${_chimera_}"
assert_contains "chimera apk update" "apk update" "${_chimera_}"
assert_contains "chimera apk add sshd" "apk add openssh" "${_chimera_}"
assert_contains "chimera dinit enable sshd" "dinit enable sshd" "${_chimera_}"
assert_contains "chimera 串口 getty 模板" "dinit enable agetty-service@ttyS2" "${_chimera_}"
assert_contains "chimera sing-box" "dl sing-box" "${_chimera_}"

# Chimera 统一镜像：podman 在 base 安装，不再 enable yunshu
assert_contains "chimera 安装 podman" "apk add podman" "${_chimera_}"
assert_not_contains "chimera 不 enable yunshu" "dinit enable yunshu" "${_chimera_}"

# ARMtix（pacstrap + pacman + OpenRC）：引导/包列表/overlay/openrc enable 都要命中
_armtix_=$(sh "${KIT_ROOT}/build.sh" armtix --dry-run 2>&1)
assert_eq "armtix dry-run exit code" "0" "$?"
_armtix_stages_=$(printf '%s\n' "${_armtix_}" | sed -n 's/^\[armtix\] ==> //p' | tr '\n' ' ')
assert_eq "armtix stage order" "bootstrap prepare packages deploy render scripts vendor system network services secrets check " "${_armtix_stages_}"
assert_contains "armtix pacstrap 引导" "pacstrap" "${_armtix_}"
assert_contains "armtix 安装 dnsmasq" "pacman -S dnsmasq" "${_armtix_}"
assert_contains "armtix growpart" "install growpart" "${_armtix_}"
assert_contains "armtix openrc enable sshd" "openrc enable sshd (default)" "${_armtix_}"
assert_contains "armtix 串口 getty" "openrc enable agetty.ttyS2 (default)" "${_armtix_}"
assert_contains "armtix sing-box" "dl sing-box" "${_armtix_}"

# ARMtix 统一镜像：podman 在 base 安装，不再 enable yunshu
assert_contains "armtix 安装 podman" "pacman -S podman" "${_armtix_}"
assert_not_contains "armtix 不 enable yunshu" "openrc enable yunshu" "${_armtix_}"

finish
