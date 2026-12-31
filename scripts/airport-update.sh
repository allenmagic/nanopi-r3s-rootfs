#!/bin/sh
# airport-update —— 通过订阅 URL 拉取机场节点并更新 config-airport.json
#
# 用法:
#   airport-update [--if-due] [--force] [--dry-run] [--no-restart]
#
# 输入: router.env 的 AIRPORT_SUBSCRIPTION_URL / AIRPORT_SUBSCRIPTION_UA /
#       AIRPORT_UPDATE_INTERVAL_HOURS
# 输出: /etc/sing-box/airport-nodes.json（节点 tag 规范化为可读名称）+ 重新生成的 config-airport.json
#       /var/lib/sing-box/airport-update.state（下次到期时间/节点数）
#       /var/lib/sing-box/backups/config-airport-<ts>.json（保留最近 5 份）
#
# 安全: 不打印 URL/token/节点内容；临时文件 0600；jq 只用 contains()，
#       不使用正则函数（Gentoo jq 关闭 oniguruma）。
set -u

PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin${PATH:+:${PATH}}"
export PATH

SB_DIR="${SINGBOX_DIR:-/etc/sing-box}"
NODES_FILE="${SB_DIR}/airport-nodes.json"
CONFIG="${SB_DIR}/config-airport.json"
STATE_DIR="${STATE_DIR:-/var/lib/sing-box}"
STATE_FILE="${STATE_DIR}/airport-update.state"
BACKUP_DIR="${STATE_DIR}/backups"
LOCK_DIR="${AIRPORT_UPDATE_LOCK:-/run/airport-update.lock}"
ROUTER_ENV="${ROUTER_ENV_BIN:-/usr/local/bin/router-env}"
SB_BIN="${SINGBOX_BIN:-/usr/local/bin/sing-box}"
PROXY_METHOD_BIN="${PROXY_METHOD_BIN:-/usr/local/bin/proxy-method}"

FORCE=0
IF_DUE=0
DRY=0
NO_RESTART=0

msg()  { printf '[airport-update] %s\n' "$*"; }
warn() { printf '[airport-update] WARN: %s\n' "$*" >&2; }

while [ "$#" -gt 0 ]; do
    case "$1" in
        --if-due)     IF_DUE=1; shift ;;
        --force)      FORCE=1; shift ;;
        --dry-run)    DRY=1; shift ;;
        --no-restart) NO_RESTART=1; shift ;;
        -h|--help)
            sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) echo "未知参数: $1" >&2; exit 2 ;;
    esac
done

_state_get() {
    [ -f "${STATE_FILE}" ] || return 0
    sed -n "s/^$1=//p" "${STATE_FILE}" 2>/dev/null | head -n1
}

_write_state() {
    _last_="$1"; _next_="$2"; _interval_="$3"; _count_="$4"
    mkdir -p "${STATE_DIR}"
    _tmp_="${STATE_FILE}.tmp.$$"
    {
        printf 'LAST_OK_EPOCH=%s\n' "${_last_}"
        printf 'NEXT_EPOCH=%s\n' "${_next_}"
        printf 'INTERVAL_HOURS=%s\n' "${_interval_}"
        printf 'NODE_COUNT=%s\n' "${_count_}"
    } > "${_tmp_}" && mv -f "${_tmp_}" "${STATE_FILE}"
}

_touch_fail_state() { # <now>
    _last_=$(_state_get LAST_OK_EPOCH)
    _interval_=$(_state_get INTERVAL_HOURS)
    _count_=$(_state_get NODE_COUNT)
    case "${_last_}" in ''|*[!0-9]*) _last_=0 ;; esac
    case "${_interval_}" in ''|*[!0-9]*) _interval_=24 ;; esac
    case "${_count_}" in ''|*[!0-9]*) _count_=0 ;; esac
    _write_state "${_last_}" "$(( $1 + 900 ))" "${_interval_}" "${_count_}"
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

_env_val() {
    [ -x "${ROUTER_ENV}" ] || return 0
    "${ROUTER_ENV}" get "$1" 2>/dev/null || true
}

URL=$(_env_val AIRPORT_SUBSCRIPTION_URL)
if [ -z "${URL}" ]; then
    msg "未配置 AIRPORT_SUBSCRIPTION_URL，跳过"
    exit 0
fi

NOW=$(date +%s 2>/dev/null || echo 0)
case "${NOW}" in ''|*[!0-9]*) NOW=0 ;; esac

if [ "${IF_DUE}" = "1" ] && [ "${FORCE}" != "1" ]; then
    _next_=$(_state_get NEXT_EPOCH)
    case "${_next_}" in
        ''|*[!0-9]*) ;;
        *) if [ "${NOW}" -lt "${_next_}" ]; then exit 0; fi ;;
    esac
fi

