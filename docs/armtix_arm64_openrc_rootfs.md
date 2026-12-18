# 基于 ARMtix 与 pacstrap 构建极简 ARM64 + OpenRC Rootfs 指南

本文档记录了在 Linux 宿主机（以 **aarch64 Ubuntu** 原生环境为例）上，使用 `pacstrap` 和 **ARMtix**（Artix Linux 的 ARM64 移植版）软件源，从零构建无 `systemd`、基于 `OpenRC` 的极简 Arch 系 `arm64` 根文件系统（rootfs）的完整思路与步骤。

---

## 1. 核心构建思路

1. **采用 ARMtix 完整底层源**：ARMtix 提供去除了 `systemd` 依赖的 `system`、`world`、`galaxy` 仓库，原生支持 OpenRC 服务管理生态，避免在 Arch Linux ARM 上手动魔改 init 带来的依赖冲突。
2. **原生 `pacstrap` 引导**：在 `aarch64` 宿主机上构建目标 `aarch64` rootfs，无需 `qemu-user-static` 模拟层，可直接原生 `arch-chroot` 执行配置，速度快且稳定。
3. **前置体积裁剪（`NoExtract`）**：在 `pacstrap` 解包阶段通过 `pacman.conf` 的 `NoExtract` 规则，直接跳过安装 `man` 手册、`doc` 文档、`info`、头文件及多余的多语言 `locale` 文件，从源头减少体积。
4. **按需选包 + 后置清理**：可根据需求决定是否跳过 `base` 元包，并在打包前彻底清理 `pacman` 软件包缓存与冗余数据库。

---

## 2. 宿主机环境准备

在 `aarch64` Ubuntu 宿主机上安装 `pacman` 与 `arch-install-scripts`（包含 `pacstrap` 和 `arch-chroot`）：

```bash
sudo apt update
sudo apt install -y pacman-package-manager arch-install-scripts
```

> **提示：**
> * 如果使用较老的 Ubuntu LTS 导致自带 `pacman` 不支持 `.pkg.tar.zst` 解压，建议使用 ARM64 Arch 容器（Docker/Podman）作为构建环境。
> * 如果在 **x86_64 宿主机** 上交叉构建，需额外安装 `qemu-user-static` 和 `binfmt-support` 以便执行 `arch-chroot`。

---

## 3. 编写 `pacman-armtix.conf`（含体积裁剪规则）

创建工作目录并编写专用的 `pacman` 配置文件。由于 ARMtix 仓库目前未启用 GPG 签名，需设置 `SigLevel = Never`。

**核心体积优化配置位于 `[options]` 中的 `NoExtract` 字段**：

```bash
mkdir -p ~/armtix-build/rootfs
cd ~/armtix-build

cat << 'EOF' > pacman-armtix.conf
[options]
HoldPkg           = pacman glibc
Architecture      = aarch64
CheckSpace
SigLevel          = Never
ParallelDownloads = 5

# === 体积裁剪：解包阶段直接过滤无用文件 ===
# 1. 排除文档、man 手册、info 页面、gtk-doc 及 C/C++ 头文件
NoExtract = usr/share/man/* usr/share/doc/* usr/share/info/* usr/share/gtk-doc/*
NoExtract = usr/include/*

# 2. 仅保留英文和 C locale，排除其余全球多语言翻译文件与字符集映射
NoExtract = usr/share/locale/* !usr/share/locale/en_US/* !usr/share/locale/C/*
NoExtract = usr/share/i18n/charmaps/* !usr/share/i18n/charmaps/UTF-8.gz
NoExtract = usr/share/i18n/locales/* !usr/share/i18n/locales/en_US !usr/share/i18n/locales/C

# === ARMtix 官方软件源 ===
[system]
SigLevel = Never
Server = https://repo.armtixlinux.org/$repo/os/$arch

[world]
SigLevel = Never
Server = https://repo.armtixlinux.org/$repo/os/$arch

[galaxy]
SigLevel = Never
Server = https://repo.armtixlinux.org/$repo/os/$arch
EOF
```

**验证网络与仓库可用性：**
```bash
curl -I https://repo.armtixlinux.org/system/os/aarch64/system.db
# 应返回 HTTP 200
```

---

## 4. 使用 `pacstrap` 拉取最小根文件系统

使用 `-C` 指定自定义配置，`-M` 跳过复制宿主机 mirrorlist，`-G` 跳过复制宿主机密钥环。

