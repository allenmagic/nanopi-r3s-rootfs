#!/bin/sh
# distros/opensuse/adapter.sh —— openSUSE Tumbleweed (systemd/systemd-networkd) 适配器
#
# openSUSE 没有官方 aarch64 chroot tarball（appliances/ 只有 VM/ISO 产物），
# 因此从官方容器镜像 registry.opensuse.org/opensuse/tumbleweed 取 arm64
# rootfs 层（单层 gzip）解包。该层自带 zypper/rpm、ports/aarch64 仓库配置和
# 签名公钥，但没有 systemd/内核工具，后续在 chroot 内用 zypper 安装。
#
# 与 Fedora 的差异（均已按 RPM 内容核对）：
#   - dnsmasq.service 是 Type=dbus，路由器不需要 dbus，用 drop-in 改回 Type=simple
#   - nftables.service 加载 /etc/nftables/rules/main.nft（不是 /etc/nftables.conf）
#   - sshd_config 在 /usr/etc（只读供应商目录），改配置走 /etc/ssh/sshd_config.d/
#   - util-linux 拆成 util-linux / util-linux-systemd（findmnt/lsblk/logger）
#   - udev 是独立包，systemd-firstboot.service 由它带入；镜像内必须预生成 machine-id，
#     否则首次开机会在串口交互式询问

ROOT_PASSWORD="${ROOT_PASSWORD:-}"
HOSTNAME_VAL="${HOSTNAME_VAL:-nanopi-r3s-opensuse}"
SERIAL_DEV="${SERIAL_DEV:-ttyS2}"
SERIAL_BAUD="${SERIAL_BAUD:-1500000}"

OBS_IMAGE="${OBS_IMAGE:-registry.opensuse.org/opensuse/tumbleweed:latest}"
OBS_OCI="${OBS_OCI:-https://registry.opensuse.org}"
OBS_PORTS="${OBS_PORTS:-https://download.opensuse.org/ports/aarch64}"

# ---------- bootstrap ----------

_oci_fetch() {
	# _oci_fetch <accept> <url> <out>
	curl -fsSL --connect-timeout 20 --retry 3 --retry-delay 2 --retry-all-errors \
		-H "Accept: $1" "$2" -o "$3"
}

