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

finish
