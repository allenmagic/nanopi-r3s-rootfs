#!/bin/sh
# proxy-method —— 查看/切换代理方式（yunshu | airport | none）
#
# 用法:
#   proxy-method get
#   proxy-method set <yunshu|airport|none>   # 写 router.env 并 apply
#   proxy-method apply                       # 按当前 router.env 收敛运行态
#   proxy-method status                      # 查看期望值/实际进程/机场更新状态
#   proxy-method restart-singbox             # 仅重启 sing-box 服务（内部使用）
set -u

PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin${PATH:+:${PATH}}"
export PATH

ROUTER_ENV="/usr/local/bin/router-env"
GEN_DOMAINS="/usr/local/bin/gen-proxy-domains"
AIRPORT_UPDATE="/usr/local/bin/airport-update"
DOMAINS_OUT="/etc/dnsmasq.d/30-proxy-domains.servers"

msg()  { printf '[proxy-method] %s\n' "$*"; }
warn() { printf '[proxy-method] WARN: %s\n' "$*" >&2; }

_method() {
    _m_=""
    [ -x "${ROUTER_ENV}" ] && _m_=$("${ROUTER_ENV}" get PROXY_METHOD 2>/dev/null || true)
    case "${_m_}" in
        yunshu|airport|none) printf '%s\n' "${_m_}" ;;
        *) printf 'none\n' ;;
    esac
}

_init_type() {
    if [ -d /run/systemd/system ] || { command -v systemctl >/dev/null 2>&1 && [ -d /etc/systemd/system ]; }; then
        printf 'systemd\n'
    elif command -v rc-service >/dev/null 2>&1 && [ -d /etc/runlevels ]; then
        printf 'openrc\n'
    elif [ -d /etc/runit/runsvdir ] && [ -d /etc/sv ]; then
        printf 'runit\n'
    elif command -v dinitctl >/dev/null 2>&1 || [ -d /etc/dinit.d ]; then
        printf 'dinit\n'
    elif [ -x /etc/init.d/sing-box ] || [ -x /etc/init.d/yunshu ]; then
        printf 'sysvinit\n'
    else
        printf 'unknown\n'
    fi
}
INIT_TYPE="$(_init_type)"

_svc() { # <action> <service>
    _act_="$1"; _svc_="$2"
    case "${INIT_TYPE}" in
        systemd) systemctl "${_act_}" "${_svc_}.service" >/dev/null 2>&1 || return 1 ;;
        openrc)  rc-service "${_svc_}" "${_act_}" >/dev/null 2>&1 || return 1 ;;
        runit)
            case "${_act_}" in
                start)   sv start "/etc/sv/${_svc_}" >/dev/null 2>&1 || return 1 ;;
                stop)    sv stop "/etc/sv/${_svc_}" >/dev/null 2>&1 || return 1 ;;
                restart) sv restart "/etc/sv/${_svc_}" >/dev/null 2>&1 || return 1 ;;
            esac
            ;;
        dinit)
            case "${_act_}" in
                restart)
                    dinitctl restart "${_svc_}" >/dev/null 2>&1 && return 0
                    dinitctl stop "${_svc_}" >/dev/null 2>&1 || true
                    dinitctl start "${_svc_}" >/dev/null 2>&1 || return 1 ;;
                *) dinitctl "${_act_}" "${_svc_}" >/dev/null 2>&1 || return 1 ;;
            esac
            ;;
        sysvinit) "/etc/init.d/${_svc_}" "${_act_}" >/dev/null 2>&1 || return 1 ;;
        *) return 1 ;;
    esac
    return 0
}

clear_domains() {
    if [ -x "${GEN_DOMAINS}" ]; then
        "${GEN_DOMAINS}" --clear --out "${DOMAINS_OUT}" --hup >/dev/null 2>&1 || true
    else
        : > "${DOMAINS_OUT}" 2>/dev/null || true
        _pid_="$(pidof dnsmasq 2>/dev/null | awk '{print $1}')"
        [ -n "${_pid_}" ] && kill -HUP "${_pid_}" 2>/dev/null || true
    fi
}

stop_yunshu() {
    case "${INIT_TYPE}" in
        systemd|dinit)
            _svc stop vpn-routes || true
            _svc stop yunshu || true
            ;;
        *)
            _svc stop yunshu || true
            ;;
    esac
    # 兜底清理容器/路由（服务未运行时也是幂等的）
    [ -x /etc/yunshu/run-container.sh ] && /etc/yunshu/run-container.sh stop >/dev/null 2>&1 || true
    [ -x /usr/local/bin/vpn-routes ] && /usr/local/bin/vpn-routes del >/dev/null 2>&1 || true
}

