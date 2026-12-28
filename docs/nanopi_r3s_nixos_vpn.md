# NanoPi R3S 极简策略分流部署指南与性能评估

> **历史方案说明**：本文描述的 “Fake-IP 静态路由 + Hairpin SNAT + dnsmasq”
> 曾作为 `INFRA=yunshu` 的实现。自 2026-12-10 起，`INFRA=yunshu` 已改回
> R3S 本机 podman 运行 YunShu（见 [yunshu.md](yunshu.md)）；本文件
> 仅作为 NAS 侧 VPN 容器的替代设计参考保留。

本文档面向通用 Linux（Debian / Ubuntu / Alpine / Gentoo / Void 等）环境下的 NanoPi R3S 主路由，描述如何在不运行 `sing-box` 等代理内核的前提下，通过 **Fake-IP 静态路由 + Hairpin SNAT + `dnsmasq`** 将不到 400 条指定域名流量低延迟导入局域网内 NixOS NAS 的 VPN 容器，并从资源占用、转发性能与运维边界等维度，与“在 R3S 上运行 `sing-box` 代理转发到 VPN 容器”的方案进行定量对比评估。

---

## 1. 网络拓扑与节点清单

### 1.1 物理与逻辑拓扑

```text
                      ┌───────────────────────────┐
                      │      上级 CPE 路由 / WAN   │
                      └─────────────┬─────────────┘
                                    │ eth0 (WAN)
                      ┌─────────────▼─────────────┐
                      │     NanoPi R3S 主路由      │
                      │  eth1: 192.168.10.1/24    │
                      │  DHCP / dnsmasq / SNAT    │
                      │  Route: 198.18.0.0/15     │
                      └─────────────┬─────────────┘
                                    │ eth1 (1G LAN)
                      ┌─────────────▼─────────────┐
                      │        2.5G 交换机         │
                      └─┬───────────┬───────────┬─┘
                        │           │           │
         ┌──────────────▼──┐  ┌─────▼───────┐  ┌▼─────────────────────────┐
         │  局域网其余设备   │  │ NixOS NAS   │  │      VPN Container       │
         │ 192.168.10.x/24 │  │ 宿主机       │  │     192.168.10.10/24     │
         │ GW/DNS: .10.1   │  │ .10.2/24    │  │ 内置 tun0 / Fake-IP DNS  │
         └─────────────────┘  └─────────────┘  │ 暴露 53 端口             │
                                               └──────────────────────────┘
```

### 1.2 节点角色与核心参数

| 节点 / 设备 | 接口与网段 | IP 地址 | 核心职责 |
| :--- | :--- | :--- | :--- |
| **上级 CPE 路由** | R3S `eth0` 上联 | 上级网关 | 提供宽带 WAN 出口 |
| **NanoPi R3S 主路由** | `eth0`（WAN） / `eth1`（LAN） | `192.168.10.1/24` | 局域网默认网关、DHCP、`dnsmasq` 域名分流、Hairpin SNAT 与静态路由 |
| **2.5G 交换机** | 二层汇聚 | 透明交换 | 终端与 NAS 宿主机间提供 2.5G 二层直连互访 |
| **局域网其余设备** | 接入 2.5G 交换机 | `192.168.10.x/24` | 网关与 DNS 均指向 `192.168.10.1` |
| **NixOS NAS 宿主机** | 接入 2.5G 交换机 | `192.168.10.2/24` | 承载存储服务与 VPN 容器 |
| **VPN Container** | 容器独立 LAN IP + `tun0` | `192.168.10.10/24` | 暴露 `53` 端口 Fake-IP DNS（假设网段 `198.18.0.0/15`），承接代理流量经 `tun0` 出站 |

---

## 2. 方案核心原理与关键防断流红线

### 2.1 数据流向机制

1. **DNS 控制面分流**：局域网所有设备默认向 R3S（`192.168.10.1`）请求 DNS。R3S 的 `dnsmasq` 仅将列表内不到 400 条域名转发给 `192.168.10.10:53`，由 VPN 容器返回 `198.18.0.0/15` 虚拟地址（Fake-IP）；其余域名走原有上游 DNS 返回真实公网 IP。
2. **业务数据面转发（Hairpin SNAT）**：
   * 未命中列表的流量直接经 R3S `eth1 → eth0` 满速直连 WAN。
   * 命中列表的流量目标地址为 `198.18.0.0/15`，命中 R3S 静态路由 `via 192.168.10.10 dev eth1`。
   * R3S 关闭 `ICMP Redirect` 并在 `postrouting` 将源地址改写（SNAT）为 `192.168.10.1` 后送往 `192.168.10.10`，强制回包对称返回 R3S 解 NAT，彻底杜绝同网段非对称路由丢包。
