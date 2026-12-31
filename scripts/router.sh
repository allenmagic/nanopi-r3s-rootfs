#!/bin/sh
# router —— NanoPi R3S 统一管理命令（薄封装现有运行期工具）
#
# 用法:
#   router [status [--json]]                 系统状态总览
#   router init [--force] [--no-fetch]       初始化/修复：env/config/服务/名单/订阅
#   router proxy [get|set <yunshu|airport|none>|apply]
#   router env get <KEY> | set <KEY> <VALUE> | apply [--config-only] [--force]
#   router domains list|add <domain>...|del <domain>...|apply
#   router airport update [--if-due|--force|--dry-run] | status
#   router yunshu <...>                     透传 /usr/local/bin/yunshu
#   router update <...>                     透传 /usr/local/bin/r3s-update
#   router log [service] [--lines N]        查看 /run 下日志
#
# 说明：本命令只做参数解析、只读状态汇总和调用编排，实际动作由
# router-env / proxy-method / gen-proxy-domains / airport-update / yunshu /
# r3s-update 完成，保持单一事实来源。
set -u

PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin${PATH:+:${PATH}}"
export PATH

BIN_DIR="${ROUTER_BIN_DIR:-/usr/local/bin}"
ROUTER_ENV_BIN="${ROUTER_ENV_BIN:-${BIN_DIR}/router-env}"
PROXY_METHOD_BIN="${PROXY_METHOD_BIN:-${BIN_DIR}/proxy-method}"
GEN_DOMAINS="${GEN_PROXY_DOMAINS_BIN:-${BIN_DIR}/gen-proxy-domains}"
AIRPORT_UPDATE_BIN="${AIRPORT_UPDATE_BIN:-${BIN_DIR}/airport-update}"
YUNSHU_BIN="${YUNSHU_BIN:-${BIN_DIR}/yunshu}"
R3S_UPDATE_BIN="${R3S_UPDATE_BIN:-${BIN_DIR}/r3s-update}"

SINGBOX_DIR="${SINGBOX_DIR:-/etc/sing-box}"
AIRPORT_STATE_DIR="${AIRPORT_STATE_DIR:-/var/lib/sing-box}"
PROXY_DOMAINS_TXT="${PROXY_DOMAINS_TXT:-${SINGBOX_DIR}/proxy-domains.txt}"
PROXY_DOMAINS_OUT="${PROXY_DOMAINS_OUT:-/etc/dnsmasq.d/30-proxy-domains.servers}"
ROUTER_RELEASE_FILE="${ROUTER_RELEASE_FILE:-/etc/router-rootfs-release}"
ROUTER_LOG_FILE="${ROUTER_LOG_FILE:-/run/messages}"
WATCHDOG_LOG_FILE="${WATCHDOG_LOG_FILE:-/run/network-watchdog.log}"
ROUTER_P4_BASE="${ROUTER_P4_BASE:-/mnt/rw/data}"
ROUTER_P4_ENV="${ROUTER_P4_ENV:-${ROUTER_P4_BASE}/env/router.env}"
ROUTER_ETC_ENV="${ROUTER_ETC_ENV:-/etc/router.env}"

AIRPORT_UPSTREAM="${AIRPORT_DNS_UPSTREAM:-172.19.0.2#53}"
YUNSHU_UPSTREAM="${YUNSHU_DNS_UPSTREAM:-10.251.1.1#53}"

msg()  { printf '[router] %s\n' "$*"; }
warn() { printf '[router] WARN: %s\n' "$*" >&2; }
err()  { printf '[router] ERROR: %s\n' "$*" >&2; }

_need_bin() { # <path> <desc>
    [ -x "$1" ] || { err "缺少 $2: $1"; return 1; }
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
    else
        printf 'sysvinit\n'
    fi
}

_svc_running() { # <svc> ; 返回 0=running 1=not running
    _init_=$(_init_type)
    case "${_init_}" in
        systemd)
            systemctl is-active --quiet "${1}.service" >/dev/null 2>&1
            ;;
        openrc)
            command -v rc-service >/dev/null 2>&1 && rc-service "$1" status >/dev/null 2>&1
            ;;
        runit)
            command -v sv >/dev/null 2>&1 && sv status "/etc/sv/$1" 2>/dev/null | grep -q '^run:'
            ;;
        dinit)
            command -v dinitctl >/dev/null 2>&1 && dinitctl status "$1" 2>/dev/null | grep -qi 'started'
            ;;
        sysvinit)
            [ -x "/etc/init.d/$1" ] && "/etc/init.d/$1" status >/dev/null 2>&1
            ;;
        *)
            return 1
            ;;
    esac
}

