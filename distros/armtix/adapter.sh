#!/bin/sh
# distros/armtix/adapter.sh —— ARMtix (Artix Linux ARM64 / OpenRC) 适配器
#
# ARMtix 没有现成的 rootfs 压缩包，也没有 systemd 依赖的官方容器镜像；
# 引导走 Arch 系标准做法：在 aarch64 主机上用 pacstrap + 自定义 pacman.conf
# （distros/armtix/pacman.conf，system/world/galaxy 三个仓库）安装基础包。
#
# 关键点：
#   - pacstrap -P 把 -C 指定的 pacman.conf 复制进目标 /etc/pacman.conf，
#     后续 pm_install（in_root pacman -S）直接用同一份仓库配置；
#   - esysusers / etmpfiles 必须与 filesystem 同一事务最先装：其他包的
#     alpm hook 会在 chroot 里调用它们建用户/目录；
#   - Artix 的 openrc 二进制全部在 /usr/bin（无 /sbin/openrc），
#     PID 1 是 /usr/bin/openrc-init，需要 `init` 符号链接；
#   - 无 busybox：pgrep（procps-ng）替代 pidof，logger 由 util-linux 提供；
#   - 串口控制台沿用 openrc 的 agetty 模板（RC_SVCNAME 带端口），
#     无头设备移除 tty1-6 的 runlevel 链接。

ROOT_PASSWORD="${ROOT_PASSWORD:-}"
HOSTNAME_VAL="${HOSTNAME_VAL:-nanopi-r3s-armtix}"
SERIAL_DEV="${SERIAL_DEV:-ttyS2}"
SERIAL_BAUD="${SERIAL_BAUD:-1500000}"
TIMEZONE="${TIMEZONE:-Asia/Shanghai}"

# ---------- bootstrap ----------

adapter_bootstrap() {
	if is_dry_run; then
		log "[dry-run] pacstrap (ARMtix aarch64): filesystem glibc bash coreutils pacman artix-keyring ca-certificates esysusers etmpfiles openrc -> ${ROOTFS}"
		log "[dry-run] pacman 仓库: https://repo.armtixlinux.org/{system,world,galaxy}/os/aarch64"
		return 0
	fi

	case "${ROOTFS}" in
		""|"/"|"${KIT_ROOT}") die "拒绝危险的 ROOTFS 路径: ${ROOTFS}" ;;
	esac
	command -v pacstrap >/dev/null 2>&1 || \
		die "缺少 pacstrap（安装 arch-install-scripts）"
	command -v pacman >/dev/null 2>&1 || \
		die "缺少 pacman（安装 pacman-package-manager）"
	_host_=$(uname -m)
	case "${_host_}" in
		aarch64|arm64) : ;;
		*) die "ARMtix 适配器需要在 aarch64 主机上构建（当前 ${_host_}）" ;;
	esac

	# 下载阶段需要可用的 DNS：pacstrap 本身不做 resolv.conf 处理
	rm -rf "${ROOTFS:?}"
	mkdir -p "${ROOTFS}/etc"
	[ -s /etc/resolv.conf ] && cp -f /etc/resolv.conf "${ROOTFS}/etc/resolv.conf" || true

	log "pacstrap 引导 ARMtix 基础系统 -> ${ROOTFS}"
	# -C 自定义仓库配置；-M 不复制宿主 mirrorlist；-G 不复制宿主 keyring
	# （SigLevel=Never，不需要）；-P 把 -C 的配置复制到目标 /etc/pacman.conf
	pacstrap -C "${DISTRO_DIR}/pacman.conf" -M -G -P "${ROOTFS}" \
		filesystem glibc bash coreutils pacman artix-keyring ca-certificates \
		esysusers etmpfiles openrc \
		|| die "pacstrap 失败"
	[ -x "${ROOTFS}/usr/bin/pacman" ] || die "pacstrap 后缺少 pacman（引导异常）"

	# pacman 首次运行可能在目标内重写 resolv.conf，这里兜底再复制一次
	[ -s /etc/resolv.conf ] && cp -f /etc/resolv.conf "${ROOTFS}/etc/resolv.conf" || true

	# openrc-init 作为 PID 1（Artix 没有 /usr/sbin/init）
	ln -sfn openrc-init "${ROOTFS}/usr/bin/init"

	log "ARMtix rootfs 引导完成: ${ROOTFS}"
}

