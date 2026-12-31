#!/bin/sh
# sing-box-run —— sing-box 服务统一入口
#
# 按 router.env 的 PROXY_METHOD 选择配置：
#   yunshu / none -> /etc/sing-box/config.json         （控制面：Tailscale/Headscale/cf-in/API）
#   airport       -> /etc/sing-box/config-airport.json （控制面 + 机场数据面）
#
# airport 模式额外负责：等待 singtun0 → 加 198.18.0.0/15 路由 → 生成 dnsmasq
# 动态名单并 SIGHUP；退出时清空名单、删路由。base 模式直接 exec sing-box。
set -u

PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin${PATH:+:${PATH}}"
export PATH

SB_DIR="${SINGBOX_DIR:-/etc/sing-box}"
SB_BIN="/usr/local/bin/sing-box"
DOMAINS_OUT="${PROXY_DOMAINS_OUT:-/etc/dnsmasq.d/30-proxy-domains.servers}"
DOMAINS_TXT="${PROXY_DOMAINS_TXT:-/etc/sing-box/proxy-domains.txt}"
AIRPORT_UPSTREAM="${AIRPORT_DNS_UPSTREAM:-172.19.0.2#53}"
GEN_DOMAINS="/usr/local/bin/gen-proxy-domains"

msg() {
    printf '[sing-box-run] %s\n' "$*" >&2
    command -v logger >/dev/null 2>&1 && logger -t sing-box-run "$*" 2>/dev/null || true
}

_method() {
    _m_=""
    if [ -x /usr/local/bin/router-env ]; then
        _m_=$(/usr/local/bin/router-env get PROXY_METHOD 2>/dev/null || true)
    fi
    case "${_m_}" in
        yunshu|airport|none) printf '%s\n' "${_m_}" ;;
        *) printf 'none\n' ;;
    esac
}

# 启动前渲染配置（带 hash 幂等；无 router.env 时自动跳过，保留 rootfs 默认配置）
if [ -x /usr/local/bin/router-env ]; then
    /usr/local/bin/router-env apply >/dev/null 2>&1 || \
        msg "router-env apply 失败（继续使用现有配置）"
fi

METHOD="$(_method)"

if [ "${METHOD}" = "airport" ]; then
    CONFIG="${SB_DIR}/config-airport.json"
else
    CONFIG="${SB_DIR}/config.json"
fi

if [ ! -f "${CONFIG}" ]; then
    msg "缺少 sing-box 配置: ${CONFIG}"
    exit 1
fi
if ! "${SB_BIN}" check -c "${CONFIG}" >/dev/null 2>&1; then
    msg "sing-box check 失败: ${CONFIG}"
    exit 1
fi

if [ "${METHOD}" != "airport" ]; then
    # none：清空动态名单，避免残留代理上游；yunshu：名单由 yunshu 服务管理，不动
    if [ "${METHOD}" = "none" ] && [ -x "${GEN_DOMAINS}" ]; then
        "${GEN_DOMAINS}" --clear --out "${DOMAINS_OUT}" --hup >/dev/null 2>&1 || true
    fi
    exec "${SB_BIN}" run -c "${CONFIG}"
fi

# ---- airport 模式：托管子进程 ----
CHILD=0
STOP_REQ=0
OWNER_FILE="${AIRPORT_OWNER_FILE:-/run/sing-box-run.airport.owner}"

_on_signal() {
    STOP_REQ=1
    [ "${CHILD}" -gt 0 ] && kill -TERM "${CHILD}" 2>/dev/null || true
}

# 仅当当前实例仍是 owner 时才清理共享动态名单，避免重启时旧实例清掉新实例的名单
_cleanup() {
    _cur_=$(cat "${OWNER_FILE}" 2>/dev/null || true)
    if [ "${_cur_}" = "$$" ]; then
        if [ -x "${GEN_DOMAINS}" ]; then
            "${GEN_DOMAINS}" --clear --out "${DOMAINS_OUT}" --hup >/dev/null 2>&1 || true
        fi
        rm -f "${OWNER_FILE}" 2>/dev/null || true
    fi
}

# 等子进程真正退出（trap 打断 wait 时继续等，超时后 KILL）
_wait_child() {
    _w_=0
    while kill -0 "${CHILD}" 2>/dev/null; do
        wait "${CHILD}" 2>/dev/null
        kill -0 "${CHILD}" 2>/dev/null || break
        sleep 1
        _w_=$((_w_ + 1))
        if [ "${_w_}" -ge 20 ]; then
            kill -KILL "${CHILD}" 2>/dev/null || true
            break
        fi
    done
    wait "${CHILD}" 2>/dev/null || true
}

trap _on_signal TERM INT HUP

"${SB_BIN}" run -c "${CONFIG}" &
CHILD=$!

# 等待 TUN 出现（cf-in 等 inbound 初始化慢时要给足时间）
_i_=0
while [ "${_i_}" -lt 30 ]; do
    if ! kill -0 "${CHILD}" 2>/dev/null; then
        _wait_child
        msg "sing-box 在 TUN 就绪前退出"
        exit 1
    fi
    ip link show singtun0 >/dev/null 2>&1 && break
    sleep 1
    _i_=$((_i_ + 1))
done

if ! ip link show singtun0 >/dev/null 2>&1; then
    msg "等待 singtun0 超时，停止 sing-box"
    kill -TERM "${CHILD}" 2>/dev/null || true
    _wait_child
    exit 1
fi

# 等接口 UP + 地址就绪（sing-box 建好接口后还要配置 UP/地址，太早加路由会失败）
_i_=0
while [ "${_i_}" -lt 30 ]; do
    _link_=$(ip link show dev singtun0 2>/dev/null | head -n1)
    _flags_=$(printf '%s' "${_link_}" | sed -n 's/.*<\([^>]*\)>.*/\1/p')
    case ",${_flags_}," in
        *,UP,*) _isup_=1 ;;
        *)      _isup_=0 ;;
    esac
    if [ "${_isup_}" = "1" ] && \
       ip -4 -o addr show dev singtun0 2>/dev/null | grep -q '172\.19\.0\.1/'; then
        break
    fi
    sleep 1
    _i_=$((_i_ + 1))
done

# 路由随 singtun0 生命周期由内核自动清理；不在这里显式 del，避免重启竞态
_rc_=1
_i_=0
while [ "${_i_}" -lt 30 ]; do
    if ip route replace 198.18.0.0/15 dev singtun0 2>/dev/null; then
        _rc_=0
        break
    fi
    sleep 1
    _i_=$((_i_ + 1))
done
if [ "${_rc_}" -ne 0 ]; then
    msg "添加 198.18.0.0/15 dev singtun0 路由失败"
fi

if [ -f "${DOMAINS_TXT}" ] && [ -x "${GEN_DOMAINS}" ]; then
    "${GEN_DOMAINS}" --txt "${DOMAINS_TXT}" --out "${DOMAINS_OUT}" \
        --upstream "${AIRPORT_UPSTREAM}" --hup >/dev/null 2>&1 || \
        msg "生成 dnsmasq 代理名单失败"
elif [ -x "${GEN_DOMAINS}" ]; then
    "${GEN_DOMAINS}" --clear --out "${DOMAINS_OUT}" --hup >/dev/null 2>&1 || true
fi
printf '%s\n' "$$" > "${OWNER_FILE}" 2>/dev/null || true

wait "${CHILD}"
_rc_=$?
_wait_child
trap - TERM INT HUP
_cleanup
if [ "${STOP_REQ}" = "1" ]; then
    exit 0
fi
exit "${_rc_}"
