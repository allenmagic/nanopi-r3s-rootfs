# Gentoo 适配器

第五个适配器，验证 stage3 + `ROOT=` emerge 路径。

- 包管理：`emerge`（默认下载 stage3-arm64-musl-openrc，解压后 `ROOT=` 安装到目标 rootfs）
- libc：**musl**（可用 `GENTOO_LIBC=glibc` 切回 glibc stage3）
- init：OpenRC
- 网络：netifrc（WAN DHCP + LAN 静态 + lan-mac）
- 产物：rootfs

## 状态

- [x] meta / package.list
- [x] stage3 bootstrap（musl / 下载 / 解压 / portage make.conf、package.mask）
- [x] `package.use/` 按文件维护（base / fastfetch / curl），bootstrap 时复制到 stage3
- [x] `ROOT= emerge` 安装 + 被真身遮住的 busybox 软链清理
- [x] OpenRC 服务启用 / check（带 runlevel）
- [x] inittab 串口 getty、syslog / crond / busybox-ntpd、cgroup v2、时区
- [x] nftables / rootfs-resize / lan-mac / modules-load
- [ ] 真实 CI 构建（待跑）

## USE 裁剪

`package.use/` 拆成多个文件维护，构建时复制到 stage3 的 `/etc/portage/package.use/`：

- `00-base`：busybox applet、systemd-utils 去掉 udev
- `10-fastfetch`：关闭 X / Wayland / DRM / Vulkan / OpenGL / VAAPI 等桌面与硬件探测依赖
- `20-curl`：只保留 `ssl openssl curl_ssl_openssl http2`；
  关闭 ldap / kerberos / idn / rtmp / ssh / http3 / brotli / psl / zstd 等可选特性

这样能减少无头路由器上不需要的动态库和编译时间。

## libc 与预编译二进制

默认 musl。`tailscale`、`cloudflared`、`sing-box` 都是静态链接的 Go 二进制，已验证不依赖 glibc；
`ccache` 使用官方 musl-static 版本。`base/gai.conf` 是 glibc 专用，musl 下会被忽略，
Cloudflare Tunnel 的 IPv4 选择由 sing-box `edge_ip_version: 4` 保证。

## 已知约束

- 暂只支持同架构构建（CI 用 aarch64 runner）
- 全部源码编译（不使用官方 binhost；GPG 信任链在构建 chroot 内不稳定）
- 首次构建需同步 stage3 + portage tree，耗时明显长于 Alpine/Void
- CI 下串行 emerge、关闭 sandbox，避免 ARM runner 的 PTY 配额问题
