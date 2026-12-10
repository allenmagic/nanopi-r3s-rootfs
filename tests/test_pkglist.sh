#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"
. "${KIT_ROOT}/lib/common.sh"
. "${KIT_ROOT}/lib/pkglists.sh"
DISTRO=test

_tmp_=$(mktemp)
trap 'rm -f "${_tmp_}"' EXIT
cat > "${_tmp_}" <<'EOF'
# ============================================================
# test package list
# ============================================================
# ========== base ==========
[pm] bash
[dl@https://example.com/tool.tar.gz] tool
[fw@https://example.com/rtl.fw] rtl_nic/rtl.fw

# ========== base-net ==========
[pm] dnsmasq

# ========== sing-box ==========
[pm] sing-box
EOF

_sections_=$(pkglist_sections "${_tmp_}" | tr '\n' ' ')
assert_eq "sections" "base base-net sing-box " "${_sections_}"

_entries_=$(pkglist_entries "${_tmp_}")
assert_eq "entry count" "5" "$(printf '%s\n' "${_entries_}" | grep -c .)"
assert_contains "pm entry" "$(printf 'base\tpm\tbash')" "${_entries_}"
assert_contains "dl entry" "$(printf 'base\tdl\thttps://example.com/tool.tar.gz\ttool')" "${_entries_}"
assert_contains "fw entry" "$(printf 'base\tfw\thttps://example.com/rtl.fw\trtl_nic/rtl.fw')" "${_entries_}"
assert_contains "base-net entry" "$(printf 'base-net\tpm\tdnsmasq')" "${_entries_}"
assert_contains "sing-box entry" "$(printf 'sing-box\tpm\tsing-box')" "${_entries_}"

_secs_() { pkglist_active_sections | tr '\n' ' '; }
INFRA=base
assert_eq "base 段" "base cloudflared base-net " "$(_secs_)"
INFRA=sing-box
assert_eq "sing-box 段" "base sing-box base-net " "$(_secs_)"
INFRA=landscape
assert_eq "landscape 段" "base landscape " "$(_secs_)"
# yunshu：保留 cloudflared（与分流无关的独立能力）+ base-net。
# base-net 不能漏 —— alpine 把 dnsmasq/nftables 拆在该段，漏了 yunshu 产物
# 就没有 DNS 和防火墙，check 直接红（2026-12-04 CI 就是这么红的）。
INFRA=yunshu
assert_eq "yunshu 段" "base base-net sing-box yunshu " "$(_secs_)"
# l3：sing-box 二进制（DNS/TS）+ base-net；cloudflared/tailscale 由
# sing-box（cf-in / endpoint）接管，不再安装独立组件。
INFRA=l3
assert_eq "l3 段" "base base-net sing-box " "$(_secs_)"

# sing-box/l3 安装时过滤独立 tailscale/cloudflared
_skip() { if "$@"; then echo 1; else echo 0; fi; }
INFRA=base
assert_eq "base 不跳过 tailscale" "0" "$(_skip infra_skips_package tailscale)"
INFRA=sing-box
assert_eq "sing-box 跳过 tailscale" "1" "$(_skip infra_skips_package tailscale)"
assert_eq "sing-box 跳过 cloudflared" "1" "$(_skip infra_skips_package cloudflared)"
INFRA=l3
assert_eq "l3 跳过 tailscale" "1" "$(_skip infra_skips_package tailscale)"
assert_eq "l3 跳过 cloudflared" "1" "$(_skip infra_skips_package cloudflared)"
# yunshu 已把 Tailscale/Cloudflare 迁到 sing-box，本地容器模式不再需要
INFRA=yunshu
assert_eq "yunshu 跳过 tailscale" "1" "$(_skip infra_skips_package tailscale)"
assert_eq "yunshu 跳过 cloudflared" "1" "$(_skip infra_skips_package cloudflared)"

# 每个发行版的 package.list 都必须有 yunshu 段（podman 落在这里）。
#
# 注意不能用 pkglist_sections 判：它从 entry 反推段名，空段自然不出现。
# 这里直接扫段头。
for _pl_ in "${KIT_ROOT}"/distros/*/package.list; do
    _dname_=$(basename "$(dirname "${_pl_}")")
    if grep -qx '# ========== yunshu ==========' "${_pl_}"; then
        assert_eq "${_dname_} 有 yunshu 段" "yes" "yes"
    else
        assert_eq "${_dname_} 有 yunshu 段" "yes" "no"
    fi
    done

finish
