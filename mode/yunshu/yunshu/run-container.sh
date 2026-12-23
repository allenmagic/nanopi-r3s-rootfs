#!/bin/sh
# 直接使用 podman 管理 YunShu 容器。
#
# 不使用 podman-compose：podman-compose 是 Python 程序，会额外拉入
# python + PyYAML + python-dotenv；本模式只有一个容器，直接用 podman run
# 更精简，也避免在 OpenRC rootfs 里维护 Python 运行时。
set -eu

ENVFILE="${YUNSHU_ENVFILE:-/etc/yunshu/yunshu.env}"
[ -f "${ENVFILE}" ] || { echo "缺少 ${ENVFILE}" >&2; exit 1; }
# shellcheck disable=SC1090
. "${ENVFILE}"

CONTAINER_NAME="${YUNSHU_CONTAINER_NAME:-yunshu}"
: "${YUNSHU_IMAGE:?YUNSHU_IMAGE 未设置}"
: "${YUNSHU_HOSTNAME:=nanopi-r3s-yunshu}"

# ---- 存储/状态目录 ----
# SquashFS 镜像的 / 是 overlay：容器存储、YunShu 状态这类大目录/高频写入
# 必须落在真实 ext4（/mnt/rw/data），否则会 copy-up 进 overlay upper，
# 既占双份空间，也可能触发 overlay 嵌套 overlay。
# ext4 单分区镜像（/ 不是 overlay）继续用传统路径。
_data_dir() {
    if [ "$(findmnt -no FSTYPE / 2>/dev/null || true)" = "overlay" ] \
        && [ -d /mnt/rw/data ]; then
        printf '%s' /mnt/rw/data
    fi
}
_DATA_DIR="$(_data_dir)"

: "${YUNSHU_STATE_DIR:=}"
if [ -z "${YUNSHU_STATE_DIR}" ]; then
    if [ -n "${_DATA_DIR}" ]; then
        YUNSHU_STATE_DIR="${_DATA_DIR}/yunshu"
    else
        YUNSHU_STATE_DIR=/var/lib/yunshu
    fi
fi

: "${YUNSHU_STORAGE_ROOT:=}"
if [ -z "${YUNSHU_STORAGE_ROOT}" ]; then
    if [ -n "${_DATA_DIR}" ]; then
        YUNSHU_STORAGE_ROOT="${_DATA_DIR}/containers"
    else
        YUNSHU_STORAGE_ROOT=/var/lib/containers/storage
    fi
fi
: "${YUNSHU_RUNROOT:=/run/containers/storage}"

mkdir -p "${YUNSHU_STATE_DIR}" "${YUNSHU_STORAGE_ROOT}" "${YUNSHU_RUNROOT}"

# 所有 podman 调用统一带 --root/--runroot（等价于 storage.conf 的
# graphroot/runroot 覆盖），保证镜像层落在 p3 的真实 ext4 上。
podman() {
    command podman --root "${YUNSHU_STORAGE_ROOT}" --runroot "${YUNSHU_RUNROOT}" "$@"
}
# 构建期固化的镜像归档：SquashFS + overlay 布局落在 p4 可写数据分区
# /mnt/rw/data/images/yunshu/（不占只读 rootfs，可随时删除/更新）；
# ext4 单分区根可写，沿用 /usr/lib/yunshu。缺失时回退在线拉取。
if [ -n "${_DATA_DIR}" ]; then
    : "${YUNSHU_IMAGE_DIR:=${_DATA_DIR}/images/yunshu}"
else
    : "${YUNSHU_IMAGE_DIR:=/usr/lib/yunshu}"
fi
YUNSHU_IMAGE_TAR="${YUNSHU_IMAGE_TAR:-${YUNSHU_IMAGE_DIR}/image.tar}"
MACHINE_ID=/etc/yunshu/machine-id
RESOLV=/etc/yunshu/resolv.conf

# overlay 根上，默认 graphroot（/var/lib/containers/storage）落在 overlayfs，
# `podman ps/info` 等不带 --root 的命令会报
# "overlay is not supported over overlayfs"。这里把它指向 p3 的真实 ext4。
_ensure_default_storage() {
    [ -n "${_DATA_DIR}" ] || return 0
    _default=/var/lib/containers/storage
    mkdir -p /var/lib/containers "${_DATA_DIR}/containers"
    [ -L "$_default" ] && return 0
    [ -e "$_default" ] && rm -rf "$_default"
    ln -s "${_DATA_DIR}/containers" "$_default"
}

_ensure_tun_dev() {
    mkdir -p /dev/net "${YUNSHU_STATE_DIR}"
    [ -e /dev/net/tun ] || mknod /dev/net/tun c 10 200
    chmod 666 /dev/net/tun
}

_running() {
    [ "$(podman inspect -f '{{.State.Running}}' "${CONTAINER_NAME}" 2>/dev/null || true)" = "true" ]
}

# 首次启动把固化的镜像 load 进 podman storage，之后 --pull=never 完全离线。
# 镜像已在 storage 里时跳过（重启不重复 load，节省 SD 卡 IO）。
_ensure_image() {
    if podman image exists "${YUNSHU_IMAGE}" 2>/dev/null; then
        return 0
    fi
    _img_tar="${YUNSHU_IMAGE_TAR}"
    # 兼容旧 rootfs 内置路径（历史镜像 / ext4 镜像）
    if [ ! -f "${_img_tar}" ] && [ -f /usr/lib/yunshu/image.tar ] && \
       [ "${_img_tar}" != "/usr/lib/yunshu/image.tar" ]; then
        _img_tar=/usr/lib/yunshu/image.tar
    fi
    if [ -f "${_img_tar}" ]; then
        echo "[yunshu] load 镜像: ${_img_tar}" >&2
        if ! podman load -i "${_img_tar}" >/dev/null; then
            echo "[yunshu] podman load 失败，回退在线拉取" >&2
            return 1
        fi
        return 0
    fi
    echo "[yunshu] 未找到固化镜像 ${_img_tar}，回退在线拉取" >&2
    return 1
}

start() {
    _ensure_default_storage
    _ensure_tun_dev
    # 服务被重复拉起时不要无谓重建容器（runit 在 vpn-routes 退出后会重跑 run）。
    if _running; then
        return 0
    fi
    # 镜像缺失时 load；load 失败才允许 podman 联网拉取
    _pull_="never"
    if ! _ensure_image; then
        _pull_="missing"
    fi
    podman rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
    podman run -d \
        --name "${CONTAINER_NAME}" \
        --network host \
        --hostname "${YUNSHU_HOSTNAME}" \
        --restart unless-stopped \
        --pull="${_pull_}" \
        --device /dev/net/tun \
        --cap-add NET_ADMIN \
        --cap-add NET_RAW \
        --cap-add SYS_ADMIN \
        -v "${YUNSHU_STATE_DIR}:/var/lib/yunshu" \
        -v "${MACHINE_ID}:/etc/machine-id:ro" \
        -v "${RESOLV}:/etc/resolv.conf:ro" \
        -e "YUNSHU_CORP_CODE=${YUNSHU_CORP_CODE:-}" \
        -e "YUNSHU_SP_ADDR=${YUNSHU_SP_ADDR:-}" \
        "${YUNSHU_IMAGE}"
}

stop() {
    podman stop -t 10 "${CONTAINER_NAME}" >/dev/null 2>&1 || true
    podman rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
}

status() {
    _running
}

case "${1:-start}" in
    start)  start ;;
    stop)   stop ;;
    status) status ;;
    *)
        echo "用法: $0 {start|stop|status}" >&2
        exit 2
        ;;
esac