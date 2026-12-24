#!/bin/sh
# Alpine 精简救援 rootfs：复用 alpine 适配器，但不安装 podman
HOSTNAME_VAL="${HOSTNAME_VAL:-nanopi-r3s-rescue}"
. "${KIT_ROOT}/distros/alpine/adapter.sh"
