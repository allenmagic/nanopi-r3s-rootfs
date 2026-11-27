# Alpine 适配器

第一个适配器，用于验证流水线契约。

- 包管理：`apk`
- init：OpenRC
- 网络：ifupdown（`/etc/network/interfaces`）
- 产物：rootfs

## 状态

- [x] package.list 解析 / 段选择
- [x] dry-run：`./build.sh alpine --dry-run`
- [x] bootstrap（下载 minirootfs，真实构建路径已实现）
- [x] hostname / root 密码 / SSH / 串口 / interfaces
- [ ] 真实构建在 ARM 环境跑通（需要 root + binfmt/qemu）
- [ ] check.sh 对齐完整路由栈

`DISTRO_SUITE=latest-stable` 与旧仓库一致；需要可复现时改成具体版本（如 `v3.22`）。
