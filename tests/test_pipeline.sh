#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"

_out_=$(sh "${KIT_ROOT}/build.sh" alpine --dry-run 2>&1)
_rc_=$?
assert_eq "dry-run exit code" "0" "${_rc_}"

_stages_=$(printf '%s\n' "${_out_}" | sed -n 's/^\[alpine\] ==> //p' | tr '\n' ' ')
assert_eq "stage order" "bootstrap prepare packages deploy render scripts system network services secrets check " "${_stages_}"
assert_contains "apk install runs" "apk add openssh" "${_out_}"
assert_contains "network stage" "configure_network" "${_out_}"
assert_contains "bootstrap stage" "bootstrap:" "${_out_}"
assert_contains "check stage" "[dry-run] check" "${_out_}"

# yunshu 模式：本机 podman-compose 容器。overlay 与 package 段都必须生效，
# 且阶段顺序与 base 一致（不能因为 case 分支提前退出）。
_vpn_=$(INFRA=yunshu sh "${KIT_ROOT}/build.sh" alpine --dry-run 2>&1)
assert_eq "yunshu dry-run exit code" "0" "$?"
assert_contains "yunshu overlay 部署" "部署 overlay: yunshu" "${_vpn_}"
assert_contains "yunshu 仍部署 base overlay" "部署 overlay: base" "${_vpn_}"
assert_contains "yunshu 安装 podman" "apk add podman" "${_vpn_}"
assert_contains "yunshu 安装 podman-compose" "apk add podman-compose" "${_vpn_}"
assert_contains "yunshu 启用服务" "yunshu" "${_vpn_}"
_vpn_stages_=$(printf '%s\n' "${_vpn_}" | sed -n 's/^\[alpine\] ==> //p' | tr '\n' ' ')
assert_eq "yunshu stage order" "bootstrap prepare packages deploy render scripts system network services secrets check " "${_vpn_stages_}"

finish
