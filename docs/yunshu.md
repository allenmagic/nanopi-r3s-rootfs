# INFRA=yunshu：本机 podman-compose 运行 YunShu

这是旧版本 `base/yunshu/` + `base/init/*/yunshu` + `scripts/vpn-routes.sh`
的恢复版本。R3S 本机用 `podman-compose` 运行 YunShu 容器，由容器的 `tun0`
承载 Fake-IP 流量。

## 构建

```sh
sudo INFRA=yunshu PACK=1 ./build.sh debian
# 或 alpine / ubuntu / void / gentoo / gentoo-musl
```

## 运行时布局

| 路径 | 来源 | 说明 |
|---|---|---|
| `/etc/yunshu/compose.yaml` | `mode/yunshu/yunshu/` | `network_mode: host`，挂载 `/dev/net/tun` 与 `/var/lib/yunshu` |
| `/etc/yunshu/yunshu.env` | 同上 | 镜像、corp code、SP 地址、tun0/fake-IP/DNS 参数 |
| `/etc/yunshu/resolv.conf` | 同上 | 容器控制面 bootstrap DNS |
| `/etc/containers/containers.conf.d/50-netavark-nftables.conf` | `mode/yunshu/containers/` | 固定 netavark 使用 nftables |
| `/etc/dnsmasq.d/15-vpn-tunnel-dns.conf` | `mode/yunshu/dnsmasq.d/` | 隧道 DNS 上游 `10.251.1.1` |
| `/usr/local/bin/vpn-routes` | `scripts/vpn-routes.sh` | 维护 `198.18.0.0/15` 与 DNS 主机路由 |
| init 单元 | `mode/yunshu/init/<init>/` | openrc/runit/systemd/sysvinit |

systemd 使用 `yunshu.service` + `vpn-routes.service`；openrc/runit/sysvinit
由 `yunshu` 服务自己拉起 `vpn-routes` 守护进程。

## 网络与内核

- 容器固定创建 `tun0`；`mode/base/nftables.d/` 放行 LAN/VPN ↔ `tun0` 与
  隧道 DNS 回包。其他模式没有 `tun0`，这些规则不会命中。
- netavark 固定 nftables 后端，匹配纯 nftables 内核（不启用 xtables/ip_tables）。
- 内核需要 `CONFIG_TUN`、`CONFIG_NET_NS`、cgroup v2 与 `USER_NS`（rootless）；
  `arm64-mainline-bsp` 的 docker profile 已满足。
- 精简 rootfs 若没有 udev，各 init 会在启动容器前兜底创建 `/dev/net/tun`。

## 固定设备身份

YunShu 控制台会按 `host_name` / `machine-id`（以及网卡 MAC）识别设备；不同
发行版的默认 hostname 和 machine-id 不同，会各建一个设备。compose 已固定：

| 字段 | 值 | 说明 |
|---|---|---|
| `container_name` | `yunshu` | 容器名固定 |
| `hostname` | `nanopi-r3s-yunshu` | 所有发行版共用 |
| machine-id | `5212e91dae029bf58f9beffe3402c288` | 由 `mode/yunshu/yunshu/machine-id` 挂到容器 `/etc/machine-id:ro` |

**关于 MAC**：容器使用 `network_mode: host`，没有自己的网卡，因此 compose
的 `mac_address` 不生效。YunShu 上报的是宿主物理网卡 MAC：

- 同一块 R3S 换发行版：物理网卡 MAC 不变，设备身份保持稳定；
- 不同硬件板卡：MAC 天然不同。如果要求跨板卡也固定为同一个 MAC，只能
  在宿主侧用 `ip link set <iface> address <mac>` 修改网卡 MAC（会影响
  DHCP/交换机邻居表），或者改成非 host 网络拓扑（tun0 就不再在宿主命名
  空间，需要额外路由方案）。这两种都不适合放进 compose。

## 认证状态

`YUNSHU_STATE_DIR=/var/lib/yunshu` 通过 compose 挂载到容器内。登录状态保存在
该目录，重启/重建容器不会丢失；重烧卡才会丢。

## 恢复来源

文件取自删除提交 `6db6984` 的父提交 `b066c7f`
（`feat(kit): sing-box 构建不启用独立 cloudflared`）。对应的旧分支快照为
`0874af0`（`86d6853` 的父提交）。