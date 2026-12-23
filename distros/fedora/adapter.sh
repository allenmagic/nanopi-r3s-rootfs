#!/bin/sh
# distros/fedora/adapter.sh —— Fedora (systemd/systemd-networkd) 适配器
#
# 通过 dnf --installroot 直接从 Fedora 仓库引导最小系统（等效 Debian 的 mmdebstrap），
# 再用 package.list 安装路由器所需包。

ROOT_PASSWORD="${ROOT_PASSWORD:-}"
HOSTNAME_VAL="${HOSTNAME_VAL:-nanopi-r3s-fedora}"
SERIAL_DEV="${SERIAL_DEV:-ttyS2}"
SERIAL_BAUD="${SERIAL_BAUD:-1500000}"

FEDORA_RELEASE="${FEDORA_RELEASE:-45}"
FEDORA_MIRROR="${FEDORA_MIRROR:-https://dl.fedoraproject.org/pub/fedora/linux}"

# dnf --installroot 引导时需要的最小包集（@core = 等效 minbase）
# 显式追加 passwd：@core 不含 shadow-utils/passwd
FEDORA_BOOTSTRAP_PKGS="@core systemd dnf passwd"

# ---------- bootstrap ----------

adapter_bootstrap() {
	if is_dry_run; then
		log "[dry-run] dnf --installroot=${ROOTFS} --releasever=${FEDORA_RELEASE} install ${FEDORA_BOOTSTRAP_PKGS}"
		return 0
	fi

	case "${ROOTFS}" in
		""|"/"|"${KIT_ROOT}") die "拒绝危险的 ROOTFS 路径: ${ROOTFS}" ;;
	esac

	command -v dnf >/dev/null 2>&1 || die "Fedora 引导需要 dnf（apt install dnf / dnf --installroot）"

	rm -rf "${ROOTFS:?}"
	mkdir -p "${ROOTFS}"

	# 创建仓库配置（dnf --installroot 在安装前不会自动配仓库）
	mkdir -p "${ROOTFS}/etc/yum.repos.d"
		rm -f "${ROOTFS}"/etc/yum.repos.d/*.repo
	cat > "${ROOTFS}/etc/yum.repos.d/fedora.repo" <<EOF
[fedora]
name=Fedora ${FEDORA_RELEASE} - aarch64
baseurl=${FEDORA_MIRROR}/releases/${FEDORA_RELEASE}/Everything/aarch64/os/
enabled=1
gpgcheck=0

[fedora-updates]
name=Fedora ${FEDORA_RELEASE} - aarch64 - Updates
baseurl=${FEDORA_MIRROR}/updates/${FEDORA_RELEASE}/Everything/aarch64/
enabled=1
gpgcheck=0
EOF

	# dnf --installroot 从 Fedora 仓库直接安装最小系统
	# --forcearch 确保在 x86 主机上也下载 aarch64 包
	log "dnf --installroot 引导 Fedora ${FEDORA_RELEASE} (aarch64) ..."
	dnf --installroot="${ROOTFS}" \
		--releasever="${FEDORA_RELEASE}" \
		--forcearch=aarch64 \
		--setopt=install_weak_deps=False \
		--setopt=tsflags=nodocs \
		install -y ${FEDORA_BOOTSTRAP_PKGS} || die "dnf --installroot 引导失败"

	# @core 会安装 fedora-repos 默认仓库（使用 $releasever），
	# chroot 内 dnf 无法展开 $releasever 导致 404。
	# Fedora 45 起默认仓库位于 /usr/share/dnf5/repos.d/（dnf5 system repos），
	# 只清 /etc/yum.repos.d 会漏掉 updates / fedora-cisco-openh264。
	rm -f "${ROOTFS}"/etc/yum.repos.d/*.repo \
	      "${ROOTFS}"/usr/share/dnf5/repos.d/*.repo \
	      "${ROOTFS}"/usr/share/yum/repos.d/*.repo 2>/dev/null || true
	# 兜底：即使后续包又装回默认仓库，chroot 内也能展开 $releasever
	mkdir -p "${ROOTFS}/etc/dnf/vars" "${ROOTFS}/etc/yum/vars"
	echo "${FEDORA_RELEASE}" > "${ROOTFS}/etc/dnf/vars/releasever"
	echo "${FEDORA_RELEASE}" > "${ROOTFS}/etc/yum/vars/releasever"
	mkdir -p "${ROOTFS}/etc/yum.repos.d"
	cat > "${ROOTFS}/etc/yum.repos.d/fedora.repo" <<EOF
[fedora]
name=Fedora ${FEDORA_RELEASE} - aarch64
baseurl=${FEDORA_MIRROR}/releases/${FEDORA_RELEASE}/Everything/aarch64/os/
enabled=1
gpgcheck=0

[fedora-updates]
name=Fedora ${FEDORA_RELEASE} - aarch64 - Updates
baseurl=${FEDORA_MIRROR}/updates/${FEDORA_RELEASE}/Everything/aarch64/
enabled=1
gpgcheck=0
EOF

	# systemd-resolved 把 resolv.conf 设成 stub symlink，chroot 内不可用
	[ -L "${ROOTFS}/etc/resolv.conf" ] && rm -f "${ROOTFS}/etc/resolv.conf"
	cp /etc/resolv.conf "${ROOTFS}/etc/resolv.conf"
	log "Fedora rootfs 就绪: ${ROOTFS} (${FEDORA_RELEASE})"

}

# ---------- packages ----------

adapter_install_packages() {
	[ -f "${DISTRO_DIR}/package.list" ] || return 0
	if is_dry_run; then
		log "[dry-run] dnf makecache"
		pkglist_install "${DISTRO_DIR}/package.list"
		return 0
	fi
	# Container Minimal 带有 dnf 但没有 repo 缓存；第一次 makecache 需要
	# /proc 和 /sys 挂载（chroot_prepare 已处理）。
	in_root dnf makecache || die "dnf makecache 失败"
	pkglist_install "${DISTRO_DIR}/package.list"
}

# ---------- system ----------

adapter_setup_system() {
	if is_dry_run; then
		log "[dry-run] Fedora 系统设置（密码/SSH/hostname/串口/journald/systemd-networkd）"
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

	# SSH 允许密码登录
	if [ -f "${KIT_ROOT}/scripts/enable-ssh-password.sh" ]; then
		install -m 0755 "${KIT_ROOT}/scripts/enable-ssh-password.sh" \
			"${ROOTFS}/tmp/enable-ssh-password.sh"
		in_root /bin/sh /tmp/enable-ssh-password.sh
		rm -f "${ROOTFS}/tmp/enable-ssh-password.sh"
	fi

	# hostname
	echo "${HOSTNAME_VAL}" > "${ROOTFS}/etc/hostname"
	grep -q "127.0.1.1[[:space:]]*${HOSTNAME_VAL}" "${ROOTFS}/etc/hosts" 2>/dev/null || \
		printf '127.0.1.1\t%s\n' "${HOSTNAME_VAL}" >> "${ROOTFS}/etc/hosts"

	# SELinux：路由器场景不需要，显式禁用（@core 自带 policy）
	mkdir -p "${ROOTFS}/etc/selinux"
	echo 'SELINUX=disabled' > "${ROOTFS}/etc/selinux/config"
	if [ -f "${ROOTFS}/etc/selinux/config" ]; then
		sed -i 's/^SELINUX=.*/SELINUX=disabled/' "${ROOTFS}/etc/selinux/config"
	fi

	# 串口 getty（systemd unit，与 debian 一致）
	mkdir -p "${ROOTFS}/etc/systemd/system/getty.target.wants"
	cat > "${ROOTFS}/etc/systemd/system/serial-getty@${SERIAL_DEV}.service" <<EOF
