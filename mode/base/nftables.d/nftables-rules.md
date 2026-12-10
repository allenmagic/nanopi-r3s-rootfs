# nftables 规则说明

本文档对应当前目录下的：

- `00-inet-vars.nft`
- `10-inet-nat.nft`
- `20-inet-filter.nft`

`INFRA=yunshu` 下 R3S 本机用 podman 直接运行 YunShu：容器创建 `tun0`，
规则中保留 `yunshu_interfaces` 的直通与 DNS 回包放行；其他模式没有该接口，
规则不会命中。

## 1. 接口变量

| 变量 | 值 | 说明 |
|---|---|---|
| `WAN` | `eth0` | WAN 口 |
| `LAN` | `eth1` | LAN 口 |
| `SB_TUN` | `singtun0` | sing-box 的 TUN |
| `YUNSHU_TUN` | `tun0` | yunshu 的 TUN |
| `YUNSHU_DNS` | `10.251.1.1` | YunShu 隧道 DNS |
| `WG` | `wg0` | WireGuard |
| `TS` | `{ ts0, tailscale0 }` | Tailscale |

集合：

- `lan_interfaces` / `wan_interfaces` / `vpn_interfaces`
- `tun_interfaces` = `{ singtun0 }`
- `yunshu_interfaces` = `{ tun0 }`（仅 yunshu 模式存在）
- `mode_hook`：base 中的空链；`mode/<name>/nftables.d` 可向它追加模式专用规则
  （yunshu 在这里放行 `LAN -> WAN` 普通上网流量）
- `wan_mgmt_nets`：WAN 侧管理网段，由 `wan-mgmt` 动态维护
- `flood_blacklist_v4` / `flood_blacklist_v6`
- `flowtable f`：`eth0` + `eth1`

## 2. NAT（`10-inet-nat.nft`）

`prerouting`（dstnat）：

```nft
iifname @lan_interfaces udp dport 53 redirect to :53;
iifname @lan_interfaces tcp dport 53 redirect to :53;
```

- LAN 客户端自带 DNS 也强制归口到 sing-box 的 `dns-in`；
- `dns-in` 监听 `LAN_IP:53`。

`postrouting`（srcnat）：

```nft
meta nfproto ipv4 oifname @wan_interfaces masquerade;
meta nfproto ipv4 iifname @vpn_interfaces oifname @lan_interfaces masquerade;
```

- WAN 口统一 masquerade；
- VPN 访问 LAN 时 masquerade；
- LAN → `singtun0` **不做** SNAT，保留真实 LAN 源地址，便于 sing-box sniff 域名。

## 3. INPUT（发往路由器本机）

默认 `drop`。主要放行：

- `lo`、`established,related`
- WAN 的 WireGuard/Tailscale UDP 握手、受限 ICMP/ICMPv6
- LAN / TUN / VPN / WAN 同网段的 SSH
- LAN DHCP
- LAN / TUN 的 53（sing-box `dns-in`）
- LAN / TUN 的 ICMP
- `vpn_interfaces` / `tun_interfaces` / `lan_interfaces` 的整段放行

未命中的流量限速记录 `INPUT_DROP` 后丢弃。

## 4. FORWARD（转发）

默认 `drop`。关键规则：

| 方向 | 说明 |
|---|---|
| `LAN -> @tun_interfaces` | LAN 流量进入 sing-box（`auto_redirect`） |
| `@tun_interfaces -> WAN` | sing-box 处理后的转发 |
| `@tun_interfaces -> LAN` | 回程 |
| `LAN -> LAN` | 内网互访 |
| `VPN <-> LAN` | VPN 访问内网 |
| `VPN <-> @tun_interfaces` | VPN 流量进入 sing-box |
| `VPN -> WAN` | VPN 客户端普通上网 |

**有意不放行 `LAN -> WAN`**：普通 LAN 流量由 sing-box 全量接管，默认
`direct-out` 发出；保留内核直通会形成旁路。

`flow offload @f` 仅对 `eth0`/`eth1` 生效。

## 5. OUTPUT

默认 `accept`；只对 `ct state new` 做限速日志（`OUTPUT_NEW`）。

## 6. 与 sing-box 的对应关系

```text
LAN DNS  ──► nft redirect :53 ──► sing-box dns-in
LAN 数据 ──► auto_redirect  ──► singtun0 ──► route rules
                                                ├─ yunshu-domains / 198.18/15 ──► nas-proxy ──► NAS 3proxy
                                                └─ 其他 ──► direct-out ──► WAN
```

- `singtun0` 是唯一的 TUN；
- sing-box 自己的出口（到 NAS 的 DNS/HTTP 代理、Tailscale endpoint）由
  `exclude_uid: [0]` 排除，不经过 `singtun0`；
- 内核需支持 `NF_TABLES` / `NF_NAT` / `NFT_NAT` / `NFT_MASQ` / `NFT_CT` /
  `NFT_FLOW_OFFLOAD` / `IP_MULTIPLE_TABLES`；不启用 iptables/xtables。
