#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"

_RULES_="${KIT_ROOT}/mode/sing-box/sing-box/rules"
_CONF_="${KIT_ROOT}/mode/sing-box/sing-box/config.json"

assert_eq "yunshu txt 存在" "yes" "$([ -s "${_RULES_}/yunshu-domains.txt" ] && echo yes || echo no)"
assert_eq "yunshu srs 存在" "yes" "$([ -s "${_RULES_}/yunshu-domains.srs" ] && echo yes || echo no)"
assert_eq "srs magic" "SRS" "$(head -c 3 "${_RULES_}/yunshu-domains.srs" 2>/dev/null)"
assert_eq "不再提交 JSON" "no" "$([ -e "${_RULES_}/yunshu-domains.json" ] && echo yes || echo no)"
assert_contains "config 指向 srs" "yunshu-domains.srs" "$(cat "${_CONF_}")"
assert_contains "config binary format" '"format": "binary"' "$(cat "${_CONF_}")"

# Tailscale 收敛到 sing-box：两个 endpoint（官方 + Headscale）
assert_contains "官方 Tailscale endpoint" '"tag": "ts-official"' "$(cat "${_CONF_}")"
assert_contains "Headscale endpoint" '"tag": "hs-aliyun"' "$(cat "${_CONF_}")"
assert_contains "Headscale 地址段占位符" "__HEADSCALE_IP_PREFIX__" "$(cat "${_CONF_}")"
assert_eq "不再依赖 tailscaled 进程" "no" \
    "$(grep -q 'process_path' "${_CONF_}" && echo yes || echo no)"

# l3 同样带两个 endpoint，且不应有 tun inbound
_L3_CONF_="${KIT_ROOT}/mode/l3/sing-box/config.json"
assert_contains "l3 官方 Tailscale endpoint" '"tag": "ts-official"' "$(cat "${_L3_CONF_}")"
assert_contains "l3 Headscale endpoint" '"tag": "hs-aliyun"' "$(cat "${_L3_CONF_}")"
assert_eq "l3 无 tun inbound" "no" \
    "$(grep -qE '"type"[[:space:]]*:[[:space:]]*"tun"' "${_L3_CONF_}" && echo yes || echo no)"

finish
