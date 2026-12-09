#!/bin/sh
# distros/gentoo/adapter.sh —— Gentoo (stage3 + ROOT= emerge / OpenRC) 适配器

ROOT_PASSWORD="${ROOT_PASSWORD:-}"
HOSTNAME_VAL="${HOSTNAME_VAL:-nanopi-r3s-${DISTRO:-gentoo}}"
SERIAL_DEV="${SERIAL_DEV:-ttyS2}"
SERIAL_BAUD="${SERIAL_BAUD:-1500000}"
TIMEZONE="${TIMEZONE:-Asia/Shanghai}"

case "${ARCH}" in
    aarch64|arm64) GENTOO_ARCH=arm64 ;;
    x86_64|amd64)  GENTOO_ARCH=amd64 ;;
    *)             GENTOO_ARCH="${ARCH}" ;;
esac

GENTOO_MIRROR_BASE="${GENTOO_MIRROR_BASE:-https://distfiles.gentoo.org}"
GENTOO_MIRROR="${GENTOO_MIRROR:-${GENTOO_MIRROR_BASE}/releases/${GENTOO_ARCH}/autobuilds}"
# 目标 libc：musl（默认）/ glibc，对应不同的 stage3 文件名
GENTOO_LIBC="${GENTOO_LIBC:-glibc}"
if [ "${GENTOO_LIBC}" = "glibc" ]; then
    GENTOO_STAGE3="stage3-${GENTOO_ARCH}-openrc"
else
    GENTOO_STAGE3="stage3-${GENTOO_ARCH}-${GENTOO_LIBC}-openrc"
fi
# gentoo-musl 等变体共用 distros/gentoo 的 package.list / package.use
GENTOO_CONFIG_DIR="${GENTOO_CONFIG_DIR:-${DISTRO_DIR}}"
STAGE3_DIR="${STAGE3_DIR:-${BUILD_BASE}/gentoo/stage3}"
PKGDIR="${PKGDIR:-${BUILD_BASE}/gentoo/packages}"
CCACHE_VERSION="${CCACHE_VERSION:-4.14.3}"
CCACHE_SHA256="${CCACHE_SHA256:-f13e56bdb02f62b6f08f54ac527a0a7674dff22ea607167f33621fe2f2ded37b}"
CCACHE_DIR="${CCACHE_DIR:-${BUILD_BASE}/gentoo/ccache}"
CCACHE_ENABLED=0
TREE_DIR="${TREE_DIR:-${BUILD_BASE}/gentoo/tree}"
TREE_FRESH="${TREE_FRESH:-0}"

# ---------- stage3 工具 ----------
_stage3_run() {
    chroot "${STAGE3_DIR}" /usr/bin/env ROOT=/gentoo-rootfs "$@"
}

# ccache：官方 aarch64 musl 静态二进制，装进 stage3，
# 用于加速每次因 binpkg 元数据不匹配而重编的 C/C++ 包。
_install_ccache() {
    case "${ARCH}" in
        aarch64|arm64) _cc_arch_=aarch64 ;;
        *) log "ccache: 仅 aarch64 启用（当前 ARCH=${ARCH}），跳过"; return 0 ;;
    esac
    _cc_name_="ccache-${CCACHE_VERSION}-linux-${_cc_arch_}-musl-static"
    _cc_tar_="${BUILD_BASE}/gentoo/cache/${_cc_name_}.tar.xz"
    _cc_url_="https://github.com/ccache/ccache/releases/download/v${CCACHE_VERSION}/${_cc_name_}.tar.xz"

    if is_dry_run; then
        log "[dry-run] ccache ${CCACHE_VERSION} (${_cc_arch_} musl-static) -> ${STAGE3_DIR}/usr/bin/ccache"
        CCACHE_ENABLED=1
        return 0
    fi

    command -v curl >/dev/null 2>&1 || die "缺少 curl（ccache 下载）"
    command -v sha256sum >/dev/null 2>&1 || die "缺少 sha256sum（ccache 校验）"
    mkdir -p "$(dirname "${_cc_tar_}")"
    [ -f "${_cc_tar_}" ] || curl -fsSL "${_cc_url_}" -o "${_cc_tar_}" || die "下载 ccache 失败"
    _cc_sum_=$(sha256sum "${_cc_tar_}" | awk '{print $1}')
    [ "${_cc_sum_}" = "${CCACHE_SHA256}" ] || {
        rm -f "${_cc_tar_}"
        die "ccache SHA256 校验失败: ${_cc_sum_}"
    }
    if [ ! -x "${STAGE3_DIR}/usr/bin/ccache" ]; then
        _cc_tmp_=$(mktemp -d)
        tar xf "${_cc_tar_}" -C "${_cc_tmp_}" || { rm -rf "${_cc_tmp_}"; die "解压 ccache 失败"; }
        install -m 0755 "${_cc_tmp_}/${_cc_name_}/ccache" "${STAGE3_DIR}/usr/bin/ccache" || {
            rm -rf "${_cc_tmp_}"
            die "安装 ccache 失败"
        }
        rm -rf "${_cc_tmp_}"
    fi

    # Portage 的 FEATURES=ccache 需要在 /usr/lib*/ccache/bin 找到编译器
    # masquerade 符号链接；静态包不自带，手动补（对应 Gentoo ebuild 的
    # ccache-config + eselect compiler-shadow）。
    for _libdir_ in lib lib64; do
        _cc_bindir_="${STAGE3_DIR}/usr/${_libdir_}/ccache/bin"
        mkdir -p "${_cc_bindir_}"
        for _c_ in cc c++ gcc g++ cpp \
                    aarch64-unknown-linux-gnu-cc aarch64-unknown-linux-gnu-c++ \
                    aarch64-unknown-linux-gnu-gcc aarch64-unknown-linux-gnu-g++ \
                    aarch64-unknown-linux-gnu-cpp; do
            ln -sf /usr/bin/ccache "${_cc_bindir_}/${_c_}"
        done
    done

    # make.conf 里的 CCACHE_* 不一定会进入构建环境，写系统配置更可靠
    cat > "${STAGE3_DIR}/etc/ccache.conf" <<'EOF'
