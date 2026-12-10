# nanopi-r3s-rootfs

`nanopi-r3s-rootfs`（原 `nanopi-r3s-rootfs-kit`）—— NanoPi R3S 多发行版 rootfs 构建仓库。目标是把"每个发行版都要重复做一遍"的流程收进公共流水线，只把发行版差异留在 `distros/<os>/`，overlay 按构建模式放在 `mode/`。

当前状态：**骨架 + dry-run + 单元测试**；Alpine 适配器已搭好 dry-run 路径，真实构建（下载 minirootfs / chroot / 装包）下一步补。

## 快速开始

```sh
# 不需要 root，只打印流水线各阶段和包列表
./build.sh alpine --dry-run

# 运行单元测试
./tests/run.sh
```

## 内置工具

- `fastfetch`：登录信息展示（可选，不影响路由功能）

真实构建（未完成，需要 root + qemu）：

```sh
sudo ./build.sh alpine
sudo PACK=1 INFRA=sing-box ./build.sh alpine
```

## 目录

```
lib/
  run-distro.sh     # 统一流水线入口
  common.sh         # 日志、deploy_overlay、in_root
  pkglists.sh       # [pm]/[dl@]/[fw@] 解析
  render.sh         # 网络占位符 + sing-box API Secret
  scripts.sh        # 运行时脚本安装
  check.sh          # 公共检查
  download.sh       # [dl@] / [fw@] 下载
  pm/               # apt / apk / xbps / dnf / emerge / pacman
  init/             # systemd / openrc / runit / sysvinit
distros/alpine/     # 第一个适配器（dry-run）
mode/base/          # 公共基础配置（base 模式）
mode/sing-box/      # INFRA=sing-box：TUN 全量接管
mode/l3/            # INFRA=l3：sing-box 瘦身 + 内核 Fake-IP 路由
mode/yunshu/        # INFRA=yunshu：本机 podman 运行 YunShu
scripts/            # 运行时脚本
docs/adding-a-distro.md
```

`mode/base/`、`mode/sing-box/`、`scripts/`、`network.env`、`lib/chroot-helper.sh`、`lib/slim-rootfs.sh`、`tools/inject-secrets.sh` 最初从 `nanopi-r3s-rootfs` 的 main `9fcd28f` 导入。

> `nanopi-r3s-rootfs` 已冻结，本仓库是唯一的维护主线；两边不再同步，新改动只进本仓库。

## 设计要点

- `meta.conf` 声明包管理器、init、网络后端、产物类型、支持级别
- sing-box 镜像的 Cloudflare Tunnel 由 sing-box 内嵌 `cf-in` inbound 承载
  （sing-box 构建期不下载、不启用独立 cloudflared；token 在 img 阶段注入到 `cf-in`，
  见 `mode/sing-box/sing-box/sing-box配置说明.md`）
- **yunshu（`INFRA=yunshu`）**：R3S 本机用 `podman run` 直接运行 YunShu 容器
  （host 网络，创建 `tun0`）。`vpn-routes` 维护 `198.18.0.0/15` 与隧道 DNS
  路由；netavark 固定走 nftables，匹配纯 nftables 内核。分流域名由
  `yunshu-domains.txt` 生成 dnsmasq `server=/<domain>/10.251.1.1#53`，只有
  清单内域名进入 tun0，其余域名走公共 DNS/WAN。Tailscale/Cloudflare 由本模式
  内置的 sing-box endpoints / cf-in 提供，不安装独立 tailscale/cloudflared。
  详见 [docs/yunshu.md](docs/yunshu.md)。
- **sing-box / l3 收敛独立组件**：Tailscale（官方 + Headscale）以两个
  `tailscale` endpoint 的形式运行在 sing-box 内（`ts-official` → `tailscale0`，
  `hs-aliyun` → `ts0`）；Cloudflare Tunnel 走 sing-box 的 `cf-in` inbound。
  sing-box / l3 / yunshu 都不安装/启用独立 `tailscaled` 与 `cloudflared`；
  只有 base 模式保留。注意官方 Tailscale 固定使用 `100.64.0.0/10`，Headscale
  的 `ip_prefix` 必须与之错开，并同步 `network.env` 的 `HEADSCALE_IP_PREFIX`。
- **l3 镜像**：sing-box 只保留 DNS 决策（分流域名 → 容器 `:53` 取 Fake-IP）和
  Tailscale endpoint；数据面完全交给内核：`local.d` 静态路由把 Fake-IP 指向容器，
  nftables 做出口 SNAT，普通流量 `LAN→WAN` 直接走 flowtable。
  与 `sing-box` 镜像相互独立（不启用 `tun-in`/`auto_redirect`/`nas-proxy`）。
  出口接口由 `network.env` 的 `VPN_ROUTE_IFACE` 决定：容器在 WAN 侧用 `eth0`，
  下移 LAN 做 hairpin 时改 `eth1`。
- `adapter.sh` 只覆盖钩子；公共流程在 `lib/`
- `ARTIFACT=rootfs | image`：NixOS 这类声明式系统可以只实现 `adapter_build_image`
- dry-run 不落盘，方便在 CI 里验证契约和包列表

详见 [docs/adding-a-distro.md](docs/adding-a-distro.md)。

## CI / Release

`build-rootfs.yml`：仅 `workflow_dispatch`，输入 `distro=all|alpine|debian|void|gentoo|gentoo-musl|ubuntu`、`infra=all|base|sing-box|yunshu|l3`；在 `ubuntu-24.04-arm` 上按 `<distro, infra>` 矩阵跑单元测试 + dry-run + 真实构建，全部成功后由一个 `publish` job 汇总到同一个 GitHub Release：

```sh
gh workflow run build-rootfs.yml -f distro=gentoo -f infra=base
# Gentoo musl 变体
gh workflow run build-rootfs.yml -f distro=gentoo-musl -f infra=base
# 全部 mode 全量
gh workflow run build-rootfs.yml -f distro=all -f infra=all
```

- Tag：`rootfs-<YYYYMMDD>`（单日一个 Release）
- Release 标题：`nanopi-r3s-rootfs-<YYYYMMDD>`
- Asset：`<distro>-<infra>-aarch64-rootfs.tar.xz`（SHA256 打印在 CI 日志中）
- 例如：`rootfs-20261128`，内含 `debian-sing-box-aarch64-rootfs.tar.xz` 等
- 部分重跑会向同一天的 Release 补充/覆盖对应 asset；任一组合失败则本次不发布

## 现状 / TODO

- [x] 流水线契约、meta、包列表解析、占位符渲染、公共检查
- [x] Alpine dry-run 适配器
- [ ] Alpine 真实 rootfs 构建 + 启动验证
- [ ] Debian 适配器（迁移验证）
- [x] Ubuntu LTS 适配器
- [ ] CentOS Stream 10 适配器
- [x] CI 工作流（matrix：distro × infra）
- [x] `INFRA=yunshu`：`mode/yunshu/` overlay + podman + 五个 distro 的 yunshu 段
- [ ] `INFRA=yunshu` 实机验证（tun0 路由、隧道 DNS、容器自启、`/dev/net/tun`）
- [x] `INFRA=l3`：sing-box 瘦身 + 内核 Fake-IP 路由/SNAT（`mode/l3/` overlay）
- [ ] `INFRA=l3` 实机验证（WAN 侧出口、切 LAN hairpin、MSS/PMTUD）
- [ ] 远端仓库（先不建）

本仓库由原 `nanopi-r3s-rootfs-kit` 更名而来；旧的 `nanopi-r3s-rootfs` 已删除。