_svc_state() { # <svc> -> running|stopped
    if _svc_running "$1"; then printf 'running\n'; else printf 'stopped\n'; fi
}

_yunshu_container_state() {
    if command -v podman >/dev/null 2>&1 && podman container exists yunshu >/dev/null 2>&1; then
        podman inspect -f '{{.State.Status}}' yunshu 2>/dev/null || printf 'unknown\n'
    else
        printf 'absent\n'
    fi
}

_release_val() { # <key>
    for _rf_ in "${ROUTER_RELEASE_FILE}" /etc/router-rootfs-release /etc/r3s-rootfs-release; do
        [ -f "${_rf_}" ] || continue
        _v_=$(sed -n "s/^$1=//p" "${_rf_}" 2>/dev/null | head -n1)
        [ -n "${_v_}" ] && { printf '%s\n' "${_v_}"; return 0; }
    done
}

_method() {
    _m_=""
    if [ -x "${ROUTER_ENV_BIN}" ]; then
        _m_=$("${ROUTER_ENV_BIN}" get PROXY_METHOD 2>/dev/null || true)
    fi
    case "${_m_}" in
        yunshu|airport|none) printf '%s\n' "${_m_}" ;;
        *) printf 'none\n' ;;
    esac
}

_num() { # 保证输出为非负整数
    case "${1:-}" in
        ''|*[!0-9]*) printf '0\n' ;;
        *) printf '%s\n' "$1" ;;
    esac
}

