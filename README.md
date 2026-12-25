# nanopi-r3s-rootfs

NanoPi R3S 多发行版 rootfs 构建仓库。公共流水线在 `lib/`，发行版差异收敛在
`distros/<os>/`，公共系统配置在 `mode/base/`。所有发行版统一为 **base + podman** 的
单一 rootfs（不再区分 base/yunshu）；YunShu 运行时、service 与容器镜像由 img 阶段部署。

## 支持发行版

| distro | init | 包管理器 | 说明 |
|---|---|---|---|
| `alpine` | OpenRC | apk | 统一 rootfs（含 podman） |
| `alpine-rescue` | OpenRC | apk | 精简救援 rootfs（无 podman，供 SquashFS p3 rescue 使用） |
| `debian` | systemd | apt | |
| `ubuntu` | systemd | apt | |
| `fedora` | systemd | dnf | |
| `opensuse` | systemd | zypper | |
| `void` | runit | xbps | |
| `gentoo` | OpenRC | emerge | |
| `gentoo-musl` | OpenRC | emerge | 复用 gentoo 适配器/包列表 |
| `chimera` | dinit | apk | |
| `armtix` | OpenRC | pacman | |

## 快速开始

```sh
# dry-run：不落盘，打印各阶段与包列表
./build.sh alpine --dry-run

# 真实构建（需要 root + binfmt/qemu 或 arm64 宿主机）
sudo PACK=1 ./build.sh alpine

# 单元测试
./tests/run.sh
```

产物：`build/<distro>/<distro>-rootfs-minimal.tar.xz`；CI 中重命名为
`<distro>-aarch64-rootfs.tar.xz` 并上传 Release。

## 目录结构

```text
lib/
  run-distro.sh        # 统一流水线入口（bootstrap → ... → check → pack）
  common.sh            # 日志 / deploy_overlay / in_root / 服务列表
  pkglists.sh          # package.list 解析（[pm] / [dl@] / [fw@]）
  render.sh            # 占位符替换 + sing-box API Secret
  scripts.sh           # 安装公共运行时脚本
  check.sh             # 公共检查
  download.sh          # [dl@] / [fw@] 下载/安装
  pm/                  # apt / apk / xbps / dnf / emerge / pacman / zypper
  init/                # systemd / openrc / runit / sysvinit / dinit
distros/<os>/          # meta.conf + package.list + adapter.sh
mode/base/             # 所有发行版共用的基础配置（systemd/OpenRC/runit/dinit/sysvinit）
scripts/               # 运行时脚本（网络看门狗、wan-mgmt、lan-mac、rootfs-resize、modules-load）
files/firmware/        # 仓库内置固件（rtl_nic/rtl8168h-2.fw，所有发行版统一使用）
tests/                 # 不联网的单元/契约测试
docs/                  # 添加发行版 / 发行版说明
```

## 设计要点

- **统一 rootfs**：`podman` 已移入各发行版 base 包列表；不再有 `INFRA=base|yunshu`
  的包列表、overlay 或 service 差异；
- **YunShu 由 img 阶段部署**：`/etc/yunshu/*`、service 定义、`/usr/local/bin/yunshu`
  管理命令、容器镜像归档均由 `nanopi-r3s-img` 写入镜像（service 默认不 enable）；
  详见 [docs/yunshu.md](docs/yunshu.md) 与 `../docs/nanopi_r3s_yunshu_unified_rootfs.md`；
- **dnsmasq 动态分流**：`mode/base/dnsmasq.conf` 固定引用
  `servers-file=/etc/yunshu/dnsmasq.d/servers.conf`，默认空文件，运行期由
  `yunshu enable/disable` 写入并 SIGHUP 生效（无需重启 dnsmasq）；
- **nftables**：统一使用带 SYN flood 规则的 `mode/base/nftables.d/90-forward.nft`；
- **固件**：所有发行版统一从 `files/firmware/rtl_nic/rtl8168h-2.fw` 安装未压缩固件
  （R3S LAN RTL8111H 需要；当前内核未开启 `CONFIG_FW_LOADER_COMPRESS`），并在各发行版
  `adapter_check` 中断言；
- **netavark**：容器网络固定 nftables 后端，匹配纯 nftables 内核；
- Tailscale（官方 + Headscale）由 sing-box 两个 `tailscale` endpoint 提供，Cloudflare
  Tunnel 由 sing-box `cf-in` inbound 承载，不安装独立 tailscaled/cloudflared；
- `adapter.sh` 仅覆盖发行版钩子；`ARTIFACT=image` 可绕过 rootfs 流水线（如 NixOS）；
- dry-run 不落盘，便于 CI 验证契约和包列表。

## CI / Release

`build-rootfs.yml`（仅 `workflow_dispatch`）：

```sh
gh workflow run build-rootfs.yml -f distro=alpine-rescue
gh workflow run build-rootfs.yml -f distro=all
```

- 矩阵仅按 `distro` 展开（`all | alpine | alpine-rescue | debian | void | gentoo |
  gentoo-musl | ubuntu | fedora | opensuse | chimera | armtix`）；
- `/publish` 汇总到同一个 GitHub Release：`rootfs-<YYYYMMDD>`；
- Asset：`<distro>-aarch64-rootfs.tar.xz`（如 `alpine-aarch64-rootfs.tar.xz`、
  `alpine-rescue-aarch64-rootfs.tar.xz`、`debian-aarch64-rootfs.tar.xz`）；
- 同一天多次触发会向同一 Release 覆盖/补充对应资产；任一组合失败则本次不发布。

## 文档

- 添加新发行版：[docs/adding-a-distro.md](docs/adding-a-distro.md)
- YunShu 说明：[docs/yunshu.md](docs/yunshu.md)
- 其他发行版笔记：`docs/armtix_arm64_openrc_rootfs.md`、`docs/gentoo_r3s_use.md`、
  `docs/nanopi_r3s_nixos_vpn.md`
