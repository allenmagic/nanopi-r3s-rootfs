#!/bin/sh
# Gentoo musl 变体：复用 distros/gentoo 的适配器、包列表和 package.use
GENTOO_LIBC=musl
GENTOO_CONFIG_DIR="${KIT_ROOT}/distros/gentoo"
. "${KIT_ROOT}/distros/gentoo/adapter.sh"