### 方案 A：标准极简（包含 `base` + OpenRC + 基础网络/SSH）
适合需要完整基础工具链和后续通过 `pacman` 管理软件的场景：

```bash
sudo pacstrap -C ./pacman-armtix.conf -M -G ./rootfs \
  base openrc dhcpcd-openrc openssh-openrc
```

### 方案 B：极限裁剪（绕过 `base` 元包）
适合对体积敏感的无头/嵌入式设备，仅拉取最核心的运行时与 OpenRC：

```bash
sudo pacstrap -C ./pacman-armtix.conf -M -G ./rootfs \
  filesystem glibc bash coreutils util-linux iproute2 \
  openrc dhcpcd-openrc openssh-openrc
```
*(如需在目标设备上保留包管理功能，额外追加 `pacman` 即可。)*

**验证构建结果：**
```bash
ls ./rootfs/sbin/init                  # 应存在（指向 OpenRC init）
ls ./rootfs/usr/lib/systemd/systemd    # 应提示 No such file or directory
du -sh ./rootfs/usr/share/man ./rootfs/usr/share/doc ./rootfs/usr/share/locale
```

---

## 5. `arch-chroot` 离线初始化配置

将配置文件写入目标系统，并进入 `arch-chroot` 完成主机名、root 密码以及 OpenRC 开机服务配置：

```bash
# 将定制的 pacman.conf（含 NoExtract 规则）复制到目标系统，确保后续升级也持续过滤文档
sudo cp ./pacman-armtix.conf ./rootfs/etc/pacman.conf

# 基础系统配置与服务启用
sudo arch-chroot ./rootfs /bin/bash -c "
  echo 'armtix-minimal' > /etc/hostname
  passwd -d root
  rc-update add dhcpcd default
  rc-update add sshd default
"
```

### 无头设备串口登录配置（可选）
对于没有显示器的 ARM64 开发板/路由器，建议编辑 `./rootfs/etc/inittab`，取消对应串口终端（如 `ttyS0`、`ttyAMA0` 或 `ttyFIQ0`）的注释，例如：

```text
s0:12345:respawn:/sbin/agetty --noclear 115200 ttyS0 vt100
```

**验证服务自启：**
```bash
ls -l ./rootfs/etc/runlevels/default/
# 应能看到 dhcpcd 和 sshd 的软链接
```

---

## 6. 构建后深度清理与打包

### 1. 清理缓存与临时文件
在打包前清除 `pacman` 下载的软件包缓存。如果目标系统不需要离线查询软件仓库列表，也可以一并清理同步数据库（下次运行 `pacman -Sy` 时会自动重建）：

```bash
# 必选：清理已下载的 .pkg.tar.zst 缓存
sudo rm -rf ./rootfs/var/cache/pacman/pkg/*

# 可选：清理同步数据库与日志（进一步节省数 MB 空间）
sudo rm -rf ./rootfs/var/lib/pacman/sync/*
sudo rm -rf ./rootfs/var/log/*
```

### 2. 检查最终体积与打包
使用 `--numeric-owner` 保留文件原始 UID/GID，避免在不同宿主机解压时权限错乱：

```bash
# 查看未压缩体积
sudo du -sh ./rootfs

# 打包为 tar.gz
sudo tar --numeric-owner -C ./rootfs -cpf armtix-aarch64-openrc-minimal.tar.gz .

# 查看压缩包大小
ls -lh armtix-aarch64-openrc-minimal.tar.gz
```

---

## 7. 关键注意事项

1. **切勿混用 Arch Linux ARM 的 `[core]` 源**：ARMtix 的 `[system]` 仓库已经提供了无 `systemd` 依赖的底层核心包。混用 ALARM 的 `[core]` 会导致 `libsystemd` 与 OpenRC/底层库发生严重冲突。
2. **关于 `NoExtract` 的持久性**：因为第 5 步已将带有 `NoExtract` 的 `pacman.conf` 复制到了目标系统的 `/etc/pacman.conf`，后续在目标设备上使用 `pacman -Syu` 更新或安装新软件时，依然会自动过滤 `man`/`doc`/`locale` 文件。
3. **无法直接用 `musl` 替换 `glibc`**：ARMtix 仓库的所有预编译二进制包均链接自 `glibc`，不可直接替换为 `musl`。若强需求 `musl` + OpenRC，建议直接采用 Alpine Linux (`apk.static`) 构建。