cache_dir = /ccache
max_size = 3G
compression = true
EOF

    mkdir -p "${CCACHE_DIR}"
    # 静态二进制的默认 sysconfdir 不一定是 /etc；缓存目录级配置最可靠
    cat > "${CCACHE_DIR}/ccache.conf" <<'EOF'
max_size = 3G
compression = true
EOF
    CCACHE_ENABLED=1
    log "ccache ${CCACHE_VERSION} 已安装（${_cc_arch_} musl-static，含 masquerade）"
}

# 目标 64 位库目录：Gentoo glibc 使用 /usr/lib64，musl stage3 使用 /usr/lib。
_target_libdir() {
    if [ "${GENTOO_LIBC}" = "musl" ]; then
        printf 'lib\n'
        return 0
    fi
    for _d_ in "${STAGE3_DIR}/usr/lib64" "${STAGE3_DIR}/lib64"; do
        if [ -e "${_d_}/libc.so.6" ]; then
            printf 'lib64\n'
            return 0
        fi
    done
    # stage3 尚未解压或探测失败时按 Gentoo 64 位 profile 推断。
    case "${GENTOO_ARCH}" in
        amd64|arm64) printf 'lib64\n' ;;
        *)           printf 'lib\n' ;;
    esac
}

# C++ 运行时：目标 rootfs 不安装 gcc，但 btop 等 C++ 程序需要
# libstdc++ / libgcc_s；从 stage3 的 gcc 目录复制（libc/架构一致）。
# 注意必须复制到目标 libc 的 64 位库目录（glibc: /usr/lib64，musl: /usr/lib），
# 并刷新 glibc 的 ld.so 缓存，否则 btop 会报 libstdc++.so.6 找不到。
_install_cxx_runtime() {
    _gccdir_=$(ls -d "${STAGE3_DIR}"/usr/lib/gcc/*/* 2>/dev/null | sort -V | tail -n1)
    [ -n "${_gccdir_}" ] || return 0

    _libdir_=$(_target_libdir)
    CXX_RUNTIME_LIBDIR="${_libdir_}"
    mkdir -p "${ROOTFS}/usr/${_libdir_}"
    for _p_ in "${_gccdir_}/libstdc++.so.6"* "${_gccdir_}/libgcc_s.so.1"*; do
        [ -e "${_p_}" ] || continue
        cp -a "${_p_}" "${ROOTFS}/usr/${_libdir_}/"
    done

    if [ "${GENTOO_LIBC}" = "glibc" ]; then
        # 注册库目录并刷新缓存；musl 的 loader 默认搜索 /usr/lib，无需 ldconfig。
        _conf_="${ROOTFS}/etc/ld.so.conf"
        mkdir -p "${ROOTFS}/etc/ld.so.conf.d"
        if [ ! -f "${_conf_}" ]; then
            printf 'include /etc/ld.so.conf.d/*.conf\n' > "${_conf_}"
        elif ! grep -q 'ld.so.conf.d' "${_conf_}"; then
            printf '\ninclude /etc/ld.so.conf.d/*.conf\n' >> "${_conf_}"
        fi
        printf '/usr/%s\n' "${_libdir_}" > "${ROOTFS}/etc/ld.so.conf.d/00-router-cxx.conf"

        if [ -x "${ROOTFS}/sbin/ldconfig" ]; then
            chroot "${ROOTFS}" /sbin/ldconfig || \
                log "ldconfig 刷新失败，btop 可能找不到 libstdc++"
        elif [ -x "${STAGE3_DIR}/sbin/ldconfig" ]; then
            "${STAGE3_DIR}/sbin/ldconfig" -r "${ROOTFS}" || \
                log "ldconfig 刷新失败，btop 可能找不到 libstdc++"
        else
            log "未找到 ldconfig，跳过缓存刷新"
        fi
    fi

    log "已复制 C++ 运行时到 /usr/${_libdir_}: libstdc++/libgcc_s"
}

_stage3_enter() {
    mkdir -p "${PKGDIR}" \
             "${STAGE3_DIR}/gentoo-rootfs" \
             "${STAGE3_DIR}/dev" "${STAGE3_DIR}/proc" "${STAGE3_DIR}/sys" \
             "${STAGE3_DIR}/dev/pts" "${STAGE3_DIR}/dev/shm" "${STAGE3_DIR}/run" \
             "${STAGE3_DIR}/packages"
    mountpoint -q "${STAGE3_DIR}/gentoo-rootfs" || \
        mount --bind "${ROOTFS}" "${STAGE3_DIR}/gentoo-rootfs"
    # 本地 binpkg 目录：make.conf 里 PKGDIR=/packages，便于跨 run 复用
    mountpoint -q "${STAGE3_DIR}/packages" || \
        mount --bind "${PKGDIR}" "${STAGE3_DIR}/packages"
    if [ "${CCACHE_ENABLED}" = "1" ]; then
        mkdir -p "${CCACHE_DIR}" "${STAGE3_DIR}/ccache"
        mountpoint -q "${STAGE3_DIR}/ccache" || \
            mount --bind "${CCACHE_DIR}" "${STAGE3_DIR}/ccache"
    fi
    # portage tree 缓存：绑定宿主 TREE_DIR，避免每次 emerge-webrsync
    mkdir -p "${TREE_DIR}" "${STAGE3_DIR}/var/db/repos/gentoo"
    mountpoint -q "${STAGE3_DIR}/var/db/repos/gentoo" || \
        mount --bind "${TREE_DIR}" "${STAGE3_DIR}/var/db/repos/gentoo"
    for _m_ in dev proc sys run; do
        mountpoint -q "${STAGE3_DIR}/${_m_}" || \
            mount --bind "/${_m_}" "${STAGE3_DIR}/${_m_}"
    done
    mountpoint -q "${STAGE3_DIR}/dev/pts" || \
        mount --bind /dev/pts "${STAGE3_DIR}/dev/pts"
    # emerge 的并行编译需要 /dev/shm 为 1777 的 tmpfs（bind /dev 不含子挂载点）
    mountpoint -q "${STAGE3_DIR}/dev/shm" || \
        mount -t tmpfs -o mode=1777,nodev,nosuid tmpfs "${STAGE3_DIR}/dev/shm"
    # DNS：stage3 自带的 resolv.conf 可能不可用，总是覆盖为宿主配置
    [ -f /etc/resolv.conf ] && \
        cp -f /etc/resolv.conf "${STAGE3_DIR}/etc/resolv.conf" 2>/dev/null || true
}

_stage3_leave() {
    for _p_ in "${STAGE3_DIR}/var/db/repos/gentoo" \
                "${STAGE3_DIR}/dev/shm" "${STAGE3_DIR}/dev/pts" \
                "${STAGE3_DIR}/run" "${STAGE3_DIR}/sys" \
                "${STAGE3_DIR}/proc" "${STAGE3_DIR}/dev" \
                "${STAGE3_DIR}/ccache" "${STAGE3_DIR}/packages" \
                "${STAGE3_DIR}/gentoo-rootfs"; do
        if mountpoint -q "${_p_}" 2>/dev/null; then
            umount "${_p_}" 2>/dev/null || umount -l "${_p_}" 2>/dev/null || true
        fi
    done
}

# 目标 rootfs 基础骨架（emerge acct-group/* 需要 passwd/group）
_init_target() {
    # 必须用 POSIX 写法：build.sh 在 Ubuntu 上由 dash 执行，
    # bash 的 {a,b} 花括号展开会创建一个名为 "{a,b}" 的字面目录。
    case "${ROOTFS}" in
        ""|"/"|"${KIT_ROOT}") die "拒绝危险的 ROOTFS: ${ROOTFS}" ;;
    esac
    rm -rf "${ROOTFS}"
    for _d_ in dev proc sys run tmp var etc usr root home; do
        mkdir -p "${ROOTFS}/${_d_}"
    done
    for _d_ in cache lib log run empty tmp/portage; do
        mkdir -p "${ROOTFS}/var/${_d_}"
    done
    for _d_ in bin sbin lib local; do
        mkdir -p "${ROOTFS}/usr/${_d_}"
    done
    for _d_ in bin sbin; do
        mkdir -p "${ROOTFS}/usr/local/${_d_}"
    done
    for _d_ in init.d conf.d portage env.d runlevels/boot runlevels/default runlevels/sysinit; do
        mkdir -p "${ROOTFS}/etc/${_d_}"
    done

    cat > "${ROOTFS}/etc/group" <<'EOF'
root:x:0:
bin:x:1:
daemon:x:2:
sys:x:3:
adm:x:4:
tty:x:5:
disk:x:6:
lp:x:7:
mem:x:8:
kmem:x:9:
wheel:x:10:
cdrom:x:11:
dialout:x:18:
floppy:x:19:
audio:x:29:
video:x:27:
input:x:24:
kvm:x:78:
render:x:999:
sgx:x:998:
shadow:x:997:
EOF
    cat > "${ROOTFS}/etc/passwd" <<'EOF'
root:x:0:0:root:/root:/bin/bash
EOF
    cat > "${ROOTFS}/etc/shadow" <<'EOF'
root:!:19000:0:99999:7:::
EOF
    cat > "${ROOTFS}/etc/gshadow" <<'EOF'
root:::
EOF
    chmod 640 "${ROOTFS}/etc/shadow" "${ROOTFS}/etc/gshadow"
}

_portage_config() {
    _nproc_=$(nproc 2>/dev/null || echo 4)
    if [ "${CI:-false}" = "true" ]; then
        # GitHub ARM runner 的 PTY 配额低：关 sandbox，串行 emerge。
        # 不要改成 --jobs>1：Portage 在 pretend/merge 阶段存在竞态，
        # builddir/pretend.log 会被并行任务删除（2026-11-28 实测 FileNotFoundError）。
        _makeopts_="-j${_nproc_}"
        _jobs_="1"
        _features_="-getbinpkg -sandbox -usersandbox -userpriv -ipc-sandbox -network-sandbox -pid-sandbox"
    else
        _makeopts_="-j${_nproc_}"
        _jobs_="${_nproc_}"
        _features_="-getbinpkg"
    fi

    _ccache_feature_=""
    if [ "${CCACHE_ENABLED}" = "1" ]; then
        _ccache_feature_=" ccache"
    fi

    mkdir -p "${PKGDIR}" "${STAGE3_DIR}/etc/portage"
    cat > "${STAGE3_DIR}/etc/portage/make.conf" <<EOF
GENTOO_MIRRORS="${GENTOO_MIRROR_BASE}"
MAKEOPTS="${_makeopts_}"
EMERGE_DEFAULT_OPTS="--jobs=${_jobs_} --quiet-build"
FEATURES="\${FEATURES} ${_features_} buildpkg${_ccache_feature_}"
USE="\${USE} -X -wayland -gtk -qt5 -qt6 -dbus -pam -nls -systemd -elogind -udev -gnome -gnome-keyring -bluetooth -cups -alsa -pulseaudio -pipewire -python -perl -doc -man -examples ipv6 ssl ncurses unicode"
# 无头设备：不拉显卡/输入驱动，也不安装翻译数据
VIDEO_CARDS=""
INPUT_DEVICES=""
L10N=""
PYTHON_SINGLE_TARGET="python3_14"
# 本地 binpkg（/packages 由 _stage3_enter 绑定到宿主 PKGDIR）
PKGDIR="/packages"
BINPKG_COMPRESS="zstd"
EOF

    if [ "${CCACHE_ENABLED}" = "1" ]; then
        cat >> "${STAGE3_DIR}/etc/portage/make.conf" <<'EOF'
# ccache（/ccache 由 _stage3_enter 绑定到宿主 CCACHE_DIR；
# max_size / compression 写在 /etc/ccache.conf）
CCACHE_DIR="/ccache"
EOF
    fi

    # 不使用 binhost（GPG 信任链在 chroot 里不稳定）
    rm -rf "${STAGE3_DIR}/etc/portage/binrepos.conf" \
           "${STAGE3_DIR}/etc/portage/binrepos.conf.old" 2>/dev/null || true

    # package.mask / package.use：老 stage3 里它们可能是普通文件，新的是目录
    _write_portage_conf() {
        _name_="$1"; _body_="$2"
        _p_="${STAGE3_DIR}/etc/portage/${_name_}"
        if [ -d "${_p_}" ] || [ ! -e "${_p_}" ]; then
            mkdir -p "${_p_}"
            printf '%s\n' "${_body_}" > "${_p_}/router"
        else
            printf '%s\n' "${_body_}" > "${_p_}"
        fi
    }

    _write_portage_conf package.mask 'sys-apps/systemd
sys-apps/gentoo-systemd-integration
sys-fs/udev-init-scripts'

    # package.use 拆分维护在 distros/gentoo/package.use/，按文件复制到 stage3
    _portage_package_use() {
        _src_="${GENTOO_CONFIG_DIR}/package.use"
        [ -d "${_src_}" ] || return 0
        _p_="${STAGE3_DIR}/etc/portage/package.use"
        if [ -d "${_p_}" ] || [ ! -e "${_p_}" ]; then
            mkdir -p "${_p_}"
            rm -f "${_p_}/router"
            for _f_ in "${_src_}"/*; do
                [ -f "${_f_}" ] || continue
                cp -f "${_f_}" "${_p_}/$(basename "${_f_}")"
            done
        else
            # 老 stage3 的 package.use 是普通文件：合并后覆盖
            cat "${_src_}"/* > "${_p_}"
        fi
    }
    _portage_package_use

    mkdir -p "${STAGE3_DIR}/var/tmp/portage"
    chmod 1777 "${STAGE3_DIR}/var/tmp/portage" 2>/dev/null || true
}

adapter_bootstrap() {
    if is_dry_run; then
        log "[dry-run] stage3 (${GENTOO_LIBC}): ${GENTOO_MIRROR}/latest-${GENTOO_STAGE3}.txt -> ${STAGE3_DIR}"
        log "[dry-run] target skeleton: ${ROOTFS}; portage config in stage3"
        _install_ccache
        return 0
    fi
    _host_=$(uname -m)
    case "${_host_}" in aarch64|arm64) _host_=aarch64 ;; x86_64|amd64) _host_=x86_64 ;; esac
    [ "${_host_}" = "${ARCH}" ] || die "Gentoo 适配器暂只支持同架构构建（host=${_host_} target=${ARCH}）"
    command -v curl >/dev/null 2>&1 || die "缺少 curl"
    command -v xz >/dev/null 2>&1 || die "缺少 xz"

    case "${STAGE3_DIR}" in ""|"/"|"${KIT_ROOT}") die "拒绝危险的 STAGE3_DIR: ${STAGE3_DIR}" ;; esac

    _cache_="${BUILD_BASE}/gentoo/cache"
    mkdir -p "${_cache_}"
    _latest_="${_cache_}/latest-stage3.txt"
    curl -fsSL "${GENTOO_MIRROR}/latest-${GENTOO_STAGE3}.txt" -o "${_latest_}" || \
        die "下载 latest-stage3 失败"
    _file_=$(grep -v '^#' "${_latest_}" | grep '\.tar' | awk '{print $1}' | head -n1)
    [ -n "${_file_}" ] || die "无法解析 stage3 文件名"
    _tar_="${_cache_}/$(basename "${_file_}")"
    [ -f "${_tar_}" ] || curl -fsSL "${GENTOO_MIRROR}/${_file_}" -o "${_tar_}" || die "下载 stage3 失败"
    xz -t "${_tar_}" 2>/dev/null || { rm -f "${_tar_}"; die "stage3 tarball 损坏"; }

    # 只保留当前版本，避免 stage3 缓存跨版本累积
    for _old_ in "${_cache_}"/stage3-*-openrc-*.tar.xz; do
        [ -e "${_old_}" ] || continue
        [ "${_old_}" = "${_tar_}" ] || rm -f "${_old_}"
    done

    rm -rf "${STAGE3_DIR}"
    mkdir -p "${STAGE3_DIR}"
    tar xpf "${_tar_}" --numeric-owner --xattrs-include='*.*' --same-owner -C "${STAGE3_DIR}" 2>/dev/null || \
        tar xpf "${_tar_}" -C "${STAGE3_DIR}"
    [ -x "${STAGE3_DIR}/usr/bin/emerge" ] || die "stage3 解压异常（缺 emerge）"

    # musl 的 bits/stat.h 用 __unused 作为 padding 字段名；lowdown（btop 的
    # BDEPEND）会 #define __unused，导致编译冲突。重命名字段名不影响结构体布局。
    if [ "${GENTOO_LIBC}" = "musl" ]; then
        sed -i 's/unsigned __unused\[2\];/unsigned __unused_pad[2];/' \
            "${STAGE3_DIR}/usr/include/bits/stat.h" 2>/dev/null || true
    fi

    _init_target
    _install_ccache
    _portage_config
    log "Gentoo stage3 解压完成: ${STAGE3_DIR}; target: ${ROOTFS}"
}

adapter_install_packages() {
    [ -f "${GENTOO_CONFIG_DIR}/package.list" ] || return 0
    _atomfile_=$(mktemp)
    _sections_="base"
    # sing-box / l3 都需要 sing-box 二进制，且不装独立 cloudflared
    if infra_uses_singbox_stack; then
        _sections_="${_sections_} sing-box"
    elif infra_is_yunshu; then
        _sections_="${_sections_} cloudflared yunshu"
    else
        _sections_="${_sections_} cloudflared"
    fi
    for _sec_ in ${_sections_}; do
        pkglist_entries "${GENTOO_CONFIG_DIR}/package.list" "${_sec_}"
    done | awk -F '\t' '$2 == "pm" { print $3 }' | sort -u > "${_atomfile_}"

    if is_dry_run; then
        log "[dry-run] stage3 emerge: $(tr '\n' ' ' < "${_atomfile_}")"
        log "[dry-run] portage tree: ${TREE_DIR} (TREE_FRESH=${TREE_FRESH})"
    else
        _stage3_enter
        _rc_=0
        if [ "${TREE_FRESH}" = "1" ] && \
           [ -n "$(ls -A "${TREE_DIR}" 2>/dev/null)" ]; then
            log "复用 portage tree 缓存（TREE_FRESH=1）"
        else
            # 同步 portage tree 到 stage3 自身（与原实现一致，不带 ROOT）；
            # TREE_DIR 已绑定到 /var/db/repos/gentoo，同步结果直接落到宿主缓存
            chroot "${STAGE3_DIR}" /usr/bin/emerge-webrsync || _rc_=$?
        fi
        if [ "${_rc_}" -eq 0 ]; then
            mkdir -p "${BUILD_BASE}/gentoo"
            date +%s > "${BUILD_BASE}/gentoo/emerge-start"
            _stage3_run /usr/bin/emerge --usepkg=y --buildpkg=y \
                --autounmask=y --autounmask-continue=y --autounmask-keep-masks=y \
                $(tr '\n' ' ' < "${_atomfile_}") || _rc_=$?
            date +%s > "${BUILD_BASE}/gentoo/emerge-end"
            if [ "${CCACHE_ENABLED}" = "1" ]; then
                chroot "${STAGE3_DIR}" /usr/bin/env CCACHE_DIR=/ccache /usr/bin/ccache -s \
                    2>/dev/null | sed 's/^/  ccache: /' || true
            fi
        fi
        _stage3_leave
        [ "${_rc_}" -eq 0 ] || { rm -f "${_atomfile_}"; die "emerge 失败"; }
    fi
    rm -f "${_atomfile_}"

    if is_dry_run; then
        if [ "${GENTOO_LIBC}" = "musl" ]; then
            _dry_libdir_=lib
        else
            _dry_libdir_=lib64
        fi
        log "[dry-run] copy C++ runtime (libstdc++/libgcc_s) -> ${ROOTFS}/usr/${_dry_libdir_}"
    else
        _install_cxx_runtime
    fi

    # 下载类包（host 侧装到 $ROOTFS）
    for _sec_ in ${_sections_}; do
        pkglist_entries "${GENTOO_CONFIG_DIR}/package.list" "${_sec_}" |
        while IFS=$(printf '\t') read -r _section_ _kind_ _a_ _b_; do
            case "${_kind_}" in
                dl) infra_skips_package "${_b_}" && continue
                    dl_install "${_a_}" "${_b_}" ;;
                fw) fw_install "${_a_}" "${_b_}" ;;
            esac
        done
    done

    is_dry_run && return 0

    # release GPG keys（stage3 有就复制）
    mkdir -p "${ROOTFS}/usr/share/openpgp-keys"
    [ -f "${STAGE3_DIR}/usr/share/openpgp-keys/gentoo-release.asc" ] && \
        cp "${STAGE3_DIR}/usr/share/openpgp-keys/gentoo-release.asc" "${ROOTFS}/usr/share/openpgp-keys/"

    # 去掉被真身遮住的 busybox applet 软链（ip 必须用 iproute2）
    _shadow_=0
    for _d_ in bin usr/bin sbin usr/sbin; do
        for _l_ in "${ROOTFS}/${_d_}"/*; do
            [ -L "${_l_}" ] || continue
            case "$(readlink "${_l_}")" in */busybox|busybox) ;; *) continue ;; esac
            _n_="${_l_##*/}"
            for _e_ in bin usr/bin sbin usr/sbin; do
                [ "${_e_}" = "${_d_}" ] && continue
                _r_="${ROOTFS}/${_e_}/${_n_}"
                if [ -f "${_r_}" ] && [ ! -L "${_r_}" ]; then
                    rm -f "${_l_}"
                    _shadow_=$((_shadow_ + 1))
                    break
                fi
            done
        done
    done
    log "去掉 ${_shadow_} 个被真身遮住的 busybox 软链"
}

