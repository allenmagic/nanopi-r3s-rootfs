#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"

_RULES_="${KIT_ROOT}/mode/yunshu/sing-box/rules"
_CONF_="${KIT_ROOT}/mode/yunshu/sing-box/config.json"

# 域名清单与编译产物（.txt / .srs）为本地维护文件，未入仓库；
# 构建前需在 mode/yunshu/sing-box/rules/ 下放置这两个文件。
if [ -s "${_RULES_}/yunshu-domains.txt" ]; then
    assert_eq "yunshu txt 存在" "yes" "yes"
else
    assert_eq "yunshu txt 存在" "yes" "no"
fi
if [ -s "${_RULES_}/yunshu-domains.srs" ]; then
    assert_eq "yunshu srs 存在" "yes" "yes"
    assert_eq "srs magic" "SRS" "$(head -c 3 "${_RULES_}/yunshu-domains.srs" 2>/dev/null)"
else
    assert_eq "yunshu srs 存在" "yes" "no"
fi
assert_eq "不再提交 JSON" "no" "$([ -e "${_RULES_}/yunshu-domains.json" ] && echo yes || echo no)"

# sing-box config（已迁移到 mode/yunshu/sing-box/config.json）
assert_contains "config 指向 srs" "yunshu-domains.srs" "$(cat "${_CONF_}")"
assert_contains "config binary format" '"format": "binary"' "$(cat "${_CONF_}")"

# Tailscale 收敛到 sing-box：两个 endpoint（官方 + Headscale）
assert_contains "官方 Tailscale endpoint" '"tag": "ts-official"' "$(cat "${_CONF_}")"
assert_contains "Headscale endpoint" '"tag": "hs-aliyun"' "$(cat "${_CONF_}")"
assert_contains "Headscale 地址段占位符" "__HEADSCALE_IP_PREFIX__" "$(cat "${_CONF_}")"
assert_eq "不再依赖 tailscaled 进程" "no" \
    "$(grep -q 'process_path' "${_CONF_}" && echo yes || echo no)"

finish