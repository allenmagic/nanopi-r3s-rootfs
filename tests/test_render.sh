#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"
. "${KIT_ROOT}/lib/common.sh"
. "${KIT_ROOT}/lib/render.sh"
DISTRO=test
DRY_RUN=0

_tmp_=$(mktemp -d)
trap 'rm -rf "${_tmp_}"' EXIT
_root_="${_tmp_}/root"
mkdir -p "${_root_}/etc/dnsmasq.d" "${_root_}/etc/nftables.d" \
         "${_root_}/etc/sing-box/rules" "${_root_}/etc/local.d"

cat > "${_root_}/etc/dnsmasq.d/10-dhcp.conf" <<'EOF'
interface=__LAN_IFACE__
dhcp-range=__DHCP_RANGE_START__,__DHCP_RANGE_END__,__DHCP_LEASE_TIME__
EOF
cat > "${_root_}/etc/nftables.d/00-vars.nft" <<'EOF'
define WAN = __WAN_IFACE__
define LAN = __LAN_IFACE__
define ROUTER_LAN_IP = __ROUTER_LAN_IP__
define LAN_NET = __LAN_NET__
EOF
# yunshu 模式：Fake-IP 变量落 nftables，静态路由落 local.d
cat > "${_root_}/etc/nftables.d/30-inet-fakeip-vars.nft" <<'EOF'
define FAKEIP_NET = __VPN_FAKEIP_NET__
define VPN_ROUTER = __VPN_ROUTER_IP__
EOF
cat > "${_root_}/etc/local.d/20-vpn-fakeip-route.start" <<'EOF'
ip route replace __VPN_FAKEIP_NET__ via __VPN_ROUTER_IP__ dev __LAN_IFACE__
EOF
# l3 变体：出口接口/MSS 落 nftables，静态路由同样落 local.d
cat > "${_root_}/etc/nftables.d/05-l3-vars.nft" <<'EOF'
define VPN_ROUTE_IF = __VPN_ROUTE_IFACE__
define VPN_MSS = __VPN_MSS__
EOF
cat > "${_root_}/etc/local.d/20-l3-route.start" <<'EOF'
IFACE="__VPN_ROUTE_IFACE__"
NEXT="__VPN_ROUTER_IP__"
NET="__VPN_FAKEIP_NET__"
EOF
cat > "${_root_}/etc/sing-box/config.json" <<'EOF'
{
  "listen": "__LAN_IP__",
  "hostname": "__ROUTER_TS_HOSTNAME__",
  "dns": "__VPN_ROUTER_IP__",
  "headscale_prefix": "__HEADSCALE_IP_PREFIX__",
  "secret": "__SINGBOX_API_SECRET__"
}
EOF

NETWORK_ENV="${_tmp_}/network.env"
cat > "${NETWORK_ENV}" <<'EOF'
WAN_IFACE=eth0
LAN_IFACE=eth1
LAN_IP=192.168.8.1
LAN_CIDR=24
LAN_NETMASK=255.255.255.0
LAN_NETWORK=192.168.8.0/24
DHCP_RANGE_START=192.168.8.100
DHCP_RANGE_END=192.168.8.200
DHCP_LEASE_TIME=12h
HOSTNAME_VAL=test-router
EOF
export NETWORK_ENV

render_placeholders "${_root_}"

assert_contains "dnsmasq LAN_IFACE" "interface=eth1" "$(cat "${_root_}/etc/dnsmasq.d/10-dhcp.conf")"
assert_contains "dnsmasq DHCP range" "192.168.8.100" "$(cat "${_root_}/etc/dnsmasq.d/10-dhcp.conf")"
assert_contains "nftables WAN" "define WAN = eth0" "$(cat "${_root_}/etc/nftables.d/00-vars.nft")"
assert_contains "nftables LAN net" "192.168.8.0/24" "$(cat "${_root_}/etc/nftables.d/00-vars.nft")"
assert_contains "sing-box LAN IP" "192.168.8.1" "$(cat "${_root_}/etc/sing-box/config.json")"
assert_contains "sing-box ts hostname 留给 img 阶段注入" "__ROUTER_TS_HOSTNAME__" "$(cat "${_root_}/etc/sing-box/config.json")"
assert_not_contains "sing-box ts hostname 不随系统 hostname 渲染" "test-router" "$(cat "${_root_}/etc/sing-box/config.json")"

if grep -q '__SINGBOX_API_SECRET__' "${_root_}/etc/sing-box/config.json"; then
    assert_eq "API secret replaced" "yes" "no"
else
    assert_eq "API secret replaced" "yes" "yes"
