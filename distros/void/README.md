# Void Linux 适配器

- 包管理：`xbps`（xbps-static 引导 base-minimal）
- init：runit
- 网络：dhcpcd（LAN 静态 + lan-mac）
- 产物：rootfs

## 状态

- [x] meta / package.list
- [x] xbps-static bootstrap
- [x] runit 服务启用 / check
- [x] rsyslog / nftables.conf / rootfs-resize / modules-load shim
- [ ] 真实 CI 构建（待跑）

## 已知约束

- 暂只支持同架构构建（CI 用 aarch64 runner）
- rsyslog 写 tmpfs `/run/messages`，重启即清空（与旧 Void 实现一致，也是全仓库统一的日志策略）
- `modules-load` 由 `scripts/modules-load.sh` 补齐（Void kmod 不含）