adapter_setup_system() {
    if is_dry_run; then
        log "[dry-run] Gentoo 系统设置（root/SSH/inittab/cgroup/syslog/crond/nftables）"
        return 0
    fi

    sed -i 's/^[[:space:]]*-//' "${ROOTFS}"/etc/sysctl.d/*.conf 2>/dev/null || true
    chmod +x "${ROOTFS}"/etc/local.d/*.start 2>/dev/null || true
    find "${ROOTFS}/etc" \( -name '*.md' -o -name '*.example' \) \
        -exec rm -f {} + 2>/dev/null || true

    if [ -n "${ROOT_PASSWORD}" ]; then
        _hash_=$(openssl passwd -6 "${ROOT_PASSWORD}") || die "openssl passwd 失败"
        sed -i "s|^root:[^:]*:|root:${_hash_}:|" "${ROOTFS}/etc/shadow"
    else
        sed -i 's|^root:[^:]*:|root:!:|' "${ROOTFS}/etc/shadow"
    fi

    /bin/sh "${KIT_ROOT}/scripts/enable-ssh-password.sh" "${ROOTFS}"

    sed -i '/^root:/ s|:[^:]*$|:/bin/bash|' "${ROOTFS}/etc/passwd"
    if [ ! -f "${ROOTFS}/etc/shells" ]; then
        printf '/bin/sh\n/bin/bash\n' > "${ROOTFS}/etc/shells"
    else
        grep -qx '/bin/bash' "${ROOTFS}/etc/shells" 2>/dev/null || echo '/bin/bash' >> "${ROOTFS}/etc/shells"
    fi

    mkdir -p "${ROOTFS}/etc/env.d"
    cat > "${ROOTFS}/etc/profile.env" <<'EOF'
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export LANG="C.UTF-8"
EOF
    # btop 等 TUI 需要 UTF-8 locale；musl/glibc 都支持 C.UTF-8
    printf 'LANG="C.UTF-8"\n' > "${ROOTFS}/etc/env.d/02locale"

    echo "${HOSTNAME_VAL}" > "${ROOTFS}/etc/hostname"
    echo "hostname=\"${HOSTNAME_VAL}\"" > "${ROOTFS}/etc/conf.d/hostname"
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

    cat > "${ROOTFS}/etc/inittab" <<EOF
id:3:initdefault:
si::sysinit:/sbin/openrc sysinit
rc::bootwait:/sbin/openrc boot
d3:3:wait:/sbin/openrc default
l0u:0:wait:/sbin/telinit u
l0:0:wait:/sbin/openrc shutdown
l0s:0:wait:/sbin/halt.sh
l6u:6:wait:/sbin/telinit u
l6:6:wait:/sbin/openrc reboot
l6r:6:wait:/sbin/reboot -d
S2:12345:respawn:/sbin/agetty -L ${SERIAL_BAUD} ${SERIAL_DEV} vt100
EOF

    sed -i 's|^#rc_cgroup_mode="unified"|rc_cgroup_mode="unified"|' "${ROOTFS}/etc/rc.conf"
    grep -q '^rc_cgroup_mode=' "${ROOTFS}/etc/rc.conf" || \
        echo 'rc_cgroup_mode="unified"' >> "${ROOTFS}/etc/rc.conf"

    # busybox ntpd
    cat > "${ROOTFS}/etc/init.d/busybox-ntpd" <<'INITEOF'
#!/sbin/openrc-run
description="Busybox NTP daemon"

depend() {
    use dns
    after net
}

start_pre() {
    /bin/busybox hwclock --hctosys --utc 2>/dev/null || true
}

start() {
    ebegin "Starting ntpd"
    [ -r /etc/conf.d/busybox-ntpd ] && . /etc/conf.d/busybox-ntpd
    _args_=""
    for _s_ in ${NTP_SERVERS:-pool.ntp.org ntp.cloudflare.com}; do
        _args_="${_args_} -p ${_s_}"
    done
    start-stop-daemon --start --quiet --background \
        --make-pidfile --pidfile /run/busybox-ntpd.pid \
        --exec /bin/busybox -- ntpd -n ${_args_}
    eend $?
}

stop() {
    ebegin "Stopping ntpd"
    start-stop-daemon --stop --quiet --pidfile /run/busybox-ntpd.pid
    /bin/busybox hwclock --systohc --utc 2>/dev/null || true
    eend $?
}
INITEOF
    chmod 755 "${ROOTFS}/etc/init.d/busybox-ntpd"
    cat > "${ROOTFS}/etc/conf.d/busybox-ntpd" <<'CONFEOF'
NTP_SERVERS="pool.ntp.org ntp.cloudflare.com"
CONFEOF

    # syslogd → /run/messages（tmpfs，避免 SD 卡写入；重启即清空）
    cat > "${ROOTFS}/etc/init.d/syslog" <<'INITEOF'
#!/sbin/openrc-run
description="Busybox syslog daemon"

start() {
    [ -f /etc/conf.d/syslog ] && . /etc/conf.d/syslog
    ebegin "Starting syslogd"
    start-stop-daemon --start --quiet --background \
        --make-pidfile --pidfile /run/syslogd.pid \
        --exec /bin/busybox -- syslogd -n ${SYSLOGD_OPTS:--O /run/messages -s 1024}
    eend $?
}

stop() {
    ebegin "Stopping syslogd"
    start-stop-daemon --stop --quiet --pidfile /run/syslogd.pid
    eend $?
}
INITEOF
    chmod 755 "${ROOTFS}/etc/init.d/syslog"

    cat > "${ROOTFS}/etc/init.d/crond" <<'INITEOF'
#!/sbin/openrc-run
description="Busybox cron daemon"

start() {
    ebegin "Starting crond"
    start-stop-daemon --start --quiet --background \
        --make-pidfile --pidfile /run/crond.pid \
        --exec /bin/busybox -- crond -f -l 0
    eend $?
}

stop() {
    ebegin "Stopping crond"
    start-stop-daemon --stop --quiet --pidfile /run/crond.pid
    eend $?
}
INITEOF
    chmod 755 "${ROOTFS}/etc/init.d/crond"
    mkdir -p "${ROOTFS}/var/spool/cron/crontabs"
    chmod 0700 "${ROOTFS}/var/spool/cron/crontabs"

    # 时区
    if [ -f "${ROOTFS}/usr/share/zoneinfo/${TIMEZONE}" ]; then
        cp "${ROOTFS}/usr/share/zoneinfo/${TIMEZONE}" "${ROOTFS}/etc/localtime" 2>/dev/null || true
    else
        warn "时区文件 /usr/share/zoneinfo/${TIMEZONE} 不存在"
    fi

    # 日志目标保持在 /run/messages（tmpfs）；删掉历史上把它改回 /var/log 的 sed
    sed -i 's/^#previous_dmesg=no/previous_dmesg=yes/' "${ROOTFS}/etc/conf.d/bootmisc" 2>/dev/null || true
    mkdir -p "${ROOTFS}/var/log"
    touch "${ROOTFS}/var/log/btmp"
    chmod 600 "${ROOTFS}/var/log/btmp"

    cat > "${ROOTFS}/etc/conf.d/nftables" <<'EOF'
NFTABLES_SAVE="/etc/nftables.nft"
SAVE_ON_STOP="no"
EOF

    log "Gentoo 系统设置完成"
}

adapter_configure_network() {
    _env_="${NETWORK_ENV:-${KIT_ROOT}/network.env}"
    # shellcheck disable=SC1090
    [ -f "${_env_}" ] && . "${_env_}"
    if is_dry_run; then
        log "[dry-run] Gentoo netifrc: ${WAN_IFACE:-eth0} dhcp / ${LAN_IFACE:-eth1} ${LAN_IP:-192.168.8.1}"
        return 0
    fi

    cat > "${ROOTFS}/etc/conf.d/net" <<EOF
config_${WAN_IFACE:-eth0}="dhcp"
udhcpc_${WAN_IFACE:-eth0}="-b -t 5 -T 2"
config_${LAN_IFACE:-eth1}="${LAN_IP:-192.168.8.1}/${LAN_CIDR:-24}"
modules="!plug"

preup() {
    [ "\${IFACE}" = "${LAN_IFACE:-eth1}" ] || return 0
    LAN_IFACE="\${IFACE}" /usr/local/bin/lan-mac
    return 0
}
EOF

    ln -sf net.lo "${ROOTFS}/etc/init.d/net.${LAN_IFACE:-eth1}"
    ln -sf net.lo "${ROOTFS}/etc/init.d/net.${WAN_IFACE:-eth0}"
    sed -i "s/need localmount net$/need localmount net.${LAN_IFACE:-eth1}/" \
        "${ROOTFS}/etc/init.d/dnsmasq" 2>/dev/null || true

    log "Gentoo 网络配置完成"
}

adapter_enable_services() {
    _ts_="tailscale/"
    _cf_="cloudflared/"
    if infra_uses_singbox_stack; then _ts_=""; _cf_="sing-box/"; fi
    if is_dry_run; then
        log "[dry-run] openrc enable: sysctl/bootmisc/hostname/cgroups/local/syslog/crond/net/nftables/dnsmasq/sshd/busybox-ntpd/${_ts_}${_cf_}network-watchdog/wan-mgmt"
        return 0
    fi
    _env_="${NETWORK_ENV:-${KIT_ROOT}/network.env}"
    # shellcheck disable=SC1090
    [ -f "${_env_}" ] && . "${_env_}"

    for _pair_ in "sysctl boot" "bootmisc boot" "hostname boot" "cgroups sysinit" \
                   "local default" "syslog default" "crond default" "net.lo boot" \
                   "net.${WAN_IFACE:-eth0} default" "net.${LAN_IFACE:-eth1} default" \
                   "nftables default" "dnsmasq default" "sshd default" \
                   "busybox-ntpd default" \
                   "network-watchdog default" "wan-mgmt default"; do
        _svc_=${_pair_% *}
        _rl_=${_pair_#* }
        init_enable "${_svc_}" "${_rl_}"
    done
    if infra_uses_singbox_stack; then
        # tailscale / cloudflared 收敛到 sing-box（endpoint / cf-in）
        init_enable sing-box
    else
        init_enable tailscale default
        init_enable cloudflared default
    fi

    rm -f "${ROOTFS}/etc/runlevels/boot/keymaps" \
          "${ROOTFS}/etc/runlevels/boot/save-keymaps" \
          "${ROOTFS}/etc/runlevels/default/keymaps" \
          "${ROOTFS}/etc/runlevels/default/save-keymaps" \
          "${ROOTFS}/etc/runlevels/boot/termencoding" \
          "${ROOTFS}/etc/runlevels/boot/save-termencoding" 2>/dev/null || true

    # 纯 aarch64 目标不需要 binfmt_misc（内核 minimal/docker 均未启用），
    # 移除 stage3 默认启用的 binfmt 服务，避免开机 "binfmt failed to start"。
    rm -f "${ROOTFS}/etc/runlevels/boot/binfmt" \
          "${ROOTFS}/etc/runlevels/sysinit/binfmt" \
          "${ROOTFS}/etc/runlevels/default/binfmt" 2>/dev/null || true
}

adapter_check() {
    if is_dry_run; then
        log "[dry-run] Gentoo check"
        return 0
    fi

    checks_common

    for _b_ in init bash busybox sshd dnsmasq nft ip \
                network-watchdog modules-load btop lan-mac rootfs-resize \
                wan-mgmt growpart resize2fs agetty; do
        check_bin "${_b_}"
    done
    # sing-box/l3 用内建 tailscale endpoint，不安装独立 tailscaled
    if ! infra_uses_singbox_stack; then check_bin tailscaled; fi
    # l3 的 section 选择曾经漏掉 sing-box，导致镜像没有 sing-box 二进制
    if infra_uses_singbox_stack; then
        check_bin sing-box
        check_file /etc/sing-box/config.json
    fi
    _cxx_libdir_="${CXX_RUNTIME_LIBDIR:-$(_target_libdir)}"
    check_file "/usr/${_cxx_libdir_}/libstdc++.so.6"
    check_file "/usr/${_cxx_libdir_}/libgcc_s.so.1"

    _check_svc_rl() {
        if init_is_enabled "$1" "$2"; then check_ok "$1 ($2)"; else check_fail "$1 ($2) 未启用"; fi
    }
    _check_svc_rl sysctl boot
    _check_svc_rl bootmisc boot
    _check_svc_rl hostname boot
    _check_svc_rl cgroups sysinit
    _check_svc_rl local default
    _check_svc_rl syslog default
    _check_svc_rl crond default
    _check_svc_rl net.lo boot
    _check_svc_rl "net.${WAN_IFACE:-eth0}" default
    _check_svc_rl "net.${LAN_IFACE:-eth1}" default
    _check_svc_rl nftables default
    _check_svc_rl dnsmasq default
    _check_svc_rl sshd default
    _check_svc_rl busybox-ntpd default
    if infra_uses_singbox_stack; then
        if init_is_enabled cloudflared default; then
            check_fail "sing-box/l3 模式不应启用独立 cloudflared"
        else
            check_ok "cloudflared 未启用（由 cf-in 接管）"
        fi
        if init_is_enabled tailscale default; then
            check_fail "sing-box/l3 模式不应启用独立 tailscale"
        else
            check_ok "tailscale 未启用（由 sing-box endpoint 接管）"
        fi
    else
        _check_svc_rl tailscale default
        check_bin cloudflared
        _check_svc_rl cloudflared default
    fi
    _check_svc_rl network-watchdog default
    _check_svc_rl wan-mgmt default

    check_file /lib/firmware/rtl_nic/rtl8168h-2.fw
    check_file /etc/conf.d/net
    check_file /etc/conf.d/hostname
    check_file /etc/profile.env
    check_file /etc/local.d/10-rootfs-resize.start
    check_file /etc/ssl/certs/ca-certificates.crt
    check_file /var/log/btmp

    if grep -qE ':respawn:/sbin/agetty .*-L ' "${ROOTFS}/etc/inittab" 2>/dev/null; then
        check_ok "inittab getty -L"
    else
        check_fail "inittab getty 缺 -L"
    fi
    if grep -qE '^l6r:6:.*reboot' "${ROOTFS}/etc/inittab" 2>/dev/null; then
        check_ok "inittab l6r"
    else
        check_fail "inittab 缺 l6r"
    fi
    if grep -q '/run/messages' "${ROOTFS}/etc/init.d/syslog" 2>/dev/null; then
        check_ok "syslog → tmpfs /run/messages"
    else
        check_fail "syslog 未指向 /run/messages"
    fi
    if grep -q '^previous_dmesg=yes' "${ROOTFS}/etc/conf.d/bootmisc" 2>/dev/null; then
        check_ok "bootmisc previous_dmesg"
    else
        check_fail "bootmisc 未保留上次 dmesg"
    fi
    if grep -q 'NFTABLES_SAVE="/etc/nftables.nft"' "${ROOTFS}/etc/conf.d/nftables" 2>/dev/null; then
        check_ok "nftables 加载 /etc/nftables.nft"
    else
        check_fail "nftables 未指向 /etc/nftables.nft"
    fi
    if [ -x "${ROOTFS}/etc/local.d/10-rootfs-resize.start" ]; then
        check_ok "local.d rootfs-resize 可执行"
    else
        check_fail "local.d rootfs-resize 不可执行"
    fi
    if grep -q 'udhcpc_' "${ROOTFS}/etc/conf.d/net" 2>/dev/null; then
        check_ok "netifrc udhcpc -b"
    else
        check_fail "netifrc 未配置 udhcpc -b"
    fi
    if grep -q 'need localmount net\.' "${ROOTFS}/etc/init.d/dnsmasq" 2>/dev/null; then
        check_ok "dnsmasq 只依赖 LAN 接口"
    else
        check_fail "dnsmasq 仍 need net"
    fi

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
                if [ "${_mode_}" = "600" ]; then check_ok "api.secret 0600"; else check_fail "api.secret 权限不是 600"; fi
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
            if grep -q '"type": "http"' "${ROOTFS}/etc/sing-box/config.json" 2>/dev/null; then
                check_ok "nas-proxy outbound"
            else
                check_fail "缺少 nas-proxy outbound"
            fi
            if grep -q '"level": "error"' "${ROOTFS}/etc/sing-box/config.json" 2>/dev/null && \
               grep -q '"output": "/dev/null"' "${ROOTFS}/etc/sing-box/config.json" 2>/dev/null && \
               ! grep -q '"experimental"' "${ROOTFS}/etc/sing-box/config.json" 2>/dev/null; then
                check_ok "sing-box 日志 error + /dev/null，无 cache_file"
            else
                check_fail "sing-box 日志/缓存配置不符合预期"
            fi
            if in_root /usr/local/bin/sing-box check -c /etc/sing-box/config.json >/dev/null 2>&1; then
                check_ok "sing-box check"
            else
                check_fail "sing-box check 失败"
            fi
            if init_is_enabled sing-box default; then check_ok "sing-box"; else check_fail "sing-box 未启用"; fi
            ;;
    esac

    if infra_is_yunshu; then
        check_file /etc/local.d/20-vpn-fakeip-route.start
        if [ -f "${ROOTFS}/etc/local.d/20-vpn-fakeip-route.start" ]; then
            if grep -q '__[A-Z_]\+__' "${ROOTFS}/etc/local.d/20-vpn-fakeip-route.start"; then
                check_fail "yunshu 路由脚本有未替换占位符"
            else
                check_ok "yunshu 路由脚本占位符已替换"
            fi
            if [ -x "${ROOTFS}/etc/local.d/20-vpn-fakeip-route.start" ]; then
                check_ok "yunshu 路由脚本可执行"
            else
                check_fail "yunshu 路由脚本不可执行"
            fi
        fi
        check_file /etc/dnsmasq.d/30-vpn-fakeip.conf
        check_file /etc/dnsmasq.d/31-vpn-fakeip-aaaa.conf
        if [ -f "${ROOTFS}/etc/dnsmasq.d/30-vpn-fakeip.conf" ]; then
            if grep -q '^server=/' "${ROOTFS}/etc/dnsmasq.d/30-vpn-fakeip.conf"; then
                check_ok "yunshu 分流域名配置非空"
            else
                check_fail "yunshu 分流域名配置为空（gen-vpn-domains 可能未运行）"
            fi
        fi
        if init_is_enabled local default; then check_ok "local（yunshu 路由脚本的执行者）"; else check_fail "local 未启用"; fi
    fi

    check_summary
}