start_yunshu() {
    # 先 stop 再 start：OpenRC 在开机 guard 跳过时会仍标记 started，
    # 直接 start 不会重新执行 start()，必须重启服务状态。
    case "${INIT_TYPE}" in
        systemd|dinit)
            _svc stop vpn-routes || true
            _svc stop yunshu || true
            _svc start yunshu || warn "启动 yunshu 服务失败"
            _svc start vpn-routes || warn "启动 vpn-routes 服务失败"
            ;;
        *)
            _svc stop yunshu || true
            _svc start yunshu || warn "启动 yunshu 服务失败"
            ;;
    esac
}

_singbox_running() {
    if command -v pgrep >/dev/null 2>&1; then
        pgrep -x sing-box >/dev/null 2>&1
    elif command -v pidof >/dev/null 2>&1; then
        pidof sing-box >/dev/null 2>&1
    else
        ps -eo comm 2>/dev/null | grep -qx 'sing-box'
    fi
}

restart_singbox() {
    _svc stop sing-box || true
    _i_=0
    while _singbox_running && [ "${_i_}" -lt 25 ]; do
        sleep 1
        _i_=$((_i_ + 1))
    done
    _svc start sing-box || warn "启动 sing-box 服务失败"
    _i_=0
    while [ "${_i_}" -lt 10 ]; do
        _singbox_running && break
        sleep 1
        _i_=$((_i_ + 1))
    done
}

apply_method() {
    _m_="$1"
    case "${_m_}" in
        airport)
            stop_yunshu
            clear_domains
            [ -x "${ROUTER_ENV}" ] && "${ROUTER_ENV}" apply >/dev/null 2>&1 || true
            if [ -x "${AIRPORT_UPDATE}" ]; then
                "${AIRPORT_UPDATE}" --if-due --no-restart >/dev/null 2>&1 || true
            fi
            restart_singbox
            ;;
        yunshu)
            [ -x "${ROUTER_ENV}" ] && "${ROUTER_ENV}" apply >/dev/null 2>&1 || true
            restart_singbox
            start_yunshu
            ;;
        none)
            stop_yunshu
            [ -x "${ROUTER_ENV}" ] && "${ROUTER_ENV}" apply >/dev/null 2>&1 || true
            restart_singbox
            clear_domains
            ;;
        *)
            warn "未知 PROXY_METHOD: ${_m_}（应为 yunshu|airport|none）"
            return 1
            ;;
    esac
    msg "已应用 PROXY_METHOD=${_m_}"
}

cmd_status() {
    _m_=$(_method)
    printf 'PROXY_METHOD=%s\n' "${_m_}"
    if [ -f /etc/sing-box/config-airport.json ] && [ "${_m_}" = "airport" ]; then
        printf 'sing-box 配置: /etc/sing-box/config-airport.json\n'
    else
        printf 'sing-box 配置: /etc/sing-box/config.json\n'
    fi
    _procs_=$(ps -eo pid,args 2>/dev/null | grep '[s]ing-box run' || true)
    if [ -n "${_procs_}" ]; then
        printf 'sing-box 进程:\n%s\n' "${_procs_}"
    else
        printf 'sing-box 进程: 未运行\n'
    fi
    if command -v podman >/dev/null 2>&1; then
        if podman container exists yunshu >/dev/null 2>&1; then
            _st_=$(podman inspect -f '{{.State.Status}}' yunshu 2>/dev/null || true)
            printf 'yunshu 容器: %s\n' "${_st_:-unknown}"
        else
            printf 'yunshu 容器: 不存在\n'
        fi
    fi
    if [ -f /var/lib/sing-box/airport-update.state ]; then
        printf '机场更新状态:\n'
        sed 's/^/  /' /var/lib/sing-box/airport-update.state
    fi
}

case "${1:-status}" in
    get)
        _method
        ;;
    set)
        [ "$#" -eq 2 ] || { echo "用法: proxy-method set <yunshu|airport|none>" >&2; exit 2; }
        case "$2" in yunshu|airport|none) ;; *) echo "非法 PROXY_METHOD: $2" >&2; exit 2 ;; esac
        [ -x "${ROUTER_ENV}" ] || { echo "缺少 ${ROUTER_ENV}" >&2; exit 1; }
        "${ROUTER_ENV}" set PROXY_METHOD "$2" || exit 1
        apply_method "$2"
        ;;
    apply)
        apply_method "$(_method)"
        ;;
    status)
        cmd_status
        ;;
    restart-singbox)
        restart_singbox
        ;;
    -h|--help|help)
        sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
        ;;
    *)
        echo "未知命令: $1（用法: proxy-method {get|set|apply|status}）" >&2
        exit 2
        ;;
esac
