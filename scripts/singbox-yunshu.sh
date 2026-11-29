#!/bin/sh
# singbox-yunshu.sh —— 维护 sing-box 的 YunShu 分流域名规则集（二进制 srs）
#
# 源文件：/etc/sing-box/rules/yunshu-domains.txt
# 生成：  /etc/sing-box/rules/yunshu-domains.srs（sing-box binary rule-set）
#
# 仓库内提交预编译的 srs；构建/CI 只复制、不编译。修改 txt 后需在本机执行
# `yunshu-domain render`（或 apply）并提交更新后的 srs。
#
# 用法：
#   yunshu-domain list
#   yunshu-domain add corp.example.com
#   yunshu-domain del corp.example.com
#   yunshu-domain render        # 由 txt 编译 srs
#   yunshu-domain apply         # 编译 + sing-box check + 重启 sing-box
#
set -eu

TXT="${YUNSHU_DOMAINS_TXT:-/etc/sing-box/rules/yunshu-domains.txt}"
SRS="${YUNSHU_DOMAINS_SRS:-/etc/sing-box/rules/yunshu-domains.srs}"
CONF="${SINGBOX_CONF:-/etc/sing-box/config.json}"

_singbox_bin() {
    if [ -n "${SINGBOX_BIN:-}" ] && [ -x "${SINGBOX_BIN}" ]; then
        printf '%s\n' "${SINGBOX_BIN}"
        return 0
    fi
    command -v sing-box 2>/dev/null || true
}

_usage() {
    cat >&2 <<'EOF'
用法: yunshu-domain {list|add <domain>...|del <domain>...|render|apply}

  list     列出当前清单
  add      追加域名（自动去重）并重新编译 srs
  del      删除域名（支持 example.com / *.example.com / *..example.com）
  render   由 txt 编译 yunshu-domains.srs
  apply    render + sing-box check + 重启 sing-box
EOF
}

# 归一化一行：
#   - 去首尾空白/CR
#   - 跳过空行和 # 注释
#   - 去掉行内注释
#   - 去掉开头的 *.. / *. / *
#   - 只保留 [A-Za-z0-9._-]
_norm() {
    _d_="$1"
    _d_="$(printf '%s' "${_d_}" | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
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

# 由 txt 生成源 JSON，再用 sing-box 编译为 srs；不保留 JSON
render() {
    [ -f "${TXT}" ] || { echo "缺少 ${TXT}" >&2; return 1; }

    _sb_="$(_singbox_bin)"
    [ -n "${_sb_}" ] || { echo "找不到 sing-box，无法编译 srs" >&2; return 1; }

    _tmpd_="$(mktemp -d "${TMPDIR:-/tmp}/yunshu-domain.XXXXXX")" || return 1
    _json_="${_tmpd_}/yunshu-domains.json"
    _dom="${_tmpd_}/dom"
    _suf="${_tmpd_}/suf"
    _kw="${_tmpd_}/kw"
    : > "${_dom}"
    : > "${_suf}"
    : > "${_kw}"

    while IFS= read -r _line_ || [ -n "${_line_}" ]; do
        _d_="$(_norm "${_line_}" 2>/dev/null)" || continue
        case "${_d_}" in
            *.*)
                printf '%s\n' "${_d_}" >> "${_dom}"
                printf '.%s\n' "${_d_}" >> "${_suf}"
                ;;
            *)
                printf '%s\n' "${_d_}" >> "${_kw}"
                ;;
        esac
    done < "${TXT}"

    sort -u "${_dom}" > "${_dom}.s" && mv -f "${_dom}.s" "${_dom}"
    sort -u "${_suf}" > "${_suf}.s" && mv -f "${_suf}.s" "${_suf}"
    sort -u "${_kw}"  > "${_kw}.s"  && mv -f "${_kw}.s"  "${_kw}"

    _nd="$(wc -l < "${_dom}" | tr -d ' ')"
    _ns="$(wc -l < "${_suf}" | tr -d ' ')"
    _nk="$(wc -l < "${_kw}"  | tr -d ' ')"

    _join() {
        awk 'BEGIN { ORS = "" } { if (NR > 1) printf ","; printf "\"%s\"", $0 }' "$1"
    }

    {
        printf '{\n'
        printf '  "version": 1,\n'
        printf '  "rules": [\n'
        printf '    {\n'
        printf '      "domain": [%s],\n' "$(_join "${_dom}")"
        printf '      "domain_suffix": [%s],\n' "$(_join "${_suf}")"
        printf '      "domain_keyword": [%s]\n' "$(_join "${_kw}")"
        printf '    }\n'
        printf '  ]\n'
        printf '}\n'
    } > "${_json_}"

    _srs_tmp_="${SRS}.tmp.$$"
    if ! "${_sb_}" rule-set compile -o "${_srs_tmp_}" "${_json_}"; then
        rm -f "${_srs_tmp_}"
        rm -rf "${_tmpd_}"
        echo "sing-box rule-set compile 失败" >&2
        return 1
    fi
    mv -f "${_srs_tmp_}" "${SRS}"
    rm -rf "${_tmpd_}"
    echo "已生成 ${SRS}（domain=${_nd} suffix=${_ns} keyword=${_nk}）"
}

list() {
    [ -f "${TXT}" ] || { echo "缺少 ${TXT}" >&2; return 1; }
    cat "${TXT}"
}

add() {
    [ "$#" -gt 0 ] || { _usage; return 1; }
    for _a_ in "$@"; do
        case "${_a_}" in
            ''|*[!A-Za-z0-9.*_-]*) echo "非法域名: ${_a_}" >&2; return 1 ;;
        esac
        grep -qxF -- "${_a_}" "${TXT}" 2>/dev/null || printf '%s\n' "${_a_}" >> "${TXT}"
    done
    render
}

del() {
    [ "$#" -gt 0 ] || { _usage; return 1; }
    for _a_ in "$@"; do
        case "${_a_}" in
            '*..'*) _b_="${_a_#\*..}" ;;
            '*.'*)  _b_="${_a_#\*.}" ;;
            *)      _b_="${_a_}" ;;
        esac
        grep -vxF -e "${_a_}" -e "*.${_b_}" -e "*..${_b_}" "${TXT}" > "${TXT}.tmp" || true
        mv -f "${TXT}.tmp" "${TXT}"
    done
    render
}

apply() {
    [ -f "${SRS}" ] && cp -f "${SRS}" "${SRS}.bak"

    if ! render; then
        rm -f "${SRS}.bak"
        return 1
    fi

    _sb_="$(_singbox_bin)"
    if [ -n "${_sb_}" ]; then
        if ! "${_sb_}" check -c "${CONF}"; then
            echo "sing-box check 失败，回滚规则集" >&2
            [ -f "${SRS}.bak" ] && mv -f "${SRS}.bak" "${SRS}"
            return 1
        fi
    fi

    if command -v rc-service >/dev/null 2>&1; then
        rc-service sing-box restart
    elif command -v sv >/dev/null 2>&1; then
        sv restart sing-box
    elif command -v systemctl >/dev/null 2>&1; then
        systemctl restart sing-box
    else
        echo "找不到 rc-service/sv/systemctl，无法重启 sing-box" >&2
        return 1
    fi

    rm -f "${SRS}.bak"
}

case "${1:-}" in
    render) render ;;
    list)   list ;;
    add)    shift; add "$@" ;;
    del)    shift; del "$@" ;;
    apply)  apply ;;
    *)      _usage; exit 2 ;;
esac
