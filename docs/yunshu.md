> **注意（2026-12-31 更新）**：本文档描述的是历史设计；当前实现已改为「单一 rootfs +
> img 部署双代理 + `router.env` 的 `PROXY_METHOD` 选择」，配置路径与脚本已变化，
> 以仓库根目录 `README.md` 与 `nanopi-r3s-img` 的 `router.env.example` 为准。

# INFRA=yunshu：本机 podman 运行 YunShu

R3S 本机用 `podman run` 直接运行 YunShu 容器，由容器的 `tun0` 承载
Fake-IP 流量。这里不使用 `podman-compose`：它依赖 Python + PyYAML +
python-dotenv，而本模式只有一个容器，init 脚本直接调 podman 更精简。

## 构建

```sh
sudo INFRA=yunshu PACK=1 ./build.sh debian
# 或 alpine / ubuntu / void / gentoo / gentoo-musl
```

**镜像固化在 img 阶段完成**：rootfs 构建阶段不再把容器镜像打进 rootfs
（避免 57MB 归档固化在只读 `rootfs.squashfs` lower 中）。`nanopi-r3s-img`
的 `build_yunshu_image` job 用 `skopeo` 把 `YUNSHU_IMAGE` 按 digest 拉取为
docker-archive，并写入可写目录：

- SquashFS 镜像：p4 rootdata 的 `/data/images/yunshu/image.tar`
  （运行态 `/mnt/rw/data/images/yunshu/`，含 `image.ref` / `image.sha256`）；
- ext4 单分区镜像：根分区 `/usr/lib/yunshu/image.tar`（根 `/` 本身可写）。

这样设备**首次启动即可离线运行**，且归档可随时删除或替换更新，不必重做
rootfs.squashfs。

- 镜像引用默认 `ghcr.io/allenmagic/yunshu:arm64`（由 yunshu-nix 的
  GitHub Actions 构建并发布到 ghcr.io，可匿名拉取），可用 `YUNSHU_IMAGE` 覆盖；
- 运行期找不到归档时回退在线 `podman pull`。

## 运行时布局

| 路径 | 来源 | 说明 |
|---|---|---|
| `/etc/yunshu/run-container.sh` | `mode/yunshu/yunshu/` | `podman run/stop/status` 的唯一入口 |
| `/mnt/rw/data/images/yunshu/image.tar` | img 阶段 `build_yunshu_image`（skopeo） | 固化的容器镜像（p4 可写，可删/可更新）；首启 `podman load`，之后 `--pull=never` 离线运行 |
| `/mnt/rw/data/images/yunshu/image.ref` | 同上 | 镜像引用 + digest（可追溯） |
| `/mnt/rw/data/images/yunshu/image.sha256` | 同上 | 归档完整性校验 |
| `/etc/yunshu/yunshu.env` | 同上 | 镜像、corp code、SP 地址、hostname、tun0/fake-IP/DNS 参数 |
| `/etc/yunshu/machine-id` | 同上 | 固定 machine-id，只读挂入容器 |
| `/etc/yunshu/resolv.conf` | 同上 | 容器控制面 bootstrap DNS |
| `/etc/yunshu/yunshu-domains.txt` | 构建期从 `mode/yunshu/yunshu-domains.txt` 复制 | 分流域名清单，可用 `gen-vpn-domains` 重新生成 dnsmasq 规则 |
| `/etc/containers/containers.conf.d/50-netavark-nftables.conf` | `mode/yunshu/containers/` | 固定 netavark 使用 nftables |
| `/etc/dnsmasq.d/30-vpn-fakeip.conf` | 构建期 `gen-vpn-domains` 生成 | `server=/<domain>/10.251.1.1#53`，只把分流域名送给 YunShu DNS |
| `/etc/dnsmasq.d/31-vpn-fakeip-aaaa.conf` | 同上 | 全局 `filter-AAAA`，避免 IPv6 绕过 |
| `/etc/sing-box/config.json` | `mode/yunshu/sing-box/` | 只保留 Tailscale endpoints；cf-in 由 img 阶段注入 |
| `/usr/local/bin/vpn-routes` | `scripts/vpn-routes.sh` | 维护 `198.18.0.0/15` 与 DNS 主机路由 |
| init 单元 | `mode/yunshu/init/<init>/` | yunshu / sing-box / vpn-routes 的 init |

`run-container.sh` 启动的参数等价于：

```sh
podman run -d --name yunshu \
  --network host --hostname nanopi-r3s-yunshu \
  --restart unless-stopped \
  --device /dev/net/tun \
  --cap-add NET_ADMIN --cap-add NET_RAW --cap-add SYS_ADMIN \
  -v /var/lib/yunshu:/var/lib/yunshu \
  -v /etc/yunshu/machine-id:/etc/machine-id:ro \
  -v /etc/yunshu/resolv.conf:/etc/resolv.conf:ro \
  -e YUNSHU_CORP_CODE=... -e YUNSHU_SP_ADDR=... \
  ghcr.io/allenmagic/yunshu:arm64
```

systemd 使用 `yunshu.service` + `vpn-routes.service`；dinit 使用独立
`yunshu`（scripted，stop-command 调 `run-container.sh stop`）+ `vpn-routes`
服务；openrc/runit/sysvinit 由 `yunshu` 服务自己拉起 `vpn-routes` 守护进程。

