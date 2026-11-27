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
         "${_root_}/etc/sing-box/rules"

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
cat > "${_root_}/etc/sing-box/config.json" <<'EOF'
{
  "listen": "__LAN_IP__",
  "hostname": "__ROUTER_HOSTNAME__",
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
assert_contains "sing-box hostname" "test-router" "$(cat "${_root_}/etc/sing-box/config.json")"

if grep -q '__SINGBOX_API_SECRET__' "${_root_}/etc/sing-box/config.json"; then
    assert_eq "API secret replaced" "yes" "no"
else
    assert_eq "API secret replaced" "yes" "yes"
fi
assert_eq "API secret file exists" "yes" "$([ -f "${_root_}/etc/sing-box/api.secret" ] && echo yes || echo no)"
assert_eq "API secret mode" "600" "$(stat -c '%a' "${_root_}/etc/sing-box/api.secret")"

finish
