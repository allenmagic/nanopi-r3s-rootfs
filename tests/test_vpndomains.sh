#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"
_GEN_="${KIT_ROOT}/scripts/gen-vpn-domains.sh"

_tmp_=$(mktemp -d)
trap 'rm -rf "${_tmp_}"' EXIT

# 覆盖源清单的全部形态：双点通配、单点通配、裸域名、无点关键词、非法字符
cat > "${_tmp_}/domains.txt" <<'EOF'
# 注释行不应进入输出
*..economist.com
*.googleapis.com
github.com
docker
bad_domain!
   spaced.example.com   # 行内注释
EOF

sh "${_GEN_}" --txt "${_tmp_}/domains.txt" \
    --out "${_tmp_}/out.conf" --aaaa-out "${_tmp_}/aaaa.conf" \
    >"${_tmp_}/stdout" 2>"${_tmp_}/stderr"
assert_eq "生成退出码" "0" "$?"

_out_=$(cat "${_tmp_}/out.conf")
_err_=$(cat "${_tmp_}/stderr")

# 三种通配形态折叠成同一条 /x/（dnsmasq 的 /x/ 本身覆盖 apex + 子域）
assert_contains "*..x 归一"      "server=/economist.com/192.168.10.10#53" "${_out_}"
assert_contains "*.x 归一"       "server=/googleapis.com/192.168.10.10#53" "${_out_}"
assert_contains "裸域名保留"      "server=/github.com/192.168.10.10#53" "${_out_}"
assert_contains "行内注释截断"    "server=/spaced.example.com/192.168.10.10#53" "${_out_}"

# 无点关键词无法用 dnsmasq 表达，必须丢弃并告警
case "${_out_}" in
    *"server=/docker/"*) assert_eq "无点关键词被丢弃" "no" "yes" ;;
    *)                   assert_eq "无点关键词被丢弃" "no" "no" ;;
esac
assert_contains "无点关键词告警" "docker" "${_err_}"

# 非法字符丢弃并告警
case "${_out_}" in
    *"bad_domain"*) assert_eq "非法条目被丢弃" "no" "yes" ;;
    *)              assert_eq "非法条目被丢弃" "no" "no" ;;
esac
assert_contains "非法条目告警" "bad_domain" "${_err_}"

# 注释行不进输出
case "${_out_}" in
    *"注释行不应进入输出"*) assert_eq "注释被跳过" "no" "yes" ;;
    *)                      assert_eq "注释被跳过" "no" "no" ;;
esac

# 输出里不能残留通配符（dnsmasq 只接受开头单个 *）
case "${_out_}" in
    *'*'*) assert_eq "输出无通配符" "no" "yes" ;;
    *)     assert_eq "输出无通配符" "no" "no" ;;
esac

# dnsmasq 的 filter-AAAA 只能全局开启，不能按域名写 filter-AAAA=/x/
if grep -qx 'filter-AAAA' "${_tmp_}/aaaa.conf"; then
    assert_eq "AAAA 全局过滤已启用" "yes" "yes"
else
    assert_eq "AAAA 全局过滤已启用" "yes" "no"
fi
case "$(cat "${_tmp_}/aaaa.conf")" in
    *'filter-AAAA='*) assert_eq "AAAA 不使用非法按域名语法" "no" "yes" ;;
    *)                assert_eq "AAAA 不使用非法按域名语法" "no" "no" ;;
esac

# 生成结果必须能通过 dnsmasq 自身的语法检查
if command -v dnsmasq >/dev/null 2>&1; then
    if dnsmasq --test --conf-file="${_tmp_}/out.conf" \
        --conf-file="${_tmp_}/aaaa.conf" >/dev/null 2>&1; then
        assert_eq "dnsmasq 语法检查" "ok" "ok"
    else
        assert_eq "dnsmasq 语法检查" "ok" "fail"
    fi
fi

# 默认不生成兜底上游：同一域名两种答案混用比解析失败更难排查
case "${_out_}" in
    *"223.5.5.5"*) assert_eq "默认无兜底上游" "no" "yes" ;;
    *)             assert_eq "默认无兜底上游" "no" "no" ;;
esac

# --with-fallback 才会追加
sh "${_GEN_}" --txt "${_tmp_}/domains.txt" \
    --out "${_tmp_}/fb.conf" --aaaa-out "${_tmp_}/fb-aaaa.conf" \
    --with-fallback 223.5.5.5 >/dev/null 2>&1
assert_eq "兜底上游条数" "2" "$(grep -c '^server=/github.com/' "${_tmp_}/fb.conf")"

# 幂等：连跑两次产物逐字节一致
sh "${_GEN_}" --txt "${_tmp_}/domains.txt" \
    --out "${_tmp_}/out2.conf" --aaaa-out "${_tmp_}/aaaa2.conf" >/dev/null 2>&1
if cmp -s "${_tmp_}/out.conf" "${_tmp_}/out2.conf" && \
   cmp -s "${_tmp_}/aaaa.conf" "${_tmp_}/aaaa2.conf"; then
    assert_eq "幂等" "yes" "yes"
else
    assert_eq "幂等" "yes" "no"
fi

# 对仓库真实清单冒烟：这是构建期实际会跑的路径
sh "${_GEN_}" --txt "${KIT_ROOT}/mode/sing-box/sing-box/rules/yunshu-domains.txt" \
    --out "${_tmp_}/real.conf" --aaaa-out "${_tmp_}/real-aaaa.conf" \
    >/dev/null 2>&1
_real_count_=$(grep -c '^server=' "${_tmp_}/real.conf")
if [ "${_real_count_}" -ge 300 ]; then
    assert_eq "真实清单域名数 >= 300" "yes" "yes"
else
    assert_eq "真实清单域名数 >= 300" "yes" "no (${_real_count_})"
fi
assert_eq "真实清单输出无通配符" "0" "$(grep -c '\*' "${_tmp_}/real.conf")"

# 真实清单里的 a16z / docker 应被跳过
assert_contains "真实清单跳过无点关键词" "docker" "$(sh "${_GEN_}" \
    --txt "${KIT_ROOT}/mode/sing-box/sing-box/rules/yunshu-domains.txt" \
    --out "${_tmp_}/real.conf" --aaaa-out "${_tmp_}/real-aaaa.conf" 2>&1 >/dev/null)"

finish