# ---------- packages ----------
# 默认实现（pkglist_install）即可：base / base-net / yunshu 三个段
# 全部走 pm_install（in_root pacman -S --needed），dl/fw 走宿主侧安装。

# ---------- scripts ----------

adapter_install_scripts() {
	install_runtime_scripts "${ROOTFS}" "${KIT_ROOT}/scripts"

	# rootfs-resize.sh 把 /usr/local/sbin 加进 PATH 后调用裸命令 growpart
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
		log "[dry-run] ARMtix 系统设置（root/SSH/hostname/sysctl/nftables/dnsmasq/chrony/串口 getty）"
		return 0
	fi

	# base/sysctl.d 用 systemd-sysctl 的 "-" 前缀（键不存在静默跳过）；
	# OpenRC 的 sysctl 服务不认，剥掉行首前缀
	sed -i 's/^[[:space:]]*-//' "${ROOTFS}"/etc/sysctl.d/*.conf 2>/dev/null || true
	chmod +x "${ROOTFS}"/etc/local.d/*.start 2>/dev/null || true
	find "${ROOTFS}/etc" \( -name '*.md' -o -name '*.example' \) \
		-exec rm -f {} + 2>/dev/null || true

	# /etc/shadow / gshadow：shadow 包的 alpm hook 通常已生成，缺失时兜底
	if [ ! -s "${ROOTFS}/etc/shadow" ]; then
		in_root pwconv >/dev/null 2>&1 || true
	fi
	if [ ! -s "${ROOTFS}/etc/shadow" ]; then
		awk -F: 'BEGIN { OFS = ":" }
			{ print $1, "!", $3, $4, $5, $6, "" }' "${ROOTFS}/etc/passwd" \
			> "${ROOTFS}/etc/shadow"
	fi
	chmod 0640 "${ROOTFS}/etc/shadow"
	if [ ! -s "${ROOTFS}/etc/gshadow" ]; then
		awk -F: 'BEGIN { OFS = ":" } { print $1, "!", $3, $4 }' \
			"${ROOTFS}/etc/group" > "${ROOTFS}/etc/gshadow"
	fi
	chmod 0640 "${ROOTFS}/etc/gshadow"

	# root 密码 / 锁定
	if [ -n "${ROOT_PASSWORD}" ]; then
		printf 'root:%s\n' "${ROOT_PASSWORD}" | in_root chpasswd || die "chpasswd 失败"
	else
		sed -i 's|^root:[^:]*:|root:!:|' "${ROOTFS}/etc/shadow"
	fi

	# root shell（filesystem 包已指向 /usr/bin/bash，usrmerge 下即 /bin/bash）
	touch "${ROOTFS}/etc/shells"
	grep -qx '/bin/bash' "${ROOTFS}/etc/shells" || echo '/bin/bash' >> "${ROOTFS}/etc/shells"
	grep -qx '/bin/sh'   "${ROOTFS}/etc/shells" || echo '/bin/sh'   >> "${ROOTFS}/etc/shells"

	# SSH 允许密码登录（openssh 自带的 sshd_config 顶部 Include 了
	# sshd_config.d/*.conf，enable-ssh-password.sh 直接写主配置即可）
	/bin/sh "${KIT_ROOT}/scripts/enable-ssh-password.sh" "${ROOTFS}"

	# hostname
	echo "${HOSTNAME_VAL}" > "${ROOTFS}/etc/hostname"
	if [ ! -f "${ROOTFS}/etc/hosts" ]; then
		cat > "${ROOTFS}/etc/hosts" <<EOF
127.0.0.1       localhost
127.0.1.1       ${HOSTNAME_VAL}
::1             localhost ip6-localhost ip6-loopback
EOF
	else
		grep -q "127.0.1.1[[:space:]]*${HOSTNAME_VAL}" "${ROOTFS}/etc/hosts" 2>/dev/null || \
			printf '127.0.1.1\t%s\n' "${HOSTNAME_VAL}" >> "${ROOTFS}/etc/hosts"
	fi
	# 覆盖 openrc 包的默认值（hostname="localhost"）
	printf 'hostname="%s"\n' "${HOSTNAME_VAL}" > "${ROOTFS}/etc/conf.d/hostname"

	# 时区
	ln -sfn "/usr/share/zoneinfo/${TIMEZONE}" "${ROOTFS}/etc/localtime"
	printf '%s\n' "${TIMEZONE}" > "${ROOTFS}/etc/timezone"

	# locale：glibc 内置 C.UTF-8
	mkdir -p "${ROOTFS}/etc/profile.d"
	printf 'export LANG=C.UTF-8\nexport LC_ALL=C.UTF-8\n' \
		> "${ROOTFS}/etc/profile.d/locale.sh"
	chmod 0644 "${ROOTFS}/etc/profile.d/locale.sh"

	# rc_logger 会常驻一个 rc.log 写进程；SD 卡不做日志落盘
	sed -i 's/^rc_logger=.*/rc_logger="NO"/' "${ROOTFS}/etc/rc.conf"
	grep -q '^rc_logger=' "${ROOTFS}/etc/rc.conf" || \
		echo 'rc_logger="NO"' >> "${ROOTFS}/etc/rc.conf"

	# 保留上次 dmesg（排障用）；日志本身在 /var/log（tmpfs 之外，重启保留）
	sed -i 's/^#previous_dmesg=no/previous_dmesg=yes/' \
		"${ROOTFS}/etc/conf.d/bootmisc" 2>/dev/null || true
	mkdir -p "${ROOTFS}/var/log"
	touch "${ROOTFS}/var/log/btmp"
	chmod 0600 "${ROOTFS}/var/log/btmp"

	# nftables：Artix 默认 NFTABLES_SAVE 指向 /var/lib/nftables/rules-save，
	# 且 stop 时回写；路由器规则是仓库里的 /etc/nftables.nft（只读加载）
	cat > "${ROOTFS}/etc/conf.d/nftables" <<'EOF'
NFTABLES_SAVE="/etc/nftables.nft"
SAVE_OPTIONS="-n"
SAVE_ON_STOP="no"
EOF

	# dnsmasq：Artix 默认带 --enable-dbus（需要 dbus）；路由器不用 dbus
	cat > "${ROOTFS}/etc/conf.d/dnsmasq" <<'EOF'
DNSMASQ_OPTS="--user=dnsmasq --group=dnsmasq"
EOF
	# bootmisc 每次启动都会以 root 重建 /var/lib/misc；dnsmasq 的租约文件
	# 写在这里，必须预建并改属主，否则首次写租约即失败
	mkdir -p "${ROOTFS}/var/lib/misc"
	in_root chown dnsmasq:dnsmasq /var/lib/misc || \
		warn "无法把 /var/lib/misc 改属 dnsmasq（dnsmasq 用户可能尚不存在）"

	# chrony：服务 pidfile 在 /run/chrony，包内 tmpfiles 只覆盖 /var/lib/chrony
	mkdir -p "${ROOTFS}/etc/tmpfiles.d"
	cat > "${ROOTFS}/etc/tmpfiles.d/chrony-run.conf" <<'EOF'
d /run/chrony 0755 chrony chrony -
EOF

	# resolv.conf：无条件指向本地 dnsmasq（dhcpcd 侧用 nohook 防止覆写）
	rm -f "${ROOTFS}/etc/resolv.conf"
	printf 'nameserver 127.0.0.1\n' > "${ROOTFS}/etc/resolv.conf"

	# dhcpcd：不覆写 resolv.conf / hostname
	if [ -f "${ROOTFS}/etc/dhcpcd.conf" ]; then
		grep -q '^nohook resolv\.conf' "${ROOTFS}/etc/dhcpcd.conf" || \
			printf '\nnohook resolv.conf\n' >> "${ROOTFS}/etc/dhcpcd.conf"
		grep -q '^nohook hostname' "${ROOTFS}/etc/dhcpcd.conf" || \
			printf 'nohook hostname\n' >> "${ROOTFS}/etc/dhcpcd.conf"
	fi

	# 串口控制台：/etc/securetty 需放行 ttyS2（root 才能登录）
	grep -qx "${SERIAL_DEV}" "${ROOTFS}/etc/securetty" 2>/dev/null || \
		printf '%s\n' "${SERIAL_DEV}" >> "${ROOTFS}/etc/securetty"

	log "ARMtix 系统设置完成"
}

