#!/bin/sh
# distros/chimera/adapter.sh —— Chimera Linux (dinit/ifupdown-ng) 适配器
#
# Chimera 的 bootstrap（chimera-linux-aarch64-ROOTFS-<date>-bootstrap.tar.gz）
# 只有 base-bootstrap world + /etc/apk/keys + 空 fstab，没有 /etc/apk/repositories、
# /etc/shadow、/etc/hostname、/etc/ssh 等。流程：
#   bootstrap 解压 → 写 /etc/apk/repositories → chroot apk update/add
#   → overlay → scripts → setup_system → ifupdown-ng → dinit boot.d 链接。
#
# dinit（dinit-chimera）要点：
#   - boot 服务 waits-for.d /etc/dinit.d/boot.d，build 期建软链即「启用」
#   - /etc/rc.local 由 local.target 原生执行（sysctl.d 由 early-sysctl 读，
#     modules-load.d 由 early-modules 读，二者都支持 "-" 前缀，不能去掉）
#   - machine-id 不预置：early-machine-id 首次启动生成并落盘
#   - 包内 /usr/lib/dinit.d/dnsmasq 带 --enable-dbus，overlay 在 /etc/dinit.d/
#     提供同名服务覆盖（去掉 dbus）
#   - 串口 getty 走 agetty-service@ttyS2 模板（agetty-serial 自动探测，
#     波特率/终端由 /etc/default/agetty-ttyS2 覆盖）

ROOT_PASSWORD="${ROOT_PASSWORD:-}"
HOSTNAME_VAL="${HOSTNAME_VAL:-nanopi-r3s-chimera}"
SERIAL_DEV="${SERIAL_DEV:-ttyS2}"
SERIAL_BAUD="${SERIAL_BAUD:-1500000}"

CHIMERA_LIVE_URL="${CHIMERA_LIVE_URL:-https://repo.chimera-linux.org/live/latest}"
CHIMERA_REPO="${CHIMERA_REPO:-https://repo.chimera-linux.org/current}"

# ---------- bootstrap ----------

adapter_bootstrap() {
	if is_dry_run; then
		log "[dry-run] bootstrap: ${CHIMERA_LIVE_URL}/chimera-linux-${ARCH}-ROOTFS-*-bootstrap.tar.gz -> ${ROOTFS}"
		log "[dry-run] apk 仓库: ${CHIMERA_REPO}/main + ${CHIMERA_REPO}/user"
		return 0
	fi

	case "${ROOTFS}" in
		""|"/"|"${KIT_ROOT}") die "拒绝危险的 ROOTFS 路径: ${ROOTFS}" ;;
	esac
	command -v curl >/dev/null 2>&1 || die "缺少 curl"
	_cache_="${BUILD_BASE}/${DISTRO}/cache"
	mkdir -p "${_cache_}" "${ROOTFS}"

	# 1) 从 live/latest 目录索引找最新的 bootstrap（无固定 URL 清单）
	_idx_="${_cache_}/latest-index.html"
	curl -fsSL --connect-timeout 20 --retry 3 --retry-delay 2 --retry-all-errors \
		"${CHIMERA_LIVE_URL}/" -o "${_idx_}" || die "获取 Chimera live/latest 索引失败"
	_file_=$(grep -oE "chimera-linux-${ARCH}-ROOTFS-[0-9]+-bootstrap\.tar\.gz" "${_idx_}" \
		| sort -V | tail -n1)
	[ -n "${_file_}" ] || die "索引中没有 ${ARCH} 的 ROOTFS bootstrap: ${CHIMERA_LIVE_URL}/"

	# 2) 下载（按文件名缓存）
	_tar_="${_cache_}/${_file_}"
	if [ ! -s "${_tar_}" ]; then
		log "下载 Chimera rootfs bootstrap: ${_file_}"
		curl -fsSL --connect-timeout 20 --retry 3 --retry-delay 2 --retry-all-errors \
			"${CHIMERA_LIVE_URL}/${_file_}" -o "${_tar_}.part" \
			|| { rm -f "${_tar_}.part"; die "下载 Chimera bootstrap 失败: ${_file_}"; }
		mv -f "${_tar_}.part" "${_tar_}"
	fi

	# 3) 可选 sha256 校验（索引存在则校验）
	_sums_="${_cache_}/sha256sums.txt"
	if curl -fsSL --connect-timeout 20 --retry 2 "${CHIMERA_LIVE_URL}/sha256sums.txt" -o "${_sums_}" 2>/dev/null; then
		_want_=$(awk -v f="${_file_}" '$2 == f { print $1; exit }' "${_sums_}")
		if [ -n "${_want_}" ]; then
			_got_=$(sha256sum "${_tar_}" | awk '{ print $1 }')
			[ "${_want_}" = "${_got_}" ] || die "Chimera bootstrap sha256 不匹配: ${_file_}"
		fi
	fi

	# 4) 解压
	log "解包 Chimera bootstrap (${ARCH}) -> ${ROOTFS}"
	rm -rf "${ROOTFS:?}"
	mkdir -p "${ROOTFS}"
	tar -xzf "${_tar_}" -C "${ROOTFS}" || die "解包 Chimera bootstrap 失败"
	[ -x "${ROOTFS}/usr/bin/apk" ] || die "bootstrap 缺少 apk: ${_file_}"

	# 5) 仓库：bootstrap 不带 /etc/apk/repositories，必须写（apk v3）
	mkdir -p "${ROOTFS}/etc/apk"
	{
		echo "${CHIMERA_REPO}/main"
		echo "${CHIMERA_REPO}/user"
	} > "${ROOTFS}/etc/apk/repositories"

	log "Chimera rootfs 就绪: ${ROOTFS} (${_file_})"
}

