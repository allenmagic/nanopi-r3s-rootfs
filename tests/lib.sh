#!/bin/sh
set -u

PASS=0
FAIL=0

assert_eq() {
    _name_="$1"; _want_="$2"; _got_="$3"
    if [ "${_want_}" = "${_got_}" ]; then
        PASS=$((PASS + 1))
        printf '  ✓ %s\n' "${_name_}"
    else
        FAIL=$((FAIL + 1))
        printf '  ✗ %s (want=%s got=%s)\n' "${_name_}" "${_want_}" "${_got_}" >&2
    fi
}

assert_contains() {
    _name_="$1"; _needle_="$2"; _hay_="$3"
    case "${_hay_}" in
        *"${_needle_}"*)
            PASS=$((PASS + 1))
            printf '  ✓ %s\n' "${_name_}"
            ;;
        *)
            FAIL=$((FAIL + 1))
            printf '  ✗ %s (missing: %s)\n' "${_name_}" "${_needle_}" >&2
            ;;
    esac
}

assert_not_contains() {
    _name_="$1"; _needle_="$2"; _hay_="$3"
    case "${_hay_}" in
        *"${_needle_}"*)
            FAIL=$((FAIL + 1))
            printf '  ✗ %s (unexpected: %s)\n' "${_name_}" "${_needle_}" >&2
            ;;
        *)
            PASS=$((PASS + 1))
            printf '  ✓ %s\n' "${_name_}"
            ;;
    esac
}

finish() {
    printf '%s: %s passed, %s failed\n' "${0##*/}" "${PASS}" "${FAIL}"
    if [ "${FAIL}" -eq 0 ]; then exit 0; else exit 1; fi
}
