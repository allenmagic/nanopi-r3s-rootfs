#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"

_CONF_="${KIT_ROOT}/mode/base/sing-box/config.template.json"
_FRAG_="${KIT_ROOT}/mode/base/sing-box/config-airport.fragment.json"

# 统一镜像的 sing-box config 只做 Tailscale endpoint + DNS 直连，不做 TUN 路由
assert_contains "官方 Tailscale endpoint" '"tag": "ts-official"' "$(cat "${_CONF_}")"
assert_contains "Headscale endpoint" '"tag": "hs-aliyun"' "$(cat "${_CONF_}")"
assert_contains "LAN 网段占位符" "__LAN_NET__" "$(cat "${_CONF_}")"
assert_eq "不再依赖 tailscaled 进程" "no" \
    "$(grep -q 'process_path' "${_CONF_}" && echo yes || echo no)"
assert_contains "cf-in 路由规则" '"inbound": ["cf-in"]' "$(cat "${_CONF_}")"
assert_contains "cf-in 协议 auto（支持 HTTP/2 回退）" '"protocol": "auto"' "$(cat "${_CONF_}")"

# 机场增量模板：只写机场相关部分，控制面由 base 模板继承
assert_contains "airport tun-in" '"tag": "tun-in"' "$(cat "${_FRAG_}")"
assert_contains "airport fakeip 198.18/15" '"inet4_range": "198.18.0.0/15"' "$(cat "${_FRAG_}")"
assert_contains "airport hijack-dns" '"action": "hijack-dns"' "$(cat "${_FRAG_}")"
assert_contains "airport 路由到 airport-select" '"outbound": "airport-select"' "$(cat "${_FRAG_}")"
assert_contains "airport cache_file" '/etc/sing-box/cache.db' "$(cat "${_FRAG_}")"
assert_not_contains "airport 不重复定义控制面" '"ts-official"' "$(cat "${_FRAG_}")"

# nftables 统一代理 TUN 集合
_NFT_="${KIT_ROOT}/mode/base/nftables.d"
assert_contains "nft 合并 TUN 集合" "define PROXY_TUN_IFS_LIST = { \$AIRPORT_TUN, \$YUNSHU_TUN }" "$(cat "${_NFT_}/00-inet-vars.nft")"
assert_contains "nft filter 使用统一集合" "set proxy_tun_interfaces" "$(cat "${_NFT_}/20-inet-filter.nft")"
assert_not_contains "nft 不再有 yunshu_interfaces" "yunshu_interfaces" "$(cat "${_NFT_}/20-inet-filter.nft")"

finish