# 锁（目录锁，防止并发；带陈旧锁检测）
mkdir -p "$(dirname "${LOCK_DIR}")" 2>/dev/null || true
if ! mkdir "${LOCK_DIR}" 2>/dev/null; then
    _oldpid_=$(cat "${LOCK_DIR}/pid" 2>/dev/null || true)
    if [ -n "${_oldpid_}" ] && kill -0 "${_oldpid_}" 2>/dev/null; then
        exit 0
    fi
    rm -rf "${LOCK_DIR}" 2>/dev/null || true
    mkdir "${LOCK_DIR}" 2>/dev/null || exit 0
fi
printf '%s\n' "$$" > "${LOCK_DIR}/pid" 2>/dev/null || true
_TMPD=""
_cleanup() {
    rmdir "${LOCK_DIR}" 2>/dev/null || true
    [ -n "${_TMPD}" ] && rm -rf "${_TMPD}" 2>/dev/null || true
}
trap _cleanup EXIT INT TERM HUP

command -v jq >/dev/null 2>&1 || { warn "缺少 jq"; _touch_fail_state "${NOW}"; exit 1; }
command -v curl >/dev/null 2>&1 || { warn "缺少 curl"; _touch_fail_state "${NOW}"; exit 1; }

umask 077
_TMPD=$(mktemp -d "${TMPDIR:-/tmp}/airport-update.XXXXXX") || { _touch_fail_state "${NOW}"; exit 1; }
RAW="${_TMPD}/sub.json"
HDR="${_TMPD}/headers.txt"

UA=$(_env_val AIRPORT_SUBSCRIPTION_UA)
if [ -z "${UA}" ]; then
    _ver_=$("${SB_BIN}" version 2>/dev/null | head -n1 | awk '{print $3}')
    case "${_ver_}" in ''|*[!0-9.]*) _ver_=1.14.11 ;; esac
    UA="sing-box/${_ver_}"
fi

if ! curl -fsSL --connect-timeout 15 --max-time 60 -A "${UA}" -D "${HDR}" -o "${RAW}" "${URL}" 2>/dev/null; then
    _touch_fail_state "${NOW}"
    warn "订阅拉取失败"
    exit 1
fi
if [ ! -s "${RAW}" ]; then
    _touch_fail_state "${NOW}"
    warn "订阅响应为空"
    exit 1
fi
if ! jq -e 'type == "object"' "${RAW}" >/dev/null 2>&1; then
    _touch_fail_state "${NOW}"
    warn "订阅响应不是合法 JSON 对象"
    exit 1
fi

