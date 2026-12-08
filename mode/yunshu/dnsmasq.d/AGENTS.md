# DNSMASQ.D（yunshu 模式）

## 概述

base 的 dnsmasq 同时负责 DHCP 与 DNS（上游是 `20-upstream-dns.conf` 里的阿里/腾讯 DNS）。yunshu 模式在此之上**只增加按域名选择上游**的能力：分流域名问 VPN 容器拿 Fake-IP，其余域名照旧走公网 DNS。

## 关键文件

| 文件 | 作用 | 关键点 |
|------|------|--------|
| `config/dnsmasq.conf` | 全局监听与加载 | `interface=eth1` 仅监听 LAN；`bind-dynamic`；`conf-dir=/etc/dnsmasq.d/,*.conf` |
| `config/dnsmasq.d/20-upstream-dns.conf` | 默认上游 | 阿里/腾讯 DNS，**所有未命中 `server=` 域名的查询走这里** |
| `config/dnsmasq.d/30-vpn-fakeip.conf` | 分流域名上游 | 由 `gen-vpn-domains` 生成，每个域名一行 `server=/<domain>/<容器IP>#53` |
| `config/dnsmasq.d/31-vpn-fakeip-aaaa.conf` | 分流域名 AAAA 拦截 | 由 `gen-vpn-domains` 生成，`filter-AAAA=/<domain>/` |

## 为什么 `30-` / `31-` 不能手改

源清单里混着 `*..x` / `*.x` / 裸域名三种写法，dnsmasq 只接受开头单个 `*` 的通配，直接拼会生成非法 pattern。归一化逻辑（以及丢弃无点 keyword）全部收敛在 `gen-vpn-domains` 里，改清单后重跑脚本即可。

## 为什么要有 `31-vpn-fakeip-aaaa.conf`

R3S 的 `base/sysctl.d/90-router.conf` 设了 `net.ipv6.conf.all.forwarding = 0`，IPv6 根本转不了。分流域名若下发 AAAA，双栈客户端会优先尝试 IPv6（绕过代理或直接失败），多一次失败 RTT 甚至卡住。`filter-AAAA` 在 DNS 层就把这批 AAAA 挡掉。

## 反模式（本项目）

- 不要在 `30-` / `31-` 里手写规则，下次 `gen-vpn-domains` 会覆盖。
- 不要给同一域名同时列容器与公网 DNS 作为兜底（`--with-fallback`）：容器返回 fake-IP、兜底返回真实 IP，同一域名两种答案混用比解析失败更难排查。
- 不要为 `min-cache-ttl` 设大值：容器重建后下发过期 Fake-IP 会让客户端拿着死地址打黑洞。