3. **隐性收益**：如果 `192.168.10.10` 容器是以 `macvlan` 挂载在 NixOS 宿主机（`192.168.10.2`）网卡上的，宿主机通常无法直接与容器通信；经由 R3S 的 Hairpin SNAT 弹回后，NixOS 宿主机自身也能无缝代理访问这批域名。

### 2.2 部署前的两条红线

* **关闭 `send_redirects`**：Linux 内核判定是否发送 ICMP 重定向采用 `all || 具体网卡` 逻辑。只需要关 `all` 与 `default` 两层即可 —— 新出现的接口继承 `default`，无需逐口重复。R3S 镜像的 `base/sysctl.d/90-router.conf` 已经对 `all` + `default` 双关闭，**无需额外配置**；仅当你手工改过该文件或换了发行版时才需要确认。
* **VPN 容器必须排除 `192.168.10.0/24` 路由**：容器内 `tun0` 接管默认路由时，必须将 `192.168.10.0/24` 写入路由排除项，确保返回 `192.168.10.1` 的回包以及发往外网节点的加密包均走容器 `eth0`，不被 `tun0` 吞噬。

> **接口名**：R3S 镜像的 LAN 口就是 `eth1`，`network.env` 里的 `LAN_BRIDGE=br_lan` 是未被任何脚本读取的历史变量，**不要**按 `br-lan` 写规则。下文所有 `eth1` 均指真实 LAN 接口名。

---

## 3. 完整部署步骤

> **说明**：若你的 VPN 容器自定义的 Fake-IP 网段不是 `198.18.0.0/15`，请全局替换下方命令中的 CIDR；若 R3S 的 LAN 口为网桥（如 `br-lan`），请将 `eth1` 替换为实际桥接口名。

### 3.1 R3S 配置内核参数与静态路由

**内核参数**：镜像自带的 `base/sysctl.d/90-router.conf` 已包含
`ip_forward = 1`、`send_redirects` 的 `all` + `default` 双关闭、
`rp_filter` 三段策略，无需重复配置。仅当从别的系统手工迁移时才补：

```bash
cat <<'EOF' > /etc/sysctl.d/99-r3s-hairpin.conf
net.ipv4.ip_forward = 1
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
EOF

sysctl --system
```

**静态路由**（重启后需持久化，见 §3.5）：

```bash
ip route replace 198.18.0.0/15 via 192.168.10.10 dev eth1
```

`replace` 而非 `add`：脚本可能被 `local.d` 重复执行，必须幂等。

### 3.2 R3S 配置 `nftables` 发卡转发与 SNAT

R3S 镜像的 `base/nftables.nft` 是 `flush ruleset; include "/etc/nftables.d/*.nft"`，所有 `*.nft` 落在同一解析上下文里 —— **同名 table、同名 chain 可以跨文件续写**，因此正确做法是**新建一个 `/etc/nftables.d/30-inet-fakeip.nft` 往 base 已有的 `table inet filter` / `table inet nat` 里追加规则**，而不是另起一张表（另起表会丢失 base 的 conntrack / flowtable / masquerade 行为）。

```bash
cat <<'EOF' > /etc/nftables.d/30-inet-fakeip.nft
# 依赖 00-inet-vars.nft 的 $ROUTER_LAN_IP 与 10-/20- 里定义的 @lan_interfaces
table inet filter {
    chain forward {
        # 豁免容器自身防环路；回程由 base 的 ct state established,related 覆盖
        iifname @lan_interfaces oifname @lan_interfaces \
            ip daddr 198.18.0.0/15 ip saddr != 192.168.10.10 accept
    }
}

table inet nat {
    chain postrouting {
        # 源地址改写为 R3S LAN IP，确保回包严格对称返回 R3S
        iifname @lan_interfaces oifname @lan_interfaces \
            ip daddr 198.18.0.0/15 ip saddr != 192.168.10.10 \
            snat ip to 192.168.10.1
    }
}
EOF
```

