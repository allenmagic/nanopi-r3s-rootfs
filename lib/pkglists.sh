#!/bin/sh
# pkglists.sh —— package.list 解析
#
# 输出 TSV：section<TAB>kind<TAB>arg1[<TAB>arg2]
#   kind: pm | dl | fw

pkglist_entries() {
    _file_="$1"
    _want_="${2:-}"
    [ -f "${_file_}" ] || die "package.list 不存在: ${_file_}"
    awk -v want="${_want_}" '
        /^#[[:space:]]*=+[[:space:]]*[A-Za-z0-9_-]+[[:space:]]*=+[[:space:]]*$/ {
            s = $0
            sub(/^#[[:space:]]*=+[[:space:]]*/, "", s)
            sub(/[[:space:]]*=+[[:space:]]*$/, "", s)
            section = s
            next
        }
        /^[[:space:]]*(#|$)/ { next }
        /^\[pm\][[:space:]]+/ {
            s = $0
            sub(/^\[pm\][[:space:]]+/, "", s)
            sub(/[[:space:]]+$/, "", s)
            if (want == "" || want == section) printf "%s\tpm\t%s\n", section, s
            next
        }
        /^\[dl@/ {
            s = $0
            sub(/^\[dl@/, "", s)
            i = index(s, "] ")
            if (i == 0) next
            url = substr(s, 1, i - 1)
            bin = substr(s, i + 2)
            if (want == "" || want == section) printf "%s\tdl\t%s\t%s\n", section, url, bin
            next
        }
        /^\[fw@/ {
            s = $0
            sub(/^\[fw@/, "", s)
            i = index(s, "] ")
            if (i == 0) next
            url = substr(s, 1, i - 1)
            rel = substr(s, i + 2)
            if (want == "" || want == section) printf "%s\tfw\t%s\t%s\n", section, url, rel
            next
        }
    ' "${_file_}"
}

pkglist_sections() {
    pkglist_entries "$1" | cut -f1 | awk '!seen[$0]++'
}

# 按 INFRA 返回参与构建的段（每行一个）
#
# case 首命中即停，所以逗号列表（如 landscape,yunshu）只会取第一个匹配分支。
# yunshu 分支需要 base-net：alpine 把 dnsmasq/nftables/tailscale 拆在 base-net，
# 其余发行版放在 base。不追加 base-net 的话 alpine 的 yunshu 产物会缺 dnsmasq
# 和 nftables —— 而 check 会报「dnsmasq 缺失 / nft 缺失」，CI 直接红。
# yunshu 不需要 tailscale/cloudflared，由 infra_skips_package 过滤。
pkglist_active_sections() {
    _sections_="base"
    case ",${INFRA:-base}," in
        *",landscape,"*) _sections_="${_sections_} landscape" ;;
        *",sing-box,"*)  _sections_="${_sections_} sing-box base-net" ;;
        *",yunshu,"*)    _sections_="${_sections_} base-net sing-box yunshu" ;;
        # l3：需要 sing-box 二进制（DNS/TS）与 base-net；cloudflared 保留
        # （瘦身配置不再内嵌 cf-in）。
        *",l3,"*)        _sections_="${_sections_} base-net sing-box" ;;
        *)               _sections_="${_sections_} cloudflared base-net" ;;
    esac
    printf '%s\n' ${_sections_}
}

# sing-box / l3 用内置能力替代独立组件，避免装了又不用：
#   tailscale   → sing-box tailscale endpoint（官方 + Headscale）
#   cloudflared → sing-box cf-in inbound
# 包列表里仍保留这些条目给 base，安装时按 INFRA 过滤。
infra_skips_package() {
    case "${1:-}" in
        tailscale|cloudflared)
            if infra_is_singbox || infra_is_l3 || infra_is_yunshu; then
                return 0
            fi
            ;;
    esac
    return 1
}

# 按 INFRA 选择段并安装
pkglist_install() {
    _file_="$1"
    _sections_=$(pkglist_active_sections)

    _tab_=$(printf '\t')
    for _sec_ in ${_sections_}; do
        # 不能用 `pkglist_entries ... | while`：管道让循环跑在子 shell 里，
        # dl/fw 失败时 die 只退出子 shell，后面的 section 仍继续执行、阶段
        # 最终返回 0（2026-12-11 ubuntu 固件下载失败直到 check 才暴露）。
        # 改读临时文件，让循环留在当前 shell，下载失败立即终止构建。
        _entries_=$(mktemp "${TMPDIR:-/tmp}/pkglist.XXXXXX") || die "mktemp 失败"
        if ! pkglist_entries "${_file_}" "${_sec_}" > "${_entries_}"; then
            rm -f "${_entries_}"
            die "解析 package.list 失败: ${_file_} (${_sec_})"
        fi
        while IFS="${_tab_}" read -r _section_ _kind_ _a_ _b_; do
            [ -n "${_kind_}" ] || continue
            case "${_kind_}" in
                pm) infra_skips_package "${_a_}" && continue
                    pm_install "${_a_}" ;;
                dl) infra_skips_package "${_b_}" && continue
                    dl_install "${_a_}" "${_b_}" ;;
                fw) fw_install "${_a_}" "${_b_}" ;;
                *)  warn "未知包类型: ${_kind_}" ;;
            esac
        done < "${_entries_}"
        rm -f "${_entries_}"
    done
}
