# Gentoo 适配器

第五个适配器，验证 stage3 + `ROOT=` emerge 路径。

- 包管理：`emerge`（下载 stage3-arm64-openrc，解压后 `ROOT=` 安装到目标 rootfs）
- init：OpenRC
- 网络：netifrc（WAN DHCP + LAN 静态 + lan-mac）
- 产物：rootfs

## 状态

- [x] meta / package.list
- [x] stage3 bootstrap（下载 / 解压 / portage make.conf、package.mask、package.use）
- [x] `ROOT= emerge` 安装 + 被真身遮住的 busybox 软链清理
- [x] OpenRC 服务启用 / check（带 runlevel）
- [x] inittab 串口 getty、syslog / crond / busybox-ntpd、cgroup v2、时区
- [x] nftables / rootfs-resize / lan-mac / modules-load
- [ ] 真实 CI 构建（待跑）

## 已知约束

- 暂只支持同架构构建（CI 用 aarch64 runner）
- 全部源码编译（不使用官方 binhost；GPG 信任链在构建 chroot 内不稳定）
- 首次构建需同步 stage3 + portage tree，耗时明显长于 Alpine/Void
- CI 下串行 emerge、关闭 sandbox，避免 ARM runner 的 PTY 配额问题