# ==================== status ====================
cmd_status() {
    _json=0
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --json) _json=1 ;;
            -h|--help) echo "用法: router status [--json]"; return 0 ;;
            *) err "未知参数: $1"; return 2 ;;
        esac
        shift
    done

    _distro=$(_release_val DISTRO)
    _image_tag=$(_release_val IMAGE_TAG)
    _rootfs_rel=$(_release_val ROOTFS_RELEASE)
    _build_date=$(_release_val BUILD_DATE)
    _method_=$(_method)

    if [ "${_method_}" = "airport" ] && [ -f "${SINGBOX_DIR}/config-airport.json" ]; then
        _config="${SINGBOX_DIR}/config-airport.json"
    else
        _config="${SINGBOX_DIR}/config.json"
    fi
    _has_base=no; [ -f "${SINGBOX_DIR}/config.json" ] && _has_base=yes
    _has_airport=no; [ -f "${SINGBOX_DIR}/config-airport.json" ] && _has_airport=yes

    _svc_sb=$(_svc_state sing-box)
    _svc_dns=$(_svc_state dnsmasq)
    _svc_nft=$(_svc_state nftables)
    _svc_wd=$(_svc_state network-watchdog)
    _yunshu_state=$(_yunshu_container_state)

    _tun="none"
    if ip -4 -br addr show dev singtun0 >/dev/null 2>&1; then
        _tun=$(ip -4 -br addr show dev singtun0 2>/dev/null | head -n1 | awk '{print $1" "$3}')
    elif ip -4 -br addr show dev tun0 >/dev/null 2>&1; then
        _tun=$(ip -4 -br addr show dev tun0 2>/dev/null | head -n1 | awk '{print $1" "$3}')
    fi
    _route=$(ip route show 198.18.0.0/15 2>/dev/null | head -n1)
    [ -n "${_route}" ] || _route="none"

    _domains_count=0
    _domains_up=""
    if [ -f "${PROXY_DOMAINS_OUT}" ]; then
        _domains_count=$(grep -c '^server=' "${PROXY_DOMAINS_OUT}" 2>/dev/null || true)
        _domains_count=$(_num "${_domains_count}")
        _domains_up=$(grep -m1 '^server=' "${PROXY_DOMAINS_OUT}" 2>/dev/null | sed 's|^server=/[^/]*/||')
    fi

    _state_file="${AIRPORT_STATE_DIR}/airport-update.state"
    _air_last=0; _air_next=0; _air_interval=0; _air_nodes=0; _air_backups=0
    if [ -f "${_state_file}" ]; then
        _air_last=$(_num "$(sed -n 's/^LAST_OK_EPOCH=//p' "${_state_file}" 2>/dev/null | head -n1)")
        _air_next=$(_num "$(sed -n 's/^NEXT_EPOCH=//p' "${_state_file}" 2>/dev/null | head -n1)")
        _air_interval=$(_num "$(sed -n 's/^INTERVAL_HOURS=//p' "${_state_file}" 2>/dev/null | head -n1)")
    fi
    if [ -f "${SINGBOX_DIR}/airport-nodes.json" ] && command -v jq >/dev/null 2>&1; then
        _air_nodes=$(_num "$(jq 'length' "${SINGBOX_DIR}/airport-nodes.json" 2>/dev/null || echo 0)")
    fi
    if [ -d "${AIRPORT_STATE_DIR}/backups" ]; then
        _air_backups=$(ls -1 "${AIRPORT_STATE_DIR}/backups"/config-airport-*.json 2>/dev/null | wc -l | tr -d ' ')
        _air_backups=$(_num "${_air_backups}")
    fi

    _p4_free=""
    if [ -d /mnt/rw ]; then
        _p4_free=$(df -h /mnt/rw 2>/dev/null | awk 'NR==2{print $4}')
    fi
    [ -n "${_p4_free}" ] || _p4_free=$(df -h / 2>/dev/null | awk 'NR==2{print $4}')

    if [ "${_json}" = "1" ]; then
        if ! command -v jq >/dev/null 2>&1; then
            err "--json 需要 jq"
            return 1
        fi
        jq -n \
            --arg distro "${_distro}" \
            --arg image_tag "${_image_tag}" \
            --arg rootfs_release "${_rootfs_rel}" \
            --arg build_date "${_build_date}" \
            --arg method "${_method_}" \
            --arg config "${_config}" \
            --arg svc_sb "${_svc_sb}" \
            --arg svc_dns "${_svc_dns}" \
            --arg svc_nft "${_svc_nft}" \
            --arg svc_wd "${_svc_wd}" \
            --arg yunshu "${_yunshu_state}" \
            --arg has_base "${_has_base}" \
            --arg has_airport "${_has_airport}" \
            --arg tun "${_tun}" \
            --arg route "${_route}" \
            --argjson domains_count "${_domains_count}" \
            --arg domains_upstream "${_domains_up}" \
            --argjson air_nodes "${_air_nodes}" \
            --argjson air_last "${_air_last}" \
            --argjson air_next "${_air_next}" \
            --argjson air_interval "${_air_interval}" \
            --argjson air_backups "${_air_backups}" \
            --arg p4_free "${_p4_free}" \
            '{
              release: {distro:$distro, image_tag:$image_tag, rootfs_release:$rootfs_release, build_date:$build_date},
              proxy: {method:$method, config:$config},
              services: {sing_box:$svc_sb, dnsmasq:$svc_dns, nftables:$svc_nft, network_watchdog:$svc_wd, yunshu_container:$yunshu},
              configs: {base:$has_base, airport:$has_airport},
              network: {tun:$tun, route:$route},
              domains: {count:$domains_count, upstream:$domains_upstream},
              airport: {nodes:$air_nodes, last_epoch:$air_last, next_epoch:$air_next, interval_hours:$air_interval, backups:$air_backups},
              storage: {p4_free:$p4_free}
            }'
        return 0
    fi

    printf '=== NanoPi R3S router status ===\n'
    printf '发行版/版本 : distro=%s image_tag=%s rootfs=%s build=%s\n' \
        "${_distro:-unknown}" "${_image_tag:-unknown}" "${_rootfs_rel:-unknown}" "${_build_date:-unknown}"
    printf '代理方式    : PROXY_METHOD=%s\n' "${_method_}"
    printf 'sing-box    : 配置=%s (base=%s airport=%s)\n' "${_config}" "${_has_base}" "${_has_airport}"
    printf '服务状态    : sing-box=%s dnsmasq=%s nftables=%s watchdog=%s\n' \
        "${_svc_sb}" "${_svc_dns}" "${_svc_nft}" "${_svc_wd}"
    printf 'yunshu 容器 : %s\n' "${_yunshu_state}"
    printf '数据面      : tun=%s\n' "${_tun}"
    printf '路由        : %s\n' "${_route}"
    if [ -n "${_domains_up}" ]; then
        printf '代理名单    : %s 条，上游 %s\n' "${_domains_count}" "${_domains_up}"
    else
        printf '代理名单    : %s 条（空）\n' "${_domains_count}"
    fi
    if [ -f "${_state_file}" ]; then
        printf '机场订阅    : 节点=%s 上次更新=%s 下次到期=%s 周期=%sh 备份=%s\n' \
            "${_air_nodes}" "${_air_last}" "${_air_next}" "${_air_interval}" "${_air_backups}"
    else
        printf '机场订阅    : 未更新\n'
    fi
    printf 'p4 可用空间 : %s\n' "${_p4_free:-unknown}"
}