# ---------- network ----------

adapter_configure_network() {
	_env_="${NETWORK_ENV:-${KIT_ROOT}/network.env}"
	# shellcheck disable=SC1090
	[ -f "${_env_}" ] && . "${_env_}"
	if is_dry_run; then
		log "[dry-run] netifrc: ${WAN_IFACE:-eth0} dhcp / ${LAN_IFACE:-eth1} ${LAN_IP:-192.168.8.1}"
		return 0
	fi

	# 只用 dhcpcd（Artix 的 netifrc 默认模块）；不写 udhcpc_* 变量
	cat > "${ROOTFS}/etc/conf.d/net" <<EOF
config_${WAN_IFACE:-eth0}="dhcp"
config_${LAN_IFACE:-eth1}="${LAN_IP:-192.168.8.1}/${LAN_CIDR:-24}"
modules="!plug"

preup() {
    [ "\${IFACE}" = "${LAN_IFACE:-eth1}" ] || return 0
    LAN_IFACE="\${IFACE}" /usr/local/bin/lan-mac
    return 0
}
EOF

	# netifrc 用 net.lo 模板服务实例化各接口
	ln -sfn net.lo "${ROOTFS}/etc/init.d/net.${WAN_IFACE:-eth0}"
	ln -sfn net.lo "${ROOTFS}/etc/init.d/net.${LAN_IFACE:-eth1}"
	# dnsmasq 只依赖 LAN 接口（WAN 拿不到 DHCP 时 dnsmasq 也要能起）
	sed -i "s/need localmount net$/need localmount net.${LAN_IFACE:-eth1}/" \
		"${ROOTFS}/etc/init.d/dnsmasq" 2>/dev/null || true

	log "ARMtix 网络配置完成（netifrc + dhcpcd）"
}