if ! jq -c '
    [ (.outbounds // [])[]
      | select(type == "object" and .type == "vless")
      | select(((.tag // "") | contains("剩余流量")) | not)
      | select(((.tag // "") | contains("距离下次重置")) | not)
      | select(((.tag // "") | contains("套餐到期")) | not)
    ] as $n
    | if ($n | length) < 1 or ($n | length) > 200 then
        error("node count out of range")
      else
        (reduce range(0; $n | length) as $i (
            { out: [], seen: {} };
            ($n[$i]) as $node
            # 可读 tag：保留字母/数字/中文/日文/韩文/常见分隔符，去掉 emoji 等符号
            | ( ($node.tag // "")
                | explode
                | map(select(
                    (. >= 48 and . <= 57) or (. >= 65 and . <= 90) or (. >= 97 and . <= 122)
                    or (. >= 19968 and . <= 40959)
                    or (. >= 12352 and . <= 12543)
                    or (. >= 44032 and . <= 55215)
                    or . == 45 or . == 95 or . == 46 or . == 32 or . == 40 or . == 41
                  ))
                | implode
                | split(" ")
                | map(select(length > 0))
                | join("-")
              ) as $b0
            | (if ($b0 | length) == 0 then ("airport-node-" + (($i + 1) | tostring)) else $b0 end) as $b
            | (if (.seen[$b] // 0) > 0 then ($b + "-" + ((.seen[$b] + 1) | tostring)) else $b end) as $name
            | .seen[$b] = ((.seen[$b] // 0) + 1)
            | .seen[$name] = 1
            | .out += [ ($node | .tag = $name | if (has("flow") and .flow == "") then del(.flow) else . end) ]
          )) | .out
      end
' "${RAW}" > "${_TMPD}/nodes.json" 2>/dev/null; then
    _touch_fail_state "${NOW}"
    warn "节点提取/校验失败（无 vless 节点或数量异常）"
    exit 1
fi

NODE_COUNT=$(jq 'length' "${_TMPD}/nodes.json" 2>/dev/null || echo 0)
case "${NODE_COUNT}" in ''|*[!0-9]*) NODE_COUNT=0 ;; esac
if [ "${NODE_COUNT}" -lt 1 ]; then
    _touch_fail_state "${NOW}"
    warn "无可用节点"
    exit 1
fi

if [ "${DRY}" = "1" ]; then
    msg "dry-run: 解析到 ${NODE_COUNT} 个节点，未写入"
    exit 0
fi

mkdir -p "${STATE_DIR}" "${BACKUP_DIR}"
chmod 755 "${STATE_DIR}" 2>/dev/null || true
chmod 700 "${BACKUP_DIR}" 2>/dev/null || true

# 保存旧节点/配置用于回滚
[ -f "${NODES_FILE}" ] && cp -p "${NODES_FILE}" "${_TMPD}/old-nodes.json" || true
[ -f "${CONFIG}" ] && cp -p "${CONFIG}" "${_TMPD}/old-config.json" || true

_rollback() {
    if [ -f "${_TMPD}/old-nodes.json" ]; then
        install -m 600 "${_TMPD}/old-nodes.json" "${NODES_FILE}" 2>/dev/null || true
    else
        rm -f "${NODES_FILE}"
    fi
    if [ -f "${_TMPD}/old-config.json" ]; then
        install -m 600 "${_TMPD}/old-config.json" "${CONFIG}" 2>/dev/null || true
    else
        rm -f "${CONFIG}"
    fi
    # 以恢复后的节点重新生成配置（保持一致；失败则保留上面的旧配置）
    "${ROUTER_ENV}" apply --config-only --force >/dev/null 2>&1 || true
}

# 备份当前配置（保留最近 5 份）
if [ -f "${CONFIG}" ]; then
    _ts_=$(date +%Y%m%d-%H%M%S 2>/dev/null || echo now)
    cp -p "${CONFIG}" "${BACKUP_DIR}/config-airport-${_ts_}.json" 2>/dev/null || true
    _list_=$(ls -1t "${BACKUP_DIR}"/config-airport-*.json 2>/dev/null | tail -n +6 || true)
    if [ -n "${_list_}" ]; then
        printf '%s\n' "${_list_}" | while IFS= read -r _f_; do
            [ -n "${_f_}" ] && rm -f "${_f_}"
        done
    fi
fi

OLD_HASH=""
[ -f "${CONFIG}" ] && OLD_HASH=$(sha256sum "${CONFIG}" | awk '{print $1}')

install -m 600 "${_TMPD}/nodes.json" "${NODES_FILE}" || { _rollback; _touch_fail_state "${NOW}"; exit 1; }

if ! "${ROUTER_ENV}" apply --config-only --force >/dev/null 2>&1; then
    _rollback
    _touch_fail_state "${NOW}"
    warn "配置生成失败，已回滚"
    exit 1
fi
if [ ! -f "${CONFIG}" ]; then
    _rollback
    _touch_fail_state "${NOW}"
    warn "config-airport.json 未生成，已回滚"
    exit 1
fi
if ! "${SB_BIN}" check -c "${CONFIG}" >/dev/null 2>&1; then
    _rollback
    _touch_fail_state "${NOW}"
    warn "sing-box check 失败，已回滚"
    exit 1
fi

NEW_HASH=$(sha256sum "${CONFIG}" | awk '{print $1}')

# 刷新周期：优先响应头 profile-update-interval，其次 env，默认 24h
INTERVAL=$(awk '
    BEGIN { IGNORECASE = 1 }
    tolower($1) == "profile-update-interval:" { gsub(/\r/, "", $2); v = $2 }
    END { if (v != "") print v }
' "${HDR}" 2>/dev/null | tail -n1)
case "${INTERVAL}" in ''|*[!0-9]*) INTERVAL=$(_env_val AIRPORT_UPDATE_INTERVAL_HOURS) ;; esac
case "${INTERVAL}" in ''|*[!0-9]*) INTERVAL=24 ;; esac
[ "${INTERVAL}" -ge 1 ] 2>/dev/null || INTERVAL=24
[ "${INTERVAL}" -le 720 ] 2>/dev/null || INTERVAL=720
NEXT=$(( NOW + INTERVAL * 3600 ))

if [ "${NEW_HASH}" = "${OLD_HASH}" ]; then
    _write_state "${NOW}" "${NEXT}" "${INTERVAL}" "${NODE_COUNT}"
    msg "配置无变化（节点 ${NODE_COUNT}），跳过重启"
    exit 0
fi

METHOD=$(_env_val PROXY_METHOD)
case "${METHOD}" in airport) ;; *) METHOD=none ;; esac

if [ "${METHOD}" = "airport" ] && [ "${NO_RESTART}" = "0" ]; then
    "${PROXY_METHOD_BIN}" restart-singbox >/dev/null 2>&1 || true
    _ok_=0
    _i_=0
    while [ "${_i_}" -lt 10 ]; do
        if _singbox_running; then _ok_=1; break; fi
        sleep 1
        _i_=$((_i_ + 1))
    done
    if [ "${_ok_}" != "1" ]; then
        _rollback
        _touch_fail_state "${NOW}"
        "${PROXY_METHOD_BIN}" restart-singbox >/dev/null 2>&1 || true
        warn "sing-box 重启后未运行，已回滚"
        exit 1
    fi
fi

_write_state "${NOW}" "${NEXT}" "${INTERVAL}" "${NODE_COUNT}"
msg "已更新 ${NODE_COUNT} 个节点（sha256 $(printf '%s' "${NEW_HASH}" | cut -c1-8)）${METHOD:+ method=${METHOD}}"
exit 0