# ---------- packages ----------

adapter_install_packages() {
	[ -f "${DISTRO_DIR}/package.list" ] || return 0
	if is_dry_run; then
		log "[dry-run] apk update"
		pkglist_install "${DISTRO_DIR}/package.list"
		return 0
	fi
	# apk v3 索引是 ADB 二进制，需要先 update 建立本地索引缓存
	in_root apk update || die "apk update 失败"
	pkglist_install "${DISTRO_DIR}/package.list"
}

# ---------- scripts ----------

adapter_install_scripts() {
	install_runtime_scripts "${ROOTFS}" "${KIT_ROOT}/scripts"

	# Chimera 自带 sed 与 cloud-utils-growpart 的 /bin/growpart 不兼容
	# （运行报 "sed: extra characters at the end of g command"），
	# 改用仓库内纯 sfdisk 实现的 growpart；rootfs-resize 的 PATH 已优先 /usr/local/sbin
	if is_dry_run; then
		log "[dry-run] install growpart -> ${ROOTFS}/usr/local/sbin/growpart"
		return 0
	fi
	[ -f "${KIT_ROOT}/scripts/growpart.sh" ] || die "缺少 scripts/growpart.sh"
	install -m 0755 -D "${KIT_ROOT}/scripts/growpart.sh" \
		"${ROOTFS}/usr/local/sbin/growpart"
	log "  已安装: usr/local/sbin/growpart"
}

# ---------- system ----------

