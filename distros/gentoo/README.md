# Gentoo 适配器

验证 stage3 + `ROOT=` emerge 路径，提供 glibc / musl 两个构建变体。

- `distros/gentoo`：glibc（stage3-arm64-openrc）
- `distros/gentoo-musl`：musl（stage3-arm64-musl-openrc），复用 gentoo 适配器与包列表
- 包管理：`emerge`（解压 stage3 后 `ROOT=` 安装到目标 rootfs）
- init：OpenRC
- 网络：netifrc（WAN DHCP + LAN 静态 + lan-mac）
- 产物：rootfs

## 状态

- [x] meta / package.list
- [x] stage3 bootstrap（glibc / musl，下载 / 解压 / portage make.conf、package.mask）
- [x] `package.use/` 按文件维护（base / fastfetch / curl / dnsmasq / nftables / … / kmod），bootstrap 时复制到 stage3
- [x] `ROOT= emerge` 安装 + 被真身遮住的 busybox 软链清理
- [x] OpenRC 服务启用 / check（带 runlevel）
- [x] 默认 `LANG=C.UTF-8`
- [x] inittab 串口 getty、syslog / crond / busybox-ntpd、cgroup v2、时区
- [x] nftables / rootfs-resize / lan-mac / modules-load
- [ ] 真实 CI 构建（待跑）

## USE 裁剪

`package.use/` 拆成多个文件维护，构建时复制到 stage3 的 `/etc/portage/package.use/`：

全局 `make.conf` 同时关闭 X/Wayland/GTK/Qt/dbus/pam/nls/蓝牙/音频/多语言文档等依赖。

包级裁剪（只保留 ebuild IUSE 中真实存在的 flag）：

- `05-buildtools`：`dev-lang/rust-bin -clippy -rustfmt`
- `10-fastfetch`：关闭 X / Wayland / DRM / Vulkan / OpenGL / VAAPI / chafa / imagemagick 等
- `15-core-libs`：`ncurses -cxx`、`gmp -cxx`、`libpcre2 -pcre16 -pcre32 -readline -bzip2 -zlib`、`libxml2/sqlite -readline`、`gptfdisk -ncurses`、`gnutls -cxx -idn -tls-heartbeat`
- `20-curl`：只保留 `ssl openssl curl_ssl_openssl http2`，关闭 ldap/kerberos/idn/ssh/http3/brotli/psl/zstd 等；`openssl -quic`
- `30-dnsmasq`：只保留 `dhcp`，关闭 dbus/dnssec/idn/lua/conntrack/tftp
- `40-nftables`：`json gmp readline -python -xtables -doc -debug -libedit -static-libs -test -verify-sig`（`json` 被 netavark 强制依赖；保留 nft CLI）
- `50-iproute2`：`-berkdb -iptables -atm -elf`
- `55-util-linux`：`-su -cramfs -hardlink -ncurses -readline -suid`（`logger` 保留）
- `60-openssh`：`-pam -security-key -kerberos -ldns`
- `90-bash`：`readline -plugins -net`
- `95-openrc`：`netifrc sysv-utils -audit -selinux`
- `96-e2fsprogs`：`-fuse -cron`
- `97-procps`：`kill`
- `98-kmod`：`tools zstd -lzma -zlib -pkcs7`（内核 MODULE_COMPRESS/MODULE_SIG 均未启用）
- `45-glib`：`-mime -introspection -elf -xattr`（去 `shared-mime-info`、libelf/elfutils 链路等）

`make.conf` 另外设置 `CPU_FLAGS_ARM="aes crc32 neon sha1 sha2"`（RK3566 实机支持）。

另通过阶段内 `package.provided` 跳过 `sys-fs/fuse-overlayfs`、
`app-alternatives/gpg` / `app-crypt/gnupg` / `app-crypt/pinentry`（保留 `gpgme` 库；
仅在使用 OpenPGP 镜像签名验证或 rootless podman 时需要加回）。

原始提案中的无效 flag（`nftables -cli`、`openssh -X/-ldap`、`fastfetch -glib/-gio/-xfce/...`、
`curl -rtmp/-samba`、`kmod -python`）已剔除，详见 `docs/gentoo_r3s_use.md`。

## 日志

busybox syslogd 写 **tmpfs `/run/messages`**（`-O /run/messages -s 1024`），重启即清空，
不写 SD 卡。`/var/log` 仍用于 `btmp`（失败登录记录）等少量文件。

系统内置 syslog 由 `adapter.sh` 写入 `/etc/init.d/syslog`，因此 `adapter_check` 会断言
`/run/messages`（历史上这里曾被 `sed` 改回 `/var/log/messages`，已移除）。

## libc 与预编译二进制

- `gentoo` → glibc stage3
- `gentoo-musl` → musl stage3（`GENTOO_CONFIG_DIR` 复用 `distros/gentoo` 的包列表/package.use）

`tailscale`、`cloudflared`、`sing-box` 都是静态链接的 Go 二进制，两种 libc 都可用；
`ccache` 使用官方 musl-static 版本。`base/gai.conf` 是 glibc 专用，musl 下会被忽略，
Cloudflare Tunnel 的 IPv4 选择由 sing-box `edge_ip_version: 4` 保证。

```sh
sudo INFRA=sing-box ./build.sh gentoo        # glibc
sudo INFRA=sing-box ./build.sh gentoo-musl   # musl
```

## 已知约束

- 暂只支持同架构构建（CI 用 aarch64 runner）
- 全部源码编译（不使用官方 binhost；GPG 信任链在构建 chroot 内不稳定）
- 首次构建需同步 stage3 + portage tree，耗时明显长于 Alpine/Void
- CI 下串行 emerge、关闭 sandbox，避免 ARM runner 的 PTY 配额问题