两个注意点：

* **不要在新文件里重复 `define LAN = …` 之类的符号** —— nft 会在同一次解析中报 `redefinition of symbol`。需要自定义变量时只新增不重名的。
* base 的 `forward` 链 policy 是 `drop`，但已在 `20-inet-filter.nft` 里写了 `iifname @lan_interfaces oifname @lan_interfaces accept`，所以 `eth1 → eth1` 本身是放行的；上面这条 `accept` 的作用是把 fake-IP 流量显式列在 flowtable 之前，行为更可预测。

如果 R3S 用的不是本镜像、`forward` 链 policy 为 drop 且没放行 `eth1 → eth1`，则必须把上面 `forward` 链里的 `accept` 规则合并进你原有的 `forward` 链。

### 3.3 R3S 配置 `dnsmasq` 转发指定域名

确认 R3S 的 DHCP 已向客户端下发 `192.168.10.1` 作为 DNS（`dhcp-option=6,192.168.10.1`，镜像的 `base/dnsmasq.d/10-dhcp-eth1.conf` 已有）。将约 400 条需要代理的根域名按行写入 `/etc/sing-box/rules/yunshu-domains.txt`（支持 `#` 注释）。

**不要用「逐行拼 `server=/.../`」的朴素脚本**。源清单里的形态是混合的：

| 形态 | 示例 | 数量 |
| :--- | :--- | :--- |
| 双点通配 | `*..economist.com` | 2 |
| 单点通配 | `*.googleapis.com` | 249 |
| 裸域名 | `github.com` | 107 |
| 无点关键词 | `a16z`、`docker` | 2 |

朴素脚本会生成 `server=/*..economist.com/…`，dnsmasq 只接受**开头单个 `*`** 的通配（`man dnsmasq`：`/*google.com/` 才会匹配 `supergoogle.com`），`*..` 会直接被当成非法 pattern 或匹配不到任何东西。

正确做法是归一化后生成。`man dnsmasq` 对域名匹配的说明是：

> Matching of domains is normally done on complete labels, so `/google.com/` matches google.com and www.google.com but NOT supergoogle.com.

也就是说 **`/x/` 本身就已经覆盖 apex + 所有子域**，`*..x` / `*.x` / 裸域名 `x` 三者可以统一折叠成一条 `server=/x/<上游>/`。只有无点的 `a16z` / `docker` 无法用 dnsmasq 表达（它是标签匹配、不支持子串 keyword），只能丢弃并告警。

用仓库自带的生成脚本：

```bash
gen-vpn-domains --txt /etc/sing-box/rules/yunshu-domains.txt \
                --out /etc/dnsmasq.d/30-vpn-fakeip.conf \
                --aaaa-out /etc/dnsmasq.d/31-vpn-fakeip-aaaa.conf \
                --upstream 192.168.10.10#53
```

它会产出两份配置：

* `30-vpn-fakeip.conf`：每个域名一行 `server=/<domain>/192.168.10.10#53`；
* `31-vpn-fakeip-aaaa.conf`：一行全局 `filter-AAAA`（dnsmasq 不支持按域名过滤），防止双栈客户端用 AAAA 绕过代理（见 §6 风险 2）。

`--with-fallback <server>` 可选。**默认不生成兜底上游** —— 同一域名同时列容器与公网 DNS 时，容器返回 fake-IP、兜底返回真实 IP，同一域名两种答案混用比「解析失败」更难排查。

校验并重载：

```bash
dnsmasq --test && rc-service dnsmasq restart   # 或 systemctl restart dnsmasq
```

注意不要为 `dnsmasq` 配置过大的 `min-cache-ttl`，避免容器重建后下发过期的旧 Fake-IP。

### 3.4 VPN Container（`192.168.10.10`）核查清单

登录容器内部确认以下几点到位：

