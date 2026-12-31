#!/bin/sh
# router-env —— router.env 解析、系统初始化与 sing-box 配置渲染
#
# 用法:
#   router-env get <KEY>                 读取 router.env 中某个键（去掉外层引号）
#   router-env set <KEY> <VALUE>         更新/追加键值（原子写，0600）
#   router-env apply [--config-only] [--force]
#                                        启动期应用：hostname/root 密码/SSH/state seed +
#                                        由模板渲染 /etc/sing-box/config.json 与
#                                        config-airport.json（幂等，hash 变化才写盘）
#
# router.env 路径：/mnt/rw/data/env/router.env（overlay/p4）→ /etc/router.env（ext4）
# 可用 ROUTER_ENV_FILE 覆盖（测试用）。
set -u

PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin${PATH:+:${PATH}}"
export PATH

SB_DIR="${SINGBOX_DIR:-/etc/sing-box}"
STATE_DIR="${ROUTER_STATE_DIR:-/var/lib/router}"
LOCK_FILE="${ROUTER_ENV_LOCK:-/run/router-env.lock}"
TPL="${SB_DIR}/config.template.json"
FRAG="${SB_DIR}/config-airport.fragment.json"
NODES="${SB_DIR}/airport-nodes.json"
BASE_CONF="${SB_DIR}/config.json"
AIRPORT_CONF="${SB_DIR}/config-airport.json"
API_SECRET_FILE="${SB_DIR}/api.secret"

msg()  { printf '[router-env] %s\n' "$*" >&2; }
warn() { printf '[router-env] WARN: %s\n' "$*" >&2; }

_env_path() {
    if [ -n "${ROUTER_ENV_FILE:-}" ]; then
        printf '%s\n' "${ROUTER_ENV_FILE}"
        return 0
    fi
    if [ -f /mnt/rw/data/env/router.env ]; then
        printf '%s\n' /mnt/rw/data/env/router.env
        return 0
    fi
    if [ -f /etc/router.env ]; then
        printf '%s\n' /etc/router.env
        return 0
    fi
    return 1
}

_env_file_for_write() {
    if [ -n "${ROUTER_ENV_FILE:-}" ]; then
        printf '%s\n' "${ROUTER_ENV_FILE}"
        return 0
    fi
    # 优先写回当前生效的 env 文件，避免新建一个稀疏的 p4 env 遮蔽完整 /etc/router.env
    _existing_=$(_env_path 2>/dev/null) || true
    if [ -n "${_existing_}" ]; then
        printf '%s\n' "${_existing_}"
        return 0
    fi
    if [ -d /mnt/rw/data ]; then
        printf '%s\n' /mnt/rw/data/env/router.env
    else
        printf '%s\n' /etc/router.env
    fi
}

# 安全解析 KEY=VALUE：不做 shell 展开，去掉首尾空白与成对引号
_env_get_file() {
    _f_="$1"; _k_="$2"
    [ -f "${_f_}" ] || return 1
    case "${_k_}" in ''|*[!A-Za-z0-9_]*) return 1 ;; esac
    _line_=$(grep -m1 "^[[:space:]]*${_k_}=" "${_f_}" 2>/dev/null) || return 1
    [ -n "${_line_}" ] || return 1
    _v_="${_line_#*=}"
    _v_=$(printf '%s' "${_v_}" | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    case "${_v_}" in
        \'*\') _v_="${_v_#\'}"; _v_="${_v_%\'}" ;;
        \"*\") _v_="${_v_#\"}"; _v_="${_v_%\"}" ;;
    esac
    printf '%s' "${_v_}"
}

cmd_get() {
    [ "$#" -eq 1 ] || { echo "用法: router-env get <KEY>" >&2; exit 2; }
    _f_=$(_env_path) || exit 1
    _v_=$(_env_get_file "${_f_}" "$1") || exit 1
    printf '%s\n' "${_v_}"
}

cmd_set() {
    [ "$#" -eq 2 ] || { echo "用法: router-env set <KEY> <VALUE>" >&2; exit 2; }
    _key_="$1"; _val_="$2"
    case "${_key_}" in ''|*[!A-Za-z0-9_]*) echo "非法 KEY: ${_key_}" >&2; exit 2 ;; esac
    case "${_val_}" in *'
'*) echo "VALUE 不能包含换行" >&2; exit 2 ;; esac
    _f_=$(_env_file_for_write)
    _dir_=$(dirname "${_f_}")
    mkdir -p "${_dir_}"
    if [ "${_dir_}" = "/mnt/rw/data/env" ]; then
        chmod 700 "${_dir_}" 2>/dev/null || true
    fi
    [ -f "${_f_}" ] || { : > "${_f_}"; chmod 600 "${_f_}"; }
    case "${_val_}" in
        *"'"*) _quoted_="\"${_val_}\"" ;;
        *)     _quoted_="'${_val_}'" ;;
    esac
    _tmp_="${_f_}.tmp.$$"
    awk -v k="${_key_}" -v line="${_key_}=${_quoted_}" '
        BEGIN { done=0 }
        $0 ~ "^[[:space:]]*" k "=" { if (!done) { print line; done=1 } ; next }
        { print }
        END { if (!done) print line }
    ' "${_f_}" > "${_tmp_}" && mv -f "${_tmp_}" "${_f_}"
    chmod 600 "${_f_}"
}

