#!/bin/sh
# growpart.sh —— 把最后一个分区扩到块设备末尾（幂等）
#
# 用法: growpart <disk> <partnum>
#   成功 / 无需处理返回 0；参数或环境错误返回 1；分区不是最后一个返回 2。
#   rootfs-resize.sh 以 `|| true` 调用，失败不影响开机流程。
#
# 为什么需要它（nanopi-r3s-img）：
#   assemble-img.sh 先在镜像文件里用 sgdisk 建 GPT，再 dd 到 SD 卡。
#   烧录到更大的卡时，磁盘上的备份 GPT 仍停在镜像末尾，内核对磁盘容量
#   的认知与真实卡不符 —— 分区无法扩到卡尾。因此：
#     1) GPT：若备份 GPT 不在设备末尾，先 `sfdisk --relocate gpt-bak-std`
#        把它迁到设备末尾；
#     2) `printf ', +\n' | sfdisk --force --no-reread -N <n>` 把分区扩满；
#     3) `partx -u` / `blockdev --rereadpt` 通知内核（挂载中的根分区只能
#        走 BLKPG，由 partx 完成）。
#   DOS 分区表同样支持（最大扇区 = 设备扇区数 - 1），扩展分区拒绝操作。
#
# 依赖：util-linux（sfdisk >= 2.38 的 --relocate / --getsz / partx）。

set -eu

_disk_="${1:-}"
_pnum_="${2:-}"

_die_() { echo "growpart: $*" >&2; exit 1; }

[ -n "${_disk_}" ] && [ -n "${_pnum_}" ] || {
    echo "用法: $0 <disk> <partnum>" >&2
    exit 1
}
[ -b "${_disk_}" ] || _die_ "不是块设备: ${_disk_}"
_disk_="$(readlink -f "${_disk_}" 2>/dev/null || printf '%s' "${_disk_}")"
case "${_pnum_}" in ''|*[!0-9]*) _die_ "分区号必须是数字: ${_pnum_}" ;; esac
command -v sfdisk   >/dev/null 2>&1 || _die_ "缺少 sfdisk（util-linux >= 2.38）"
command -v blockdev >/dev/null 2>&1 || _die_ "缺少 blockdev（util-linux）"

# 分区设备名：mmcblk0 → p1，sda → 1
_name_="${_disk_##*/}"
case "${_name_}" in
    *[0-9]) _part_="${_disk_}p${_pnum_}" ;;
    *)      _part_="${_disk_}${_pnum_}" ;;
esac

# 解析 sfdisk --dump
#   分区行: "/dev/mmcblk0p1 : start=  32768, size= 262144, type=..."
_dump_=$(sfdisk --dump "${_disk_}" 2>/dev/null) || _die_ "读取分区表失败: ${_disk_}"
_label_=$(printf '%s\n' "${_dump_}" | sed -n 's/^label:[[:space:]]*//p' | head -n1)
[ -n "${_label_}" ] || _die_ "无法识别分区表: ${_disk_}"
_ss_=$(printf '%s\n' "${_dump_}" | sed -n 's/^sector-size:[[:space:]]*//p' | head -n1)
case "${_ss_}" in ''|*[!0-9]*) _ss_=512 ;; esac

_line_=$(printf '%s\n' "${_dump_}" | awk -v dev="${_part_}" '$1 == dev { print; exit }')
[ -n "${_line_}" ] || _die_ "分区表中找不到 ${_part_}"
_start_=$(printf '%s\n' "${_line_}" | sed 's/.*start= *\([0-9][0-9]*\).*/\1/')
_size_=$(printf '%s\n' "${_line_}" | sed 's/.*size= *\([0-9][0-9]*\).*/\1/')
_type_=$(printf '%s\n' "${_line_}" | sed 's/.*type=\([^,]*\).*/\1/')
case "${_start_}${_size_}" in *[!0-9]*|'') _die_ "解析 ${_part_} 的 start/size 失败" ;; esac

# 必须是最后一个分区（否则中间分区扩容会与后续分区重叠）
_last_end_=$(printf '%s\n' "${_dump_}" | awk '
    / : start=/ {
        s = $0; sub(/.*start= */, "", s); sub(/,.*/, "", s)
        z = $0; sub(/.*size= */, "", z); sub(/,.*/, "", z)
        e = s + z - 1
        if (e > max) max = e
    }
    END { print max + 0 }')
_cur_end_=$(( _start_ + _size_ - 1 ))
if [ "${_cur_end_}" -lt "${_last_end_}" ]; then
    echo "growpart: ${_part_} 不是最后一个分区（末尾 ${_cur_end_} < ${_last_end_}），拒绝扩容" >&2
    exit 2
fi

# 设备最大可用扇区（以 dump 的扇区单位计）
#   GPT：备份 GPT 占末尾 33 扇区，最后一个可用 LBA = 扇区数 - 34
#   DOS：最后扇区 = 扇区数 - 1
_dev_bytes_=$(( $(blockdev --getsz "${_disk_}") * 512 ))
case "${_label_}" in
    gpt)
        _max_=$(( _dev_bytes_ / _ss_ - 34 ))
        ;;
    dos)
        case "${_type_}" in
            5|f|85|0x5|0xf|0x85)
                _die_ "扩展分区（type=${_type_}）不支持扩容"
                ;;
        esac
        _max_=$(( _dev_bytes_ / _ss_ - 1 ))
        ;;
    *)
        _die_ "不支持的分区表: ${_label_}"
        ;;
