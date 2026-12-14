#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"
. "${KIT_ROOT}/lib/common.sh"

_join() { tr '\n' ' ' | sed 's/ $//'; }

# 各发行版服务名不统一：Alpine 是 tailscale，Debian/Ubuntu/Void 是 tailscaled
SERVICES_BASE="sshd dnsmasq cloudflared tailscale tailscaled"

INFRA=base
assert_eq "base 保留 cloudflared/tailscale(d)" \
    "sshd dnsmasq cloudflared tailscale tailscaled" "$(services_base_for_infra | _join)"

# yunshu 模式：不启用 cloudflared/tailscale，只启用本机 podman 容器。
# openrc/runit/sysvinit 由 yunshu 自管 vpn-routes；systemd 额外启用独立单元。
INIT=openrc
INFRA=yunshu
assert_eq "yunshu 去掉 cloudflared/tailscale(d) + sing-box + yunshu" \
    "sshd dnsmasq sing-box yunshu" "$(services_base_for_infra | _join)"
assert_eq "yunshu 判定" "1" "$(if infra_is_yunshu; then echo 1; else echo 0; fi)"
INIT=systemd
assert_eq "yunshu systemd 额外启用 vpn-routes" \
    "sshd dnsmasq sing-box yunshu vpn-routes" "$(services_base_for_infra | _join)"
INFRA=base
assert_eq "base 不是 yunshu" "0" "$(if infra_is_yunshu; then echo 1; else echo 0; fi)"

finish