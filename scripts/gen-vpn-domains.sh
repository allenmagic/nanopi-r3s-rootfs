#!/bin/sh
# gen-vpn-domains.sh —— 由分流域名清单生成 dnsmasq 分流配置
#
# 源：  /etc/sing-box/rules/yunshu-domains.txt（每行一个域名，支持 # 注释）
# 产出：
#   /etc/dnsmasq.d/30-vpn-fakeip.conf       server=/<domain>/<upstream>
#   /etc/dnsmasq.d/31-vpn-fakeip-aaaa.conf  filter-AAAA（dnsmasq 只支持全局）
#
# 为什么不能逐行拼 server=/.../：
#   源清单混用 *..x / *.x / 裸域名三种写法。dnsmasq 只接受开头单个 * 的通配，
#   *..x 会生成非法 pattern。而 man dnsmasq 明确：
#     "Matching of domains is normally done on complete labels, so
#      /google.com/ matches google.com and www.google.com but NOT
#      supergoogle.com."
#   即 /x/ 本身已覆盖 apex + 所有子域，三种写法可以统一折叠成一条 /x/。
#
# 无点条目（如 a16z / docker）是子串 keyword 语义，dnsmasq 无法表达，丢弃并告警。
#
# 用法：
#   gen-vpn-domains [--txt <path>] [--out <path>] [--aaaa-out <path>]
#                   [--upstream <ip#port>] [--with-fallback <server>]
#
# 默认不带兜底上游：同一域名同时列容器与公网 DNS 时，容器返回 fake-IP、
# 兜底返回真实 IP，同一域名两种答案混用比"解析失败"更难排查。
#
set -eu

TXT="${VPN_DOMAINS_TXT:-/etc/sing-box/rules/yunshu-domains.txt}"
OUT="${VPN_DNSMASQ_OUT:-/etc/dnsmasq.d/30-vpn-fakeip.conf}"
AAAA_OUT="${VPN_DNSMASQ_AAAA_OUT:-/etc/dnsmasq.d/31-vpn-fakeip-aaaa.conf}"
UPSTREAM="${VPN_UPSTREAM:-192.168.10.10#53}"
FALLBACK=""

usage() {
    cat >&2 <<'EOF'
用法: gen-vpn-domains [选项]

  --txt <path>          分流域名清单（默认 /etc/sing-box/rules/yunshu-domains.txt）
  --out <path>          dnsmasq server= 输出（默认 /etc/dnsmasq.d/30-vpn-fakeip.conf）
  --aaaa-out <path>     dnsmasq filter-AAAA 输出（默认 /etc/dnsmasq.d/31-vpn-fakeip-aaaa.conf）
  --upstream <ip#port>  分流域名的 DNS 上游（默认 192.168.10.10#53）
  --with-fallback <srv> 追加一个兜底上游，如 223.5.5.5。默认不生成，见文件头说明
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --txt)           [ "$#" -ge 2 ] || { usage; exit 2; }; TXT="$2"; shift 2 ;;
        --out)           [ "$#" -ge 2 ] || { usage; exit 2; }; OUT="$2"; shift 2 ;;
        --aaaa-out)      [ "$#" -ge 2 ] || { usage; exit 2; }; AAAA_OUT="$2"; shift 2 ;;
        --upstream)      [ "$#" -ge 2 ] || { usage; exit 2; }; UPSTREAM="$2"; shift 2 ;;
        --with-fallback) [ "$#" -ge 2 ] || { usage; exit 2; }; FALLBACK="$2"; shift 2 ;;
        -h|--help)       usage; exit 0 ;;
        *)               printf '未知参数: %s\n' "$1" >&2; usage; exit 2 ;;
    esac
done

[ -f "${TXT}" ] || { printf '缺少域名清单: %s\n' "${TXT}" >&2; exit 1; }
[ -n "${UPSTREAM}" ] || { printf '上游不能为空\n' >&2; exit 1; }

_tmpd_=$(mktemp -d "${TMPDIR:-/tmp}/gen-vpn-domains.XXXXXX")
trap 'rm -rf "${_tmpd_}"' EXIT INT TERM HUP
_clean="${_tmpd_}/domains"
: > "${_clean}"

_skipped=0
_invalid=0

# _norm <line>：归一化一行，成功时打印域名，失败返回 1。
# 与 scripts/singbox-yunshu.sh 的 _norm 前 9 步一致：去 CR、去首尾空白、
# 跳过注释、按首个空白截断、剥 *.. / *. / * 前缀、校验字符集。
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
        # 注释/空行静默跳过；含非法字符的行要告警，方便发现清单格式漂移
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

# 折叠：*.googleapis.com 与 *..googleapis.com 与裸 googleapis.com 会归一成同一个
# 域名，去重后每个域名只剩一行
sort -u "${_clean}" > "${_clean}.sorted"
mv -f "${_clean}.sorted" "${_clean}"

_count=$(wc -l < "${_clean}" | tr -d ' ')

# 原子写入：先写同目录临时文件再 mv，避免 dnsmasq 读到半截配置
_write() {
    _dst_="$1"
    _dst_dir_=$(dirname -- "${_dst_}")
    mkdir -p "${_dst_dir_}"
    _tmp_="${_dst_}.tmp.$$"
    cat > "${_tmp_}"
    mv -f "${_tmp_}" "${_dst_}"
}

{
    printf '# 由 gen-vpn-domains 生成，勿手改。\n'
    printf '# 源：%s（%s 条域名）\n' "${TXT}" "${_count}"
    if [ -n "${FALLBACK}" ]; then
        printf '# 上游：%s（兜底 %s）\n' "${UPSTREAM}" "${FALLBACK}"
    else
        printf '# 上游：%s\n' "${UPSTREAM}"
    fi
    while IFS= read -r _d_; do
        [ -n "${_d_}" ] || continue
        printf 'server=/%s/%s\n' "${_d_}" "${UPSTREAM}"
        [ -n "${FALLBACK}" ] && printf 'server=/%s/%s\n' "${_d_}" "${FALLBACK}"
    done < "${_clean}"
} | _write "${OUT}"

{
    printf '# 由 gen-vpn-domains 生成，勿手改。\n'
    printf '# dnsmasq 的 filter-AAAA 只支持全局开关，不支持按域名过滤。\n'
    printf '# R3S 的 IPv6 forwarding 是关的，因此这里全局丢弃 AAAA；\n'
    printf '# 否则双栈客户端可能绕过分流域名走 IPv6。\n'
    if [ "${_count}" -gt 0 ]; then
        printf 'filter-AAAA\n'
    fi
} | _write "${AAAA_OUT}"

printf '已生成 %s: %s 个域名（跳过 %s 条无点关键词，%s 条非法）\n' \
    "${OUT}" "${_count}" "${_skipped}" "${_invalid}"
printf '已生成 %s: filter-AAAA %s\n' "${AAAA_OUT}" \
    "$([ "${_count}" -gt 0 ] && echo enabled || echo disabled)"
