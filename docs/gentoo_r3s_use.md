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
     -python -perl -doc -man -examples ipv6 ssl ncurses unicode"
```

## package.use（实际）

```text
# 00-base
sys-apps/busybox syslog mdev make-symlinks
sys-apps/systemd-utils -udev

# 10-fastfetch
app-misc/fastfetch -X -wayland -drm -vulkan -opengl -opencl -vaapi -vdpau -xcb -xrandr -dbus -gnome -efl -elf -imagemagick -chafa -lua -sqlite -test

# 20-curl
net-misc/curl ssl openssl curl_ssl_openssl http2 -adns -alt-svc -brotli -debug -ech -ftp -gnutls -gopher -hsts -http3 -httpsrr -idn -imap -kerberos -ldap -mbedtls -pop3 -psl -quic -rustls -sasl-scram -smtp -ssh -static-libs -test -telnet -tftp -websockets -zstd

# 30-dnsmasq
net-dns/dnsmasq dhcp -dbus -dnssec -idn -lua -conntrack -tftp

# 40-nftables
net-firewall/nftables -python -json -xtables

# 50-iproute2
sys-apps/iproute2 -berkdb -iptables -atm -elf

# 55-util-linux
sys-apps/util-linux -su

# 60-openssh
net-misc/openssh -pam -security-key -kerberos -ldns

# 70-rsync
net-misc/rsync -acl -xattr -lz4 -zstd -xxhash -iconv

# 80-nano
app-editors/nano -magic -spell -justify

# 90-bash
app-shells/bash readline -plugins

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
| btop | `-gpu` | btop 只有 `test` flag |
| curl | `-rtmp`、`-samba` | IUSE 无 |
| kmod | `-python` | IUSE 无 |
| util-linux | 未在提案中 | 全局 `-pam` 与默认 `su` 冲突（REQUIRED_USE `su? ( pam )`），改为 `-su` |

`kmod -lzma -zlib -pkcs7` 是安全的：当前内核配置 `CONFIG_MODULE_COMPRESS` 和
`CONFIG_MODULE_SIG` 都未启用；保留 `zstd` 以便将来切换模块压缩时仍可用。