fi
assert_eq "API secret file exists" "yes" "$([ -f "${_root_}/etc/sing-box/api.secret" ] && echo yes || echo no)"
assert_eq "API secret mode" "600" "$(stat -c '%a' "${_root_}/etc/sing-box/api.secret")"

# yunshu 占位符：nftables 段与 local.d 段都要覆盖
assert_contains "nft FakeIP 网段" "define FAKEIP_NET = 198.18.0.0/15" \
    "$(cat "${_root_}/etc/nftables.d/30-inet-fakeip-vars.nft")"
assert_contains "nft 容器 IP" "define VPN_ROUTER = 192.168.10.10" \
    "$(cat "${_root_}/etc/nftables.d/30-inet-fakeip-vars.nft")"
assert_eq "local.d 占位符全替换" \
    "ip route replace 198.18.0.0/15 via 192.168.10.10 dev eth1" \
    "$(cat "${_root_}/etc/local.d/20-vpn-fakeip-route.start")"

# l3 占位符：默认出口跟随 WAN，默认 MSS 1360
assert_contains "l3 nft 出口接口默认 WAN" "define VPN_ROUTE_IF = eth0" \
    "$(cat "${_root_}/etc/nftables.d/05-l3-vars.nft")"
assert_contains "l3 nft MSS 默认 1360" "define VPN_MSS = 1360" \
    "$(cat "${_root_}/etc/nftables.d/05-l3-vars.nft")"
assert_eq "l3 local.d 默认值" \
    'IFACE="eth0"
NEXT="192.168.10.10"
NET="198.18.0.0/15"' \
    "$(cat "${_root_}/etc/local.d/20-l3-route.start")"
assert_contains "l3 sing-box DNS 容器 IP" "192.168.10.10" \
    "$(cat "${_root_}/etc/sing-box/config.json")"
assert_contains "Headscale 地址段默认值" "100.64.0.0/10" \
    "$(cat "${_root_}/etc/sing-box/config.json")"

# network.env 里给了 VPN_* 时应优先于默认值
cat > "${NETWORK_ENV}" <<'EOF'
WAN_IFACE=eth0
LAN_IFACE=eth1
LAN_IP=192.168.8.1
LAN_NETWORK=192.168.8.0/24
VPN_ROUTER_IP=192.168.88.88
VPN_FAKEIP_NET=198.19.0.0/16
VPN_ROUTE_IFACE=eth1
VPN_MSS=1400
HEADSCALE_IP_PREFIX=100.65.0.0/16
EOF
cat > "${_root_}/etc/local.d/20-vpn-fakeip-route.start" <<'EOF'
ip route replace __VPN_FAKEIP_NET__ via __VPN_ROUTER_IP__ dev __LAN_IFACE__
EOF
cat > "${_root_}/etc/local.d/20-l3-route.start" <<'EOF'
IFACE="__VPN_ROUTE_IFACE__"
NEXT="__VPN_ROUTER_IP__"
NET="__VPN_FAKEIP_NET__"
EOF
# 第一轮渲染已把该文件替换成具体值，覆盖轮需要重新写回占位符
cat > "${_root_}/etc/nftables.d/05-l3-vars.nft" <<'EOF'
define VPN_ROUTE_IF = __VPN_ROUTE_IFACE__
define VPN_MSS = __VPN_MSS__
EOF
cat > "${_root_}/etc/sing-box/config.json" <<'EOF'
{
  "listen": "__LAN_IP__",
  "headscale_prefix": "__HEADSCALE_IP_PREFIX__",
  "secret": "__SINGBOX_API_SECRET__"
}
EOF
render_placeholders "${_root_}"
assert_eq "local.d 用 network.env 覆盖" \
    "ip route replace 198.19.0.0/16 via 192.168.88.88 dev eth1" \
    "$(cat "${_root_}/etc/local.d/20-vpn-fakeip-route.start")"

# l3：VPN_ROUTE_IFACE/VPN_MSS 可由 network.env 覆盖（LAN hairpin 场景）
assert_contains "l3 出口接口覆盖为 LAN" "define VPN_ROUTE_IF = eth1" \
    "$(cat "${_root_}/etc/nftables.d/05-l3-vars.nft")"
assert_contains "l3 MSS 覆盖" "define VPN_MSS = 1400" \
    "$(cat "${_root_}/etc/nftables.d/05-l3-vars.nft")"
assert_eq "l3 local.d 用 network.env 覆盖" \
    'IFACE="eth1"
NEXT="192.168.88.88"
NET="198.19.0.0/16"' \
    "$(cat "${_root_}/etc/local.d/20-l3-route.start")"
assert_contains "Headscale 地址段覆盖" "100.65.0.0/16" \
    "$(cat "${_root_}/etc/sing-box/config.json")"

finish
