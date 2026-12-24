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

# ========== yunshu ==========
[pm] podman
EOF

_sections_=$(pkglist_sections "${_tmp_}" | tr '\n' ' ')
assert_eq "sections" "base base-net yunshu " "${_sections_}"

_entries_=$(pkglist_entries "${_tmp_}")
assert_eq "entry count" "5" "$(printf '%s\n' "${_entries_}" | grep -c .)"
assert_contains "pm entry" "$(printf 'base\tpm\tbash')" "${_entries_}"
assert_contains "dl entry" "$(printf 'base\tdl\thttps://example.com/tool.tar.gz\ttool')" "${_entries_}"
assert_contains "fw entry" "$(printf 'base\tfw\thttps://example.com/rtl.fw\trtl_nic/rtl.fw')" "${_entries_}"
assert_contains "base-net entry" "$(printf 'base-net\tpm\tdnsmasq')" "${_entries_}"
assert_contains "yunshu entry" "$(printf 'yunshu\tpm\tpodman')" "${_entries_}"

_secs_() { pkglist_active_sections | tr '\n' ' '; }
INFRA=base
assert_eq "base 段" "base base-net " "$(_secs_)"
INFRA=landscape
assert_eq "landscape 段" "base landscape " "$(_secs_)"
# 统一镜像后没有 yunshu 段：INFRA=yunshu 与 base 段一致（podman 已并入 base）
INFRA=yunshu
assert_eq "yunshu 段已并入 base" "base base-net " "$(_secs_)"

finish