adapter_setup_system() {
	if is_dry_run; then
		log "[dry-run] Chimera 系统设置（root 密码/SSH/hostname/串口 getty/rc.local/dhcpcd/tmpfiles）"
		return 0
	fi

	# 清理杂项
	find "${ROOTFS}/etc" \( -name '*.md' -o -name '*.example' \) \
		-exec rm -f {} + 2>/dev/null || true

	# /etc/shadow：bootstrap 没有；shadow 包的 apk trigger 只建 users 组的影子条目，
	# root 条目可能仍缺失。不存在则 pwconv 生成，pwconv 失败则从 /etc/passwd 兜底生成。
	if [ ! -s "${ROOTFS}/etc/shadow" ]; then
		in_root pwconv >/dev/null 2>&1 || true
	fi
	if [ ! -s "${ROOTFS}/etc/shadow" ]; then
		awk -F: 'BEGIN { OFS = ":" }
			{ print $1, "!", $3, $4, $5, $6, "" }' "${ROOTFS}/etc/passwd" > "${ROOTFS}/etc/shadow"
	fi
	if ! grep -q '^root:' "${ROOTFS}/etc/shadow"; then
		awk -F: 'BEGIN { OFS = ":" }
			$1 == "root" { print $1, "!", $3, $4, $5, $6, "" }' "${ROOTFS}/etc/passwd" \
			>> "${ROOTFS}/etc/shadow"
	fi
	chmod 0640 "${ROOTFS}/etc/shadow"
	[ -f "${ROOTFS}/etc/gshadow" ] || {
		awk -F: 'BEGIN { OFS = ":" } { print $1, "!", $3, $4 }' "${ROOTFS}/etc/group" \
			> "${ROOTFS}/etc/gshadow"
		chmod 0640 "${ROOTFS}/etc/gshadow"
	}

	# root 密码 / 锁定
	if [ -n "${ROOT_PASSWORD}" ]; then
		printf 'root:%s\n' "${ROOT_PASSWORD}" | in_root chpasswd || die "chpasswd 失败"
	else
		sed -i 's|^root:[^:]*:|root:!:|' "${ROOTFS}/etc/shadow"
	fi

	# root shell -> /bin/bash；/etc/shells 由 base-shells 包在无 shells.d 时删除，
	# 这里确保存在且包含 bash
	sed -i '/^root:/ s|:[^:]*$|:/bin/bash|' "${ROOTFS}/etc/passwd"
	touch "${ROOTFS}/etc/shells"
	grep -qx '/bin/bash' "${ROOTFS}/etc/shells" || echo '/bin/bash' >> "${ROOTFS}/etc/shells"
	grep -qx '/bin/sh' "${ROOTFS}/etc/shells" || echo '/bin/sh' >> "${ROOTFS}/etc/shells"

	# hostname
	echo "${HOSTNAME_VAL}" > "${ROOTFS}/etc/hostname"
	grep -q "127.0.1.1[[:space:]]*${HOSTNAME_VAL}" "${ROOTFS}/etc/hosts" 2>/dev/null || \
		printf '127.0.1.1\t%s\n' "${HOSTNAME_VAL}" >> "${ROOTFS}/etc/hosts"

	# SSH：供应商 /usr/share/ssh/sshd_config 会 Include /etc/ssh/sshd_config，
	# 该文件默认不存在，先建空文件再复用 enable-ssh-password.sh 写入两行
	mkdir -p "${ROOTFS}/etc/ssh/sshd_config.d"
	[ -f "${ROOTFS}/etc/ssh/sshd_config" ] || : > "${ROOTFS}/etc/ssh/sshd_config"
	chmod 0600 "${ROOTFS}/etc/ssh/sshd_config"
	if [ -f "${KIT_ROOT}/scripts/enable-ssh-password.sh" ]; then
		install -m 0755 "${KIT_ROOT}/scripts/enable-ssh-password.sh" \
			"${ROOTFS}/tmp/enable-ssh-password.sh"
		in_root /bin/sh /tmp/enable-ssh-password.sh
		rm -f "${ROOTFS}/tmp/enable-ssh-password.sh"
	fi

	# 串口 getty：agetty-service@<tty> 模板；agetty-serial 会从 /proc/cmdline 自动探测
	# 波特率，/etc/default/agetty-<tty> 兜底覆盖（GETTY_BAUD/GETTY_TERM）
	mkdir -p "${ROOTFS}/etc/default"
	cat > "${ROOTFS}/etc/default/agetty-${SERIAL_DEV}" <<EOF
GETTY_BAUD=${SERIAL_BAUD}
GETTY_TERM=vt100
EOF

	# nftables：包不带 /etc/nftables.conf，服务固定加载该路径
	if [ -f "${ROOTFS}/etc/nftables.nft" ]; then
		printf 'include "/etc/nftables.nft"\n' > "${ROOTFS}/etc/nftables.conf"
	fi

	# resolv.conf：无条件覆盖为本地 dnsmasq。
	# 注意 boot 时 early-tmpfiles 会应用 /usr/lib/tmpfiles.d/resolv.conf 里的
	# "L+ /etc/resolv.conf -> ../run/resolvconf/resolv.conf" 把这里覆盖成软链；
	# 用同名 /etc/tmpfiles.d/resolv.conf（只保留 /run/resolvconf 目录，无 L+ 行）
	# 屏蔽，同时保证 resolvconf/openresolv 所需的目录存在。
	rm -f "${ROOTFS}/etc/resolv.conf"
	printf 'nameserver 127.0.0.1\n' > "${ROOTFS}/etc/resolv.conf"
	mkdir -p "${ROOTFS}/etc/tmpfiles.d"
	cat > "${ROOTFS}/etc/tmpfiles.d/resolv.conf" <<'EOF'
# 覆盖 /usr/lib/tmpfiles.d/resolv.conf：不把 /etc/resolv.conf 改成 -> ../run/resolvconf 软链
# （路由器 resolv.conf 固定指向本地 dnsmasq 127.0.0.1）
d /run/resolvconf 0755 root root -
EOF

	# dhcpcd（ifupdown-ng 的 dhcp executor 调起）：禁止覆写 resolv.conf / hostname
	if [ -f "${ROOTFS}/etc/dhcpcd.conf" ]; then
		grep -q '^nohook resolv\.conf' "${ROOTFS}/etc/dhcpcd.conf" || \
			printf '\nnohook resolv.conf\n' >> "${ROOTFS}/etc/dhcpcd.conf"
		grep -q '^nohook hostname' "${ROOTFS}/etc/dhcpcd.conf" || \
			printf 'nohook hostname\n' >> "${ROOTFS}/etc/dhcpcd.conf"
	fi

	# /etc/rc.local：dinit-chimera 的 local.target 原生执行。
	# sysctl.d 由 early-sysctl 原生读取（支持 "-" 前缀，不能像 systemd 那样去掉），
	# 这里只兜底 + 执行 local.d/*.start（rootfs-resize、LED、hw-tweak）
	cat > "${ROOTFS}/etc/rc.local" <<'EOF'
#!/bin/sh
# dinit-chimera local.target 执行本脚本（/etc/sysctl.d 由 early-sysctl 原生读取）
for f in /etc/sysctl.d/*.conf; do
    [ -f "$f" ] && sysctl -e -p "$f" >/dev/null 2>&1 || true
done
for f in /etc/local.d/*.start; do
    [ -x "$f" ] && "$f" || true
done
exit 0
EOF
	chmod 0755 "${ROOTFS}/etc/rc.local"

	# local.d 脚本设为可执行
	chmod +x "${ROOTFS}"/etc/local.d/*.start 2>/dev/null || true

	# locale：musl 内置 C.UTF-8
	mkdir -p "${ROOTFS}/etc/profile.d"
	printf 'export LANG=C.UTF-8\nexport LC_ALL=C.UTF-8\n' \
		> "${ROOTFS}/etc/profile.d/locale.sh"
	chmod 0644 "${ROOTFS}/etc/profile.d/locale.sh"

	# 不启用 dbus 服务（dnsmasq 被覆盖为无 dbus），清掉包自动建的 boot.d 链接
	rm -f "${ROOTFS}/usr/lib/dinit.d/boot.d/dbus-daemon"

	# Chimera 默认 sysctl（/usr/lib/sysctl.d/10-chimera*.conf）包含裁剪内核
	# 未启用的项（PERF_EVENTS / KEXEC / YAMA / core_uses_pid），early-sysctl
	# 遇到 unknown sysctl 会失败。按 Chimera 约定在 /etc/sysctl.d 提供同名覆盖，
	# 并保留 "-" 前缀：缺键静默跳过，内核具备该特性时仍会生效。
	mkdir -p "${ROOTFS}/etc/sysctl.d"
	cat > "${ROOTFS}/etc/sysctl.d/10-chimera.conf" <<'EOF'
# 覆盖 /usr/lib/sysctl.d/10-chimera.conf（裁剪内核兼容）
-kernel.core_uses_pid=1
fs.protected_hardlinks=1
fs.protected_symlinks=1
kernel.kptr_restrict=1
-kernel.perf_event_paranoid=2
vm.max_map_count=1048576
EOF
	cat > "${ROOTFS}/etc/sysctl.d/10-chimera-user.conf" <<'EOF'
# 覆盖 /usr/lib/sysctl.d/10-chimera-user.conf（裁剪内核兼容）
kernel.dmesg_restrict=1
-kernel.kexec_load_disabled=1
-kernel.yama.ptrace_scope=1
EOF

	# 裁剪内核未启用 CONFIG_BINFMT_MISC，dinit-chimera 的 early-binfmt 会失败；
	# 给其脚本补一个能力检查：内核不支持 binfmt_misc 时安静成功。
	_binfmt_sh_="${ROOTFS}/usr/lib/dinit.d/early/scripts/binfmt.sh"
	if [ -f "${_binfmt_sh_}" ] && ! grep -q 'binfmt_misc /proc/filesystems' "${_binfmt_sh_}"; then
		sed -i '/^exec .*\/helpers\/binfmt$/i\
# 裁剪内核未启用 BINFMT_MISC 时安静跳过\
if ! grep -q binfmt_misc /proc/filesystems 2>/dev/null; then\
    exit 0\
fi' "${_binfmt_sh_}"
	fi

	log "Chimera 系统设置完成"
}

# ---------- network ----------

adapter_configure_network() {
	_env_="${NETWORK_ENV:-${KIT_ROOT}/network.env}"
	# shellcheck disable=SC1090
	[ -f "${_env_}" ] && . "${_env_}"
	if is_dry_run; then
		log "[dry-run] ifupdown-ng: ${WAN_IFACE:-eth0} dhcp / ${LAN_IFACE:-eth1} ${LAN_IP:-192.168.8.1}"
		return 0
	fi

	mkdir -p "${ROOTFS}/etc/network"
	cat > "${ROOTFS}/etc/network/interfaces" <<EOF
auto lo
iface lo inet loopback

auto ${WAN_IFACE:-eth0}
iface ${WAN_IFACE:-eth0} inet dhcp

auto ${LAN_IFACE:-eth1}
iface ${LAN_IFACE:-eth1} inet static
    pre-up /usr/local/bin/lan-mac
    address ${LAN_IP:-192.168.8.1}
    netmask ${LAN_NETMASK:-255.255.255.0}
EOF
	log "网络配置写入 /etc/network/interfaces"
}

# ---------- services ----------

adapter_enable_services() {
	for _s_ in $(services_base_for_infra); do
		init_enable "${_s_}"
	done
	# 串口 getty 模板服务（显式启用，不依赖 nyagetty-dinit-links 的 agetty 自动扫描）
	init_enable "agetty-service@${SERIAL_DEV}"
}

# ---------- check ----------

adapter_check() {
	if is_dry_run; then
		log "[dry-run] Chimera check"
		return 0
	fi

	checks_common
	# 内核未开 FW_LOADER_COMPRESS：必须是未压缩 .fw
	check_file /lib/firmware/rtl_nic/rtl8168h-2.fw

	for _b_ in bash sshd chronyd dnsmasq nft ip ping dhcpcd ifup ifdown \
		network-watchdog lan-mac rootfs-resize wan-mgmt \
		sfdisk resize2fs partx blockdev findmnt lsblk logger; do
		check_bin "${_b_}"
	done
	if [ -x "${ROOTFS}/usr/local/sbin/growpart" ]; then
		check_ok "growpart"
	else
		check_fail "usr/local/sbin/growpart 缺失或不可执行"
	fi
	check_file /etc/sysctl.d/10-chimera.conf
	check_file /etc/sysctl.d/10-chimera-user.conf
	if grep -q 'binfmt_misc /proc/filesystems' \
			"${ROOTFS}/usr/lib/dinit.d/early/scripts/binfmt.sh" 2>/dev/null; then
		check_ok "early-binfmt 兼容无 binfmt_misc 裁剪内核"
	else
		check_fail "early-binfmt 未兼容无 binfmt_misc 内核"
	fi

	# locale
	if grep -q 'LANG=C.UTF-8' "${ROOTFS}/etc/profile.d/locale.sh" 2>/dev/null; then
		check_ok "locale C.UTF-8"
	else
		check_fail "locale 未设置 C.UTF-8"
	fi

	# dnsmasq 覆盖服务去掉 dbus（忽略注释行）
	if grep -v '^[[:space:]]*#' "${ROOTFS}/etc/dinit.d/dnsmasq" 2>/dev/null \
			| grep -q -- '--enable-dbus'; then
		check_fail "dnsmasq dinit 服务仍启用 dbus"
	else
		check_ok "dnsmasq dinit 服务无 dbus"
	fi

	# nftables 主配置
	if grep -q 'include "/etc/nftables.nft"' "${ROOTFS}/etc/nftables.conf" 2>/dev/null; then
		check_ok "nftables 加载 /etc/nftables.nft"
	else
		check_fail "nftables 未指向 /etc/nftables.nft"
	fi

	# resolv.conf 普通文件 + 指向本地 dnsmasq；tmpfiles 覆盖存在
	if [ -f "${ROOTFS}/etc/resolv.conf" ] && [ ! -L "${ROOTFS}/etc/resolv.conf" ]; then
		check_ok "resolv.conf 是普通文件"
	else
		check_fail "resolv.conf 不是普通文件"
	fi
	if grep -q '^nameserver 127\.0\.0\.1' "${ROOTFS}/etc/resolv.conf" 2>/dev/null && \
	   ! grep -q '127\.0\.0\.53' "${ROOTFS}/etc/resolv.conf" 2>/dev/null; then
		check_ok "resolv.conf 指向本地 dnsmasq (127.0.0.1)"
	else
		check_fail "resolv.conf 未指向本地 dnsmasq"
	fi
	if [ -f "${ROOTFS}/etc/tmpfiles.d/resolv.conf" ]; then
		check_ok "tmpfiles.d/resolv.conf 覆盖存在"
	else
		check_fail "tmpfiles.d/resolv.conf 覆盖缺失（开机会把 resolv.conf 改成软链）"
	fi
	if grep -q '^nohook resolv\.conf' "${ROOTFS}/etc/dhcpcd.conf" 2>/dev/null; then
		check_ok "dhcpcd nohook resolv.conf"
	else
		check_fail "dhcpcd 未配置 nohook resolv.conf"
	fi

	# rc.local + local.d
	if [ -x "${ROOTFS}/etc/rc.local" ]; then
		check_ok "rc.local 可执行"
	else
		check_fail "rc.local 不可执行"
	fi
	if [ -x "${ROOTFS}/etc/local.d/10-rootfs-resize.start" ]; then
		check_ok "local.d rootfs-resize 可执行"
	else
		check_fail "local.d rootfs-resize 不可执行"
	fi

	# 串口 getty 配置
	if [ -f "${ROOTFS}/etc/default/agetty-${SERIAL_DEV}" ]; then
		check_ok "agetty-${SERIAL_DEV} 配置"
	else
		check_fail "agetty-${SERIAL_DEV} 配置缺失"
	fi

	# SSH 密码登录（/etc/ssh/sshd_config 由 enable-ssh-password.sh 写入）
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

	# 服务启用（dinit boot.d 链接）
	for _s_ in $(services_base_for_infra); do
		if init_is_enabled "${_s_}"; then check_ok "${_s_}"; else check_fail "${_s_} 未启用"; fi
	done
	if init_is_enabled "agetty-service@${SERIAL_DEV}"; then
		check_ok "agetty-service@${SERIAL_DEV}"
	else
		check_fail "agetty-service@${SERIAL_DEV} 未启用"
	fi

	# yunshu 模式检查
	if infra_is_yunshu; then
		check_bin sing-box
		check_bin yunshu-domain
		check_file /etc/sing-box/config.json
		check_file /etc/yunshu/yunshu-domains.txt
		check_file /etc/yunshu/dinit-start.sh
		if init_is_enabled sing-box; then check_ok "sing-box"; else check_fail "sing-box 未启用"; fi
		if init_is_enabled yunshu; then check_ok "yunshu"; else check_fail "yunshu 未启用"; fi
	fi

	check_summary
}
