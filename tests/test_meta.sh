#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"

# shellcheck disable=SC1091
. "${KIT_ROOT}/distros/alpine/meta.conf"

assert_eq "distro name" "alpine" "${DISTRO_NAME}"
assert_eq "package manager" "apk" "${PM}"
assert_eq "init" "openrc" "${INIT}"
assert_eq "network" "ifupdown" "${NETWORK}"
assert_eq "artifact" "rootfs" "${ARTIFACT}"

finish