_env_val() { # <envfile> <key>
    _env_get_file "$1" "$2" 2>/dev/null || true
}

_seed_state() { # <b64> <dst> <label>
    _b64_="$1"; _dst_="$2"; _label_="$3"
    [ -n "${_b64_}" ] || return 0
    if [ -d "${_dst_}" ] && [ -n "$(ls -A "${_dst_}" 2>/dev/null)" ]; then
        return 0
    fi
    command -v base64 >/dev/null 2>&1 || { warn "${_label_} state 缺少 base64，跳过 seed"; return 0; }
    _tmp_=$(mktemp) || return 0
    if ! printf '%s' "${_b64_}" | base64 -d > "${_tmp_}" 2>/dev/null; then
        rm -f "${_tmp_}"
        warn "${_label_} state base64 解码失败，跳过 seed"
        return 0
    fi
    mkdir -p "${_dst_}"
    chmod 700 "${_dst_}"
    if ! tar -xzf "${_tmp_}" -C "${_dst_}" 2>/dev/null && \
       ! tar -xf "${_tmp_}" -C "${_dst_}" 2>/dev/null; then
        rm -f "${_tmp_}"
        warn "${_label_} state 解压失败（需 tar 或 tar.gz），跳过 seed"
        return 0
    fi
    rm -f "${_tmp_}"
    chmod -R go-rwx "${_dst_}" 2>/dev/null || true
    msg "已 seed ${_label_} state: ${_dst_}"
}

