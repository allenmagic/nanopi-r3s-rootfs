#!/bin/sh
# /usr/local/bin/network-watchdog.sh
# 网络看门狗 —— 监测 WAN/LAN 连通性，断线时自动恢复
#
# 检测逻辑：
#   1. WAN: ping 公网（223.5.5.5），连续 FAILURE_THRESHOLD 次失败才动作，
#      避免上游/ISP 瞬时抖动触发无谓重启
#   2. LAN: 检查接口 IP 配置，异常立即恢复
#   3. WAN 恢复后只拉起未运行的关键服务（ENSURE_SERVICES），
#      不再在断网期间重启 VPN（sing-box 断网时启动容易失败）
#   4. cf-in（sing-box cloudflared inbound）健康检查：进程在跑但连续
#      CFIN_FAIL_THRESHOLD 轮没有任何到 edge :7844 的连接时重启 sing-box
#      （sing-cloudflared 把永久注册错误当作终态，不会自行重试）
#
# 用法:
#   network-watchdog.sh check           # 单次检查
#   network-watchdog.sh daemon-start    # 启动后台守护进程
#   network-watchdog.sh daemon-stop     # 停止守护进程

set -e

# ==================== 配置 ====================
WAN_IF="${WAN_IF:-eth0}"
LAN_IF="${LAN_IF:-eth1}"
# 网卡 IRQ/RPS 绑定脚本：local.d 首次执行，看门狗每轮及接口重启后补跑
IRQ_TUNE="${IRQ_TUNE:-/usr/local/bin/irq-tune}"
# LAN_IP 可由环境变量固定；否则每次检查时动态读取，
# 避免服务早于 systemd-networkd 配置 IP 时把 LAN_IP 永久固化为空。
LAN_IP="${LAN_IP:-}"

PING_TARGET="${PING_TARGET:-223.5.5.5}"
PING_COUNT=3
PING_TIMEOUT=5
CHECK_INTERVAL=300
# 连续失败多少轮才重启 WAN（每轮 CHECK_INTERVAL 秒）
FAILURE_THRESHOLD="${FAILURE_THRESHOLD:-2}"
# 服务未运行时最多尝试启动几次
SERVICE_RETRIES="${SERVICE_RETRIES:-3}"
# WAN 正常后要保证在运行的服务（不存在的服务会被跳过）
ENSURE_SERVICES="${ENSURE_SERVICES:-nftables dnsmasq sing-box}"
# cf-in 连续无活跃 edge 连接多少轮后重启 sing-box
CFIN_FAIL_THRESHOLD="${CFIN_FAIL_THRESHOLD:-2}"
SINGBOX_CONFIG="${SINGBOX_CONFIG:-/etc/sing-box/config.json}"
CFIN_EDGE_PORT="${CFIN_EDGE_PORT:-7844}"

# 日志写 tmpfs /run：SD 卡是易损件，看门狗每轮都会写一行，不能落盘。
# 重启即清空；需要长期留存时由 syslog 的副本提供（logger 那一路）。
LOG_FILE="/run/network-watchdog.log"
PID_FILE="/run/network-watchdog.pid"
FAIL_FILE="/run/network-watchdog.wanfail"
CFIN_FAIL_FILE="/run/network-watchdog.cfinfail"

# ==================== 日志 ====================
log() {
    # /run 不可写（如早期启动、只读根）时不能让 set -e 直接终止看门狗
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "$LOG_FILE" 2>/dev/null || true
    logger -t network-watchdog "$1" 2>/dev/null || true
}

# 幂等重跑网卡 IRQ/RPS 绑定（接口重新注册、IRQ 号变化后恢复亲和性）
tune_network_irq() {
    [ -x "$IRQ_TUNE" ] || return 0
    "$IRQ_TUNE" "$WAN_IF" "$LAN_IF" >/dev/null 2>&1 || true
}

