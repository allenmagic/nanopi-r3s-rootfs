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

	# @core 安装后可能覆盖仓库配置；确保可用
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

	# systemd-resolved 禁用（路由器用 dnsmasq 做 DNS/DHCP）
	if [ -f "${ROOTFS}/etc/systemd/resolved.conf" ]; then
		sed -i 's/^#DNSStubListener=.*/DNSStubListener=no/' \
			"${ROOTFS}/etc/systemd/resolved.conf"
	fi
	# 确保 /etc/resolv.conf 不被 resolved 接管
	if [ -L "${ROOTFS}/etc/resolv.conf" ]; then
		rm -f "${ROOTFS}/etc/resolv.conf"
	fi
	if [ ! -f "${ROOTFS}/etc/resolv.conf" ]; then
		echo 'nameserver 127.0.0.1' > "${ROOTFS}/etc/resolv.conf"
	fi

	# nftables：确保主配置文件指向 overlay 部署的 nftables.nft
	if [ -f "${ROOTFS}/etc/nftables.nft" ]; then
		printf 'include "/etc/nftables.nft"\n' > "${ROOTFS}/etc/nftables.conf"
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
	cat > "${ROOTFS}/etc/systemd/network/20-lan.network" <<EOF
[Match]
Name=${LAN_IFACE:-eth1}

[Network]
Address=${LAN_IP:-192.168.8.1}/${LAN_CIDR:-24}
DHCPServer=yes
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
	# systemd-resolved 不需要（路由器用 dnsmasq）
	if [ -L "${ROOTFS}/etc/systemd/system/multi-user.target.wants/systemd-resolved.service" ]; then
		rm -f "${ROOTFS}/etc/systemd/system/multi-user.target.wants/systemd-resolved.service"
	fi
	if infra_is_singbox || infra_is_l3; then
		for _s_ in ${SERVICES_SINGBOX}; do
			init_enable "${_s_}"
		done
	fi
}

# ---------- check ----------

adapter_check() {
	if is_dry_run; then
		log "[dry-run] Fedora check"
		return 0
	fi

	checks_common

	for _b_ in bash sshd chronyd dnsmasq nft ip \
		network-watchdog dhclient lan-mac rootfs-resize \
		wan-mgmt growpart resize2fs systemd-run; do
		check_bin "${_b_}"
	done
	# sing-box/l3 用内建 tailscale endpoint；yunshu 不需要 tailscale
	if ! infra_uses_singbox_stack && ! infra_is_yunshu; then check_bin tailscaled; fi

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

	# systemd-resolved 不应启用
	if init_is_enabled systemd-resolved; then
		check_fail "systemd-resolved 不应启用（dnsmasq 接管 DNS）"
	else
		check_ok "systemd-resolved 未启用"
	fi

	# 核心服务检查
	for _s_ in $(services_base_for_infra); do
		if init_is_enabled "${_s_}"; then check_ok "${_s_}"; else check_fail "${_s_} 未启用"; fi
	done

	# cloudflared 检查
	if infra_uses_singbox_stack; then
		if init_is_enabled cloudflared; then
			check_fail "sing-box/l3 模式不应启用独立 cloudflared"
		else
			check_ok "cloudflared 未启用（由 cf-in 接管）"
		fi
	elif infra_is_yunshu; then
		if init_is_enabled cloudflared; then
			check_fail "yunshu 模式不应启用 cloudflared"
		else
			check_ok "cloudflared 未启用（yunshu 不使用）"
		fi
	else
		check_bin cloudflared
	fi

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

	# resolv.conf 检查（不应被 systemd-resolved 接管为 stub symlink）
	if [ -f "${ROOTFS}/etc/resolv.conf" ] && [ ! -L "${ROOTFS}/etc/resolv.conf" ]; then
		check_ok "resolv.conf 是普通文件"
	else
		check_fail "resolv.conf 被接管为 symlink（检查 systemd-resolved）"
	fi

	# nftables
	if grep -q 'include "/etc/nftables.nft"' "${ROOTFS}/etc/nftables.conf" 2>/dev/null; then
		check_ok "nftables.conf include /etc/nftables.nft"
	else
		check_fail "nftables.conf 未指向 /etc/nftables.nft"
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

	# sing-box 模式额外检查
	case ",${INFRA}," in
		*",sing-box,"*)
			check_bin sing-box
			check_bin yunshu-domain
			check_file /etc/sing-box/config.json
			check_file /etc/sing-box/api.secret
			check_file /etc/sing-box/rules/yunshu-domains.srs
			check_file /etc/sing-box/rules/yunshu-domains.txt
			check_file /etc/sing-box/rules/bypass-cidrs.json

			if [ -f "${ROOTFS}/etc/sing-box/api.secret" ]; then
				_mode_=$(stat -c '%a' "${ROOTFS}/etc/sing-box/api.secret" 2>/dev/null)
				if [ "${_mode_}" = "600" ]; then
					check_ok "api.secret 0600"
				else
					check_fail "api.secret 权限不是 600 (${_mode_})"
				fi
			fi
			if grep -q '__SINGBOX_API_SECRET__' "${ROOTFS}/etc/sing-box/config.json" 2>/dev/null; then
				check_fail "sing-box API Secret 占位符未替换"
			else
				check_ok "sing-box API Secret 已替换"
			fi
			if grep -q '^port=0' "${ROOTFS}/etc/dnsmasq.d/99-disable-dns-server.conf" 2>/dev/null; then
				check_ok "dnsmasq port=0"
			else
				check_fail "dnsmasq 未关闭 DNS（port=0）"
			fi
			if grep -q '"interface_name": "singtun0"' "${ROOTFS}/etc/sing-box/config.json" 2>/dev/null; then
				check_ok "sing-box TUN = singtun0"
			else
				check_fail "sing-box TUN 未使用 singtun0"
			fi
			if grep -q "\"hostname\": \"${HOSTNAME_VAL}\"" "${ROOTFS}/etc/sing-box/config.json" 2>/dev/null; then
				check_ok "sing-box hostname = ${HOSTNAME_VAL}"
			else
				check_fail "sing-box hostname 与 HOSTNAME_VAL 不一致"
			fi
			if in_root sing-box check -c /etc/sing-box/config.json >/dev/null 2>&1; then
				check_ok "sing-box check"
			else
				check_fail "sing-box check 失败"
			fi
			if init_is_enabled sing-box; then check_ok "sing-box"; else check_fail "sing-box 未启用"; fi
			;;
	esac

	check_summary
}