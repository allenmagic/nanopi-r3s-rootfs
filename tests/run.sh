#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
_rc_=0

for _t_ in "${KIT_ROOT}"/tests/test_*.sh; do
    [ -f "${_t_}" ] || continue
    printf '\n=== %s\n' "$(basename "${_t_}")"
    if sh "${_t_}"; then :; else _rc_=1; fi
done

printf '\n'
if [ "${_rc_}" -eq 0 ]; then
    echo "ALL TESTS PASSED"
else
    echo "SOME TESTS FAILED" >&2
fi
exit "${_rc_}"