1. **开启 IPv4 转发**：`sysctl net.ipv4.ip_forward` 返回 `1`（`yunshu-nix` 的 `gateway` 模式已设置）。
2. **DNS 入口走 `transparentRedirect`，不要改监听地址**。`yunshu-nix` 的 `modules/dns.nix` 里 DNS 是**绑定在 `tun0` 地址 `10.251.1.1:53`**，而不是 `0.0.0.0:53`；`gateway` 模式默认开着 `transparentRedirect`，它在容器自己的 `prerouting`（`type nat hook prerouting priority dstnat`）把 `iifname eth0 … dport 53` DNAT 到 `10.251.1.1:53`。DNAT 不改源地址，回包经 conntrack 反向转换后**源地址仍然是 `192.168.10.10:53`**，所以 R3S 的 `server=/<domain>/192.168.10.10#53` 能正常收。

   要确认的只有一条：`services.yunshu.dns.listen` **保持默认的 `10.251.1.1`**。如果把它改成 `127.0.0.1`，DNAT 目标会变成回环地址，prerouting 阶段的 `dnat to 127.0.0.1` 通常不生效（还需要 `route_localnet`），整条链路会断。

   > 侧记：`yunshu-nix/docs/使用手册.md` 里该选项的默认值写成 `127.0.0.1`，与代码实际默认值 `10.251.1.1` 不一致，以代码为准。

3. **路由排除项**：容器默认物理网关指向 `192.168.10.1`，VPN 路由排除列表包含 `192.168.10.0/24`。
4. **缓存持久化**：将 Fake-IP 映射缓存文件（如 `cache.db`）挂载到 NixOS 宿主机持久化目录，防止容器重启引发短暂断流。

另外要意识到：容器是 `privateNetwork = true` + `hostBridge` 挂载的桥接容器，**它自己出网要经 NixOS 宿主机（`192.168.10.2`）转发 + SNAT**。宿主机 nftables 的 `forward` 链若为 `policy drop` 且没放行 `br-* → eth*`，容器整个出不去 —— 表现为「R3S 侧所有检查都正常，但所有代理域名超时」。这是排障时第一个要看的地方。

### 3.5 R3S 开机持久化

R3S 镜像分两套机制执行「开机一次性任务」，**都是执行 `/etc/local.d/*.start` 里的可执行脚本**，区别只是谁触发：

| init 系 | 触发方式 | 说明 |
| :--- | :--- | :--- |
| OpenRC（Alpine / Gentoo） | `local` 服务 | 需 `rc-update add local default`；镜像的 alpine/gentoo 适配器已启用 |
| systemd（Debian / Ubuntu） | `local-router.service` 单元 | `Type=oneshot`，先 `sysctl -p` 再跑 local.d |
| runit（Void） | `local-router` run 脚本 | 同上，最后 `chpst -b local-router pause` 保活 |

因此静态路由**不要再单独写 `/etc/rc.local` 或 networkd `[Route]`**，直接落成 `local.d` 脚本即可跨发行版通用：

```bash
cat <<'EOF' > /etc/local.d/20-vpn-fakeip-route.start
#!/bin/sh
# fake-IP 网段静态路由指向 VPN 容器；replace 幂等，可重复执行
ip route replace 198.18.0.0/15 via 192.168.10.10 dev eth1
EOF
chmod +x /etc/local.d/20-vpn-fakeip-route.start
```

`nftables` 规则不需要额外持久化：写进 `/etc/nftables.d/*.nft` 后，由 base 的 `nftables` 服务在开机时读取 `/etc/nftables.nft` 的 include 通配统一加载。

> 注意 OpenRC 的 `local` 服务**没有** `after nftables dnsmasq` 依赖约束。所以 local.d 脚本必须**幂等且不假设 nft 已装载** —— `ip route replace` 满足这一点，路由即使在 nft 之前生效也无害（转发规则到位前包会被 drop）。

---

## 4. 分段验证与排障清单

按从底层到应用层的顺序逐项验证：

