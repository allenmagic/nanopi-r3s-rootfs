# sing-box 配置说明（INFRA=sing-box）

本文档对应当前仓库的 `mode/sing-box/sing-box/config.json`。

R3S 本机不再运行 podman / YunShu：分流域名统一交给 NAS 上的 x86 YunShu + 3proxy
（`192.168.10.10:7890`），R3S 只做 DNS 决策和路由。

## 1. 角色划分

```text
dnsmasq   —— 只做 DHCP（port=0，不监听 53）
nftables  —— 防火墙 / NAT / DNS 归口
sing-box  —— DNS 决策 + LAN 流量总控 + 分流 + 默认直连 + Tailscale endpoints（官方 + Headscale）+ Cloudflare Tunnel（cf-in）
NAS proxy —— 清单域名的出口（上游局域网 192.168.10.10，WAN 侧）
```

- LAN 客户端的 DNS 由 `dns-in`（`direct` inbound，监听 `LAN_IP:53`）接收；
- LAN 数据由 `tun-in`（`singtun0`，`auto_route` + `auto_redirect`）接管；
- `yunshu-domains` 命中的域名：
  - DNS 转发给 NAS 的 dnsmasq（`192.168.10.10:53`），拿到 NAS YunShu 的 fake-IP
    （`198.18.0.0/15`）；
  - 数据由 `http` 出站 `nas-proxy` 送到 NAS 的 3proxy（`192.168.10.10:7890`）；
- 其余流量走 `direct-out`，默认直连。

## 2. DNS

```json
"servers": [
  { "tag": "local",         "type": "udp", "server": "223.5.5.5" },
  { "tag": "nas-proxy-dns", "type": "udp", "server": "192.168.10.10",
    "server_port": 53 }
],
"rules": [
  { "rule_set": ["yunshu-domains"], "server": "nas-proxy-dns" }
],
"final": "local"
```

- `yunshu-domains` → 问 NAS 的 dnsmasq（它再转发到 NAS YunShu 的 `10.251.1.1`），
  返回 NAS YunShu 能映射的 fake-IP；
- 其他域名 → 本地 `223.5.5.5`；
- **不会把所有 DNS 都发给 NAS**。

`nas-proxy-dns` 不能写 `detour: direct-out`，否则运行时报
`detour to an empty direct outbound makes no sense`。sing-box 以 root 运行，
`tun-in` 的 `exclude_uid: [0]` 会排除它自己的 DNS/代理连接，不会形成回环。

## 3. 域名清单

- 源文件：`/etc/sing-box/rules/yunshu-domains.txt`
- 生成文件：`/etc/sing-box/rules/yunshu-domains.srs`（sing-box binary rule-set）
- 运维命令：`yunshu-domain {list|add|del|render|apply}`

仓库里直接提交预编译的 `yunshu-domains.srs`，构建/CI 只复制、不编译；sing-box
启动时也只做配置校验。手工改 txt 后在本机执行：

```sh
yunshu-domain apply
```

`render` 会用 `sing-box rule-set compile` 重新生成 srs（需要 sing-box ≥ 1.8）。
修改仓库里的 txt 后，也要把重新生成的 srs 一起提交：

```sh
SINGBOX_BIN="$(command -v sing-box)" \
YUNSHU_DOMAINS_TXT=mode/sing-box/sing-box/rules/yunshu-domains.txt \
YUNSHU_DOMAINS_SRS=mode/sing-box/sing-box/rules/yunshu-domains.srs \
scripts/singbox-yunshu.sh render
```

清单来自 `yunshu-nix/docs/分流域名清单.txt` 的 2026-09-15 快照，
后续可按需增删；Google / YouTube / GitHub 等域名都在清单内。

## 4. TUN

```json
{
  "type": "tun",
  "tag": "tun-in",
  "interface_name": "singtun0",
  "address": ["172.19.0.1/30"],
  "auto_route": true,
  "auto_redirect": true,
  "route_exclude_address": ["__LAN_NET__"],
  "route_exclude_address_set": ["bypass-cidrs"],
  "include_interface": ["__LAN_IFACE__"],
  "exclude_uid": [0]
}
```

- `singtun0` 是 R3S 上唯一的 TUN；
- `auto_redirect` 把 LAN 流量送进 `singtun0`；
- 排除 LAN 网段（`__LAN_NET__`），避免把本机/NAS 的管理流量卷进 TUN；
- `exclude_uid: [0]`：sing-box 以 root 运行，排除它自己的本地 output
  （到 NAS 的 DNS/HTTP 代理连接、Tailscale endpoint 等），避免被再次抓回 `singtun0`；