# ==================== 状态 / 服务辅助 ====================
wan_fail_count() {
    cat "$FAIL_FILE" 2>/dev/null || echo 0
}

set_wan_fail_count() {
    echo "$1" > "$FAIL_FILE" 2>/dev/null || true
}

cf_in_fail_count() {
    cat "$CFIN_FAIL_FILE" 2>/dev/null || echo 0
}

set_cf_in_fail_count() {
    echo "$1" > "$CFIN_FAIL_FILE" 2>/dev/null || true
}

cf_in_configured() {
    [ -f "$SINGBOX_CONFIG" ] || return 1
    grep -q '"type"[[:space:]]*:[[:space:]]*"cloudflared"' "$SINGBOX_CONFIG" 2>/dev/null
}

cf_in_connected() {
    # 没有 ss 时无法判断，视为健康，避免误重启
    command -v ss >/dev/null 2>&1 || return 0
    # sing-cloudflared 到 edge 是 UDP（QUIC）或 TCP（HTTP/2）的 :7844 连接
    ss -H -t -u -n -p 2>/dev/null | \
        awk -v port=":${CFIN_EDGE_PORT}" \
            '/sing-box/ && $6 ~ (port "$") { found=1 } END { exit !found }'
}

wan_reachable() {
    ping -c "$PING_COUNT" -W "$PING_TIMEOUT" "$PING_TARGET" >/dev/null 2>&1
}

lan_current_ip() {
    ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1
}

lan_configured() {
    _want_ip_="${LAN_IP:-$(lan_current_ip)}"
    [ -n "$_want_ip_" ] || return 1
    ip addr show "$LAN_IF" 2>/dev/null | grep -q "inet ${_want_ip_}/"
}

service_exists() {
    _svc_="$1"
    if command -v rc-service >/dev/null 2>&1 && \
       rc-service --exists "$_svc_" 2>/dev/null; then
        return 0
    fi
    [ -f "/etc/init.d/$_svc_" ] && return 0
    if command -v systemctl >/dev/null 2>&1 && \
       systemctl list-unit-files "${_svc_}.service" 2>/dev/null | grep -q "${_svc_}"; then
        return 0
    fi
    [ -d "/etc/sv/$_svc_" ] && return 0
    return 1
}

