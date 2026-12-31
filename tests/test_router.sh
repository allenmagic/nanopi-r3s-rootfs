#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"

_tmp_=$(mktemp -d)
trap 'rm -rf "${_tmp_}"' EXIT

mkdir -p "${_tmp_}/bin" "${_tmp_}/sb" "${_tmp_}/state/backups"
_log="${_tmp_}/calls.log"
: > "${_log}"
_printf_method="${_tmp_}/method"
printf 'airport\n' > "${_printf_method}"

cat > "${_tmp_}/bin/router-env" <<EOF
#!/bin/sh
echo "router-env \$*" >> "${_log}"
case "\${1:-}" in
  get)
    if [ "\$2" = "PROXY_METHOD" ]; then cat "${_printf_method}"; exit 0; fi
    exit 1 ;;
esac
exit 0
EOF
cat > "${_tmp_}/bin/proxy-method" <<EOF
#!/bin/sh
echo "proxy-method \$*" >> "${_log}"
case "\${1:-}" in get) cat "${_printf_method}" ;; esac
exit 0
EOF
cat > "${_tmp_}/bin/gen-proxy-domains" <<EOF
#!/bin/sh
echo "gen-proxy-domains \$*" >> "${_log}"
exit 0
EOF
cat > "${_tmp_}/bin/airport-update" <<EOF
#!/bin/sh
echo "airport-update \$*" >> "${_log}"
exit 0
EOF
chmod +x "${_tmp_}/bin/"*

_router() {
    ROUTER_BIN_DIR="${_tmp_}/bin" \
    SINGBOX_DIR="${_tmp_}/sb" \
    AIRPORT_STATE_DIR="${_tmp_}/state" \
    PROXY_DOMAINS_TXT="${_tmp_}/sb/proxy-domains.txt" \
    PROXY_DOMAINS_OUT="${_tmp_}/dnsmasq.servers" \
    ROUTER_ENV_FILE="${_tmp_}/router.env" \
    ROUTER_ETC_ENV="${_tmp_}/etc-router.env" \
    ROUTER_P4_BASE="${_tmp_}/p4" \
    ROUTER_RELEASE_FILE="${_tmp_}/release" \
    ROUTER_LOG_FILE="${_tmp_}/messages" \
    WATCHDOG_LOG_FILE="${_tmp_}/watchdog.log" \
    sh "${KIT_ROOT}/scripts/router.sh" "$@"
}

# ---- proxy ----
: > "${_log}"
_router proxy set airport >/dev/null
assert_contains "proxy set 调用 proxy-method" "proxy-method set airport" "$(cat "${_log}")"
assert_eq "proxy get" "airport" "$(_router proxy get)"
_rc_=0; _router proxy set invalid >/dev/null 2>&1 || _rc_=$?
assert_eq "proxy set 非法值退出码" "2" "${_rc_}"

# ---- env 透传 ----
: > "${_log}"
_router env get PROXY_METHOD >/dev/null
assert_contains "env get 透传 router-env" "router-env get PROXY_METHOD" "$(cat "${_log}")"

# ---- domains ----
cat > "${_tmp_}/sb/proxy-domains.txt" <<'EOF'
# test list
example.com
EOF
_router domains add '*.new.org' >/dev/null
assert_contains "domains add 归一化" "new.org" "$(cat "${_tmp_}/sb/proxy-domains.txt")"
_router domains add new.org >/dev/null
assert_eq "domains add 去重" "1" "$(grep -cxF 'new.org' "${_tmp_}/sb/proxy-domains.txt")"
_router domains del example.com >/dev/null
assert_eq "domains del 删除条目" "0" "$(grep -cxF 'example.com' "${_tmp_}/sb/proxy-domains.txt")"
: > "${_log}"
_router domains apply >/dev/null
assert_contains "domains apply airport 上游" "--upstream 172.19.0.2#53" "$(cat "${_log}")"
printf 'yunshu\n' > "${_printf_method}"
: > "${_log}"
_router domains apply >/dev/null
assert_contains "domains apply yunshu 上游" "--upstream 10.251.1.1#53" "$(cat "${_log}")"
printf 'none\n' > "${_printf_method}"
: > "${_log}"
_router domains apply >/dev/null
assert_contains "domains apply none 清空" "--clear" "$(cat "${_log}")"
printf 'airport\n' > "${_printf_method}"

