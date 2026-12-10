#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"
. "${KIT_ROOT}/lib/common.sh"

_join() { tr '\n' ' ' | sed 's/ $//'; }
_is_singbox() { if infra_is_singbox; then echo 1; else echo 0; fi; }
_is_l3() { if infra_is_l3; then echo 1; else echo 0; fi; }

# 各发行版服务名不统一：Alpine 是 tailscale，Debian/Ubuntu/Void 是 tailscaled
SERVICES_BASE="sshd dnsmasq cloudflared tailscale tailscaled"

INFRA=base
assert_eq "base 保留 cloudflared/tailscale(d)" \
    "sshd dnsmasq cloudflared tailscale tailscaled" "$(services_base_for_infra | _join)"
assert_eq "base 不是 sing-box" "0" "$(_is_singbox)"

INFRA=sing-box
assert_eq "sing-box 去掉 cloudflared/tailscale(d)" \
    "sshd dnsmasq" "$(services_base_for_infra | _join)"
assert_eq "sing-box 判定" "1" "$(_is_singbox)"

# INFRA 允许逗号列表（与 run-distro.sh 的 case 匹配一致）
INFRA="base,sing-box"
assert_eq "列表含 sing-box 时去掉 cloudflared/tailscale" \
    "sshd dnsmasq" "$(services_base_for_infra | _join)"

# yunshu 模式：保留 cloudflared/tailscale，并启用本机 podman-compose 容器。
# openrc/runit/sysvinit 由 yunshu 自管 vpn-routes；systemd 额外启用独立单元。
INIT=openrc
INFRA=yunshu
assert_eq "yunshu 保留 cloudflared/tailscale(d) + yunshu" \
    "sshd dnsmasq cloudflared tailscale tailscaled yunshu" "$(services_base_for_infra | _join)"
assert_eq "yunshu 不是 sing-box" "0" "$(_is_singbox)"
assert_eq "yunshu 判定" "1" "$(if infra_is_yunshu; then echo 1; else echo 0; fi)"
INIT=systemd
assert_eq "yunshu systemd 额外启用 vpn-routes" \
    "sshd dnsmasq cloudflared tailscale tailscaled yunshu vpn-routes" "$(services_base_for_infra | _join)"
INFRA=base
assert_eq "base 不是 yunshu" "0" "$(if infra_is_yunshu; then echo 1; else echo 0; fi)"

# l3 与 sing-box 一样：Tailscale / Cloudflare Tunnel 收敛到 sing-box
INFRA=l3
assert_eq "l3 去掉 cloudflared/tailscale(d)" \
    "sshd dnsmasq" "$(services_base_for_infra | _join)"
assert_eq "l3 不是 sing-box" "0" "$(_is_singbox)"
assert_eq "l3 判定" "1" "$(_is_l3)"
INFRA=base
assert_eq "base 不是 l3" "0" "$(_is_l3)"

finish