- 不使用 `process_name`（逐连接查进程，开销高）。

## 5. 出站

```json
[
  { "type": "direct", "tag": "direct-out" },
  {
    "type": "http",
    "tag": "nas-proxy",
    "server": "192.168.10.10",
    "server_port": 7890
  }
]
```

`nas-proxy` 指向 NAS 上的 3proxy（HTTP 代理）。它收到的目标可能是 fake-IP，
由 NAS 本机的 YunShu 完成真实映射。

sing-box 使用自定义精简构建（仓库 `allenmagic/nanopi-r3s-sing-box`，1.14.8），
`package.list` 直接下载 arm64 tarball 安装到 `/usr/local/bin/sing-box`。

## 6. 路由

```json
"rules": [
  { "inbound": ["dns-in"], "action": "hijack-dns" },
  { "action": "sniff" },
  { "protocol": "dns", "action": "hijack-dns" },
  { "rule_set": ["yunshu-domains"],
    "action": "route", "outbound": "nas-proxy" },
  { "ip_cidr": ["198.18.0.0/15"],
    "action": "route", "outbound": "nas-proxy" },
  { "ip_cidr": ["__HEADSCALE_IP_PREFIX__"],
    "action": "route", "outbound": "hs-aliyun" },
  { "ip_is_private": true, "action": "route", "outbound": "direct-out" },
  { "action": "route", "outbound": "direct-out" }
],
"final": "direct-out"
```

- 清单域名 / fake-IP → `nas-proxy`；
- Headscale 地址段 → `hs-aliyun` endpoint；
- 其余 → `direct-out`；
- Cloudflare Tunnel 进来的流量由 img 阶段插入的 `cf-in` 规则送到 `direct-out`
  （见第 9 节）。

## 6.1 Tailscale endpoints（官方 + Headscale）

独立 `tailscaled` 不再安装/运行，两个 Tailscale 网络都作为 sing-box 的
`tailscale` endpoint：

| endpoint | 接口 | 用途 | 关键配置 |
| :--- | :--- | :--- | :--- |
| `ts-official` | `tailscale0` | 官方 Tailscale | `auth_key`（img 注入）、`accept_routes: false`、不 advertise 路由 |
| `hs-aliyun` | `ts0` | Headscale | `control_url` + `auth_key`、`advertise_routes: [LAN_NET]` |

**地址段必须错开**：官方 Tailscale 固定使用 `100.64.0.0/10`；Headscale 的
`ip_prefix` 要改成不相交的网段，并同步 `network.env` 的
`HEADSCALE_IP_PREFIX`。两者重叠时，同一前缀的内核路由/路由规则只会命中一个
网络。

## 7. 与 nftables / 内核的约定

- 内核必须支持 `NF_TABLES`、`NF_TABLES_INET`、`NF_NAT`、`NF_NAT_MASQUERADE`、
  `NFT_NAT`、`NFT_MASQ`、`NFT_CT`、`NFT_FLOW_OFFLOAD`、
  `IP_MULTIPLE_TABLES`、`IPV6_MULTIPLE_TABLES`；
- 不再需要容器栈（podman / netavark / `NFT_FIB_INET`）。镜像仍暂用 `docker`/`full`
  内核模式，因为 `minimal` 尚未单独验证 TUN / nftables / flow-offload；
- 不启用 iptables / xtables / `BRIDGE_NETFILTER`；
- nftables 负责：
  - LAN DNS 强制归口到 `LAN_IP:53`；
  - 放行 `LAN ↔ singtun0`；
  - 不再放行 `LAN → WAN` 直通（普通流量由 sing-box `direct-out` 发出）。

## 8. 验证

```sh
sing-box check -c /etc/sing-box/config.json
ip -d link show singtun0
ip rule show | head

dig +short @192.168.8.1 www.google.com   # 期望 198.18.x.x
dig +short @192.168.8.1 baidu.com        # 期望真实 IP

curl -sS -o /dev/null -w '%{http_code}\n' https://www.google.com
ss -tnp | grep ':7890'                   # sing-box 到 NAS 代理的连接

tcpdump -ni singtun0 port 443            # LAN 流量（含发往 NAS 代理的连接）
```

## 9. Cloudflare Tunnel（cf-in）

隧道由 sing-box 1.14 的 `cloudflared` inbound 承载，不再运行独立 cloudflared 进程。
该 inbound 由自定义构建的 `with_cloudflared` tag 提供。

**仓库里的 `config.json` 不包含 cf-in**：token 是敏感信息，rootfs release 必须保持干净，
而且 `sing-box check` 会在占位符 token 上失败。镜像阶段
（`nanopi-r3s-img/scripts/inject-secrets.sh`，`SINGBOX_CLOUDFLARED_INBOUND=1`）
在 `ROUTER_CLOUDFLARED_TOKEN` 存在时注入：