## 策略分流

分流域名清单来自 `mode/yunshu/yunshu-domains.txt`（与
sing-box 共用）。构建期 `gen-vpn-domains.sh` 生成 dnsmasq 规则：

```text
server=/<domain>/10.251.1.1#53
filter-AAAA
```

dnsmasq 的 `filter-AAAA` 只能全局开启，不支持按域名过滤。R3S 的 IPv6
forwarding 是关的，所以这里全局丢弃 AAAA；否则双栈客户端可能带 AAAA
绕过分流域名。

数据路径：

1. LAN 客户端查询 `corp.example.com` → dnsmasq 命中 `server=/<domain>/...`
2. 查询发往 `10.251.1.1:53`；`vpn-routes` 已把 `10.251.1.1/32` 指向 `tun0`
3. YunShu 返回 `198.18.0.0/15` 的 Fake-IP
4. `vpn-routes` 把 `198.18.0.0/15` 指向 `tun0`，流量进入 YunShu 隧道

未命中清单的域名继续走 base 的公共上游 DNS，解析出真实 IP 后直接走 WAN。
因此 R3S 侧的分流由 `yunshu-domains.txt` 决定，YunShu 容器只负责清单内域名的
隧道与 Fake-IP。

> 运行期修改清单：编辑 `/etc/yunshu/yunshu-domains.txt` 后重新生成：
>
> ```sh
> gen-vpn-domains \
>   --txt /etc/yunshu/yunshu-domains.txt \
>   --out /etc/dnsmasq.d/30-vpn-fakeip.conf \
>   --aaaa-out /etc/dnsmasq.d/31-vpn-fakeip-aaaa.conf \
>   --upstream '10.251.1.1#53'
> # 然后重启 dnsmasq
> ```
>
> 构建期源文件仍是 `mode/yunshu/yunshu-domains.txt`，
> 构建时会复制到 rootfs 的 `/etc/yunshu/yunshu-domains.txt`。

## 网络与内核

- 容器固定创建 `tun0`；`mode/base/nftables.d/` 放行 LAN/VPN ↔ `tun0` 与
  隧道 DNS 回包。其他模式没有 `tun0`，这些规则不会命中。
- 普通域名解析出真实 IP 后需要走 WAN；base 的 forward 链默认不放行
  `LAN -> WAN`（那是 sing-box 全量接管的设计）。yunshu 用同名文件
  `mode/yunshu/nftables.d/90-forward.nft` **整体覆盖** base 的
  `mode/base/nftables.d/90-forward.nft`，把 `LAN -> WAN accept` 与
  SYN flood 防护写进 `mode_hook` 链；最终 `nftables.d` 下只存在一份
  规则，也不影响其他模式。
- netavark 固定 nftables 后端，匹配纯 nftables 内核（不启用 xtables/ip_tables）。
- 本模式不安装/启用独立 `tailscale`、`cloudflared` 进程：Tailscale 走
  `mode/yunshu/sing-box/config.json` 的 `ts-official` / `hs-aliyun` endpoints，
  Cloudflare Tunnel 由 img 阶段注入的 `cf-in` inbound 承载。
- 内核需要 `CONFIG_TUN`、`CONFIG_NET_NS`、cgroup v2 与 `USER_NS`（rootless）；
  `arm64-mainline-bsp` 的 docker profile 已满足。
- 精简 rootfs 若没有 udev，`run-container.sh` 会在启动容器前兜底创建
  `/dev/net/tun`。

## 固定设备身份

YunShu 控制台会按 `host_name` / `machine-id`（以及网卡 MAC）识别设备；不同
发行版的默认 hostname 和 machine-id 不同，会各建一个设备。当前固定：

| 字段 | 值 | 说明 |
|---|---|---|
| `container_name` | `yunshu` | 容器名固定 |
| `hostname` | `nanopi-r3s-yunshu` | `yunshu.env` 的 `YUNSHU_HOSTNAME` |
| machine-id | `5212e91dae029bf58f9beffe3402c288` | 由 `mode/yunshu/yunshu/machine-id` 挂到容器 `/etc/machine-id:ro` |

**关于 MAC**：容器使用 host 网络，没有自己的网卡，因此无法在容器参数里设置
MAC。YunShu 上报的是宿主物理网卡 MAC：

- 同一块 R3S 换发行版：物理网卡 MAC 不变，设备身份保持稳定；
- 不同硬件板卡：MAC 天然不同。如果要求跨板卡也固定为同一个 MAC，只能
  在宿主侧用 `ip link set <iface> address <mac>` 修改网卡 MAC（会影响
  DHCP/交换机邻居表），或者改成非 host 网络拓扑（tun0 就不再在宿主命名
  空间，需要额外路由方案）。

## 认证状态

`YUNSHU_STATE_DIR=/var/lib/yunshu` 通过 `run-container.sh` 挂载到容器内。
登录状态保存在该目录，重启/重建容器不会丢失；重烧卡才会丢。

## 恢复来源

文件取自删除提交 `6db6984` 的父提交 `b066c7f`
（`feat(kit): sing-box 构建不启用独立 cloudflared`）。对应的旧分支快照为
`0874af0`（`86d6853` 的父提交）。原 podman-compose 结构已改为 init 直接
调用 podman。