# ==================== init ====================
cmd_init() {
    _force=0
    _no_fetch=0
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --force)    _force=1 ;;
            --no-fetch) _no_fetch=1 ;;
            -h|--help)  echo "用法: router init [--force] [--no-fetch]"; return 0 ;;
            *) err "未知参数: $1"; return 2 ;;
        esac
        shift
    done

    _need_bin "${ROUTER_ENV_BIN}" "router-env" || return 1
    _need_bin "${PROXY_METHOD_BIN}" "proxy-method" || return 1

    # p4 env 缺失而 /etc/router.env 完整时，同步到 p4 持久目录
    if [ -z "${ROUTER_ENV_FILE:-}" ] && [ -d "${ROUTER_P4_BASE}" ] && \
       [ -f "${ROUTER_ETC_ENV}" ] && [ ! -f "${ROUTER_P4_ENV}" ]; then
        mkdir -p "$(dirname "${ROUTER_P4_ENV}")"
        if [ "$(basename "$(dirname "${ROUTER_P4_ENV}")")" = "env" ]; then
            chmod 700 "$(dirname "${ROUTER_P4_ENV}")" 2>/dev/null || true
        fi
        install -m 600 "${ROUTER_ETC_ENV}" "${ROUTER_P4_ENV}" && \
            msg "已同步 router.env → ${ROUTER_P4_ENV}"
    fi

    if [ "${_force}" = "1" ]; then
        "${ROUTER_ENV_BIN}" apply --force || { err "router-env apply 失败"; return 1; }
    else
        "${ROUTER_ENV_BIN}" apply || { err "router-env apply 失败"; return 1; }
    fi

    "${PROXY_METHOD_BIN}" apply || { err "proxy-method apply 失败"; return 1; }

    _m_=$(_method)
    if [ "${_m_}" = "airport" ] && [ "${_no_fetch}" != "1" ] && [ -x "${AIRPORT_UPDATE_BIN}" ]; then
        "${AIRPORT_UPDATE_BIN}" --if-due || warn "airport-update 失败（保留现有配置）"
    fi

    msg "init 完成 (PROXY_METHOD=${_m_})"
}

# ==================== proxy ====================
cmd_proxy() {
    case "${1:-get}" in
        get)
            _need_bin "${PROXY_METHOD_BIN}" "proxy-method" || return 1
            "${PROXY_METHOD_BIN}" get
            ;;
        set)
            [ "$#" -eq 2 ] || { echo "用法: router proxy set <yunshu|airport|none>" >&2; return 2; }
            case "$2" in yunshu|airport|none) ;; *) err "非法 PROXY_METHOD: $2"; return 2 ;; esac
            _need_bin "${PROXY_METHOD_BIN}" "proxy-method" || return 1
            "${PROXY_METHOD_BIN}" set "$2"
            ;;
        apply)
            _need_bin "${PROXY_METHOD_BIN}" "proxy-method" || return 1
            "${PROXY_METHOD_BIN}" apply
            ;;
        *)
            err "未知 proxy 子命令: $1（get|set|apply）"
            return 2
            ;;
    esac
}

# ==================== env ====================
cmd_env() {
    [ "$#" -ge 1 ] || { echo "用法: router env get <KEY>|set <KEY> <VALUE>|apply [--config-only] [--force]" >&2; return 2; }
    _need_bin "${ROUTER_ENV_BIN}" "router-env" || return 1
    exec "${ROUTER_ENV_BIN}" "$@"
}

