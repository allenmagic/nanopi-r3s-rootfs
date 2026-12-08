# INFRA=l3 — sing-box 瘦身 + 内核 Fake-IP 分流

`l3` 是独立于 `sing-box`（TUN 全量接管）和 `yunshu`（dnsmasq 分流、无 sing-box）
的第三种路由形态：

- **控制面**：sing-box 只做 DNS 决策（分流域名 → VPN 容器 `:53`）和
  Tailscale endpoints（官方 `tailscale0` + Headscale `ts0`），不再有
  `tun-in` / `auto_redirect` / `nas-proxy`；Cloudflare Tunnel 走 `cf-in`。
  独立 `tailscaled` 与 `cloudflared` 不再安装/启用。
- **数据面**：全部交给内核。Fake-IP 网段走静态路由到 VPN 容器，
  nftables 出口 SNAT；普通流量 `LAN → WAN` 直接走 flowtable。

## 数据流

```
LAN 客户端 ──DNS──► R3S sing-box :53
                      └─ 分流域名 ──► VPN 容器 :53 ──► Fake-IP 198.18.0.0/15

LAN 客户端 ──数据──► R3S 路由表
                       ├─ Fake-IP ──► 静态路由 via 容器 ──► 容器 tun0
                       └─ 其它     ──► LAN → WAN（flowtable）
```

容器侧要求（`yunshu-nix` 的 `gateway` 模式已满足）：

- 开启 `ip_forward`，`rp_filter` 宽松；
- 放行 `eth0 ↔ tun0` 转发；
- YunShu 自己把 Fake-IP 网段和分流域名导入 `tun0`。

## 参数（`network.env`）

| 变量 | 默认 | 说明 |
| :--- | :--- | :--- |
| `VPN_ROUTER_IP` | `192.168.10.10` | VPN 容器地址，Fake-IP 下一跳 / DNS 上游 |
| `VPN_FAKEIP_NET` | `198.18.0.0/15` | 容器下发的 Fake-IP 网段 |
| `VPN_ROUTE_IFACE` | `eth0` | Fake-IP 数据面出口：容器在 WAN 侧用 `eth0` |
| `VPN_MSS` | `1360` | Fake-IP 路径 TCP MSS（NAS tun0 MTU 通常 ≤1400） |
| `HEADSCALE_IP_PREFIX` | `100.64.0.0/10` | Headscale 的地址段；**必须与官方 Tailscale 的 `100.64.0.0/10` 错开**，否则两个 endpoint 争同一前缀 |

### 两种拓扑

- **当前：容器在 WAN 侧**（`192.168.10.10` 在 `192.168.10.0/24`，R3S LAN 为
  `192.168.8.0/24`）：`VPN_ROUTE_IFACE=eth0`，Fake-IP 流量按普通 WAN 出口转发，
  由 base 的 WAN masquerade 做 SNAT。
- **容器下移 LAN 做 hairpin**：`VPN_ROUTE_IFACE=eth1`，`nftables.d/30-l3-fakeip.nft`
  会把源地址 SNAT 成 LAN IP，强制回包对称返回 R3S。切换前确认：
  1. 容器与 LAN 客户端在同一二层网段；
  2. 内核 `send_redirects` 已关（`base/sysctl.d/90-router.conf` 已设置 `all` +
     `default`，新接口继承）；
  3. DNS 劫持不命中容器自身（当前 base 的 `prerouting` 只劫持 LAN 入向 53，
     容器在 LAN 时如有 DNS 环路需补 `ip saddr != $VPN_ROUTER`）。

## 容器在 LAN 侧时的回环处理

当前 WAN 拓扑（`VPN_ROUTE_IFACE=eth0`）不存在下面这些问题；切到 LAN hairpin
（`eth1`）时必须确认：

**VPN 容器自身流量是直通的**：forward 链有显式规则
`iifname $LAN ip saddr $VPN_ROUTER ip daddr != $FAKEIP_NET accept`，
容器的 DNS/加密/上网流量都走内核，不经过 sing-box（l3 数据面本来就没有 TUN，
这条规则把意图固定下来，避免以后加规则时误伤）。唯一例外是**容器发往
Fake-IP 的包**——不能放行，否则会被静态路由送回容器形成环路，交给末尾 drop。

| 回环类型 | 触发条件 | l3 的处理 |
| :--- | :--- | :--- |
| **L3 转发回环** | 容器没有把 Fake-IP 网段路由进 `tun0`，把包按默认路由发回 R3S | forward 的 Fake-IP 规则带 `ip saddr != $VPN_ROUTER`：容器自己的包不再回送，直接落到末尾 drop，环路变成可见丢包 |
| **DNS 回环** | 容器在 LAN，查询被 base 的 53 劫持送回 R3S，sing-box 又把分流域名转回容器 | `mode/l3/nftables.d/10-inet-nat.nft` 覆盖 base 的 NAT，DNS 归口排除 `$VPN_ROUTER` |
| **非对称回程** | 客户端与容器同二层，容器回包直接发给客户端、绕过 R3S | `30-l3-fakeip.nft` 把 Fake-IP 流量 SNAT 成 R3S LAN IP，强制回程对称 |
| **ICMP Redirect** | R3S 告诉客户端“Fake-IP 的下一跳是容器” | `base/sysctl.d/90-router.conf` 已对 `all` + `default`（及 eth0/eth1）关闭 `send_redirects` |

另外必须保证容器自己有一条 `198.18.0.0/15 dev tun0` 的路由（YunShu 的
Fake-IP 机制自带），否则“转发回环”兜底会把它变成丢包而不是自动纠正。

> flowtable 只对普通 `WAN ↔ LAN` 已建立流做 `flow add`；Fake-IP（NAT）和
> LAN hairpin 留在慢路径，避免卸载与 SNAT 的边界问题。

## 验证

```sh
# 1. nftables 已加载且 Fake-IP 规则存在
nft list chain inet filter forward | grep -E 'FAKEIP|fakeip'
nft list chain inet nat postrouting | grep -E 'FAKEIP|fakeip'

# 2. 静态路由
ip route show 198.18.0.0/15
ip route get 198.18.0.1

# 3. DNS 分流
dig +short @192.168.8.1 www.google.com   # 期望 198.18.x.x
dig +short @192.168.8.1 baidu.com        # 期望真实 IP

# 4. 数据面（在容器内抓包）
tcpdump -ni tun0 -n net 198.18.0.0/15

# 5. sing-box 只做控制面
ip link show | grep -E 'singtun0|ts0|tailscale0'   # 不应有 singtun0
ip -br addr show ts0 tailscale0                    # 官方 + Headscale 两个接口
```

## 维护注意

- `mode/l3/nftables.d/20-inet-filter.nft` 覆盖 base 的同名文件：base 的 filter 链
  有 sing-box 专属规则（`singtun0`、禁止 `LAN→WAN`），l3 需要另一套策略，
  因此整文件覆盖。**base 的 input/forward 行为变更需要同步到这里。**
- 分类完全依赖 DNS Fake-IP：客户端若使用 DoH/DoT 或硬编码 DNS，分流域名会
  拿到真实 IP 直连（与 `sing-box` 变体的 `sniff` 行为不同）。
- 普通流量已放开 `LAN→WAN` 内核直通，sing-box 不再能看到/控制这部分流量。
- 静态路由由 `local.d` 在开机时安装一次。出口接口 down/up 后内核会清掉
  `via` 该接口的路由，当前 `network-watchdog` 不会重装；如果生产环境 WAN
  会抖动，需要把 `ip route replace` 挂到网络 up hook 或 watchdog 的恢复流程里。
