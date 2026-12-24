#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"

_CONF_="${KIT_ROOT}/mode/base/sing-box/config.json"

# 统一镜像的 sing-box config 只做 Tailscale endpoint + DNS 直连，不做 TUN 路由
assert_contains "官方 Tailscale endpoint" '"tag": "ts-official"' "$(cat "${_CONF_}")"
assert_contains "Headscale endpoint" '"tag": "hs-aliyun"' "$(cat "${_CONF_}")"
assert_contains "LAN 网段占位符" "__LAN_NET__" "$(cat "${_CONF_}")"
assert_eq "不再依赖 tailscaled 进程" "no" \
    "$(grep -q 'process_path' "${_CONF_}" && echo yes || echo no)"
assert_contains "cf-in 路由规则" '"inbound": ["cf-in"]' "$(cat "${_CONF_}")"
assert_contains "cf-in 协议 auto（支持 HTTP/2 回退）" '"protocol": "auto"' "$(cat "${_CONF_}")"

finish