# ---- init ----
: > "${_log}"
_router init --no-fetch >/dev/null
assert_contains "init 调 router-env apply" "router-env apply" "$(cat "${_log}")"
assert_contains "init 调 proxy-method apply" "proxy-method apply" "$(cat "${_log}")"
assert_not_contains "init --no-fetch 不拉订阅" "airport-update" "$(cat "${_log}")"
: > "${_log}"
_router init >/dev/null
assert_contains "init airport 拉订阅" "airport-update --if-due" "$(cat "${_log}")"

# ---- init 同步 p4 env ----
mkdir -p "${_tmp_}/p4"
printf "PROXY_METHOD='airport'\nROUTER_TS_HOSTNAME='t'\n" > "${_tmp_}/etc-router.env"
ROUTER_BIN_DIR="${_tmp_}/bin" \
SINGBOX_DIR="${_tmp_}/sb" \
AIRPORT_STATE_DIR="${_tmp_}/state" \
PROXY_DOMAINS_TXT="${_tmp_}/sb/proxy-domains.txt" \
PROXY_DOMAINS_OUT="${_tmp_}/dnsmasq.servers" \
ROUTER_ETC_ENV="${_tmp_}/etc-router.env" \
ROUTER_P4_BASE="${_tmp_}/p4" \
ROUTER_RELEASE_FILE="${_tmp_}/release" \
ROUTER_LOG_FILE="${_tmp_}/messages" \
WATCHDOG_LOG_FILE="${_tmp_}/watchdog.log" \
sh "${KIT_ROOT}/scripts/router.sh" init --no-fetch >/dev/null
assert_eq "init 同步 p4 env" "yes" "$([ -f "${_tmp_}/p4/env/router.env" ] && echo yes || echo no)"
assert_eq "p4 env 权限" "600" "$(stat -c '%a' "${_tmp_}/p4/env/router.env")"

# ---- airport update 透传 ----
: > "${_log}"
_router airport update --force >/dev/null
assert_contains "airport update 透传" "airport-update --force" "$(cat "${_log}")"

# ---- 未部署组件提示 ----
_rc_=0; _router yunshu status >/dev/null 2>&1 || _rc_=$?
assert_eq "缺少 yunshu 返回非零" "1" "${_rc_}"
_rc_=0; _router update status >/dev/null 2>&1 || _rc_=$?
assert_eq "缺少 r3s-update 返回非零" "1" "${_rc_}"

# ---- log ----
printf 'line1\nline2\nline3\n' > "${_tmp_}/messages"
_out_=$(_router log --lines 2)
assert_contains "log tail" "line3" "${_out_}"
assert_not_contains "log lines 截断" "line1" "${_out_}"

# ---- status / status --json ----
cat > "${_tmp_}/release" <<'EOF'
DISTRO=gentoo
IMAGE_TAG=router-img-20261231
ROOTFS_RELEASE=rootfs-20261231
BUILD_DATE=20261231
EOF
printf '{"endpoints":[],"inbounds":[],"services":[]}\n' > "${_tmp_}/sb/config.json"
printf '{"endpoints":[],"inbounds":[],"services":[]}\n' > "${_tmp_}/sb/config-airport.json"
printf '[{"type":"vless","tag":"日本移联01"}]\n' > "${_tmp_}/sb/airport-nodes.json"
printf 'LAST_OK_EPOCH=100\nNEXT_EPOCH=200\nINTERVAL_HOURS=24\nNODE_COUNT=1\n' > "${_tmp_}/state/airport-update.state"
printf 'server=/a.com/172.19.0.2#53\n' > "${_tmp_}/dnsmasq.servers"
_out_=$(_router status)
assert_contains "status 显示版本" "router-img-20261231" "${_out_}"
assert_contains "status 显示 method" "PROXY_METHOD=airport" "${_out_}"
assert_contains "status 显示名单" "1 条，上游 172.19.0.2#53" "${_out_}"
if command -v jq >/dev/null 2>&1; then
    _json_=$(_router status --json)
    assert_eq "status json proxy method" "airport" "$(printf '%s' "${_json_}" | jq -r '.proxy.method')"
    assert_eq "status json release" "gentoo" "$(printf '%s' "${_json_}" | jq -r '.release.distro')"
    assert_eq "status json nodes" "1" "$(printf '%s' "${_json_}" | jq -r '.airport.nodes')"
    assert_eq "status json domains count" "1" "$(printf '%s' "${_json_}" | jq -r '.domains.count')"
fi

finish