```json
{
  "type": "cloudflared",
  "tag": "cf-in",
  "token": "<ROUTER_CLOUDFLARED_TOKEN>",
  "protocol": "quic",
  "edge_ip_version": 4,
  "ha_connections": 4
}
```

并在路由最前面插入：

```json
{ "inbound": ["cf-in"], "action": "route", "outbound": "direct-out" }
```

sing-box 构建期不下载独立 `cloudflared` 二进制，也不启用其 init 服务
（base 模式仍安装并启用）；
img 注入 cf-in 时还会兜底移除旧 rootfs 的 enable 链接，避免同一 tunnel 注册两组 connector。

- `edge_ip_version: 4`：R3S 的 WAN 通常只有 IPv4 默认路由，避免选到不可达的 IPv6 edge；
  `base/gai.conf` 作为系统级兜底；
- `ha_connections`：Cloudflare 按 4 条 connector 连接判定 Healthy，1~3 条显示 DEGRADED，
  0 条才是 Down。默认 4，可用 `SINGBOX_CLOUDFLARED_HA` 调高（实测 8 条可全部建立）；
  上限是 SRV 发现的 edge 地址数。调高只增加 edge 级冗余，**不能**避免 WAN/路由器整体故障：
  所有连接共用同一条 WAN，真正的跨链路高可用需要在另一台/另一网络再跑一个 connector；
- 隧道暴露哪些主机名/服务由 Cloudflare 侧 ingress 配置决定（例如
  `router.allenmagic.cn → http://192.168.8.1:8000`），cf-in 只负责把流量带进 sing-box。

验证：

```sh
ss -tunp | grep sing-box | grep 7844          # 期望 = ha_connections 条（默认 4）
curl -sS -o /dev/null -w '%{http_code}\n' https://router.allenmagic.cn/
```

## 10. NAS proxy（yunshu-domains 的统一出口）

R3S 的 arm64 YunShu 无法正常访问 Google/YouTube/GitHub；NAS 上独立部署了
x86 YunShu 2.3.10.30 + 3proxy，作为清单域名的出口。R3S 不再运行本地 YunShu。

NAS proxy（固定）：

- IP：`192.168.10.10`
- 3proxy：`7890`（HTTP/SOCKS）
- dnsmasq：`53 -> 10.251.1.1`（返回 NAS YunShu 能映射的 fake-IP）
- 设备名：`qnap-yunshu-proxy`；状态目录：`/var/lib/yunshu-proxy`

R3S 对应配置：

- 出站 `nas-proxy`：`http 192.168.10.10:7890`
- DNS 服务器 `nas-proxy-dns`：`udp 192.168.10.10:53`
- DNS 规则：`yunshu-domains` → `nas-proxy-dns`
- 路由规则：`yunshu-domains` / `198.18.0.0/15` → `nas-proxy`

R3S 的 LAN 临时为 `192.168.8.1/24`；`.10.10` 位于 WAN/上游网络，不在 LAN。
sing-box 以 root 直连 `.10.10`（`exclude_uid: [0]`），LAN 客户端不直接访问代理，
只把清单域名交给 `nas-proxy` 出站。后续若把 LAN 改成 `.10.0/24`，必须先避免与上游冲突。

流程：

1. LAN 客户端查询 `LAN_IP:53`；
2. 清单域名命中 DNS 规则，转发到 NAS 的 `.10:53`；
3. NAS dnsmasq 转发到 YunShu 的 `10.251.1.1`，返回 NAS YunShu 的
   fake-IP（`198.18.0.0/15`）；
4. 客户端连接 fake-IP，R3S 的 TUN 抓包并 sniff 出域名；
5. 路由规则命中清单域名，走 `nas-proxy`；
6. 3proxy 连接 fake-IP，NAS YunShu 映射到真实地址；
7. 未命中清单的域名/流量走 `direct-out`（百度等直连）。

注意：

- `nas-proxy-dns` 不能写 `detour: direct-out`，否则运行时报
  `detour to an empty direct outbound makes no sense`；
- NAS proxy 的 IP 变化时要同步修改 `nas-proxy` / `nas-proxy-dns`；
- 新增域名只需维护 `yunshu-domains.txt`，然后用 `yunshu-domain apply` 重新生成
  `yunshu-domains.srs`；DNS 和路由规则共用同一 rule set；
- GitHub 若仍走 arm64 YunShu，fake-IP 可能被映射到 Google 证书，浏览器报“不是私密连接”。
