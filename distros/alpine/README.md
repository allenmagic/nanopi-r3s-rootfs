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

已钉版本：`DISTRO_SUITE=v3.24` + `ALPINE_MINIROOTFS_VERSION=3.24.4`。
apk 源仍是 `v3.24` 分支（会收到安全更新）；要完全位级可复现需要额外的包快照镜像。
