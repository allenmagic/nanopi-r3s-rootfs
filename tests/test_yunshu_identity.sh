#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"

_envfile_="${KIT_ROOT}/mode/yunshu/yunshu/yunshu.env"
_runner_="${KIT_ROOT}/mode/yunshu/yunshu/run-container.sh"
_machine_id_="${KIT_ROOT}/mode/yunshu/yunshu/machine-id"

assert_contains "env 固定 hostname" \
    "YUNSHU_HOSTNAME=nanopi-r3s-yunshu" "$(cat "${_envfile_}")"
assert_contains "runner 挂载 machine-id" \
    "/etc/machine-id:ro" "$(cat "${_runner_}")"
assert_contains "runner 使用 host 网络" \
    "--network host" "$(cat "${_runner_}")"
assert_contains "runner 使用固定 hostname" \
    '--hostname "${YUNSHU_HOSTNAME}"' "$(cat "${_runner_}")"
# 构建期固化的镜像：首启 load，之后 --pull=never 完全离线
assert_contains "runner 默认镜像归档路径" \
    '/usr/lib/yunshu/image.tar' "$(cat "${_runner_}")"
assert_contains "runner 首启 podman load" \
    'podman load -i' "$(cat "${_runner_}")"
assert_contains "runner 有镜像时 --pull=never" \
    '--pull="${_pull_}"' "$(cat "${_runner_}")"

if [ -e "${KIT_ROOT}/mode/yunshu/yunshu/compose.yaml" ]; then
    assert_eq "不再使用 compose" "absent" "present"
else
    assert_eq "不再使用 compose" "absent" "absent"
fi
case "$(cat "${_runner_}")" in
    */usr/bin/podman-compose*) assert_eq "不再调用 podman-compose" "absent" "present" ;;
    *)                         assert_eq "不再调用 podman-compose" "absent" "absent" ;;
esac

_id_=$(tr -d '\n' < "${_machine_id_}")
assert_eq "machine-id 32 位小写 hex" "32" "${#_id_}"
case "${_id_}" in
    *[!0-9a-f]*) assert_eq "machine-id 字符合法" "hex" "invalid" ;;
    *)            assert_eq "machine-id 字符合法" "hex" "hex" ;;
esac

finish