#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"
. "${KIT_ROOT}/lib/common.sh"

_join() { tr '\n' ' ' | sed 's/ $//'; }

SERVICES_BASE="sshd dnsmasq sing-box"
INFRA=base
assert_eq "base 含 sing-box" "sshd dnsmasq sing-box" "$(services_base_for_infra | _join)"
assert_eq "base 不是 yunshu" "0" "$(if infra_is_yunshu; then echo 1; else echo 0; fi)"

INIT=openrc
INFRA=yunshu
assert_eq "统一镜像不再追加 yunshu 服务" "sshd dnsmasq sing-box" "$(services_base_for_infra | _join)"
assert_eq "infra_is_yunshu 恒为假" "0" "$(if infra_is_yunshu; then echo 1; else echo 0; fi)"

finish
