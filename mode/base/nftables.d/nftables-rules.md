# nftables 规则说明

本文档对应当前目录下的：

- `00-inet-vars.nft`
- `10-inet-nat.nft`
- `20-inet-filter.nft`
- `90-forward.nft`

代理数据面由 `router.env` 的 `PROXY_METHOD` 二选一：

- `airport`：sing-box 自己的 TUN `singtun0`
- `yunshu`：本机 podman YunShu 容器的 TUN `tun0`

两者互斥，规则中合并为同一个集合 `proxy_tun_interfaces`；不存在的接口不会命中。

## 1. 接口变量

| 变量 | 值 | 说明 |
|---|---|---|
| `WAN` | `eth0` | WAN 口 |
| `LAN` | `eth1` | LAN 口 |
| `AIRPORT_TUN` | `singtun0` | airport / sing-box 的 TUN |
| `YUNSHU_TUN` | `tun0` | yunshu 容器的 TUN |
| `YUNSHU_DNS` | `10.251.1.1` | YunShu 隧道 DNS |
| `WG` | `wg0` | WireGuard |
| `TS` | `{ ts0, tailscale0 }` | Tailscale |

集合：

- `lan_interfaces` / `wan_interfaces` / `vpn_interfaces`
- `proxy_tun_interfaces` = `{ singtun0, tun0 }`
- `wan_mgmt_nets`：WAN 侧管理网段，由 `wan-mgmt` 动态维护
- `flood_blacklist_v4` / `flood_blacklist_v6`
- `flowtable f`：`eth0` + `eth1`

## 2. NAT（`10-inet-nat.nft`）

`prerouting`（dstnat）：

```nft
iifname @lan_interfaces udp dport 53 redirect to :53;
iifname @lan_interfaces tcp dport 53 redirect to :53;
```

- LAN 客户端自带 DNS 也强制归口到 dnsmasq（`LAN_IP:53`）；
- 名单域名由 dnsmasq 按 `servers-file` 转发到对应代理上游（yunshu `10.251.1.1#53` / airport `172.19.0.2#53`）。

`postrouting`（srcnat）：

```nft
meta nfproto ipv4 oifname @wan_interfaces masquerade;
meta nfproto ipv4 iifname @vpn_interfaces oifname @lan_interfaces masquerade;
```

- WAN 口统一 masquerade；
- VPN 访问 LAN 时 masquerade；
- LAN → 代理 TUN 不做 SNAT，保留真实 LAN 源地址。

## 3. INPUT（发往路由器本机）

默认 `drop`。主要放行：

- `lo`、`established,related`
- WAN 的 WireGuard/Tailscale UDP 握手、受限 ICMP/ICMPv6
- LAN / TUN / VPN / WAN 同网段的 SSH
- LAN DHCP
- LAN / TUN 的 53；代理 TUN 上来自 `$YUNSHU_DNS` 的 DNS 回包
- LAN / TUN 的 ICMP
- `vpn_interfaces` / `proxy_tun_interfaces` / `lan_interfaces` 的整段放行

未命中的流量限速记录 `INPUT_DROP` 后丢弃。

## 4. FORWARD

默认 `drop`。关键规则：

| 方向 | 说明 |
|---|---|
| `LAN <-> @proxy_tun_interfaces` | LAN 与代理数据面互通（假 IP 流量与回程） |
| `@proxy_tun_interfaces -> WAN` | 代理处理后的出站转发 |
| `LAN -> LAN` | 内网互访 |
| `VPN <-> LAN` | VPN 访问内网 |
| `VPN <-> @proxy_tun_interfaces` | VPN 流量进入代理 |
| `VPN -> WAN` | VPN 客户端普通上网 |
| `jump mode_hook` | 普通 LAN → WAN 直连流量放行 + SYN flood 防护 |

`mode_hook` 定义在 `90-forward.nft`：

- 丢弃已被拉黑的 LAN 源地址
- LAN → WAN 新 SYN 超限：记录并拉黑
- 放行 LAN → WAN IPv4 普通直连流量（非名单域名）

`flow offload @f` 仅对 `eth0`/`eth1` 生效。

## 5. OUTPUT

默认 `accept`；只对 `ct state new` 做限速日志（`OUTPUT_NEW`）。

## 6. 与代理数据面的对应关系

```text
LAN DNS ──► dnsmasq ──(servers-file 名单域名)──► 代理上游
                                                ├─ yunshu: 10.251.1.1#53 (tun0)
                                                └─ airport: 172.19.0.2#53 (singtun0, fakeip 198.18/15)
LAN 假 IP 流量 ──► 198.18.0.0/15 路由 ──► tun0 或 singtun0 ──► 代理后端
其余 LAN 流量 ──► mode_hook 直连 WAN
```

- 同时只会有一个 TUN 存在（`PROXY_METHOD` 保证互斥）；路由由各自后端启动路径添加；
- 内核需支持 `NF_TABLES` / `NF_NAT` / `NFT_NAT` / `NFT_MASQ` / `NFT_CT` /
  `NFT_FLOW_OFFLOAD` / `IP_MULTIPLE_TABLES`；不启用 iptables/xtables。
