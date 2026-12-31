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

msg() { printf '[sing-box-run] %s\n' "$*" >&2; }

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
ROUTE_ADDED=0

_on_signal() {
    [ "${CHILD}" -gt 0 ] && kill -TERM "${CHILD}" 2>/dev/null || true
}

_cleanup() {
    if [ "${ROUTE_ADDED}" = "1" ]; then
        ip route del 198.18.0.0/15 dev singtun0 2>/dev/null || true
    fi
    if [ -x "${GEN_DOMAINS}" ]; then
        "${GEN_DOMAINS}" --clear --out "${DOMAINS_OUT}" --hup >/dev/null 2>&1 || true
    fi
}

trap _on_signal TERM INT HUP

"${SB_BIN}" run -c "${CONFIG}" &
CHILD=$!

_i_=0
while [ "${_i_}" -lt 10 ]; do
    if ! kill -0 "${CHILD}" 2>/dev/null; then
        wait "${CHILD}"
        _rc_=$?
        msg "sing-box 在 TUN 就绪前退出 (rc=${_rc_})"
        exit "${_rc_}"
    fi
    ip link show singtun0 >/dev/null 2>&1 && break
    sleep 1
    _i_=$((_i_ + 1))
done

if ! ip link show singtun0 >/dev/null 2>&1; then
    msg "等待 singtun0 超时，停止 sing-box"
    kill -TERM "${CHILD}" 2>/dev/null || true
    wait "${CHILD}" 2>/dev/null || true
    exit 1
fi

if ip route replace 198.18.0.0/15 dev singtun0 2>/dev/null; then
    ROUTE_ADDED=1
else
    msg "添加 198.18.0.0/15 dev singtun0 路由失败"
fi

if [ -f "${DOMAINS_TXT}" ] && [ -x "${GEN_DOMAINS}" ]; then
    "${GEN_DOMAINS}" --txt "${DOMAINS_TXT}" --out "${DOMAINS_OUT}" \
        --upstream "${AIRPORT_UPSTREAM}" --hup >/dev/null 2>&1 || \
        msg "生成 dnsmasq 代理名单失败"
elif [ -x "${GEN_DOMAINS}" ]; then
    "${GEN_DOMAINS}" --clear --out "${DOMAINS_OUT}" --hup >/dev/null 2>&1 || true
fi

wait "${CHILD}"
_rc_=$?
trap - TERM INT HUP
_cleanup
exit "${_rc_}"