[Unit]
Description=Serial Getty on ${SERIAL_DEV}
After=systemd-user-sessions.service
Before=getty.target
IgnoreOnIsolate=yes

[Service]
ExecStart=-/sbin/agetty -L ${SERIAL_DEV} ${SERIAL_BAUD} vt100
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

	# 内核未启用 CONFIG_AUDIT；Fedora 默认 enabled 的 auditd/audit-rules
	# 会因 netlink audit socket 不可用反复失败，直接 mask。
	mkdir -p "${ROOTFS}/etc/systemd/system"
	for _unit_ in auditd.service audit-rules.service systemd-journald-audit.socket; do
		ln -sfn /dev/null "${ROOTFS}/etc/systemd/system/${_unit_}"
	done

	# systemd-resolved 禁用（路由器用 dnsmasq 做 DNS/DHCP）
	if [ -f "${ROOTFS}/etc/systemd/resolved.conf" ]; then
		sed -i 's/^#DNSStubListener=.*/DNSStubListener=no/' \
			"${ROOTFS}/etc/systemd/resolved.conf"
	fi
	# 确保 /etc/resolv.conf 不被 resolved 接管。
	# 注意：Fedora 的 /etc/resolv.conf 可能是内容为 127.0.0.53 的普通文件
	# （而非 symlink），只删 symlink 会留下失效的 stub 配置，必须直接覆盖。
	rm -f "${ROOTFS}/etc/resolv.conf"
	printf 'nameserver 127.0.0.1\n' > "${ROOTFS}/etc/resolv.conf"

	# nftables：确保主配置文件指向 overlay 部署的 nftables.nft。
	# Fedora 的 nftables.service 读的是 /etc/sysconfig/nftables.conf，
	# 只写 /etc/nftables.conf 不会生效。
	if [ -f "${ROOTFS}/etc/nftables.nft" ]; then
		printf 'include "/etc/nftables.nft"\n' > "${ROOTFS}/etc/nftables.conf"
		mkdir -p "${ROOTFS}/etc/sysconfig"
		printf 'include "/etc/nftables.conf"\n' > "${ROOTFS}/etc/sysconfig/nftables.conf"
	fi

	# C.UTF-8（与 debian/gentoo 一致）
	printf 'LANG="C.UTF-8"\nLC_ALL="C.UTF-8"\n' > "${ROOTFS}/etc/locale.conf"
	if [ -f "${ROOTFS}/etc/profile.d" ]; then
		printf 'export LANG=C.UTF-8\nexport LC_ALL=C.UTF-8\n' \
			> "${ROOTFS}/etc/profile.d/locale.sh"
		chmod 0644 "${ROOTFS}/etc/profile.d/locale.sh"
	fi

	# local.d 脚本设为可执行
	chmod +x "${ROOTFS}"/etc/local.d/*.start 2>/dev/null || true
	# systemd-sysctl 读 /etc/sysctl.d，去掉注释行开头的 "-"（模板保护用）
	sed -i 's/^[[:space:]]*-//' "${ROOTFS}"/etc/sysctl.d/*.conf 2>/dev/null || true

	log "Fedora 系统设置完成"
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
	# systemd-resolved 不需要（路由器用 dnsmasq）。它的 WantedBy=sysinit.target，
	# 预设启用后的链接在 sysinit.target.wants，不能只删 multi-user 那一处。
	for _w_ in "${ROOTFS}"/etc/systemd/system/*.wants/*resolved* \
	           "${ROOTFS}"/etc/systemd/system/*.wants/*resolve1*; do
		[ -L "${_w_}" ] && rm -f "${_w_}"
	done
	# Fedora @core preset 默认启用 NetworkManager 和 firewalld：
	#   - NetworkManager 会接管 eth0/eth1 并生成默认 DHCP 连接，CPU 静态 LAN IP 丢失，
	#     与 systemd-networkd 冲突；
	#   - firewalld 与我们的 nftables.service 冲突。
	# 清掉 preset 生成的 wants 链接并 mask，确保仅 systemd-networkd + nftables 接管。
	for _u_ in NetworkManager.service NetworkManager-dispatcher.service \
	           NetworkManager-wait-online.service firewalld.service; do
		rm -f "${ROOTFS}"/etc/systemd/system/*.wants/"${_u_}"
		rm -f "${ROOTFS}/etc/systemd/system/${_u_}"
		ln -sf /dev/null "${ROOTFS}/etc/systemd/system/${_u_}"
	done
	rm -f "${ROOTFS}/etc/systemd/system/dbus-org.freedesktop.NetworkManager.service" \
	      "${ROOTFS}/etc/systemd/system/dbus-org.freedesktop.nm-dispatcher.service" \
	      "${ROOTFS}/etc/systemd/system/dbus-org.fedoraproject.FirewallD1.service"
	# mask 掉，防止被其它依赖或后续 preset 拉起
	ln -sf /dev/null "${ROOTFS}/etc/systemd/system/systemd-resolved.service"
}

# ---------- check ----------

adapter_check() {
	if is_dry_run; then
		log "[dry-run] Fedora check"
		return 0
	fi

	checks_common

	for _b_ in bash sshd chronyd dnsmasq nft ip \
		network-watchdog lan-mac rootfs-resize \
		wan-mgmt growpart resize2fs systemd-run; do
		check_bin "${_b_}"
	done
	# 内核未开 FW_LOADER_COMPRESS：必须是未压缩 .fw
	check_file /lib/firmware/rtl_nic/rtl8168h-2.fw

	# releasever 固定后，即使 fedora-repos 被升级重装、默认仓库回到
	# /usr/share/dnf5/repos.d，chroot 内 dnf 也能正常展开 $releasever
	if [ "$(cat "${ROOTFS}/etc/dnf/vars/releasever" 2>/dev/null)" = "${FEDORA_RELEASE}" ]; then
		check_ok "dnf releasever=${FEDORA_RELEASE}"
	else
		check_fail "dnf releasever 未固定"
	fi

	# locale
	if grep -qi 'LANG.*C\.UTF-\?8' "${ROOTFS}/etc/locale.conf" 2>/dev/null; then
		check_ok "locale C.UTF-8"
	else
		check_fail "locale 未设置 C.UTF-8"
	fi

	# SELinux
	if [ -f "${ROOTFS}/etc/selinux/config" ] && grep -q '^SELINUX=disabled' "${ROOTFS}/etc/selinux/config" 2>/dev/null; then
		check_ok "SELinux disabled"
	else
		check_fail "SELinux 未显式禁用"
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

	# systemd-resolved 不应启用
	if init_is_enabled systemd-resolved; then
		check_fail "systemd-resolved 不应启用（dnsmasq 接管 DNS）"
	else
		check_ok "systemd-resolved 未启用"
	fi

	# Fedora 默认服务不应与 networkd/nftables 抢管理权
	for _u_ in NetworkManager firewalld; do
		if init_is_enabled "${_u_}"; then
			check_fail "${_u_} 不应启用（与 systemd-networkd/nftables 冲突）"
		else
			check_ok "${_u_} 未启用"
		fi
	done

	# 核心服务检查
	for _s_ in $(services_base_for_infra); do
		if init_is_enabled "${_s_}"; then check_ok "${_s_}"; else check_fail "${_s_} 未启用"; fi
	done

	# cloudflared 不再安装（sing-box cf-in 替代），不做额外检查

	# 文件完整性
	check_file /etc/systemd/network/10-wan.network
	check_file /etc/systemd/network/20-lan.network
	check_file /etc/nftables.conf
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

	# resolv.conf 检查（不应被 systemd-resolved 接管为 stub symlink）
	if [ -f "${ROOTFS}/etc/resolv.conf" ] && [ ! -L "${ROOTFS}/etc/resolv.conf" ]; then
		check_ok "resolv.conf 是普通文件"
	else
		check_fail "resolv.conf 被接管为 symlink（检查 systemd-resolved）"
	fi
	if grep -q '^nameserver 127\.0\.0\.1' "${ROOTFS}/etc/resolv.conf" 2>/dev/null && \
	   ! grep -q '127\.0\.0\.53' "${ROOTFS}/etc/resolv.conf" 2>/dev/null; then
		check_ok "resolv.conf 指向本地 dnsmasq (127.0.0.1)"
	else
		check_fail "resolv.conf 未指向本地 dnsmasq（残留 systemd-resolved stub？）"
	fi

	# nftables
	if grep -q 'include "/etc/nftables.nft"' "${ROOTFS}/etc/nftables.conf" 2>/dev/null; then
		check_ok "nftables.conf include /etc/nftables.nft"
	else
		check_fail "nftables.conf 未指向 /etc/nftables.nft"
	fi
	if grep -q 'include "/etc/nftables.conf"' "${ROOTFS}/etc/sysconfig/nftables.conf" 2>/dev/null; then
		check_ok "sysconfig/nftables.conf include /etc/nftables.conf"
	else
		check_fail "sysconfig/nftables.conf 未指向 /etc/nftables.conf（Fedora nftables.service 读这里）"
	fi

	# rootfs-resize
	if [ -x "${ROOTFS}/etc/local.d/10-rootfs-resize.start" ]; then
		check_ok "local.d rootfs-resize 可执行"
	else
		check_fail "local.d rootfs-resize 不可执行"
	fi

	# SSH 密码登录（用 enable-ssh-password.sh 改过的 sshd_config）
	if grep -qE '^[[:space:]]*PasswordAuthentication[[:space:]]+yes' \
		"${ROOTFS}/etc/ssh/sshd_config" 2>/dev/null && \
	   grep -qE '^[[:space:]]*PermitRootLogin[[:space:]]+yes' \
		"${ROOTFS}/etc/ssh/sshd_config" 2>/dev/null; then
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