esac
[ "${_max_}" -gt "${_start_}" ] || _die_ "设备可用扇区异常（max=${_max_} start=${_start_}）"

# GPT：备份 GPT 不在设备末尾时先迁移（否则 sfdisk 认为磁盘已到尾）
if [ "${_label_}" = "gpt" ]; then
    _last_lba_=$(printf '%s\n' "${_dump_}" | sed -n 's/^last-lba:[[:space:]]*//p' | head -n1)
    case "${_last_lba_}" in ''|*[!0-9]*) _die_ "无法解析 GPT last-lba" ;; esac
    if [ "${_last_lba_}" -ne "${_max_}" ]; then
        echo "growpart: 备份 GPT 不在设备末尾（last-lba=${_last_lba_} 应为 ${_max_}），迁移备份 GPT"
        sfdisk --relocate gpt-bak-std --force "${_disk_}" >/dev/null \
            || _die_ "迁移备份 GPT 失败（util-linux 需 >= 2.38）"
    fi
fi

if [ "${_cur_end_}" -ge "${_max_}" ]; then
    echo "growpart: ${_part_} 已在磁盘末尾（end=${_cur_end_} max=${_max_}），无需扩容"
    exit 0
fi

echo "growpart: 扩容 ${_part_}: ${_size_} 扇区 → ${_max_}（末尾 ${_cur_end_} → ${_max_}）"
printf ', +\n' | sfdisk --force --no-reread -N "${_pnum_}" "${_disk_}" >/dev/null \
    || _die_ "sfdisk 扩容失败"
sync
blockdev --flushbufs "${_disk_}" 2>/dev/null || true

# 回读校验：分区表确实变大且到磁盘末尾
_new_dump_=$(sfdisk --dump "${_disk_}" 2>/dev/null) || _die_ "扩容后读取分区表失败"
_new_line_=$(printf '%s\n' "${_new_dump_}" | awk -v dev="${_part_}" '$1 == dev { print; exit }')
_new_size_=$(printf '%s\n' "${_new_line_}" | sed 's/.*size= *\([0-9][0-9]*\).*/\1/')
case "${_new_size_}" in ''|*[!0-9]*) _die_ "扩容后解析 ${_part_} 的 size 失败" ;; esac
[ "${_new_size_}" -gt "${_size_}" ] || _die_ "sfdisk 未改变分区大小（${_size_} → ${_new_size_}）"
_new_end_=$(( _start_ + _new_size_ - 1 ))
[ "${_new_end_}" -eq "${_max_}" ] \
    || _die_ "分区未扩到磁盘末尾（end=${_new_end_} max=${_max_}）"

# 通知内核：挂载中的分区 rereadpt 会 EBUSY，优先 partx（BLKPG）；
# blockdev --getsz 固定以 512 字节扇区计数。
_notify_kernel() {
    if command -v partx >/dev/null 2>&1; then
        partx -u --nr "${_pnum_}" "${_disk_}" 2>/dev/null || \
            partx -u "${_disk_}" 2>/dev/null || true
    fi
    blockdev --rereadpt "${_disk_}" 2>/dev/null || true
}
_expect_512=$(( _new_size_ * _ss_ / 512 ))
_i_=0
_kernel_sz_=""
while [ "${_i_}" -lt 3 ]; do
    _notify_kernel
    _kernel_sz_="$(blockdev --getsz "${_part_}" 2>/dev/null || true)"
    case "${_kernel_sz_}" in ''|*[!0-9]*) _kernel_sz_="" ;; esac
    [ "${_kernel_sz_}" = "${_expect_512}" ] && break
    sleep 1
    _i_=$((_i_ + 1))
done
if [ "${_kernel_sz_}" != "${_expect_512}" ]; then
    _die_ "内核分区大小未更新（内核=${_kernel_sz_:-未知} 期望=${_expect_512} 个 512B 扇区）"
fi

echo "growpart: 完成（${_part_} 现有 ${_kernel_sz_} 个 512B 扇区）"
