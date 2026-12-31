#!/bin/sh
# gen-proxy-domains —— 由代理域名清单生成 dnsmasq servers-file
#
# 源：  /etc/sing-box/proxy-domains.txt（每行一个域名，支持 # 注释）
# 产出：/etc/dnsmasq.d/30-proxy-domains.servers
#       server=/<domain>/<upstream>
#
# 该文件由 dnsmasq --servers-file 引用，SIGHUP 重读，无需重启 dnsmasq。
# 注意：不要把它改成 .conf 放到 conf-dir 里（SIGHUP 不重读 conf-dir）。
#
# 清单写法归一化：*..x / *.x / 裸 x 都折叠成 /x/（dnsmasq 的 /x/ 匹配
# x 及其所有子域）；无点关键词 dnsmasq 无法表达，丢弃并告警。
#
# 用法：
#   gen-proxy-domains [--txt <path>] [--out <path>] --upstream <ip#port> [--hup]
#   gen-proxy-domains [--out <path>] --clear [--hup]
#
set -eu

TXT="${PROXY_DOMAINS_TXT:-/etc/sing-box/proxy-domains.txt}"
OUT="${PROXY_DOMAINS_OUT:-/etc/dnsmasq.d/30-proxy-domains.servers}"
UPSTREAM="${PROXY_DOMAINS_UPSTREAM:-}"
HUP=0
CLEAR=0

usage() {
    cat >&2 <<'EOF'
用法: gen-proxy-domains [选项]

  --txt <path>          代理域名清单（默认 /etc/sing-box/proxy-domains.txt）
  --out <path>          dnsmasq servers-file 输出（默认 /etc/dnsmasq.d/30-proxy-domains.servers）
  --upstream <ip#port>  代理域名的 DNS 上游（必填，如 10.251.1.1#53 / 172.19.0.2#53）
  --clear               清空输出文件（停用代理/切换模式时使用）
  --hup                 生成/清空后向 dnsmasq 发送 SIGHUP
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --txt)      [ "$#" -ge 2 ] || { usage; exit 2; }; TXT="$2"; shift 2 ;;
        --out)      [ "$#" -ge 2 ] || { usage; exit 2; }; OUT="$2"; shift 2 ;;
        --upstream) [ "$#" -ge 2 ] || { usage; exit 2; }; UPSTREAM="$2"; shift 2 ;;
        --clear)    CLEAR=1; shift ;;
        --hup)      HUP=1; shift ;;
        -h|--help)  usage; exit 0 ;;
        *)          printf '未知参数: %s\n' "$1" >&2; usage; exit 2 ;;
    esac
done

_hup_dnsmasq() {
    _pid_="$(pidof dnsmasq 2>/dev/null | awk '{print $1}')"
    [ -n "${_pid_}" ] || _pid_="$(cat /run/dnsmasq/dnsmasq.pid 2>/dev/null | head -n1)"
    if [ -n "${_pid_}" ]; then
        kill -HUP "${_pid_}" 2>/dev/null || true
    fi
}

_write_file() { # 从 stdin 原子写入 OUT
    _dst_="$1"
    _dst_dir_=$(dirname -- "${_dst_}")
    mkdir -p "${_dst_dir_}"
    _tmp_="${_dst_}.tmp.$$"
    cat > "${_tmp_}"
    chmod 644 "${_tmp_}" 2>/dev/null || true
    mv -f "${_tmp_}" "${_dst_}"
}

if [ "${CLEAR}" = "1" ]; then
    _write_file "${OUT}" < /dev/null
    [ "${HUP}" = "1" ] && _hup_dnsmasq
    printf '已清空 %s\n' "${OUT}"
    exit 0
fi

[ -n "${UPSTREAM}" ] || { printf '必须指定 --upstream\n' >&2; usage; exit 2; }
[ -f "${TXT}" ] || { printf '缺少域名清单: %s\n' "${TXT}" >&2; exit 1; }

_tmpd_=$(mktemp -d "${TMPDIR:-/tmp}/gen-proxy-domains.XXXXXX")
trap 'rm -rf "${_tmpd_}"' EXIT INT TERM HUP
_clean="${_tmpd_}/domains"
: > "${_clean}"

_skipped=0
_invalid=0

_norm() {
    _d_="$1"
    _d_=$(printf '%s' "${_d_}" | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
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

while IFS= read -r _line_ || [ -n "${_line_}" ]; do
    _d_=$(_norm "${_line_}") || {
        case "${_line_}" in
            ''|'#'*|[[:space:]]*) ;;
            *) printf '跳过非法条目: %s\n' "${_line_}" >&2
               _invalid=$((_invalid + 1)) ;;
        esac
        continue
    }
    case "${_d_}" in
        *.*) printf '%s\n' "${_d_}" >> "${_clean}" ;;
        *)   printf '跳过无点关键词（dnsmasq 不支持子串匹配）: %s\n' "${_d_}" >&2
             _skipped=$((_skipped + 1)) ;;
    esac
done < "${TXT}"

sort -u "${_clean}" > "${_clean}.sorted"
mv -f "${_clean}.sorted" "${_clean}"

_count=$(wc -l < "${_clean}" | tr -d ' ')

{
    printf '# 由 gen-proxy-domains 生成，勿手改。\n'
    printf '# 源：%s（%s 条域名）\n' "${TXT}" "${_count}"
    printf '# 上游：%s\n' "${UPSTREAM}"
    while IFS= read -r _d_; do
        [ -n "${_d_}" ] || continue
        printf 'server=/%s/%s\n' "${_d_}" "${UPSTREAM}"
    done < "${_clean}"
} | _write_file "${OUT}"

[ "${HUP}" = "1" ] && _hup_dnsmasq

printf '已生成 %s: %s 个域名（跳过 %s 条无点关键词，%s 条非法）\n' \
    "${OUT}" "${_count}" "${_skipped}" "${_invalid}"
