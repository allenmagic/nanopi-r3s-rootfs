# Gentoo R3S USE 配置

## 实现位置

- 全局：`distros/gentoo/adapter.sh` 写入 stage3 的 `make.conf`
- 包级：`distros/gentoo/package.use/`，bootstrap 时复制到 stage3 的
  `/etc/portage/package.use/`
- `distros/gentoo-musl` 复用同一套 package.list / package.use

## make.conf（实际）

```bash
USE="${USE} -X -wayland -gtk -qt5 -qt6 -dbus -pam -nls -systemd -elogind -udev \
     -gnome -gnome-keyring -bluetooth -cups -alsa -pulseaudio -pipewire \
     -python -perl -doc -man -examples -debug -test -static-libs -verify-sig \
     ipv6 ssl ncurses unicode"
# 体积优化
COMMON_FLAGS="-Os -pipe -ffunction-sections -fdata-sections"
CFLAGS="${COMMON_FLAGS}"
CXXFLAGS="${COMMON_FLAGS}"
LDFLAGS="-Wl,--as-needed -Wl,--gc-sections"
# RK3566（Cortex-A55）：实机 /proc/cpuinfo Features
# fp asimd aes pmull sha1 sha2 crc32 atomics ...
CPU_FLAGS_ARM="aes crc32 neon sha1 sha2"
```

## package.use（实际）

```text
# 00-base
sys-apps/busybox syslog mdev make-symlinks
sys-apps/systemd-utils -udev

# 05-buildtools
dev-lang/rust-bin -clippy -rustfmt

# 10-fastfetch
app-misc/fastfetch -X -wayland -drm -vulkan -opengl -opencl -vaapi -vdpau -xcb -xrandr -dbus -gnome -efl -elf -imagemagick -chafa -lua -sqlite -test

# 15-core-libs
sys-libs/ncurses -cxx
dev-libs/gmp -cxx
dev-libs/libpcre2 -pcre16 -pcre32 -readline -bzip2 -zlib
dev-libs/libxml2 -readline
dev-db/sqlite -readline
sys-apps/gptfdisk -ncurses
net-libs/gnutls -cxx -idn -tls-heartbeat

# 20-curl
net-misc/curl ssl openssl curl_ssl_openssl http2 -adns -alt-svc -brotli -debug -ech -ftp -gnutls -gopher -hsts -http3 -httpsrr -idn -imap -kerberos -ldap -mbedtls -pop3 -psl -quic -rustls -sasl-scram -smtp -ssh -static-libs -test -telnet -tftp -websockets -zstd
dev-libs/openssl -quic

# 30-dnsmasq
net-dns/dnsmasq dhcp -dbus -dnssec -idn -lua -conntrack -tftp

# 40-nftables
net-firewall/nftables json gmp readline -python -xtables -doc -debug -libedit -static-libs -test -verify-sig

# 45-glib
dev-libs/glib -mime -introspection -elf -xattr

# 50-iproute2
sys-apps/iproute2 -berkdb -iptables -atm -elf

# 55-util-linux
sys-apps/util-linux -su -cramfs -hardlink -ncurses -readline -suid

# 60-openssh
net-misc/openssh -pam -security-key -kerberos -ldns

# 90-bash
app-shells/bash readline -plugins -net

# 95-openrc
sys-apps/openrc netifrc sysv-utils -audit -selinux

# 96-e2fsprogs
sys-fs/e2fsprogs -fuse -cron

# 97-procps
sys-process/procps kill

# 98-kmod
sys-apps/kmod tools zstd -lzma -zlib -pkcs7
```

## 与原提案的差异

所有保留的 flag 都已对照当前 Gentoo 树的 ebuild IUSE 校验（0 个无效项）。
以下提案 flag 被剔除：

| 包 | 剔除 flag | 原因 |
|---|---|---|
| nftables | `-cli` | IUSE 无此 flag；且构建必须保留 `nft` CLI |
| openssh | `-X`、`-ldap` | IUSE 无此 flag |
| fastfetch | `-glib -gio -xfce -rpm -ddcutil -elfutils -hwdata -pci -usb -pulseaudio -pipewire` | IUSE 无；`-elfutils` 应为 `-elf` |
| curl | `-rtmp`、`-samba` | IUSE 无 |
| kmod | `-python` | IUSE 无 |
| util-linux | 未在提案中 | 全局 `-pam` 与默认 `su` 冲突（REQUIRED_USE `su? ( pam )`），改为 `-su` |

`kmod -lzma -zlib -pkcs7` 是安全的：当前内核配置 `CONFIG_MODULE_COMPRESS` 和
`CONFIG_MODULE_SIG` 都未启用；保留 `zstd` 以便将来切换模块压缩时仍可用。

### nftables USE 说明（1.1.7）

`net-firewall/nftables` 实际 IUSE：
`debug doc +gmp json libedit python +readline static-libs test xtables`
（另含 eclass `verify-sig`）。当前配置：

`json gmp readline -python -xtables -doc -debug -libedit -static-libs -test -verify-sig`