| 验证阶段 | 执行位置与命令 | 预期通过标准 | 失败排查方向 |
| :--- | :--- | :--- | :--- |
| **1. 重定向与路由** | R3S：`sysctl net.ipv4.conf.all.send_redirects` 及 `ip route get 198.18.0.1` | `send_redirects` 为 `0`；路由输出 `198.18.0.1 via 192.168.10.10 dev eth1 src 192.168.10.1` | 路由缺失 → 检查 `local.d/20-vpn-fakeip-route.start` 是否可执行、`local` 服务是否启用 |
| **2. 容器内路由** | 容器内：`ip route get 192.168.10.1` 与 `ip route get 198.18.0.1` | 前者必须走容器 `eth0`，后者必须走 `dev tun0` | 检查容器 VPN 配置是否遗漏 `192.168.10.0/24` 路由排除 |
| **3. Fake-IP DNS** | R3S：`dig @192.168.10.1 github.com +short` 与 `dig @192.168.10.1 github.com AAAA +short` | A 记录返回 `198.18.x.x`；AAAA 记录返回**空** | A 无返回 → `gen-vpn-domains` 未跑成功，或 `dnsmasq.d` 未重载；AAAA 有返回 → `filter-AAAA` 配置缺失 |
| **4. DNS 转发链路** | R3S：`dig @192.168.10.10 github.com +short`（绕过 dnsmasq 直问容器） | 返回 `198.18.x.x` | 无返回 → 容器 `transparentRedirect` 未生效，或 `services.yunshu.dns.listen` 被改成了 `127.0.0.1` |
| **5. 终端访问与零重定向** | R3S 抓包：`tcpdump -ni eth1 'icmp[icmptype] == icmp-redirect'`；同时在局域网终端和 `192.168.10.2` 访问目标域名 | 网页秒开且出口为代理节点 IP；抓包输出 `0 packets captured` | 若不通，检查 R3S 现有 `forward` 链是否默认 `drop` 拦截了 `eth1 → eth1` |
| **6. 容器出网** | NAS 宿主机：`nft list chain inet <表> forward`（或 `iptables -L FORWARD -n`） | 放行 `br-* → eth*` | 全部代理域名超时但 1–5 步均正常 → 容器的桥接出网被宿主机 forward 链 drop |

---

## 5. 资源与性能对比评估：纯内核 Hairpin SNAT vs. R3S 运行 `sing-box` 转发

将本方案（**方案 A：纯内核 L3 Hairpin SNAT + `dnsmasq`**）与在 R3S 上运行 `sing-box` 并通过内网明文代理协议（如 SOCKS5 / HTTP）转发到 `192.168.10.10`（**方案 B：R3S `sing-box` 代理转发**）进行全面对比。

### 5.1 核心指标横向对比

| 评估维度 | 方案 A：纯内核 Hairpin SNAT + `dnsmasq` | 方案 B：R3S 运行 `sing-box`（TUN / TPROXY）→ NAS 明文 Proxy | 优势结论 |
| :--- | :--- | :--- | :--- |
| **R3S 额外内存占用** | **接近 0 MB**（复用既有 `dnsmasq`，不到 400 条规则增加不足 100 KB；内核仅多 3 条规则） | **25–120 MB+**（Go 运行时基础占用约 20–40 MB；加载规则集或高并发连接时易涨至 80–120 MB） | **方案 A 压倒性占优** |
| **R3S CPU 开销与 GC 抖动** | **极低**（全程内核态 Netfilter 查表与 NAT，零用户态拷贝，无 GC 停顿） | **中偏高**（RK3566 A55 需承担用户态收发包、协议栈重组/SOCKS5 封装与周期性 Go GC） | **方案 A 显著占优** |
| **单包转发延迟** | **亚毫秒级**，全程内核态转发，无协议握手开销 | 明显更高（TUN 需穿越用户态网络栈；TPROXY 虽较轻但新建连接多一次 SOCKS5 握手 RTT） | **方案 A 明显更低** |
| **直连流量影响** | **零影响**（未命中流量完全不触及分流路径，直走内核转发，且继续被 base 的 `flowtable` 卸载） | 若 `sing-box` 接管全局入口则直连也受影响；**`auto_redirect`（TPROXY）会把 LAN 流量全部拽进用户态，flowtable 卸载失效** | **方案 A 更干净** |
| **代理带宽上限** | 受 `eth1` 单口 1Gbps 限制（详见 §5.2），实测值取决于 R3S 软中断与容器 TUN 栈 | 同样受物理限制，且额外叠加用户态转发开销 | **物理上限相同，方案 A 有余量** |
| **可靠性与存储损耗** | **极高**（零新增守护进程，无 OOM 或崩溃风险，SD 卡几乎零写入） | 存在代理进程异常重启、配置变更重载断连及运行日志写入风险 | **方案 A 更稳健** |
| **conntrack 表压力** | **有**：每个代理连接在内核里占一条 CT（`nf_conntrack` 默认上限 65536，镜像未调大） | 同样有，且 `auto_redirect` 会在本机多出一条被 TPROXY 截获的连接 | **持平，但两者都需留意** |
| **规则灵活度与容灾** | 强依赖 DNS 命中；NAS 离线时这批域名直接解析超时 | 支持 SNI 嗅探、裸 IP/GeoIP、按端口/源设备精细分流，支持 `fallback` 自动故障转移 | **方案 B 功能更强** |

