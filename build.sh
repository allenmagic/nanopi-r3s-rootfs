#!/bin/sh
set -eu
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec "${KIT_ROOT}/lib/run-distro.sh" "$@"