- `json` **必须开启**：`app-containers/netavark` RDEPEND `net-firewall/nftables[json]`；
  写 `-json` 会被 emerge autounmask 自动改回并写入 package.use
- `doc`：关闭。关闭后不会拉 `app-text/asciidoc` / `docbook2X`，ebuild 仍安装源码包里的
  预生成 man 页；全局 make.conf 也已有 `-doc`
- `debug`、`libedit`、`static-libs`、`test`、`verify-sig`：均可关闭，默认也未启用；
  显式写出防止未来 profile/默认值变化；`libedit` 与 `readline` 互斥
- `+gmp`：保留。关闭会改用 nftables 内置 mini-gmp，但当前镜像里的
  `net-libs/gnutls` 硬依赖 `dev-libs/nettle[gmp]` 与 `dev-libs/gmp`，`gmp` 包仍会被安装；
  关闭反而把 mini-gmp 编进 nft 二进制，不省体积
- `+readline`：保留（`nft -i` 交互式行编辑/历史）；如需最小化可改为 `-readline`，
  `nft -f` 脚本执行不受影响，但 `sys-libs/readline` 仍被 bash/util-linux 等依赖

另外全局 `make.conf` 增加了 `-debug -test -static-libs -verify-sig`，避免这些构建期
/调试/签名下载类 USE 被 stage3 profile 或 ebuild 默认值意外开启。

体积优化使用 `COMMON_FLAGS="-Os -pipe -ffunction-sections -fdata-sections"` 与
`LDFLAGS="-Wl,--as-needed -Wl,--gc-sections"`。
`slim-rootfs.sh` 清理 `/var/lib/portage`、`/var/cache/edb`，并删除 `/var/db/pkg`
中的元数据文件（保留 category/pkg 目录骨架，供 fastfetch 统计已安装包数量）。

### 其他裁剪说明

- `dev-libs/glib -introspection -elf -xattr`：conmon 只用 GLib 核心库；关闭
  `introspection` 避免 gobject-introspection/typelibs 构建链，关闭 `elf` 去掉
  `virtual/libelf`（`dev-libs/elfutils`）及可能连带拉入的 `app-arch/libarchive`
  依赖链，关闭 `xattr` 去掉 GIO xattr
- `sys-apps/util-linux`：`-cramfs -hardlink -ncurses -readline -suid`；
  `logger` 必须保留（`network-watchdog`、`irq-tune` 调用 `logger`），`su` 已关闭
- `dev-libs/openssl -quic`：curl 已关闭 `http3/quic`；sing-box 的 QUIC 是 Go
  `quic-go` 实现（CGO disabled），不使用系统 OpenSSL QUIC
- `dev-libs/libpcre2 -pcre16 -pcre32 -readline -bzip2 -zlib`：只保留 8-bit/JIT/unicode
- `dev-libs/gmp -cxx`、`sys-libs/ncurses -cxx`：不需要 C++ 绑定
- `net-libs/gnutls -cxx -idn -tls-heartbeat`：不需要 C++/IDN/TLS heartbeat
- `dev-db/sqlite -readline`、`dev-libs/libxml2 -readline`：仅交互式 CLI 使用
- `sys-apps/gptfdisk -ncurses`：保留 `gdisk`/`sgdisk`/`fixparts`，仅去掉 `cgdisk`
- `app-shells/bash -net`：关闭 `/dev/tcp`、`/dev/udp`
- `dev-lang/rust-bin -clippy -rustfmt`：减少构建阶段 Rust 工具链体积与时间
  （不进最终 rootfs）
- `CPU_FLAGS_ARM="aes crc32 neon sha1 sha2"`：RK3566 实机确认支持硬件
  AES/PMULL/SHA1/SHA2/CRC32/ASIMD，启用 nettle/openssl 等汇编优化；无需修改内核配置


## 精简排除（package.provided / USE）

R3S 为 rootful podman + 内核 overlayfs，不需要以下被依赖链硬拉入的包：

| 包 | 原因 | 处理 |
|---|---|---|
| `sys-fs/fuse-overlayfs` | `app-containers/container-libs` 无条件 RDEPEND；rootful + 内核 `CONFIG_OVERLAY_FS=y` 使用 kernel overlay，不依赖 FUSE overlay | `package.provided` 跳过安装 |
| `app-alternatives/gpg` / `app-crypt/gnupg` / `app-crypt/pinentry` | `podman` 硬依赖 `app-crypt/gpgme`（保留 `libgpgme/libassuan/libgpg-error`）；gpg 后端只在 OpenPGP 镜像签名验证时调用，当前默认 policy 为 `insecureAcceptAnything`，ghcr/ccr 拉取未签名镜像不需要 gpg | `package.provided` 跳过安装 |
| `x11-misc/shared-mime-info` | 由 `conmon → dev-libs/glib` 的 `mime` USE 拉入，conmon 不需要 MIME 数据库 | `package.use/45-glib`: `dev-libs/glib -mime` |

> 若未来重新启用镜像签名策略（`signedBy`）或 rootless podman，需要把对应包加回
> （移除 `package.provided` 条目 / 打开 glib `mime`）。