### 5.2 关键瓶颈深度剖析：`eth1` 上到底发生了什么

NanoPi R3S 的 `eth1` 是单口 1Gbps **全双工**以太网 —— 接收（RX）与发送（TX）使用独立的差分对，**各自独立提供 1Gbps，互不占用**。这是分析的前提。

VPN 容器（`192.168.10.10`）挂在 `eth1` 下方的交换机上。客户端发起一次大流量代理下载时，`eth1` 上实际走的是：

1. **TX 方向**：加密后的外网下载流量从 `eth0` 进入 R3S，经 `eth1` 发给 VPN 容器；
2. **RX 方向**：容器解密后，把明文数据发回 R3S（`192.168.10.1`）；
3. **TX 方向**：R3S 解 NAT 后，再次经 `eth1` 发给局域网终端。

关键在于 **第 1 步与第 3 步同属 TX 方向，两者叠加**；第 2 步单独占用 RX。所以 `eth1` 的 TX 需要跑完「R3S→容器」和「R3S→客户端」两份流量，而 RX 只承担一份。在上述路径上，**1Gbps 的 TX 被消耗两次 → 单向代理下载的理论上限是 500 Mbps 左右**（RX 侧此时只用了 500 Mbps，有富余，但 TX 已满）。

这就是两者上限相同的真正原因：**不是「两次 TX 方向复用」这种表述本身有错，而是它必须建立在「RX 与 TX 独立」这个前提上，两个前提缺一不可**。单纯说「千兆的一半」是结论正确、过程不严谨 —— 如果 `eth1` 是半双工，或者容器和客户端被分到不同物理口，结论会完全不同。

但差异在于：跑满约 500 Mbps 时，方案 A 在 RK3566 上 CPU 占用率依然很低且不产生内存波动；而方案 B（尤其是 TUN 模式）会在 R3S 上额外消耗大量 CPU 做「内核 ↔ 用户态 ↔ SOCKS5」的重复封包与拷贝，属于典型的双端重复做功（R3S 做一次用户态代理拆装，x86 NAS 容器再做一次）。

> **实测若明显低于 500 Mbps（例如卡在 450–470）**，不要当成架构上限接受，应按下面顺序排查：① RK3566 单核软中断瓶颈（`/proc/interrupts` 看 eth0/eth1 中断与 RPS 分布；当前内核已启用 `CONFIG_RPS`，由 `/usr/local/bin/irq-tune` 按 `eth0→CPU1`、`eth1→CPU2`、RPS=`CPU1-3` 配置）；② 容器 TUN 栈的单流处理能力；③ `eth1` 协商速率是否真的跑到了 1Gbps（`ethtool eth1`）；④ 代理节点本身的带宽。

### 5.3 综合评估结论与选型边界

* **当前场景首选方案 A（纯内核 Hairpin SNAT + `dnsmasq`）**：
  你的需求特征非常明确——**域名数量少（不到 400 条）、x86 NAS 容器已经具备完整的 Fake-IP DNS 与 `tun0` 能力、R3S 仅承担极简低延迟路由转发**。在此前提下，方案 A 在内存、CPU、延迟、稳定性与维护简洁度上全面胜出，把所有复杂的代理协议计算完全卸载给性能充裕的 x86 NAS，让 R3S 保持纯净的内核态转发。
* **仅在出现以下需求时，才考虑切回方案 B（在 R3S 上运行 `sing-box`）**：
  1. **需要裸 IP 或 SNI 嗅探分流**：例如需要代理不走 DNS 的直连 IP 服务（如 Telegram、游戏裸 IP），或局域网存在大量硬编码外部 DNS / DoH 的终端且不想在 R3S 上强制劫持 53 端口。
  2. **需要自动容灾切换**：希望在 NAS 关机维护时，R3S 能自动通过 `fallback` 切换至 R3S 本地备用节点或自动回落直连。
  3. **需要容器日志保留真实终端 IP 且不想折腾 VLAN**：通过 SOCKS5/TPROXY 组合策略或独立三层口规避 SNAT 源地址合并。

---

## 6. 已知风险与排障