# ==================== domains ====================
_norm_domain() {
    _d_=$(printf '%s' "$1" | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    case "${_d_}" in
        ''|'#'*) return 1 ;;
    esac
    _d_="${_d_%%[[:space:]]*}"
    case "${_d_}" in
        '*..'*) _d_="${_d_#\*..}" ;;
        '*.'*)  _d_="${_d_#\*.}" ;;
        '*'*)   _d_="${_d_#\*}" ;;
    esac
    [ -n "${_d_}" ] || return 1
    case "${_d_}" in
        *[!A-Za-z0-9._-]*) return 1 ;;
    esac
    printf '%s\n' "${_d_}"
}

cmd_domains() {
    _sub="${1:-list}"
    shift 2>/dev/null || true
    case "${_sub}" in
        list)
            if [ -f "${PROXY_DOMAINS_TXT}" ]; then
                cat "${PROXY_DOMAINS_TXT}"
            else
                warn "清单不存在: ${PROXY_DOMAINS_TXT}"
            fi
            ;;
        add)
            [ "$#" -ge 1 ] || { echo "用法: router domains add <domain>..." >&2; return 2; }
            mkdir -p "$(dirname "${PROXY_DOMAINS_TXT}")"
            [ -f "${PROXY_DOMAINS_TXT}" ] || : > "${PROXY_DOMAINS_TXT}"
            _tmp_="${PROXY_DOMAINS_TXT}.tmp.$$"
            cp "${PROXY_DOMAINS_TXT}" "${_tmp_}" || return 1
            for _arg_ in "$@"; do
                if ! _d_=$(_norm_domain "${_arg_}"); then
                    err "非法域名: ${_arg_}"
                    rm -f "${_tmp_}"
                    return 1
                fi
                if grep -qxF "${_d_}" "${_tmp_}"; then
                    msg "已存在: ${_d_}"
                    continue
                fi
                printf '%s\n' "${_d_}" >> "${_tmp_}"
                msg "已添加: ${_d_}"
            done
            mv -f "${_tmp_}" "${PROXY_DOMAINS_TXT}"
            ;;
        del)
            [ "$#" -ge 1 ] || { echo "用法: router domains del <domain>..." >&2; return 2; }
            [ -f "${PROXY_DOMAINS_TXT}" ] || { err "清单不存在: ${PROXY_DOMAINS_TXT}"; return 1; }
            _tmp_="${PROXY_DOMAINS_TXT}.tmp.$$"
            cp "${PROXY_DOMAINS_TXT}" "${_tmp_}" || return 1
            for _arg_ in "$@"; do
                if ! _d_=$(_norm_domain "${_arg_}"); then
                    err "非法域名: ${_arg_}"
                    rm -f "${_tmp_}"
                    return 1
                fi
                _tmp2_="${PROXY_DOMAINS_TXT}.tmp2.$$"
                grep -vxF "${_d_}" "${_tmp_}" > "${_tmp2_}" 2>/dev/null || true
                mv -f "${_tmp2_}" "${_tmp_}"
                msg "已删除: ${_d_}"
            done
            mv -f "${_tmp_}" "${PROXY_DOMAINS_TXT}"
            ;;
        apply)
            _need_bin "${GEN_DOMAINS}" "gen-proxy-domains" || return 1
            _m_=$(_method)
            case "${_m_}" in
                airport)
                    [ -f "${PROXY_DOMAINS_TXT}" ] || { err "缺少清单: ${PROXY_DOMAINS_TXT}"; return 1; }
                    "${GEN_DOMAINS}" --txt "${PROXY_DOMAINS_TXT}" --out "${PROXY_DOMAINS_OUT}" \
                        --upstream "${AIRPORT_UPSTREAM}" --hup
                    ;;
                yunshu)
                    [ -f "${PROXY_DOMAINS_TXT}" ] || { err "缺少清单: ${PROXY_DOMAINS_TXT}"; return 1; }
                    "${GEN_DOMAINS}" --txt "${PROXY_DOMAINS_TXT}" --out "${PROXY_DOMAINS_OUT}" \
                        --upstream "${YUNSHU_UPSTREAM}" --hup
                    ;;
                none)
                    "${GEN_DOMAINS}" --clear --out "${PROXY_DOMAINS_OUT}" --hup
                    ;;
                *)
                    err "未知 PROXY_METHOD: ${_m_}"
                    return 1
                    ;;
            esac
            ;;
        *)
            err "未知 domains 子命令: ${_sub}（list|add|del|apply）"
            return 2
            ;;
    esac
}

