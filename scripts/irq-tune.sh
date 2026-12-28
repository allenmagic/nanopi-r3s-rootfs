#!/bin/sh
# /usr/local/bin/irq-tune — R3S 网卡 IRQ/RPS 绑定（幂等，可反复执行）
#
# 用法: irq-tune [wan_if] [lan_if]
#
# 分配策略（4 核）：
#   - CPU0：系统 / 其它杂项中断，不承接 eth0/eth1 硬中断与 RPS；
#   - eth0（WAN，stmmac）：全部 IRQ → CPU1；
#   - eth1（LAN，r8169）：全部 IRQ → CPU2；
#   - eth0/eth1 的 rx 队列 RPS 掩码 → CPU1-3（0xe）；
#   - 其余 USB 网卡（如 eth2/cdc_ether）没有独立 IRQ 行：其父 xHCI 控制器
#     中断（xhci-hcd:usbN）→ CPU3，并且该网卡 RPS → CPU3（0x8）。
#
# 说明：
#   - 接口/驱动在 open 时才 request_irq，接口未 up 时找不到 IRQ 行属正常，
#     本脚本静默跳过，由 local.d 补抽与 network-watchdog 周期重跑兜底；
#   - 只改网卡 IRQ/RPS，不触碰虚拟接口（tun0/ts0/tailscale0/veth/lo）
#     及 stmmac 的 PHY GPIO 中断（stmmac-0:01）。
set -u

WAN_IF="${1:-${WAN_IF:-eth0}}"
LAN_IF="${2:-${LAN_IF:-eth1}}"
WAN_CPU="${WAN_CPU:-1}"
LAN_CPU="${LAN_CPU:-2}"
OTHER_CPU="${OTHER_CPU:-3}"
RPS_MASK="${RPS_MASK:-e}"
OTHER_RPS_MASK="${OTHER_RPS_MASK:-8}"

log_err() {
    command -v logger >/dev/null 2>&1 && logger -t irq-tune "$*" 2>/dev/null || true
}

# 从 /proc/interrupts 找出匹配动作名的全部 IRQ 号。
# 匹配规则：动作名完全等于 name，或以 "name:" / "name-" 开头。
# 例：eth0 -> eth0、eth0:mac、eth0:rx-0；xhci-hcd:usb2 -> 精确匹配。
find_irqs() {
    awk -v dev="$1" '
        /^[ \t]*[0-9]+:/ {
            line = $0
            sub(/^[ \t]*/, "", line)
            irq = line; sub(/:.*/, "", irq)
            rest = line; sub(/^[0-9]+:/, "", rest)
            n = split(rest, tok, /[ \t]+/)
            for (i = 1; i <= n; i++) {
                if (tok[i] == dev || index(tok[i], dev ":") == 1 ||
                    index(tok[i], dev "-") == 1) {
                    print irq
                    break
                }
            }
        }' /proc/interrupts
}

pin_irqs() {
    _name_="$1"
    _cpu_="$2"
    _mask_="$(printf '%x' "$((1 << _cpu_))")"

    for _irq_ in $(find_irqs "$_name_"); do
        _p_="/proc/irq/${_irq_}/smp_affinity"
        [ -w "$_p_" ] || continue
        printf '%s\n' "$_mask_" > "$_p_" 2>/dev/null || \
            log_err "irq ${_irq_} (${_name_}) -> CPU${_cpu_} 失败"
    done
}

apply_rps() {
    _dev_="$1"
    _mask_="$2"
    for _q_ in /sys/class/net/"$_dev_"/queues/rx-*/rps_cpus; do
        [ -e "$_q_" ] || continue
        printf '%s\n' "$_mask_" > "$_q_" 2>/dev/null || true
    done
}

# USB 网卡没有自己的 /proc/interrupts 行，其收包由父 xHCI 控制器中断驱动。
# 从 sysfs 取 USB 总线号（如 usb2），绑定 xhci-hcd:usb2 到 CPU3，
# 并把该网口的 RPS 掩码设为 OTHER_RPS_MASK（CPU3）。
pin_usb_netdev() {
    _dev_="$1"
    [ -L "/sys/class/net/${_dev_}/device" ] || return 0
    _p_="$(readlink -f "/sys/class/net/${_dev_}/device" 2>/dev/null)" || return 0
    case "$_p_" in
        */usb[0-9]*/*) ;;
        *) return 0 ;;
    esac
    _bus_="$(printf '%s\n' "$_p_" | sed 's#.*/\(usb[0-9][0-9]*\)/.*#\1#')"
    case "$_bus_" in
        usb[0-9]*) pin_irqs "xhci-hcd:${_bus_}" "$OTHER_CPU" ;;
    esac
    apply_rps "$_dev_" "$OTHER_RPS_MASK"
}

pin_irqs "$WAN_IF" "$WAN_CPU"
apply_rps "$WAN_IF" "$RPS_MASK"
pin_irqs "$LAN_IF" "$LAN_CPU"
apply_rps "$LAN_IF" "$RPS_MASK"

# 其余接口中只处理 USB 网卡；lo/虚拟接口无 device 链接或不在 usb 总线上，直接跳过
for _nd_ in /sys/class/net/*; do
    [ -e "$_nd_" ] || continue
    _n_="${_nd_##*/}"
    case "$_n_" in
        "$WAN_IF"|"$LAN_IF"|lo) continue ;;
    esac
    pin_usb_netdev "$_n_"
done

exit 0
