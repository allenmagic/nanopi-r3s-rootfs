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

# shellcheck disable=SC1091
. "${KIT_ROOT}/distros/debian/meta.conf"
assert_eq "debian name" "debian" "${DISTRO_NAME}"
assert_eq "debian suite" "trixie" "${DISTRO_SUITE}"
assert_eq "debian package manager" "apt" "${PM}"
assert_eq "debian init" "systemd" "${INIT}"
assert_eq "debian network" "ifupdown" "${NETWORK}"

# shellcheck disable=SC1091
. "${KIT_ROOT}/distros/void/meta.conf"
assert_eq "void name" "void" "${DISTRO_NAME}"
assert_eq "void package manager" "xbps" "${PM}"
assert_eq "void init" "runit" "${INIT}"
assert_eq "void network" "dhcpcd" "${NETWORK}"

# shellcheck disable=SC1091
. "${KIT_ROOT}/distros/gentoo/meta.conf"
assert_eq "gentoo name" "gentoo" "${DISTRO_NAME}"
assert_eq "gentoo suite" "stage3" "${DISTRO_SUITE}"
assert_eq "gentoo package manager" "emerge" "${PM}"
assert_eq "gentoo init" "openrc" "${INIT}"
assert_eq "gentoo network" "netifrc" "${NETWORK}"

# shellcheck disable=SC1091
. "${KIT_ROOT}/distros/gentoo-musl/meta.conf"
assert_eq "gentoo-musl name" "gentoo-musl" "${DISTRO_NAME}"
assert_eq "gentoo-musl suite" "stage3" "${DISTRO_SUITE}"
assert_eq "gentoo-musl package manager" "emerge" "${PM}"
assert_eq "gentoo-musl init" "openrc" "${INIT}"
assert_eq "gentoo-musl network" "netifrc" "${NETWORK}"

# shellcheck disable=SC1091
. "${KIT_ROOT}/distros/opensuse/meta.conf"
assert_eq "opensuse name" "opensuse" "${DISTRO_NAME}"
assert_eq "opensuse suite" "tumbleweed" "${DISTRO_SUITE}"
assert_eq "opensuse package manager" "zypper" "${PM}"
assert_eq "opensuse init" "systemd" "${INIT}"
assert_eq "opensuse network" "systemd-networkd" "${NETWORK}"

# shellcheck disable=SC1091
. "${KIT_ROOT}/distros/ubuntu/meta.conf"
assert_eq "ubuntu name" "ubuntu" "${DISTRO_NAME}"
assert_eq "ubuntu suite" "resolute" "${DISTRO_SUITE}"
assert_eq "ubuntu package manager" "apt" "${PM}"
assert_eq "ubuntu init" "systemd" "${INIT}"
assert_eq "ubuntu network" "ifupdown" "${NETWORK}"

# shellcheck disable=SC1091
. "${KIT_ROOT}/distros/chimera/meta.conf"
assert_eq "chimera name" "chimera" "${DISTRO_NAME}"
assert_eq "chimera suite" "current" "${DISTRO_SUITE}"
assert_eq "chimera package manager" "apk" "${PM}"
assert_eq "chimera init" "dinit" "${INIT}"
assert_eq "chimera network" "ifupdown" "${NETWORK}"

# shellcheck disable=SC1091
. "${KIT_ROOT}/distros/armtix/meta.conf"
assert_eq "armtix name" "armtix" "${DISTRO_NAME}"
assert_eq "armtix suite" "rolling" "${DISTRO_SUITE}"
assert_eq "armtix bootstrap" "pacstrap" "${BOOTSTRAP}"
assert_eq "armtix package manager" "pacman" "${PM}"
assert_eq "armtix init" "openrc" "${INIT}"
assert_eq "armtix network" "netifrc" "${NETWORK}"

finish