_apply_system() { # <envfile> <ts_b64> etc 由调用方直接读取
    _ef_="$1"

    _host_=$(_env_val "${_ef_}" ROUTER_HOSTNAME)
    if [ -n "${_host_}" ]; then
        printf '%s\n' "${_host_}" > /etc/hostname 2>/dev/null || true
        if command -v hostname >/dev/null 2>&1; then
            hostname "${_host_}" 2>/dev/null || true
        else
            printf '%s\n' "${_host_}" > /proc/sys/kernel/hostname 2>/dev/null || true
        fi
    fi

    _pw_hash_=$(_env_val "${_ef_}" ROUTER_ROOT_PASSWORD_HASH)
    if [ -z "${_pw_hash_}" ]; then
        _pw_plain_=$(_env_val "${_ef_}" ROUTER_ROOT_PASSWORD)
        if [ -n "${_pw_plain_}" ] && command -v openssl >/dev/null 2>&1; then
            _pw_hash_=$(openssl passwd -6 "${_pw_plain_}" 2>/dev/null || true)
        elif [ -n "${_pw_plain_}" ]; then
            warn "提供了 ROUTER_ROOT_PASSWORD 但缺少 openssl，未更新 root 密码（建议用 ROUTER_ROOT_PASSWORD_HASH）"
        fi
    fi
    if [ -n "${_pw_hash_}" ] && [ -f /etc/shadow ]; then
        _esc_=$(printf '%s' "${_pw_hash_}" | sed -e 's/[\\/&|]/\\&/g')
        sed -i "s|^root:[^:]*:|root:${_esc_}:|" /etc/shadow 2>/dev/null || true
    fi

    # SSH
    mkdir -p /root/.ssh && chmod 700 /root/.ssh
    _ak_b64_=$(_env_val "${_ef_}" ROUTER_SSH_AUTHORIZED_KEY_B64)
    _ak_raw_=$(_env_val "${_ef_}" ROUTER_SSH_AUTHORIZED_KEY)
    if [ -n "${_ak_b64_}" ]; then
        if printf '%s' "${_ak_b64_}" | base64 -d > /root/.ssh/authorized_keys.tmp 2>/dev/null; then
            chmod 600 /root/.ssh/authorized_keys.tmp
            mv -f /root/.ssh/authorized_keys.tmp /root/.ssh/authorized_keys
        else
            rm -f /root/.ssh/authorized_keys.tmp
            warn "ROUTER_SSH_AUTHORIZED_KEY_B64 解码失败"
        fi
    elif [ -n "${_ak_raw_}" ]; then
        printf '%s\n' "${_ak_raw_}" > /root/.ssh/authorized_keys
        chmod 600 /root/.ssh/authorized_keys
    fi

    _pk_b64_=$(_env_val "${_ef_}" ROUTER_SSH_PRIVATE_KEY_B64)
    if [ -n "${_pk_b64_}" ]; then
        if printf '%s' "${_pk_b64_}" | base64 -d > /root/.ssh/id_ed25519.tmp 2>/dev/null; then
            chmod 600 /root/.ssh/id_ed25519.tmp
            mv -f /root/.ssh/id_ed25519.tmp /root/.ssh/id_ed25519
            cat > /root/.ssh/config <<'EOF'
Host gitea.allenmagic.cn
    HostName 192.168.8.137
    User git
    IdentityFile ~/.ssh/id_ed25519
    StrictHostKeyChecking no

Host github
    HostName github.com
    User git
    IdentityFile ~/.ssh/id_ed25519
    StrictHostKeyChecking no
EOF
            chmod 600 /root/.ssh/config
            if [ ! -f /root/.ssh/known_hosts ]; then
                : > /root/.ssh/known_hosts
                chmod 644 /root/.ssh/known_hosts
            fi
        else
            rm -f /root/.ssh/id_ed25519.tmp
            warn "ROUTER_SSH_PRIVATE_KEY_B64 解码失败"
        fi
    fi

    _pub_b64_=$(_env_val "${_ef_}" ROUTER_SSH_PUBLIC_KEY_B64)
    if [ -n "${_pub_b64_}" ]; then
        if printf '%s' "${_pub_b64_}" | base64 -d > /root/.ssh/id_ed25519.pub.tmp 2>/dev/null; then
            chmod 644 /root/.ssh/id_ed25519.pub.tmp
            mv -f /root/.ssh/id_ed25519.pub.tmp /root/.ssh/id_ed25519.pub
        else
            rm -f /root/.ssh/id_ed25519.pub.tmp
            warn "ROUTER_SSH_PUBLIC_KEY_B64 解码失败"
        fi
    fi
    _kh_b64_=$(_env_val "${_ef_}" ROUTER_SSH_KNOWN_HOSTS_B64)
    if [ -n "${_kh_b64_}" ]; then
        if printf '%s' "${_kh_b64_}" | base64 -d > /root/.ssh/known_hosts.tmp 2>/dev/null; then
            chmod 644 /root/.ssh/known_hosts.tmp
            mv -f /root/.ssh/known_hosts.tmp /root/.ssh/known_hosts
        else
            rm -f /root/.ssh/known_hosts.tmp
            warn "ROUTER_SSH_KNOWN_HOSTS_B64 解码失败"
        fi
    fi

    # state seed 仅当目录为空（先于配置渲染，决定是否去掉 auth_key）
    _seed_state "$(_env_val "${_ef_}" ROUTER_TAILSCALE_STATE_B64)" "${SB_DIR}/tailscale" "Tailscale"
    _seed_state "$(_env_val "${_ef_}" ROUTER_HEADSCALE_STATE_B64)" "${SB_DIR}/headscale" "Headscale"
}

