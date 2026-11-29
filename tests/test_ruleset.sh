#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"

_RULES_="${KIT_ROOT}/sing-box/sing-box/rules"
_CONF_="${KIT_ROOT}/sing-box/sing-box/config.json"

assert_eq "yunshu txt 存在" "yes" "$([ -s "${_RULES_}/yunshu-domains.txt" ] && echo yes || echo no)"
assert_eq "yunshu srs 存在" "yes" "$([ -s "${_RULES_}/yunshu-domains.srs" ] && echo yes || echo no)"
assert_eq "srs magic" "SRS" "$(head -c 3 "${_RULES_}/yunshu-domains.srs" 2>/dev/null)"
assert_eq "不再提交 JSON" "no" "$([ -e "${_RULES_}/yunshu-domains.json" ] && echo yes || echo no)"
assert_contains "config 指向 srs" "yunshu-domains.srs" "$(cat "${_CONF_}")"
assert_contains "config binary format" '"format": "binary"' "$(cat "${_CONF_}")"

finish