adapter_bootstrap() {
	if is_dry_run; then
		log "[dry-run] 提取 ${OBS_IMAGE} 的 linux/${ARCH} rootfs 层 -> ${ROOTFS}"
		log "[dry-run] zypper 仓库: ${OBS_PORTS}/tumbleweed/repo/oss + update"
		return 0
	fi

	case "${ROOTFS}" in
		""|"/"|"${KIT_ROOT}") die "拒绝危险的 ROOTFS 路径: ${ROOTFS}" ;;
	esac
	command -v curl >/dev/null 2>&1 || die "缺少 curl"
	command -v python3 >/dev/null 2>&1 || die "缺少 python3（解析 OCI manifest）"

	# OBS_IMAGE 形如 registry.opensuse.org/opensuse/tumbleweed:latest；
	# Docker Registry API 的路径只含仓库名（去掉 host 前缀）
	_ref_="${OBS_IMAGE%%:*}"
	_tag_="${OBS_IMAGE##*:}"
	case "${_ref_}" in
		*/*) _first_="${_ref_%%/*}"
		     case "${_first_}" in
		         *.*|*:*) _repo_="${_ref_#*/}" ;;   # host/repo -> repo
		         *)       _repo_="${_ref_}" ;;       # 无 host
		     esac ;;
		*) die "OBS_IMAGE 缺少仓库名: ${OBS_IMAGE}" ;;
	esac
	_cache_="${BUILD_BASE}/opensuse/cache"
	mkdir -p "${_cache_}" "${ROOTFS}"

	# 1) index -> 本架构 manifest digest
	_idx_="${_cache_}/index-${_tag_}.json"
	_oci_fetch 'application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json' \
		"${OBS_OCI}/v2/${_repo_}/manifests/${_tag_}" "${_idx_}" \
		|| die "获取 OCI index 失败: ${OBS_IMAGE}"
	# OCI platform 用 arm64/amd64 命名，与内核 ARCH（aarch64）不同
	case "${ARCH}" in
		aarch64|arm64) _oci_arch_=arm64 ;;
		x86_64|amd64)  _oci_arch_=amd64 ;;
		*)             _oci_arch_="${ARCH}" ;;
	esac
	_man_digest_=$(python3 -c '
import json, sys
idx = json.load(open(sys.argv[1]))
for m in idx.get("manifests", []):
    p = m.get("platform") or {}
    if p.get("os") == "linux" and p.get("architecture") == sys.argv[2]:
        print(m["digest"])
        break
' "${_idx_}" "${_oci_arch_}") || die "解析 OCI index 失败"
	[ -n "${_man_digest_}" ] || die "OCI index 中没有 linux/${ARCH}: ${OBS_IMAGE}"

	# 2) manifest -> rootfs 层 digest（opensuse/tumbleweed 是单层镜像，取最后一层）
	_man_="${_cache_}/manifest.json"
	_oci_fetch 'application/vnd.docker.distribution.manifest.v2+json' \
		"${OBS_OCI}/v2/${_repo_}/manifests/${_man_digest_}" "${_man_}" \
		|| die "获取 manifest 失败: ${_man_digest_}"
	_layer_=$(python3 -c '
import json, sys
layers = json.load(open(sys.argv[1])).get("layers") or []
print(layers[-1]["digest"] if layers else "")
' "${_man_}") || die "解析 manifest 失败"
	[ -n "${_layer_}" ] || die "manifest 中没有 layer: ${_man_digest_}"

	# 3) 下载并解包（缓存按 digest 复用）
	_tar_="${_cache_}/rootfs-${_layer_#sha256:}.tar.gz"
	if [ ! -s "${_tar_}" ]; then
		log "下载 openSUSE rootfs 层: ${_layer_}"
		curl -fsSL --connect-timeout 20 --retry 3 --retry-delay 2 --retry-all-errors \
			"${OBS_OCI}/v2/${_repo_}/blobs/${_layer_}" -o "${_tar_}.part" \
			|| { rm -f "${_tar_}.part"; die "下载 rootfs 层失败: ${_layer_}"; }
		mv -f "${_tar_}.part" "${_tar_}"
	fi

	log "解包 ${OBS_IMAGE} (linux/${ARCH}) -> ${ROOTFS}"
	rm -rf "${ROOTFS:?}"
	mkdir -p "${ROOTFS}"
	tar -xzf "${_tar_}" -C "${ROOTFS}" || die "解包 rootfs 层失败"
	[ -x "${ROOTFS}/usr/bin/zypper" ] || die "容器层缺少 zypper，镜像结构可能已变化: ${OBS_IMAGE}"

	# 4) 仓库：只保留 oss + update，固定 https；关闭 autorefresh，
	#    由 packages 阶段显式 refresh 一次（否则每个 zypper 调用都会检查元数据）
	rm -f "${ROOTFS}"/etc/zypp/repos.d/*.repo
	mkdir -p "${ROOTFS}/etc/zypp/repos.d"
	cat > "${ROOTFS}/etc/zypp/repos.d/repo-oss.repo" <<EOF
[repo-oss]
name=openSUSE-Tumbleweed-Oss
enabled=1
autorefresh=0
baseurl=${OBS_PORTS}/tumbleweed/repo/oss/
EOF
	cat > "${ROOTFS}/etc/zypp/repos.d/repo-update.repo" <<EOF
[repo-update]
name=openSUSE-Tumbleweed-Update
enabled=1
autorefresh=0
baseurl=${OBS_PORTS}/update/tumbleweed/
EOF

	_ver_=$(sed -n 's/^VERSION_ID="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "${ROOTFS}/etc/os-release" | head -n1)
	log "openSUSE rootfs 就绪: ${ROOTFS} (${_ver_:-unknown})"
}

# ---------- packages ----------

adapter_install_packages() {
	[ -f "${DISTRO_DIR}/package.list" ] || return 0
	if is_dry_run; then
		log "[dry-run] zypper refresh"
		pkglist_install "${DISTRO_DIR}/package.list"
		return 0
	fi
	# 容器层自带仓库配置但没有元数据缓存；refresh 需要 chroot_prepare 的挂载
	in_root zypper --non-interactive --gpg-auto-import-keys refresh || die "zypper refresh 失败"
	pkglist_install "${DISTRO_DIR}/package.list"
}

# ---------- system ----------

adapter_setup_system() {
	if is_dry_run; then
		log "[dry-run] openSUSE 系统设置（密码/SSH/hostname/串口/machine-id/journald/dnsmasq）"
		return 0
	fi

	# 清理杂项
	find "${ROOTFS}/etc" \( -name '*.md' -o -name '*.example' \) \
		-exec rm -f {} + 2>/dev/null || true

	# root 密码 / 锁定
	if [ -n "${ROOT_PASSWORD}" ]; then
		printf 'root:%s\n' "${ROOT_PASSWORD}" | in_root chpasswd
	else
		sed -i 's|^root:[^:]*:|root:!:|' "${ROOTFS}/etc/shadow"
	fi

	# SSH：sshd_config 在 /usr/etc（供应商目录），sshd 先读 /etc/ssh/sshd_config.d/
	# 再读 /usr/etc 的 include，所以 drop-in 天然优先，不依赖
	# enable-ssh-password.sh（它只会改 /etc/ssh/sshd_config，此路径不存在）
	mkdir -p "${ROOTFS}/etc/ssh/sshd_config.d"
	cat > "${ROOTFS}/etc/ssh/sshd_config.d/50-router.conf" <<'EOF'
# 路由器默认只有 root 用户，密码由构建/镜像阶段设置
PermitRootLogin yes
PasswordAuthentication yes
EOF

	# hostname
	echo "${HOSTNAME_VAL}" > "${ROOTFS}/etc/hostname"
	grep -q "127.0.1.1[[:space:]]*${HOSTNAME_VAL}" "${ROOTFS}/etc/hosts" 2>/dev/null || \
		printf '127.0.1.1\t%s\n' "${HOSTNAME_VAL}" >> "${ROOTFS}/etc/hosts"

	# machine-id：udev 包带入 systemd-firstboot.service（ConditionFirstBoot=yes），
	# 镜像没有 machine-id 时首次开机会在串口交互式询问；这里预生成即可跳过
	in_root systemd-machine-id-setup || die "systemd-machine-id-setup 失败"
	mkdir -p "${ROOTFS}/var/lib/systemd"
	printf 'uninitialized\n' > "${ROOTFS}/var/lib/systemd/random-seed"

	# 串口 getty（systemd unit，与 debian/fedora 一致；agetty 来自 util-linux）
	mkdir -p "${ROOTFS}/etc/systemd/system/getty.target.wants"
	cat > "${ROOTFS}/etc/systemd/system/serial-getty@${SERIAL_DEV}.service" <<EOF
[Unit]
Description=Serial Getty on ${SERIAL_DEV}
After=systemd-user-sessions.service
Before=getty.target
IgnoreOnIsolate=yes

[Service]
ExecStart=-/usr/sbin/agetty -L ${SERIAL_DEV} ${SERIAL_BAUD} vt100
Type=idle
Restart=always
TTYPath=/dev/${SERIAL_DEV}
TTYReset=yes

[Install]
WantedBy=getty.target
EOF

	# journald volatile（写 tmpfs，减少 SD 卡磨损）
	mkdir -p "${ROOTFS}/etc/systemd/journald.conf.d"
	cat > "${ROOTFS}/etc/systemd/journald.conf.d/99-router.conf" <<'EOF'
[Journal]
Storage=volatile
RuntimeMaxUse=64M
RuntimeKeepFree=16M
EOF

	# 内核未启用 CONFIG_AUDIT；屏蔽可能被默认启用的审计单元
	mkdir -p "${ROOTFS}/etc/systemd/system"
	for _unit_ in auditd.service audit-rules.service systemd-journald-audit.socket; do
		ln -sfn /dev/null "${ROOTFS}/etc/systemd/system/${_unit_}"
	done

	# dnsmasq：openSUSE 的 unit 是 Type=dbus（--enable-dbus），路由器不需要
	# dbus，drop-in 改回 Type=simple，去掉 --enable-dbus
	mkdir -p "${ROOTFS}/etc/systemd/system/dnsmasq.service.d"
	cat > "${ROOTFS}/etc/systemd/system/dnsmasq.service.d/10-simple.conf" <<'EOF'
[Service]
Type=simple
BusName=
ExecStart=
ExecStart=/usr/sbin/dnsmasq --log-async --keep-in-foreground
ExecReload=/bin/kill -HUP $MAINPID
EOF

	# nftables：openSUSE 的 unit 固定加载 /etc/nftables/rules/main.nft
	# （ConditionPathExists 同路径），overlay 的规则在 /etc/nftables.nft
	if [ -f "${ROOTFS}/etc/nftables.nft" ]; then
		mkdir -p "${ROOTFS}/etc/nftables/rules"
		printf 'include "/etc/nftables.nft"\n' > "${ROOTFS}/etc/nftables/rules/main.nft"
	fi

	# resolv.conf：无条件覆盖为本地 dnsmasq。
	# 容器层可能自带内容为 127.0.0.53 的 systemd-resolved stub 普通文件
	# （不是 symlink），只删 symlink 会保留失效配置。
	rm -f "${ROOTFS}/etc/resolv.conf"
	printf 'nameserver 127.0.0.1\n' > "${ROOTFS}/etc/resolv.conf"

	# C.UTF-8（与 debian/gentoo 一致）
	printf 'LANG="C.UTF-8"\nLC_ALL="C.UTF-8"\n' > "${ROOTFS}/etc/locale.conf"
	mkdir -p "${ROOTFS}/etc/profile.d"
	printf 'export LANG=C.UTF-8\nexport LC_ALL=C.UTF-8\n' \
		> "${ROOTFS}/etc/profile.d/locale.sh"
	chmod 0644 "${ROOTFS}/etc/profile.d/locale.sh"

	# local.d 脚本设为可执行
	chmod +x "${ROOTFS}"/etc/local.d/*.start 2>/dev/null || true
	# systemd-sysctl 读 /etc/sysctl.d，去掉注释行开头的 "-"（模板保护用）
	sed -i 's/^[[:space:]]*-//' "${ROOTFS}"/etc/sysctl.d/*.conf 2>/dev/null || true

	log "openSUSE 系统设置完成"
}

# ---------- network ----------

adapter_configure_network() {
	_env_="${NETWORK_ENV:-${KIT_ROOT}/network.env}"
	# shellcheck disable=SC1090
	[ -f "${_env_}" ] && . "${_env_}"
	if is_dry_run; then
		log "[dry-run] systemd-networkd: ${WAN_IFACE:-eth0} dhcp / ${LAN_IFACE:-eth1} ${LAN_IP:-192.168.8.1}"
		return 0
	fi

	mkdir -p "${ROOTFS}/etc/systemd/network"

	# WAN：DHCP（eth0 — SoC GMAC）
	cat > "${ROOTFS}/etc/systemd/network/10-wan.network" <<EOF
[Match]
Name=${WAN_IFACE:-eth0}

[Network]
DHCP=yes
EOF

	# LAN：静态（eth1 — PCIe RTL8111H）
	# DHCP/DNS 由 dnsmasq 负责；networkd 的 DHCPServer=yes 会与 dnsmasq
	# 抢 UDP/67，导致客户端租约异常或 dnsmasq 启动失败。
	cat > "${ROOTFS}/etc/systemd/network/20-lan.network" <<EOF
[Match]
Name=${LAN_IFACE:-eth1}

[Network]
Address=${LAN_IP:-192.168.8.1}/${LAN_CIDR:-24}
IPMasquerade=no
EOF

	log "systemd-networkd 网络配置完成"
}

# ---------- services ----------

adapter_enable_services() {
	if is_dry_run; then
		log "[dry-run] systemd enable: $(services_base_for_infra | tr '\n' ' ')+ serial-getty@${SERIAL_DEV}"
		return 0
	fi
	for _s_ in $(services_base_for_infra); do
		init_enable "${_s_}"
	done
	init_enable "serial-getty@${SERIAL_DEV}.service"
	# udev 的 sysinit.target.wants 随包安装（systemd-udevd / tmpfiles / modules-load）
	# 保持原样；不安装 systemd-resolved，无需 mask
}

# ---------- check ----------

adapter_check() {
	if is_dry_run; then
		log "[dry-run] openSUSE check"
		return 0
	fi

	checks_common

	for _b_ in bash sshd chronyd dnsmasq nft ip ping \
		network-watchdog lan-mac rootfs-resize \
		wan-mgmt growpart resize2fs systemd-run findmnt logger; do
		check_bin "${_b_}"
	done
	# 内核未开 FW_LOADER_COMPRESS：必须是未压缩 .fw
	check_file /lib/firmware/rtl_nic/rtl8168h-2.fw

	# machine-id（否则首次开机 systemd-firstboot 会交互式询问）
	if grep -Eq '^[0-9a-f]{32}$' "${ROOTFS}/etc/machine-id" 2>/dev/null; then
		check_ok "machine-id 已预生成"
	else
		check_fail "machine-id 未预生成（首次开机会进入 systemd-firstboot）"
	fi

	# locale
	if grep -qi 'LANG.*C\.UTF-\?8' "${ROOTFS}/etc/locale.conf" 2>/dev/null; then
		check_ok "locale C.UTF-8"
	else
		check_fail "locale 未设置 C.UTF-8"
	fi

	# journald
	if [ -f "${ROOTFS}/etc/systemd/journald.conf.d/99-router.conf" ]; then
		check_ok "journald volatile"
	else
		check_fail "journald 未配置 volatile"
	fi

	# audit 单元已 mask（内核无 CONFIG_AUDIT）
	if [ -L "${ROOTFS}/etc/systemd/system/auditd.service" ] && \
	   [ -L "${ROOTFS}/etc/systemd/system/audit-rules.service" ]; then
		check_ok "auditd/audit-rules masked"
	else
		check_fail "auditd/audit-rules 未 mask"
	fi

	# 核心服务检查
	for _s_ in $(services_base_for_infra); do
		if init_is_enabled "${_s_}"; then check_ok "${_s_}"; else check_fail "${_s_} 未启用"; fi
	done
	# serial-getty@.service 的 WantedBy=getty.target，启用链接不在
	# multi-user.target.wants，init_is_enabled 覆盖不到，单独检查
	if [ -L "${ROOTFS}/etc/systemd/system/getty.target.wants/serial-getty@${SERIAL_DEV}.service" ]; then
		check_ok "serial-getty@${SERIAL_DEV}"
	else
		check_fail "serial-getty@${SERIAL_DEV} 未启用"
	fi

	# 文件完整性
	check_file /etc/systemd/network/10-wan.network
	check_file /etc/systemd/network/20-lan.network
	check_file /etc/nftables/rules/main.nft
	check_file /etc/local.d/10-rootfs-resize.start
	check_file /etc/systemd/journald.conf.d/99-router.conf

	# 网络配置内容
	if grep -q "Name=${WAN_IFACE:-eth0}" "${ROOTFS}/etc/systemd/network/10-wan.network" 2>/dev/null; then
		check_ok "10-wan.network"
	else
		check_fail "WAN .network 配置缺失"
	fi
	if grep -q "Name=${LAN_IFACE:-eth1}" "${ROOTFS}/etc/systemd/network/20-lan.network" 2>/dev/null; then
		check_ok "20-lan.network"
	else
		check_fail "LAN .network 配置缺失"
	fi
	if grep -q '^[[:space:]]*DHCPServer=yes' "${ROOTFS}/etc/systemd/network/20-lan.network" 2>/dev/null; then
		check_fail "20-lan.network 不应启用 DHCPServer（与 dnsmasq 抢 UDP/67）"
	else
		check_ok "20-lan.network 未启用 networkd DHCP server"
	fi

	# resolv.conf 不应被接管为 symlink，且必须指向本地 dnsmasq
	if [ -f "${ROOTFS}/etc/resolv.conf" ] && [ ! -L "${ROOTFS}/etc/resolv.conf" ]; then
		check_ok "resolv.conf 是普通文件"
	else
		check_fail "resolv.conf 被接管为 symlink"
	fi
	if grep -q '^nameserver 127\.0\.0\.1' "${ROOTFS}/etc/resolv.conf" 2>/dev/null && \
	   ! grep -q '127\.0\.0\.53' "${ROOTFS}/etc/resolv.conf" 2>/dev/null; then
		check_ok "resolv.conf 指向本地 dnsmasq (127.0.0.1)"
	else
		check_fail "resolv.conf 未指向本地 dnsmasq（残留 systemd-resolved stub？）"
	fi

	# nftables 主配置指向 overlay 规则
	if grep -q 'include "/etc/nftables.nft"' "${ROOTFS}/etc/nftables/rules/main.nft" 2>/dev/null; then
		check_ok "nftables 加载 /etc/nftables.nft"
	else
		check_fail "nftables 未指向 /etc/nftables.nft"
	fi

	# dnsmasq 去掉 dbus 依赖
	if grep -q '^Type=simple' "${ROOTFS}/etc/systemd/system/dnsmasq.service.d/10-simple.conf" 2>/dev/null; then
		check_ok "dnsmasq 使用 Type=simple（无 dbus）"
	else
		check_fail "dnsmasq 仍是 Type=dbus"
	fi

	# rootfs-resize
	if [ -x "${ROOTFS}/etc/local.d/10-rootfs-resize.start" ]; then
		check_ok "local.d rootfs-resize 可执行"
	else
		check_fail "local.d rootfs-resize 不可执行"
	fi

	# SSH 密码登录（drop-in 优先于 /usr/etc 的供应商配置）
	if grep -qE '^[[:space:]]*PasswordAuthentication[[:space:]]+yes' \
			"${ROOTFS}/etc/ssh/sshd_config.d/50-router.conf" 2>/dev/null && \
	   grep -qE '^[[:space:]]*PermitRootLogin[[:space:]]+yes' \
			"${ROOTFS}/etc/ssh/sshd_config.d/50-router.conf" 2>/dev/null; then
		check_ok "sshd 允许密码登录"
	else
		check_fail "sshd 未允许密码登录"
	fi

	# root 锁定状态
	if [ -z "${ROOT_PASSWORD}" ]; then
		if grep -q '^root:!:' "${ROOTFS}/etc/shadow" 2>/dev/null; then
			check_ok "root 已锁定"
		else
			check_fail "root 密码未锁定"
		fi
	else
		check_ok "(ROOT_PASSWORD 已提供，跳过 root 锁定检查)"
	fi

	# yunshu 模式检查
	if infra_is_yunshu; then
		check_bin sing-box
		check_bin yunshu-domain
		check_file /etc/sing-box/config.json
		check_file /etc/yunshu/yunshu-domains.txt
		if init_is_enabled sing-box; then check_ok "sing-box"; else check_fail "sing-box 未启用"; fi
		if init_is_enabled yunshu; then check_ok "yunshu"; else check_fail "yunshu 未启用"; fi
	fi

	check_summary
}
