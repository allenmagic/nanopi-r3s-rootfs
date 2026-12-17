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

# yunshu 模式：本机 podman 容器。overlay 与 package 段都必须生效，
# 且阶段顺序与 base 一致（不能因为 case 分支提前退出）。
_vpn_=$(INFRA=yunshu sh "${KIT_ROOT}/build.sh" alpine --dry-run 2>&1)
assert_eq "yunshu dry-run exit code" "0" "$?"
assert_contains "yunshu overlay 部署" "部署 overlay: yunshu" "${_vpn_}"
assert_contains "yunshu 仍部署 base overlay" "部署 overlay: base" "${_vpn_}"
assert_contains "yunshu 安装 podman" "apk add podman" "${_vpn_}"
assert_contains "yunshu 安装 sing-box" "dl sing-box" "${_vpn_}"
assert_not_contains "yunshu 不安装 podman-compose" "podman-compose" "${_vpn_}"
assert_not_contains "yunshu 不安装 tailscale" "apk add tailscale" "${_vpn_}"
assert_not_contains "yunshu 不安装 cloudflared" "dl cloudflared" "${_vpn_}"
assert_contains "yunshu 生成分流域名 DNS" "[dry-run] gen-vpn-domains" "${_vpn_}"
assert_contains "yunshu 启用服务" "yunshu" "${_vpn_}"
# 构建期固化容器镜像（vendor 阶段仅 yunshu 命中）
assert_contains "yunshu 固化镜像" "[dry-run] vendor yunshu image" "${_vpn_}"
assert_not_contains "base 不固化镜像" "vendor yunshu image" "${_out_}"
# YUNSHU_VENDOR=0 可跳过
_vendor_off_=$(INFRA=yunshu YUNSHU_VENDOR=0 sh "${KIT_ROOT}/build.sh" alpine --dry-run 2>&1)
assert_eq "YUNSHU_VENDOR=0 exit code" "0" "$?"
assert_contains "YUNSHU_VENDOR=0 打印跳过" "跳过镜像固化" "${_vendor_off_}"
assert_not_contains "YUNSHU_VENDOR=0 不 vendor" "vendor yunshu image" "${_vendor_off_}"
_vpn_stages_=$(printf '%s\n' "${_vpn_}" | sed -n 's/^\[alpine\] ==> //p' | tr '\n' ' ')
assert_eq "yunshu stage order" "bootstrap prepare packages deploy render scripts vendor system network services secrets check " "${_vpn_stages_}"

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

# Chimera yunshu：额外 vpn-routes / yunshu 容器服务 + overlay
_chimera_yunshu_=$(INFRA=yunshu sh "${KIT_ROOT}/build.sh" chimera --dry-run 2>&1)
assert_eq "chimera yunshu dry-run exit code" "0" "$?"
assert_contains "chimera yunshu overlay" "部署 overlay: yunshu" "${_chimera_yunshu_}"
assert_contains "chimera yunshu podman" "apk add podman" "${_chimera_yunshu_}"
assert_contains "chimera yunshu dinit enable yunshu" "dinit enable yunshu" "${_chimera_yunshu_}"
assert_contains "chimera yunshu dinit enable vpn-routes" "dinit enable vpn-routes" "${_chimera_yunshu_}"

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

# ARMtix yunshu：额外 yunshu 容器服务 + overlay
_armtix_yunshu_=$(INFRA=yunshu sh "${KIT_ROOT}/build.sh" armtix --dry-run 2>&1)
assert_eq "armtix yunshu dry-run exit code" "0" "$?"
assert_contains "armtix yunshu overlay" "部署 overlay: yunshu" "${_armtix_yunshu_}"
assert_contains "armtix yunshu podman" "pacman -S podman" "${_armtix_yunshu_}"
assert_contains "armtix yunshu openrc enable yunshu" "openrc enable yunshu (default)" "${_armtix_yunshu_}"
assert_contains "armtix yunshu 分流域名 DNS" "gen-vpn-domains" "${_armtix_yunshu_}"

finish
