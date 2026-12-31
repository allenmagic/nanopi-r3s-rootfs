#!/bin/sh
set -u
KIT_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "${KIT_ROOT}/tests/lib.sh"

_tmp_=$(mktemp -d)
trap 'rm -rf "${_tmp_}"' EXIT

# ---- gen-proxy-domains：归一化/去重/无点关键词/清空 ----
cat > "${_tmp_}/domains.txt" <<'EOF'
# comment
*.example.com
*..foo.org
bar.net
a16z
example.com
EOF
_out_=$(PROXY_DOMAINS_TXT="${_tmp_}/domains.txt" \
        PROXY_DOMAINS_OUT="${_tmp_}/servers.servers" \
        sh "${KIT_ROOT}/scripts/gen-proxy-domains.sh" --upstream 172.19.0.2#53 2>&1)
assert_contains "gen 跳过无点关键词" "跳过 1 条无点关键词" "${_out_}"
assert_eq "gen 生成 3 条" "3" "$(grep -c '^server=' "${_tmp_}/servers.servers")"
assert_contains "gen example" "server=/example.com/172.19.0.2#53" "$(cat "${_tmp_}/servers.servers")"
assert_contains "gen foo" "server=/foo.org/172.19.0.2#53" "$(cat "${_tmp_}/servers.servers")"
assert_not_contains "gen 不含通配符" "*" "$(grep '^server=' "${_tmp_}/servers.servers")"

PROXY_DOMAINS_OUT="${_tmp_}/servers.servers" \
    sh "${KIT_ROOT}/scripts/gen-proxy-domains.sh" --clear >/dev/null
assert_eq "gen clear 为空" "0" "$(wc -c < "${_tmp_}/servers.servers" | tr -d ' ')"

# ---- router-env get/set ----
printf "PROXY_METHOD='none'\nOTHER=1\n" > "${_tmp_}/router.env"
assert_eq "router-env get" "none" \
    "$(ROUTER_ENV_FILE="${_tmp_}/router.env" sh "${KIT_ROOT}/scripts/router-env.sh" get PROXY_METHOD)"
ROUTER_ENV_FILE="${_tmp_}/router.env" sh "${KIT_ROOT}/scripts/router-env.sh" set PROXY_METHOD airport
assert_eq "router-env set" "airport" \
    "$(ROUTER_ENV_FILE="${_tmp_}/router.env" sh "${KIT_ROOT}/scripts/router-env.sh" get PROXY_METHOD)"
assert_eq "router-env set 保留其他行" "OTHER=1" \
    "$(grep '^OTHER=' "${_tmp_}/router.env")"
assert_eq "router-env 文件权限" "600" "$(stat -c '%a' "${_tmp_}/router.env")"

# ---- router-env apply：无 jq 时安全跳过，不破坏现有配置 ----
mkdir -p "${_tmp_}/sb" "${_tmp_}/state"
mkdir -p "${_tmp_}/sb/tailscale" "${_tmp_}/sb/headscale"
cp "${KIT_ROOT}/mode/base/sing-box/config.template.json" "${_tmp_}/sb/config.template.json"
cp "${KIT_ROOT}/mode/base/sing-box/config-airport.fragment.json" "${_tmp_}/sb/config-airport.fragment.json"
if command -v jq >/dev/null 2>&1; then
    cat > "${_tmp_}/router.env" <<'EOF'
SECRETS_FORMAT_VERSION=1
PROXY_METHOD='airport'
ROUTER_TS_HOSTNAME='nanopi-r3s-test'
ROUTER_TAILSCALE_AUTH_KEY='tskey-test'
ROUTER_HEADSCALE_AUTH_KEY='hs-test'
ROUTER_HEADSCALE_CTL_URL='https://hs.example'
ROUTER_CLOUDFLARED_TOKEN='cf-token'
SINGBOX_CLOUDFLARED_HA=4
EOF
    printf '[{"type":"vless","tag":"airport-node-1","server":"a.example","server_port":443,"uuid":"u"}]\n' \
        > "${_tmp_}/sb/airport-nodes.json"
    ROUTER_ENV_FILE="${_tmp_}/router.env" SINGBOX_DIR="${_tmp_}/sb" \
        ROUTER_STATE_DIR="${_tmp_}/state" ROUTER_ENV_LOCK="${_tmp_}/lock" \
        sh "${KIT_ROOT}/scripts/router-env.sh" apply --config-only --force
    assert_eq "apply 生成 base config" "yes" "$([ -f "${_tmp_}/sb/config.json" ] && echo yes || echo no)"
    assert_eq "apply 生成 airport config" "yes" "$([ -f "${_tmp_}/sb/config-airport.json" ] && echo yes || echo no)"
    assert_eq "airport config 含 tun-in" "yes" \
        "$(grep -q '"tag": "tun-in"' "${_tmp_}/sb/config-airport.json" && echo yes || echo no)"
    assert_eq "airport config 含 airport-select" "yes" \
        "$(grep -q '"tag": "airport-select"' "${_tmp_}/sb/config-airport.json" && echo yes || echo no)"
    assert_eq "airport config 继承控制面 cf-in" "yes" \
        "$(grep -q '"tag": "cf-in"' "${_tmp_}/sb/config-airport.json" && echo yes || echo no)"
fi

finish
