#!/bin/sh
# check.sh —— 公共检查

CHECK_OK=0
CHECK_FAIL=0

check_ok()   { CHECK_OK=$((CHECK_OK + 1)); printf '  ✓ %s\n' "$*"; }
check_fail() { CHECK_FAIL=$((CHECK_FAIL + 1)); printf '  ✗ %s\n' "$*" >&2; }

check_file() {
    _p_="${ROOTFS}$1"
    if [ -e "${_p_}" ]; then check_ok "$1"; else check_fail "$1 缺失"; fi
}

check_bin() {
    _b_="$1"
    if is_dry_run; then log "[dry-run] check bin ${_b_}"; return 0; fi
    # command 是 shell 内建，必须显式起一个 shell；直接 chroot 会 ENOENT
    if in_root /bin/sh -c "command -v '${_b_}'" >/dev/null 2>&1; then
        check_ok "${_b_}"
    else
        check_fail "${_b_} 缺失"
    fi
}

check_no_placeholder() {
    _f_="${ROOTFS}$1"
    if [ ! -f "${_f_}" ]; then check_fail "$1 不存在"; return; fi
    if grep -q '__[A-Z_]\+__' "${_f_}" 2>/dev/null; then
        check_fail "$1 有未替换占位符"
    else
        check_ok "$1"
    fi
}

checks_common() {
    log "[check] 公共检查"
    check_file /etc/passwd
    check_file /etc/hostname
    # local.d 由 render_placeholders 一起替换（yunshu 的 Fake-IP 路由脚本），
    # 不纳入扫描的话漏替要到开机才暴露。
    for _f_ in /etc/dnsmasq.d/*.conf /etc/nftables.d/*.nft /etc/local.d/*.start; do
        _p_="${ROOTFS}${_f_}"
        [ -f "${_p_}" ] && check_no_placeholder "${_f_}"
    done
    # 代理运行期组件（yunshu/airport 由 PROXY_METHOD 选择；配置由 router-env 启动渲染）
    for _f_ in /etc/sing-box/config.template.json \
                /etc/sing-box/config-airport.fragment.json \
                /etc/sing-box/proxy-domains.txt \
                /etc/sing-box/config.json \
                /etc/dnsmasq.d/30-proxy-domains.servers \
                /usr/local/bin/router-env \
                /usr/local/bin/sing-box-run \
                /usr/local/bin/gen-proxy-domains \
                /usr/local/bin/proxy-method \
                /usr/local/bin/airport-update \
                /usr/local/bin/router; do
        check_file "${_f_}"
    done
}

check_summary() {
    _total_=$((CHECK_OK + CHECK_FAIL))
    log "[check] ${CHECK_OK}/${_total_} 通过"
    [ "${CHECK_FAIL}" -eq 0 ] || die "构建检查失败"
}
