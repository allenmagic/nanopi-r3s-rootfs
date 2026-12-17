#!/bin/sh
# run-distro.sh —— 统一流水线入口
#
# 用法: run-distro.sh <distro> [--dry-run]
set -eu

KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
export KIT_ROOT

DISTRO=""
DRY_RUN=0
for _arg_ in "$@"; do
    case "${_arg_}" in
        --dry-run) DRY_RUN=1 ;;
        -h|--help) sed -n '2,5p' "$0"; exit 0 ;;
        -*) die "未知参数: ${_arg_}" ;;
        *) [ -z "${DISTRO}" ] || die "多余参数: ${_arg_}"; DISTRO="${_arg_}" ;;
    esac
done
[ -n "${DISTRO}" ] || { echo "用法: $0 <distro> [--dry-run]" >&2; exit 2; }
export DISTRO DRY_RUN

DISTRO_DIR="${KIT_ROOT}/distros/${DISTRO}"
[ -f "${DISTRO_DIR}/meta.conf" ] || { echo "找不到 ${DISTRO_DIR}/meta.conf" >&2; exit 2; }

. "${KIT_ROOT}/lib/common.sh"

# ---------- 加载 meta ----------
# shellcheck disable=SC1090
. "${DISTRO_DIR}/meta.conf"
: "${DISTRO_NAME:?meta.conf 缺少 DISTRO_NAME}"
: "${BOOTSTRAP:?meta.conf 缺少 BOOTSTRAP}"
: "${PM:?meta.conf 缺少 PM}"
: "${INIT:?meta.conf 缺少 INIT}"
: "${NETWORK:?meta.conf 缺少 NETWORK}"
ARTIFACT="${ARTIFACT:-rootfs}"
SUPPORT_LEVEL="${SUPPORT_LEVEL:-experimental}"
INFRA="${INFRA:-base}"
ARCH="${ARCH:-aarch64}"
BUILD_BASE="${BUILD_BASE:-${KIT_ROOT}/build}"
ROOTFS="${ROOTFS:-${BUILD_BASE}/${DISTRO}/${DISTRO}-rootfs}"
PACK="${PACK:-0}"
OUTPUT="${OUTPUT:-${ROOTFS}-minimal.tar.xz}"
export ARTIFACT SUPPORT_LEVEL INFRA ARCH BUILD_BASE ROOTFS PACK OUTPUT

# ---------- 加载公共能力 ----------
. "${KIT_ROOT}/lib/pkglists.sh"
. "${KIT_ROOT}/lib/download.sh"
. "${KIT_ROOT}/lib/render.sh"
. "${KIT_ROOT}/lib/scripts.sh"
. "${KIT_ROOT}/lib/vendor-image.sh"
. "${KIT_ROOT}/lib/check.sh"
[ -f "${KIT_ROOT}/lib/pm/${PM}.sh" ] || die "不支持的 PM=${PM}"
. "${KIT_ROOT}/lib/pm/${PM}.sh"
[ -f "${KIT_ROOT}/lib/init/${INIT}.sh" ] || die "不支持的 INIT=${INIT}"
. "${KIT_ROOT}/lib/init/${INIT}.sh"

# ---------- 默认钩子（adapter.sh 可覆盖） ----------
adapter_bootstrap() {
    if is_dry_run; then
        log "[dry-run] bootstrap (adapter 未实现)"
        return 0
    fi
    die "adapter_bootstrap 未实现"
}

adapter_prepare() {
    if is_dry_run; then
        log "[dry-run] prepare chroot"
        return 0
    fi
    chroot_prepare
}

adapter_install_packages() {
    if [ -f "${DISTRO_DIR}/package.list" ]; then
        pkglist_install "${DISTRO_DIR}/package.list"
    fi
}

adapter_deploy_config() {
    deploy_overlay base
    if infra_is_yunshu; then
        deploy_overlay yunshu
    fi
}

adapter_render_config() {
    render_placeholders "${ROOTFS}"
    # yunshu：只把分流域名的 DNS 送给 YunShu tun0 的 10.251.1.1，
    # 其余域名走 base 的公共上游；YunShu 返回的 Fake-IP 经 198.18/15 路由进 tun0。
    if infra_is_yunshu && ! is_dry_run; then
        _gen_="${KIT_ROOT}/scripts/gen-vpn-domains.sh"
        _txt_="${KIT_ROOT}/mode/yunshu/yunshu-domains.txt"
        [ -f "${_gen_}" ] || die "缺少 ${_gen_}"
        [ -f "${_txt_}" ] || die "缺少分流域名清单 ${_txt_}"
        # 清单部署到 rootfs，便于运行期增删后重新生成 dnsmasq 规则
        mkdir -p "${ROOTFS}/etc/yunshu"
        cp -f "${_txt_}" "${ROOTFS}/etc/yunshu/yunshu-domains.txt"
        sh "${_gen_}" \
            --txt "${ROOTFS}/etc/yunshu/yunshu-domains.txt" \
            --out "${ROOTFS}/etc/dnsmasq.d/30-vpn-fakeip.conf" \
            --aaaa-out "${ROOTFS}/etc/dnsmasq.d/31-vpn-fakeip-aaaa.conf" \
            --upstream "10.251.1.1#53"
    elif infra_is_yunshu; then
        log "[dry-run] gen-vpn-domains -> etc/dnsmasq.d/30-vpn-fakeip.conf (upstream 10.251.1.1#53)"
    fi
}

