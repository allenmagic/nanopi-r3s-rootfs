#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"

_CONF_="${KIT_ROOT}/mode/yunshu/sing-box/config.json"
_TXT_="${KIT_ROOT}/mode/yunshu/yunshu-domains.txt"

# 分流域名清单（dnsmasq DNS 分流用，非 sing-box rule_set）
assert_eq "yunshu 分流域名清单存在" "yes" "$([ -s "${_TXT_}" ] && echo yes || echo no)"
_line_count_=$(wc -l < "${_TXT_}" 2>/dev/null || echo 0)
assert_contains "清单条目 >= 300" "yes" "$([ "${_line_count_}" -ge 300 ] && echo yes || echo no)"

# yunshu 的 sing-box config 只做 Tailscale endpoint + DNS 直连，不做 TUN 路由
assert_contains "官方 Tailscale endpoint" '"tag": "ts-official"' "$(cat "${_CONF_}")"
assert_contains "Headscale endpoint" '"tag": "hs-aliyun"' "$(cat "${_CONF_}")"
assert_contains "Headscale 地址段占位符" "__HEADSCALE_IP_PREFIX__" "$(cat "${_CONF_}")"
assert_eq "不再依赖 tailscaled 进程" "no" \
    "$(grep -q 'process_path' "${_CONF_}" && echo yes || echo no)"
# yunshu 模式不依赖 sing-box 内置路由规则；规则应为空
assert_contains "无 rule_set 路由" '"rules": []' "$(cat "${_CONF_}")"

finish