# ---------- services ----------

adapter_enable_services() {
	_env_="${NETWORK_ENV:-${KIT_ROOT}/network.env}"
	# shellcheck disable=SC1090
	[ -f "${_env_}" ] && . "${_env_}"

	# 串口 getty 模板：先建符号链接与 conf.d，rc-update 才能识别服务
	if ! is_dry_run; then
		ln -sfn agetty "${ROOTFS}/etc/init.d/agetty.${SERIAL_DEV}"
		cat > "${ROOTFS}/etc/conf.d/agetty.${SERIAL_DEV}" <<EOF
quiet="yes"
baud="${SERIAL_BAUD}"
term_type="vt100"
agetty_options="-L"
EOF
	fi

	for _pair_ in "sysctl boot" "bootmisc boot" "hostname boot" \
	               "cgroups sysinit" "modules boot" "net.lo boot" \
	               "net.${WAN_IFACE:-eth0} default" \
	               "net.${LAN_IFACE:-eth1} default" \
	               "local default" "nftables default" "dnsmasq default" \
	               "sshd default" "chrony default" \
	               "network-watchdog default" "wan-mgmt default"; do
		_svc_=${_pair_% *}
		_rl_=${_pair_#* }
		init_enable "${_svc_}" "${_rl_}"
	done
	# base 与 yunshu 都由 sing-box 统一接管 Tailscale / Cloudflare Tunnel
	init_enable sing-box default
	if infra_is_yunshu; then
		init_enable yunshu default
	fi
	init_enable "agetty.${SERIAL_DEV}" default

	is_dry_run && return 0

	# 无头设备：tty1-6 不存在，agetty 会无限 respawn 刷日志、空耗 CPU
	for _rl_ in boot sysinit default; do
		for _t_ in 1 2 3 4 5 6; do
			rm -f "${ROOTFS}/etc/runlevels/${_rl_}/agetty.tty${_t_}"
		done
	done
	# 键盘/终端编码服务对无头设备无意义
	rm -f "${ROOTFS}/etc/runlevels/boot/keymaps" \
	      "${ROOTFS}/etc/runlevels/boot/save-keymaps" \
	      "${ROOTFS}/etc/runlevels/boot/termencoding" \
	      "${ROOTFS}/etc/runlevels/boot/save-termencoding" 2>/dev/null || true
	# 纯 aarch64 目标不需要 binfmt_misc
	rm -f "${ROOTFS}/etc/runlevels/boot/binfmt" \
	      "${ROOTFS}/etc/runlevels/sysinit/binfmt" 2>/dev/null || true

	log "ARMtix 服务启用完成"
}

# ---------- check ----------

adapter_check() {
	if is_dry_run; then
		log "[dry-run] ARMtix check"
		return 0
	fi

	checks_common

	for _b_ in init bash sshd dnsmasq nft ip ping chronyd dhcpcd \
	            logger pgrep resize2fs findmnt lsblk agetty \
	            network-watchdog lan-mac rootfs-resize wan-mgmt \
	            sing-box modules-load sfdisk partx blockdev; do
		check_bin "${_b_}"
	done
	if [ -x "${ROOTFS}/usr/local/sbin/growpart" ]; then
		check_ok "growpart"
	else
		check_fail "usr/local/sbin/growpart 缺失或不可执行"
	fi

	check_file /lib/firmware/rtl_nic/rtl8168h-2.fw
	check_file /etc/conf.d/net
	check_file /etc/conf.d/agetty.${SERIAL_DEV}
	check_file /etc/local.d/10-rootfs-resize.start
	check_file /etc/ssl/certs/ca-certificates.crt
	check_file /var/log/btmp
	check_file /etc/pam.d/login
	check_file /etc/tmpfiles.d/chrony-run.conf
	check_file /etc/nftables.nft
	check_file /etc/sing-box/config.json

	_check_svc_rl() {
		if init_is_enabled "$1" "$2"; then check_ok "$1 ($2)"; else check_fail "$1 ($2) 未启用"; fi
	}
	_check_svc_rl sysctl boot
	_check_svc_rl bootmisc boot
	_check_svc_rl hostname boot
	_check_svc_rl cgroups sysinit
	_check_svc_rl modules boot
	_check_svc_rl net.lo boot
	_check_svc_rl "net.${WAN_IFACE:-eth0}" default
	_check_svc_rl "net.${LAN_IFACE:-eth1}" default
	_check_svc_rl local default
	_check_svc_rl nftables default
	_check_svc_rl dnsmasq default
	_check_svc_rl sshd default
	_check_svc_rl chrony default
	_check_svc_rl sing-box default
	_check_svc_rl network-watchdog default
	_check_svc_rl wan-mgmt default
	_check_svc_rl "agetty.${SERIAL_DEV}" default
	for _t_ in 1 2 3 4 5 6; do
		if init_is_enabled "agetty.tty${_t_}" default; then
			check_fail "agetty.tty${_t_} 不应启用（对应 tty 不存在）"
		else
			check_ok "agetty.tty${_t_} 未启用"
		fi
	done

	# 串口 getty 模板符号链接
	if [ -L "${ROOTFS}/etc/init.d/agetty.${SERIAL_DEV}" ]; then
		check_ok "agetty.${SERIAL_DEV} 模板链接"
	else
		check_fail "agetty.${SERIAL_DEV} 模板链接缺失"
	fi

	# sysctl.d 无 systemd 的 "-" 前缀
	if grep -rqE '^[[:space:]]*-' "${ROOTFS}/etc/sysctl.d/" 2>/dev/null; then
		check_fail "sysctl.d 仍含 '-' 前缀（OpenRC sysctl 不认会整行跳过）"
	else
		check_ok "sysctl.d 已剥离 '-' 前缀"
	fi

	# rc_logger 关闭
	if grep -q '^rc_logger="NO"' "${ROOTFS}/etc/rc.conf" 2>/dev/null; then
		check_ok "rc_logger 关闭"
	else
		check_fail "rc_logger 未关闭（会常驻写 SD 卡）"
	fi
	if grep -q '^previous_dmesg=yes' "${ROOTFS}/etc/conf.d/bootmisc" 2>/dev/null; then
		check_ok "bootmisc previous_dmesg"
	else
		check_fail "bootmisc 未保留上次 dmesg"
	fi

	# nftables
	if grep -q 'NFTABLES_SAVE="/etc/nftables.nft"' "${ROOTFS}/etc/conf.d/nftables" 2>/dev/null; then
		check_ok "nftables 加载 /etc/nftables.nft"
	else
		check_fail "nftables 未指向 /etc/nftables.nft"
	fi
	if grep -q '^SAVE_ON_STOP="no"' "${ROOTFS}/etc/conf.d/nftables" 2>/dev/null; then
		check_ok "nftables 停止时不回写规则"
	else
		check_fail "nftables SAVE_ON_STOP 未关闭"
	fi

	# dnsmasq 覆盖服务去掉 dbus（忽略注释行）
	if grep -v '^[[:space:]]*#' "${ROOTFS}/etc/conf.d/dnsmasq" 2>/dev/null \
			| grep -q -- '--enable-dbus'; then
		check_fail "dnsmasq 仍启用 dbus"
	else
		check_ok "dnsmasq 无 dbus"
	fi
	if grep -q 'need localmount net\.' "${ROOTFS}/etc/init.d/dnsmasq" 2>/dev/null; then
		check_ok "dnsmasq 只依赖 LAN 接口"
	else
		check_fail "dnsmasq 仍 need net"
	fi

	# 租约目录属主
	_want_uid_=$(awk -F: '$1 == "dnsmasq" { print $3 }' "${ROOTFS}/etc/passwd")
	_got_uid_=$(stat -c '%u' "${ROOTFS}/var/lib/misc" 2>/dev/null || echo '')
	if [ -n "${_want_uid_}" ] && [ "${_want_uid_}" = "${_got_uid_}" ]; then
		check_ok "/var/lib/misc 属主 dnsmasq"
	else
		check_fail "/var/lib/misc 属主不是 dnsmasq（want=${_want_uid_:-?} got=${_got_uid_:-?}）"
	fi

	# netifrc：dhcpcd（不写 udhcpc 参数）
	if grep -q "^config_.*=\"${LAN_IP:-192.168.8.1}/" "${ROOTFS}/etc/conf.d/net" 2>/dev/null; then
		check_ok "netifrc 配置了 LAN 静态地址"
	else
		check_fail "netifrc 缺少 LAN 静态地址"
	fi
	if grep -q 'udhcpc_' "${ROOTFS}/etc/conf.d/net" 2>/dev/null; then
		check_fail "netifrc 不应配置 udhcpc_（Artix 用 dhcpcd）"
	else
		check_ok "netifrc 未配置 udhcpc"
	fi

	# resolv.conf
	if grep -q '^nameserver 127\.0\.0\.1' "${ROOTFS}/etc/resolv.conf" 2>/dev/null; then
		check_ok "resolv.conf 指向本地 dnsmasq"
	else
		check_fail "resolv.conf 未指向本地 dnsmasq"
	fi
	if grep -q '^nohook resolv\.conf' "${ROOTFS}/etc/dhcpcd.conf" 2>/dev/null; then
		check_ok "dhcpcd nohook resolv.conf"
	else
		check_fail "dhcpcd 未配置 nohook resolv.conf"
	fi

	# securetty 放行串口
	if grep -qx "${SERIAL_DEV}" "${ROOTFS}/etc/securetty" 2>/dev/null; then
		check_ok "securetty 放行 ${SERIAL_DEV}"
	else
		check_fail "securetty 未放行 ${SERIAL_DEV}"
	fi

	# SSH 密码登录
	if grep -qE '^[[:space:]]*PasswordAuthentication[[:space:]]+yes' \
			"${ROOTFS}/etc/ssh/sshd_config" 2>/dev/null && \
	   grep -qE '^[[:space:]]*PermitRootLogin[[:space:]]+yes' \
			"${ROOTFS}/etc/ssh/sshd_config" 2>/dev/null; then
		check_ok "sshd 允许密码登录"
	else
		check_fail "sshd 未允许密码登录"
	fi
	if [ -z "${ROOT_PASSWORD}" ]; then
		if grep -q '^root:!:' "${ROOTFS}/etc/shadow" 2>/dev/null; then
			check_ok "root 已锁定"
		else
			check_fail "root 密码未锁定"
		fi
	else
		check_ok "(ROOT_PASSWORD 已提供，跳过 root 锁定检查)"
	fi

	# yunshu 模式检查（checks_common 已覆盖大部分，这里补服务状态）
	if infra_is_yunshu; then
		if init_is_enabled yunshu; then check_ok "yunshu"; else check_fail "yunshu 未启用"; fi
	fi

	check_summary
}
