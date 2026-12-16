#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"
. "${KIT_ROOT}/lib/common.sh"

_join() { tr '\n' ' ' | sed 's/ $//'; }

# sing-box 替代了 tailscale + cloudflared（基础模式使用同一二进制）
SERVICES_BASE="sshd dnsmasq sing-box"

INFRA=base
assert_eq "base 含 sing-box" \
    "sshd dnsmasq sing-box" "$(services_base_for_infra | _join)"

# yunshu 模式：额外添加 yunshu 容器服务
INIT=openrc
INFRA=yunshu
assert_eq "yunshu 含 sing-box + yunshu" \
    "sshd dnsmasq sing-box yunshu" "$(services_base_for_infra | _join)"
assert_eq "yunshu 判定" "1" "$(if infra_is_yunshu; then echo 1; else echo 0; fi)"
INIT=systemd
assert_eq "yunshu systemd 额外启用 vpn-routes" \
    "sshd dnsmasq sing-box yunshu vpn-routes" "$(services_base_for_infra | _join)"
INIT=dinit
assert_eq "yunshu dinit 额外启用 vpn-routes" \
    "sshd dnsmasq sing-box yunshu vpn-routes" "$(services_base_for_infra | _join)"
INFRA=base
assert_eq "base dinit 不含 yunshu" \
    "sshd dnsmasq sing-box" "$(services_base_for_infra | _join)"
assert_eq "base 不是 yunshu" "0" "$(if infra_is_yunshu; then echo 1; else echo 0; fi)"

finish