以下四条是本方案的结构性风险，不是配置失误。上线前应当清楚它们的存在和表现。

### 6.1 Fake-IP 缓存漂移 → 静默黑洞

Fake-IP 的本质是「域名 ↔ 虚拟 IP」的映射表。容器侧映射一旦变化（TTL 到期重映射、容器重启后未命中持久化缓存、多 worker 轮换），客户端手里持有的旧 `198.18.x.x` 就会变成死地址：

* R3S 按静态路由把它发给容器；
* 容器查不到该 fake-IP 的映射；
* `198.18.0.0/15` 不是容器的默认路由，于是**包被静默丢弃**，没有 ICMP，没有 RST。

表现是「网页一直转圈」或「连接超时」，而 DNS 层看起来完全正常（因为新查询确实是通的）。

**缓解**：把 Fake-IP 缓存文件挂到宿主机持久化目录（§3.4 第 4 条）；不要给 dnsmasq 配过大的 `min-cache-ttl`，让客户端拿到新鲜映射的机会更大。根治需要在容器侧对「查不到映射的 fake-IP 流量」做兜底，这属于 `yunshu-nix` 的职责。

### 6.2 AAAA 逃逸

`youtube` / `googleapis` 这一批分流域名必然有 IPv6 AAAA 记录。而 R3S 镜像的 `base/sysctl.d/90-router.conf` 明确设了 `net.ipv6.conf.all.forwarding = 0` —— **IPv6 根本转不了**。

双栈客户端会优先走 IPv6：如果放行 AAAA，客户端先尝试 IPv6 直连（走宽带出去，绕过代理，或者直接不可达），失败后才回退到 IPv4 fake-IP，多一次失败 RTT；如果客户端实现了 happy-eyeballs 抑制，甚至会卡住不回落。

**缓解**：`gen-vpn-domains` 产出的全局 `filter-AAAA` 在 dnsmasq 层就把 AAAA 查询挡掉，客户端只会拿到 A 记录。**不要指望容器「返回空 AAAA」** —— 走的是 DNAT 之后 tun0 上的解析，行为不受 dnsmasq 控制。

### 6.3 dnsmasq 的上游选择语义

`server=/github.com/192.168.10.10#53` 一旦写出，dnsmasq 对 `github.com` 及其子域就**只问这一个上游**。它**不会**在该上游超时后自动回落到 `base/dnsmasq.d/20-upstream-dns.conf` 里的 `223.5.5.5`。

这带来两个后果：

* 容器没起来 / tun0 未就绪 / fake-IP DNS 没监听时，这批域名**全部解析超时**（客户端侧表现为长时间无响应，而不是快速失败）；
* 想加兜底就必须显式写 `server=/github.com/223.5.5.5`，但这样一来容器返回 fake-IP、兜底返回真实 IP，同一域名两种答案混用、按查询顺序随机 —— **比解析失败更难排查**。所以 `gen-vpn-domains` 默认不生成兜底，`--with-fallback` 只在明确接受该副作用时才用。

### 6.4 容器出网依赖宿主机转发

YunShu 容器是 `privateNetwork = true` + `hostBridge` 挂载的桥接容器。它自己的出网（加密隧道包发往公网节点）要经 NixOS 宿主机（`192.168.10.2`）转发 + SNAT。

如果宿主机 nftables 的 `forward` 链是 `policy drop` 且没放行 `br-* → eth*`，容器整体出不去。这时：

* R3S 的 dnsmasq 正常转发、容器正常应答 fake-IP（§4 第 1–4 步全过）；
* 但所有实际连接全部超时（§4 第 5 步失败）。

**排障时第一件事就是去宿主机上看 forward 链**，而不是在 R3S 上反复抓包。

### 6.5 其他

* **conntrack 上限**：`nf_conntrack` 保持内核默认 65536（`base/sysctl.d/80-performance.conf` 有意没调）。Hairpin 的方案下每个代理连接占一条 CT，加上 NAS 上其他服务的连接，高并发时可能吃紧。`dmesg` 里出现 `nf_conntrack: table full, dropping packet` 即为命中。
* **`gen-vpn-domains` 无法表达无点关键词**：源清单里的 `a16z` / `docker` 是子串匹配语义，dnsmasq 只做完整标签匹配，无法等价表达。脚本默认丢弃并告警；确需覆盖时手工补 `server=/a16z.io/…` 这类具体域。