#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"

_compose_="${KIT_ROOT}/mode/yunshu/yunshu/compose.yaml"
_machine_id_="${KIT_ROOT}/mode/yunshu/yunshu/machine-id"

assert_contains "compose 固定 hostname" \
    "hostname: nanopi-r3s-yunshu" "$(cat "${_compose_}")"
assert_contains "compose 挂载 machine-id" \
    "/etc/yunshu/machine-id:/etc/machine-id:ro" "$(cat "${_compose_}")"

_id_=$(tr -d '\n' < "${_machine_id_}")
assert_eq "machine-id 32 位小写 hex" "32" "${#_id_}"
case "${_id_}" in
    *[!0-9a-f]*) assert_eq "machine-id 字符合法" "hex" "invalid" ;;
    *)            assert_eq "machine-id 字符合法" "hex" "hex" ;;
esac

finish