_ts_hostname_from_env() { # <envfile>
    _ef_="$1"
    _h_=$(_env_val "${_ef_}" ROUTER_TS_HOSTNAME)
    if [ -z "${_h_}" ]; then
        _dev_=$(_env_val "${_ef_}" ROUTER_DEVICE_NAME)
        _loc_=$(_env_val "${_ef_}" ROUTER_LOCATION)
        if [ -n "${_dev_}" ]; then
            if [ -n "${_loc_}" ]; then _h_="${_dev_}-${_loc_}"; else _h_="${_dev_}"; fi
        fi
    fi
    if [ -z "${_h_}" ]; then
        _h_=$(_env_val "${_ef_}" ROUTER_HOSTNAME)
    fi
    if [ -z "${_h_}" ] && [ -f /etc/hostname ]; then
        _h_=$(tr -d ' \t\r\n' < /etc/hostname 2>/dev/null || true)
    fi
    [ -n "${_h_}" ] || _h_="nanopi-r3s"
    printf '%s\n' "${_h_}"
}

_apply_singbox_config() { # <envfile> <force>
    _ef_="$1"; _force_="${2:-0}"

    if ! command -v jq >/dev/null 2>&1; then
        warn "缺少 jq，无法渲染 sing-box 配置（保留现有配置）"
        return 1
    fi
    if [ ! -f "${TPL}" ]; then
        warn "缺少模板 ${TPL}，无法渲染配置（保留现有配置）"
        return 1
    fi

    # 签名：env + 模板 + 机场增量 + 节点
    _sig_=$(
        {
            cat "${_ef_}" 2>/dev/null
            cat "${TPL}" 2>/dev/null
            cat "${FRAG}" 2>/dev/null
            cat "${NODES}" 2>/dev/null
            printf 'router-env-v1\n'
        } | sha256sum | awk '{print $1}'
    )
    mkdir -p "${STATE_DIR}"
    _cfg_marker="${STATE_DIR}/applied.config.sha256"
    _cfg_now=$(cat "${_cfg_marker}" 2>/dev/null || true)

    _cfg_targets_ok() {
        [ -f "${BASE_CONF}" ] || return 1
        [ -s "${API_SECRET_FILE}" ] || return 1
        if [ -f "${FRAG}" ]; then
            [ -f "${AIRPORT_CONF}" ] || return 1
        fi
        return 0
    }

    if [ "${_force_}" != "1" ] && [ "${_cfg_now}" = "${_sig_}" ] && _cfg_targets_ok; then
        return 0
    fi

    # API secret
    _api_secret_=$(_env_val "${_ef_}" ROUTER_SINGBOX_API_SECRET)
    if [ -z "${_api_secret_}" ] && [ -s "${API_SECRET_FILE}" ]; then
        _api_secret_=$(tr -d ' \t\r\n' < "${API_SECRET_FILE}")
    fi
    if [ -z "${_api_secret_}" ]; then
        _api_secret_=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
    fi
    if [ -n "${_api_secret_}" ]; then
        mkdir -p "${SB_DIR}"
        _old_secret_=$(cat "${API_SECRET_FILE}" 2>/dev/null || true)
        if [ "${_api_secret_}" != "${_old_secret_}" ]; then
            _tmp_="${API_SECRET_FILE}.tmp.$$"
            printf '%s\n' "${_api_secret_}" > "${_tmp_}" && chmod 600 "${_tmp_}" && mv -f "${_tmp_}" "${API_SECRET_FILE}"
        fi
    fi

    _ts_host_=$(_ts_hostname_from_env "${_ef_}")
    _ts_key_=$(_env_val "${_ef_}" ROUTER_TAILSCALE_AUTH_KEY)
    _hs_key_=$(_env_val "${_ef_}" ROUTER_HEADSCALE_AUTH_KEY)
    _hs_ctl_=$(_env_val "${_ef_}" ROUTER_HEADSCALE_CTL_URL)
    _cf_token_=$(_env_val "${_ef_}" ROUTER_CLOUDFLARED_TOKEN)
    _cf_ha_=$(_env_val "${_ef_}" SINGBOX_CLOUDFLARED_HA)
    case "${_cf_ha_}" in ''|*[!0-9]*) _cf_ha_=4 ;; esac
    [ "${_cf_ha_}" -ge 1 ] 2>/dev/null || _cf_ha_=4
    [ "${_cf_ha_}" -le 16 ] 2>/dev/null || _cf_ha_=16

    _ts_state_=0
    [ -s "${SB_DIR}/tailscale/tailscaled.state" ] && _ts_state_=1
    _hs_state_=0
    [ -s "${SB_DIR}/headscale/tailscaled.state" ] && _hs_state_=1

    _tmp_conf_="${BASE_CONF}.tmp.$$"
    if ! jq \
        --arg ts_host "${_ts_host_}" \
        --arg ts_key "${_ts_key_}" \
        --arg ts_state "${_ts_state_}" \
        --arg hs_key "${_hs_key_}" \
        --arg hs_ctl "${_hs_ctl_}" \
        --arg hs_state "${_hs_state_}" \
        --arg cf_token "${_cf_token_}" \
        --argjson cf_ha "${_cf_ha_}" \
        --arg api_secret "${_api_secret_}" '
        (.services // []) |= map(if .type == "api" then .secret = $api_secret else . end)
        | (.endpoints // []) |= map(
            if .type == "tailscale" then
              ((if .tag == "ts-official" then
                  if $ts_state == "1" then del(.auth_key)
                  elif $ts_key != "" then .auth_key = $ts_key
                  else empty end
                elif .tag == "hs-aliyun" then
                  if ($hs_ctl == "" or ($hs_state != "1" and $hs_key == "")) then empty
                  else .control_url = $hs_ctl
                       | (if $hs_state == "1" then del(.auth_key) else .auth_key = $hs_key end)
                  end
                else . end)
               | .hostname = $ts_host)
            else . end)
        | (.inbounds // []) |= map(select((.tag // "") != "cf-in"))
        | (.route.rules // []) |= map(select((.inbound // []) != ["cf-in"]))
        | if $cf_token != "" then
            .inbounds = ((.inbounds // []) + [{
              "type": "cloudflared", "tag": "cf-in", "token": $cf_token,
              "protocol": "auto", "edge_ip_version": 4, "ha_connections": $cf_ha
            }])
            | .route.rules = ([{"inbound": ["cf-in"], "action": "route", "outbound": "direct-out"}] + (.route.rules // []))
          else . end
        ' "${TPL}" > "${_tmp_conf_}" 2>/dev/null; then
        rm -f "${_tmp_conf_}"
        warn "sing-box 基础配置渲染失败"
        return 1
    fi
    if grep -q '__[A-Z_][A-Z_0-9]*__' "${_tmp_conf_}" 2>/dev/null; then
        warn "基础配置仍含未替换占位符（请检查模板）"
    fi
    chmod 600 "${_tmp_conf_}"
    mv -f "${_tmp_conf_}" "${BASE_CONF}"

    # airport 配置：base + fragment + 节点
    if [ -f "${FRAG}" ]; then
        _air_ok_=1
        _nodes_use_="${NODES}"
        _nodes_tmp_=""
        if [ ! -f "${NODES}" ]; then
            _nodes_tmp_=$(mktemp)
            printf '[]\n' > "${_nodes_tmp_}"
            _nodes_use_="${_nodes_tmp_}"
        fi
        _tmp_air_="${AIRPORT_CONF}.tmp.$$"
        if jq -n \
            --slurpfile base "${BASE_CONF}" \
            --slurpfile frag "${FRAG}" \
            --slurpfile nodes "${_nodes_use_}" '
            ($base[0]) as $b
            | ($frag[0]) as $f
            | (($nodes[0] // []) | if type == "array" then . else [] end) as $n
            | $b
            | .experimental = ((($b.experimental // {}) + ($f.experimental // {})))
            | .dns = $f.dns
            | .inbounds = ((($f.inbounds // []) + ($b.inbounds // [])))
            | .outbounds = (
                (($b.outbounds // []) | map(select(.tag != "airport-auto" and .tag != "airport-select")))
                + $n
                + (if ($n | length) > 0 then [{
                     "type": "urltest", "tag": "airport-auto",
                     "outbounds": ($n | map(.tag)),
                     "url": "https://www.gstatic.com/generate_204",
                     "interval": "5m", "tolerance": 50
                   }] else [] end)
                + [{
                     "type": "selector", "tag": "airport-select",
                     "outbounds": ((if ($n | length) > 0 then ["airport-auto"] else [] end) + ($n | map(.tag)) + ["direct-out"]),
                     "default": (if ($n | length) > 0 then "airport-auto" else "direct-out" end)
                   }]
              )
            | .route = (
                (($b.route // {}) + ($f.route // {}))
                | .rules = ((($b.route.rules // []) + ($f.route.rules // [])))
              )
            ' > "${_tmp_air_}" 2>/dev/null; then
            chmod 600 "${_tmp_air_}"
            mv -f "${_tmp_air_}" "${AIRPORT_CONF}"
        else
            rm -f "${_tmp_air_}"
            warn "airport 配置渲染失败"
            _air_ok_=0
        fi
        [ -n "${_nodes_tmp_}" ] && rm -f "${_nodes_tmp_}"
        if [ "${_air_ok_}" != "1" ]; then
            return 1
        fi
    fi

    printf '%s\n' "${_sig_}" > "${_cfg_marker}"
    msg "sing-box 配置已渲染: ${BASE_CONF}$([ -f "${AIRPORT_CONF}" ] && printf ' / %s' "${AIRPORT_CONF}")"
    return 0
}

cmd_apply() {
    _config_only_=0
    _force_=0
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --config-only) _config_only_=1 ;;
            --force) _force_=1 ;;
            -h|--help) echo "用法: router-env apply [--config-only] [--force]"; exit 0 ;;
            *) echo "未知参数: $1" >&2; exit 2 ;;
        esac
        shift
    done

    _ef_=$(_env_path) || exit 0

    mkdir -p "$(dirname "${LOCK_FILE}")" 2>/dev/null || true
    if command -v flock >/dev/null 2>&1; then
        exec 9>"${LOCK_FILE}"
        flock -w 15 9 >/dev/null 2>&1 || true
    fi

    # 版本校验
    _ver_=$(_env_val "${_ef_}" SECRETS_FORMAT_VERSION)
    if [ -n "${_ver_}" ] && [ "${_ver_}" != "1" ]; then
        warn "不支持的 SECRETS_FORMAT_VERSION=${_ver_}"
        exit 1
    fi

    if [ "${_config_only_}" = "1" ]; then
        _apply_singbox_config "${_ef_}" "${_force_}"
        exit $?
    fi

    mkdir -p "${STATE_DIR}"
    _full_marker="${STATE_DIR}/applied.full.sha256"
    _sig_=$(
        {
            cat "${_ef_}" 2>/dev/null
            cat "${TPL}" 2>/dev/null
            cat "${FRAG}" 2>/dev/null
            cat "${NODES}" 2>/dev/null
            printf 'router-env-v1\n'
        } | sha256sum | awk '{print $1}'
    )
    _full_now=$(cat "${_full_marker}" 2>/dev/null || true)

    _full_targets_ok() {
        [ -f "${BASE_CONF}" ] || return 1
        [ -s "${API_SECRET_FILE}" ] || return 1
        if [ -f "${FRAG}" ]; then [ -f "${AIRPORT_CONF}" ] || return 1; fi
        # env 要求 seed state 时，若目录为空则需重新应用
        if [ -n "$(_env_val "${_ef_}" ROUTER_TAILSCALE_STATE_B64)" ] && \
           [ -z "$(ls -A "${SB_DIR}/tailscale" 2>/dev/null)" ]; then
            return 1
        fi
        if [ -n "$(_env_val "${_ef_}" ROUTER_HEADSCALE_STATE_B64)" ] && \
           [ -z "$(ls -A "${SB_DIR}/headscale" 2>/dev/null)" ]; then
            return 1
        fi
        return 0
    }

    if [ "${_force_}" != "1" ] && [ "${_full_now}" = "${_sig_}" ] && _full_targets_ok; then
        exit 0
    fi

    _apply_system "${_ef_}"
    if ! _apply_singbox_config "${_ef_}" 1; then
        exit 1
    fi
    printf '%s\n' "${_sig_}" > "${_full_marker}"
    exit 0
}

case "${1:-apply}" in
    get)   shift; cmd_get "$@" ;;
    set)   shift; cmd_set "$@" ;;
    apply) shift; cmd_apply "$@" ;;
    -h|--help|help)
        sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
        ;;
    *) echo "未知命令: $1（用法: router-env {get|set|apply}）" >&2; exit 2 ;;
esac
