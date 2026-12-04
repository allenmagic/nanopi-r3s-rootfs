#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"
. "${KIT_ROOT}/lib/common.sh"

_join() { tr '\n' ' ' | sed 's/ $//'; }
_is_singbox() { if infra_is_singbox; then echo 1; else echo 0; fi; }

SERVICES_BASE="sshd dnsmasq cloudflared"

INFRA=base
assert_eq "base 保留 cloudflared" \
    "sshd dnsmasq cloudflared" "$(services_base_for_infra | _join)"
assert_eq "base 不是 sing-box" "0" "$(_is_singbox)"

INFRA=sing-box
assert_eq "sing-box 去掉 cloudflared" \
    "sshd dnsmasq" "$(services_base_for_infra | _join)"
assert_eq "sing-box 判定" "1" "$(_is_singbox)"

# INFRA 允许逗号列表（与 run-distro.sh 的 case 匹配一致）
INFRA="base,sing-box"
assert_eq "列表含 sing-box 时去掉 cloudflared" \
    "sshd dnsmasq" "$(services_base_for_infra | _join)"

# vpn 变体保留 cloudflared：VPN 分流与 Cloudflare Tunnel 是互不相干的两层能力
INFRA=vpn
assert_eq "vpn 保留 cloudflared" \
    "sshd dnsmasq cloudflared" "$(services_base_for_infra | _join)"
assert_eq "vpn 不是 sing-box" "0" "$(_is_singbox)"
assert_eq "vpn 判定" "1" "$(if infra_is_vpn; then echo 1; else echo 0; fi)"
INFRA=base
assert_eq "base 不是 vpn" "0" "$(if infra_is_vpn; then echo 1; else echo 0; fi)"

finish