# ==================== airport ====================
cmd_airport() {
    _sub="${1:-status}"
    shift 2>/dev/null || true
    case "${_sub}" in
        update)
            _need_bin "${AIRPORT_UPDATE_BIN}" "airport-update" || return 1
            exec "${AIRPORT_UPDATE_BIN}" "$@"
            ;;
        status)
            _state="${AIRPORT_STATE_DIR}/airport-update.state"
            if [ -f "${_state}" ]; then
                printf '状态文件: %s\n' "${_state}"
                sed 's/^/  /' "${_state}"
            else
                printf '尚未更新（无 %s）\n' "${_state}"
            fi
            _nodes="${SINGBOX_DIR}/airport-nodes.json"
            if [ -f "${_nodes}" ] && command -v jq >/dev/null 2>&1; then
                printf '节点文件: %s（%s 个）\n' "${_nodes}" "$(jq 'length' "${_nodes}" 2>/dev/null || echo 0)"
            fi
            if [ -f "${SINGBOX_DIR}/config-airport.json" ] && command -v jq >/dev/null 2>&1; then
                printf '配置文件: %s（%s 个 outbound）\n' \
                    "${SINGBOX_DIR}/config-airport.json" \
                    "$(jq '.outbounds | length' "${SINGBOX_DIR}/config-airport.json" 2>/dev/null || echo 0)"
            fi
            if [ -d "${AIRPORT_STATE_DIR}/backups" ]; then
                printf '备份数量: %s\n' "$(ls -1 "${AIRPORT_STATE_DIR}/backups"/config-airport-*.json 2>/dev/null | wc -l | tr -d ' ')"
            fi
            ;;
        *)
            err "未知 airport 子命令: ${_sub}（update|status）"
            return 2
            ;;
    esac
}

# ==================== yunshu / update 透传 ====================
cmd_yunshu() {
    _need_bin "${YUNSHU_BIN}" "yunshu" || return 1
    exec "${YUNSHU_BIN}" "$@"
}

cmd_update() {
    _need_bin "${R3S_UPDATE_BIN}" "r3s-update" || return 1
    exec "${R3S_UPDATE_BIN}" "$@"
}

# ==================== log ====================
cmd_log() {
    _lines=100
    _svc=messages
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --lines|-n)
                [ "$#" -ge 2 ] || { echo "用法: router log [service] [--lines N]" >&2; return 2; }
                _lines="$2"; shift 2 ;;
            -h|--help)
                echo "用法: router log [service] [--lines N]"; return 0 ;;
            -*) err "未知参数: $1"; return 2 ;;
            *) _svc="$1"; shift ;;
        esac
    done
    case "${_lines}" in ''|*[!0-9]*) err "lines 必须为数字"; return 2 ;; esac

    _file=""
    _filter=0
    case "${_svc}" in
        messages|system) _file="${ROUTER_LOG_FILE}" ;;
        sing-box) _file="${ROUTER_LOG_FILE}"; _filter=1 ;;
        network-watchdog|watchdog) _file="${WATCHDOG_LOG_FILE}" ;;
        dashboard) _file="/run/dashboard.log" ;;
        *) _file="/run/${_svc}.log" ;;
    esac
    [ -f "${_file}" ] || { err "日志文件不存在: ${_file}"; return 1; }
    if [ "${_filter}" = "1" ]; then
        grep -E 'sing-box|ERROR|FATAL' "${_file}" 2>/dev/null | tail -n "${_lines}"
    else
        tail -n "${_lines}" "${_file}"
    fi
}

cmd_help() {
    sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
}

case "${1:-status}" in
    status) shift; cmd_status "$@" ;;
    init)   shift; cmd_init "$@" ;;
    proxy)  shift; cmd_proxy "$@" ;;
    env)    shift; cmd_env "$@" ;;
    domains) shift; cmd_domains "$@" ;;
    airport) shift; cmd_airport "$@" ;;
    yunshu) shift; cmd_yunshu "$@" ;;
    update) shift; cmd_update "$@" ;;
    log)    shift; cmd_log "$@" ;;
    -h|--help|help) shift; cmd_help "$@" ;;
    *)
        err "未知命令: $1"
        echo "运行 'router help' 查看用法" >&2
        exit 2
        ;;
esac
