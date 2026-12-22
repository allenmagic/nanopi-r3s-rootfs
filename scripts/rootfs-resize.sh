#!/bin/sh
# rootfs-resize —— 把根分区 / overlay 可写分区扩到 SD 卡实际大小（幂等）
# 依赖 growpart / resize2fs；内核需 BLK_DEV_WRITE_MOUNTED=y
#
# 支持两种镜像布局：
#   1) ext4 单分区：/ 直接在块设备上 → 扩容该分区并 resize2fs /
#   2) SquashFS + OverlayFS：/ 是 overlay，upper 在 /mnt/rw（ext4 p3）
#      → 扩容 upper 所属分区，并 resize2fs 该分区设备（在线扩容）

set -e

# runit 没有依赖排序；写一个完成标记供 yunshu 等服务等待首启扩容结束。
# 所有退出路径（含无需扩容）都会触发。
trap ': > /run/.rootfs-resized 2>/dev/null || true' EXIT

# openrc 的 local 服务 PATH 不含 sbin，而 gentoo 的 growpart 装在 /usr/sbin
PATH="/usr/local/sbin:/usr/sbin:/sbin:${PATH}"
export PATH

_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"

if [ "$_fstype" = "overlay" ]; then
    # /proc/mounts 的 overlay 行形如：
    #   overlay / overlay ro,...,upperdir=/mnt/rw/upper,workdir=/mnt/rw/work,...
    _upper="$(sed -n 's/.*upperdir=\([^ ,\\]*\).*/\1/p' /proc/mounts 2>/dev/null | head -n1)"
    [ -n "$_upper" ] || exit 0
    _rwdir="$(dirname "$_upper")"
    _src="$(findmnt -no SOURCE "$_rwdir" 2>/dev/null || true)"
    [ -n "$_src" ] || exit 0
    # tmpfs 回退时 SOURCE=tmpfs，下面的 [ -b ] 会直接退出
    _tag="overlay-resize"
else
    # 必须传 /proc/mounts 里的原名：resize2fs 靠字符串比对判断是否已挂载
    _src="$(findmnt -no SOURCE / 2>/dev/null)"
    [ -n "$_src" ] || _src=/dev/root
    _tag="rootfs-resize"
fi

_real="$(readlink -f "$_src")"
[ -b "$_real" ] || exit 0

_disk="/dev/$(lsblk -no PKNAME "$_real" 2>/dev/null)"
[ -b "$_disk" ] || exit 0

_pnum="${_real##*"$(basename "$_disk")"p}"
case "$_pnum" in ''|*[!0-9]*) exit 0 ;; esac

# 真实空闲须减去分区起始扇区，否则起始偏移会被当成未分配空间
_pname="$(basename "$_real")"
_free_sectors=$(( $(cat "/sys/class/block/$(basename "$_disk")/size") \
                  - $(cat "/sys/class/block/$_pname/start") \
                  - $(cat "/sys/class/block/$_pname/size") ))

# 给备份 GPT 留 1MiB
if [ "$_free_sectors" -lt 2048 ]; then
    exit 0
fi

echo "[${_tag}] ${_disk} 未分配 $(( _free_sectors / 2048 )) MiB，开始扩容 ${_real}"

# 分区扩到磁盘末尾（起始扇区不变，内核视图一并更新）
growpart "$_disk" "$_pnum" || true

if [ "$_fstype" = "overlay" ]; then
    # p3 已挂载在 /mnt/rw，直接对块设备做在线 resize
    if resize2fs "$_real" >/dev/null 2>&1; then
        echo "[${_tag}] 完成，/mnt/rw 现有 $(df -h /mnt/rw | awk 'NR==2{print $2}')"
    else
        echo "[${_tag}] resize2fs 失败（${_real}）"
        exit 1
    fi
else
    [ -e "$_src" ] || ln -sf "$_real" "$_src"

    if resize2fs "$_src" >/dev/null 2>&1; then
        echo "[${_tag}] 完成，/ 现有 $(df -h / | awk 'NR==2{print $2}')"
    else
        echo "[${_tag}] resize2fs 失败"
        exit 1
    fi
fi