service_running() {
    _svc_="$1"
    if command -v rc-service >/dev/null 2>&1 && \
       rc-service "$_svc_" status >/dev/null 2>&1; then
        return 0
    fi
    if command -v systemctl >/dev/null 2>&1 && \
       systemctl is-active --quiet "$_svc_" 2>/dev/null; then
        return 0
    fi
    if command -v sv >/dev/null 2>&1 && \
       sv status "$_svc_" 2>/dev/null | grep -q '^run:'; then
        return 0
    fi
    if [ -f "/etc/init.d/$_svc_" ] && command -v service >/dev/null 2>&1 && \
       service "$_svc_" status >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

# ensure_service <svc>
#   只在服务未运行时启动，已运行的服务不打扰（避免重启 VPN 造成断流）
ensure_service() {
    _svc_="$1"
    service_exists "$_svc_" || return 0
    service_running "$_svc_" && return 0

    _i_=0
    while [ "$_i_" -lt "$SERVICE_RETRIES" ]; do
        _i_=$((_i_ + 1))
        log "[INFO] 服务 ${_svc_} 未运行，尝试启动（${_i_}/${SERVICE_RETRIES}）"
        rc-service "$_svc_" start 2>/dev/null || \
        service "$_svc_" start 2>/dev/null || \
        systemctl start "$_svc_" 2>/dev/null || \
        sv start "$_svc_" 2>/dev/null || true
        sleep 5
        if service_running "$_svc_"; then
            log "[INFO] ${_svc_} 已启动"
            return 0
        fi
    done
    log "[ERROR] ${_svc_} 启动失败"
    return 1
}

# ==================== 接口恢复 ====================
restart_lan() {
    log "[INFO] 重启 LAN 接口 ${LAN_IF}..."
    # Alpine/Debian: ifupdown
    if command -v ifdown >/dev/null 2>&1; then
        ifdown "$LAN_IF" 2>/dev/null || true
        sleep 1
        ifup "$LAN_IF" 2>/dev/null || true
    # Gentoo: netifrc
    elif command -v rc-service >/dev/null 2>&1 && \
         rc-service --exists "net.${LAN_IF}" 2>/dev/null; then
        rc-service "net.${LAN_IF}" restart 2>/dev/null || true
    # Void/通用: 手动 ip 命令
    else
        ip link set "$LAN_IF" down 2>/dev/null || true
        sleep 1
        ip link set "$LAN_IF" up 2>/dev/null || true
    fi
    tune_network_irq
}

restart_wan() {
    log "[INFO] 重启 WAN 接口 ${WAN_IF}..."
    # Alpine/Debian: ifupdown
    if command -v ifdown >/dev/null 2>&1; then
        ifdown "$WAN_IF" 2>/dev/null || true
        sleep 2
        ifup "$WAN_IF" 2>/dev/null || true
    # Gentoo: netifrc
    elif command -v rc-service >/dev/null 2>&1 && \
         rc-service --exists "net.${WAN_IF}" 2>/dev/null; then
        rc-service "net.${WAN_IF}" restart 2>/dev/null || true
    # Void: dhcpcd
    elif command -v dhcpcd >/dev/null 2>&1; then
        ip link set "$WAN_IF" down 2>/dev/null || true
        sleep 2
        ip link set "$WAN_IF" up 2>/dev/null || true
        dhcpcd "$WAN_IF" 2>/dev/null || true
    # 通用: 手动 ip 命令
    else
        ip link set "$WAN_IF" down 2>/dev/null || true
        sleep 2
        ip link set "$WAN_IF" up 2>/dev/null || true
    fi

    # PPPoE: 重启拨号
    if ip link show ppp0 >/dev/null 2>&1; then
        log "[INFO] 重启 PPPoE 拨号..."
        killall pppd 2>/dev/null || true
        rc-service ppp.wan restart 2>/dev/null || \
        service ppp restart 2>/dev/null || \
        systemctl restart ppp@wan 2>/dev/null || true
    fi
    tune_network_irq
}

# ==================== 检测 + 恢复 ====================
check_and_restart() {
    local lan_ok=0
    local wan_ok=0

    # 每轮兜底重跑（覆盖接口/驱动重新注册、IRQ 号变化等）
    tune_network_irq

    wan_reachable && wan_ok=1
    lan_configured && lan_ok=1

    # LAN 异常立即恢复（WAN 的阈值判断不适用于 LAN IP 丢失）
    if [ "$lan_ok" -eq 0 ]; then
        log "[WARN] LAN 接口异常（${LAN_IF} 上没有 ${LAN_IP:-$(lan_current_ip)}）"
        restart_lan
        if lan_configured; then
            log "[INFO] LAN 已恢复"
        else
            log "[ERROR] LAN 重启后仍异常"
        fi
    fi

    if [ "$wan_ok" -eq 1 ]; then
        _n_=$(wan_fail_count)
        if [ "$_n_" -gt 0 ]; then
            log "[INFO] WAN 已恢复（此前连续失败 ${_n_} 次）"
        fi
        set_wan_fail_count 0
    else
        _n_=$(wan_fail_count)
        _n_=$((_n_ + 1))
        set_wan_fail_count "$_n_"

        if [ "$_n_" -lt "$FAILURE_THRESHOLD" ]; then
            log "[WARN] WAN ping 失败（第 ${_n_}/${FAILURE_THRESHOLD} 次），暂不动作"
            return 0
        fi

        log "[WARN] WAN 连续 ${_n_} 次不可达，重启 WAN 接口..."
        restart_wan
        sleep 10
        if ! wan_reachable; then
            log "[ERROR] WAN 重启后仍不可达，等待下一轮；暂不重启服务"
            return 0
        fi
        log "[INFO] WAN 已恢复"
        set_wan_fail_count 0
    fi

    # WAN 正常后只拉起未运行的服务；已运行的保持不动
    for _svc_ in $ENSURE_SERVICES; do
        ensure_service "$_svc_" || true
    done
    check_cf_in || true
    maybe_airport_update || true
}

# cf-in 健康检查：sing-box 还在跑但所有 cloudflared 连接都永久失败时，
# ensure_service 不会处理（进程没崩），需要主动重启 sing-box。
check_cf_in() {
    service_exists sing-box || return 0
    service_running sing-box || return 0
    cf_in_configured || return 0

    if cf_in_connected; then
        _n_=$(cf_in_fail_count)
        if [ "$_n_" -gt 0 ]; then
            log "[INFO] cf-in 连接已恢复（此前连续失败 ${_n_} 次）"
        fi
        set_cf_in_fail_count 0
        return 0
    fi

    _n_=$(cf_in_fail_count)
    _n_=$((_n_ + 1))
    set_cf_in_fail_count "$_n_"

    if [ "$_n_" -lt "$CFIN_FAIL_THRESHOLD" ]; then
        log "[WARN] sing-box 在运行但 cf-in 无活跃 edge 连接（第 ${_n_}/${CFIN_FAIL_THRESHOLD} 次），暂不动作"
        return 0
    fi

    log "[WARN] cf-in 连续 ${_n_} 次无活跃 edge 连接，重启 sing-box..."
    rc-service sing-box restart 2>/dev/null || \
    service sing-box restart 2>/dev/null || \
    systemctl restart sing-box 2>/dev/null || \
    sv restart sing-box 2>/dev/null || true
    set_cf_in_fail_count 0
    sleep 10
    if cf_in_connected; then
        log "[INFO] sing-box 重启后 cf-in 已恢复"
    else
        log "[ERROR] sing-box 重启后 cf-in 仍无活跃 edge 连接"
    fi
}

# 机场订阅周期性更新：复用看门狗循环，仅 airport 模式且 WAN 可达时后台执行
maybe_airport_update() {
    [ -x /usr/local/bin/airport-update ] || return 0
    [ -x /usr/local/bin/router-env ] || return 0
    _m_=$(/usr/local/bin/router-env get PROXY_METHOD 2>/dev/null || true)
    [ "${_m_}" = "airport" ] || return 0
    wan_reachable || return 0
    /usr/local/bin/airport-update --if-due >/dev/null 2>&1 &
    return 0
}

# ==================== 守护进程 ====================
daemon_start() {
    if [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
        echo "守护进程已在运行"
        return
    fi

    log "[INFO] 启动网络看门狗守护进程（间隔 ${CHECK_INTERVAL}s，连续 ${FAILURE_THRESHOLD} 次失败才重启 WAN）"
    # 关掉继承的 stdio，避免通过 SSH/rc-service 启动时后台进程占住调用方的管道
    (
        while true; do
            check_and_restart || true
            sleep "$CHECK_INTERVAL"
        done
    ) </dev/null >/dev/null 2>&1 &
    echo $! > "$PID_FILE"
    echo "守护进程已启动 (PID: $(cat "$PID_FILE"))"
}

daemon_stop() {
    if [ -f "$PID_FILE" ]; then
        kill "$(cat "$PID_FILE")" 2>/dev/null && echo "守护进程已停止"
        rm -f "$PID_FILE"
    else
        echo "守护进程未运行"
    fi
}

# ==================== 入口 ====================
case "${1:-check}" in
    daemon-start) daemon_start ;;
    daemon-stop)  daemon_stop ;;
    check)        check_and_restart ;;
    *)
        echo "用法: $0 {check|daemon-start|daemon-stop}"
        exit 1
        ;;
esac