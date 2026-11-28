# Ubuntu LTS 适配器

- 版本：`26.04 LTS`（resolute）
- 包管理：`apt`（mmdebstrap minbase + apt）
- init：systemd
- 网络：ifupdown
- 产物：rootfs
- 镜像源：arm64 用 `ports.ubuntu.com/ubuntu-ports`，组件 `main,universe`

## 精简策略

基于 `mmdebstrap --variant=minbase` + 显式包列表，**不安装**：

- snapd / snap-confine（不使用 snap）
- cloud-init
- netplan.io / networkd-dispatcher
- ubuntu-advantage-tools
- ubuntu-minimal / ubuntu-standard 等元包
- fastfetch 等非必要工具

构建检查里会强制确认 `snapd / cloud-init / netplan.io / ubuntu-advantage-tools` 不存在。

## 状态

- [x] meta / package.list
- [x] mmdebstrap bootstrap（Ubuntu ports 源 + ubuntu keyring）
- [x] systemd 服务启用 / check
- [x] 串口 getty、journald volatile、nftables、ifupdown
- [ ] 真实 CI 构建（待跑）

## 已知约束

- 只支持同架构构建（CI 用 aarch64 runner）
- 不使用 netplan，采用 ifupdown
- Ubuntu 26.04 的 aarch64 包来自 ports.ubuntu.com
- `podman-compose` 来自 universe，已确认 26.04 可用