adapter_install_scripts() {
    install_runtime_scripts "${ROOTFS}" "${KIT_ROOT}/scripts"
}

# yunshu：构建期把容器镜像固化进 rootfs（离线首启、按 digest 可复现）。
# 仅 yunshu 模式执行；其他模式是 no-op。YUNSHU_VENDOR=0 可跳过（本地无 skopeo 时）。
adapter_vendor_image() {
    infra_is_yunshu || return 0
    case "${YUNSHU_VENDOR:-1}" in
        0|no|false) log "YUNSHU_VENDOR=${YUNSHU_VENDOR}，跳过镜像固化"; return 0 ;;
    esac
    _ref_="${YUNSHU_IMAGE:-ccr.ccs.tencentyun.com/allenmagic/yunshu:arm64}"
    vendor_image "${_ref_}" "${ROOTFS}/usr/lib/yunshu"
}

adapter_setup_system() {
    if is_dry_run; then
        log "[dry-run] setup_system (adapter 可覆盖)"
        return 0
    fi
    warn "adapter_setup_system 未覆盖（root 密码/SSH/串口/hostname 需发行版处理）"
}

adapter_configure_network() {
    if is_dry_run; then
        log "[dry-run] configure_network (adapter 未实现)"
        return 0
    fi
    die "adapter_configure_network 未实现"
}

adapter_enable_services() {
    for _s_ in $(services_base_for_infra); do
        init_enable "${_s_}"
    done
}

adapter_inject_secrets() {
    if is_dry_run; then
        log "[dry-run] inject secrets"
        return 0
    fi
    if [ -x "${ROOTFS}/inject-secrets.sh" ]; then
        in_root /bin/sh /inject-secrets.sh
    fi
}

adapter_check() {
    if is_dry_run; then
        log "[dry-run] check"
        return 0
    fi
    checks_common
    check_summary
}

adapter_pack() {
    [ "${PACK}" = "1" ] || return 0
    if is_dry_run; then
        log "[dry-run] pack -> ${OUTPUT}"
        return 0
    fi
    [ -f "${KIT_ROOT}/lib/slim-rootfs.sh" ] || die "缺少 lib/slim-rootfs.sh"
    "${KIT_ROOT}/lib/slim-rootfs.sh" "${ROOTFS}" "${OUTPUT}"
}

adapter_build_image() {
    if is_dry_run; then
        log "[dry-run] build_image (adapter 未实现)"
        return 0
    fi
    die "adapter_build_image 未实现"
}

# ---------- 发行版适配器 ----------
if [ -f "${DISTRO_DIR}/adapter.sh" ]; then
    . "${DISTRO_DIR}/adapter.sh"
fi

# ---------- 流水线 ----------
log "distro=${DISTRO_NAME} pm=${PM} init=${INIT} network=${NETWORK} infra=${INFRA} arch=${ARCH}"
log "artifact=${ARTIFACT} support=${SUPPORT_LEVEL} dry_run=${DRY_RUN}"

if [ "${ARTIFACT}" = "image" ]; then
    log "==> image"
    adapter_build_image
    exit 0
fi

if [ "${DRY_RUN}" != "1" ]; then
    mkdir -p "${BUILD_BASE}"
    trap 'chroot_cleanup' EXIT INT TERM HUP
fi

for _stage_ in bootstrap prepare packages deploy render scripts vendor system network services secrets check; do
    log "==> ${_stage_}"
    case "${_stage_}" in
        bootstrap) adapter_bootstrap ;;
        prepare)   adapter_prepare ;;
        packages)  adapter_install_packages ;;
        deploy)    adapter_deploy_config ;;
        render)    adapter_render_config ;;
        scripts)   adapter_install_scripts ;;
        vendor)    adapter_vendor_image ;;
        system)    adapter_setup_system ;;
        network)   adapter_configure_network ;;
        services)  adapter_enable_services ;;
        secrets)   adapter_inject_secrets ;;
        check)     adapter_check ;;
        *)         die "未知阶段: ${_stage_}" ;;
    esac || die "阶段失败: ${_stage_}"
done

# slim-rootfs 会拒绝仍有挂载点的 rootfs，打包前先卸载 chroot 的 bind mount
chroot_cleanup

if [ "${PACK}" = "1" ]; then
    log "==> pack"
    adapter_pack
fi

log "完成"
