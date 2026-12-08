# Debian 适配器

第二个适配器，验证 systemd + ifupdown 路径。

- 包管理：`apt`（mmdebstrap minbase + apt）
- init：systemd
- 网络：ifupdown
- 产物：rootfs
- 版本：`DISTRO_SUITE=trixie`（Debian 13，钉死）

## 状态

- [x] meta / package.list
- [x] dry-run
- [x] mmdebstrap bootstrap
- [x] systemd 服务启用 / check
- [ ] 真实 CI 构建（待跑）

## 与旧 Debian 实现的差异

- 复用 rootfs 的 package.list 解析、占位符/Secret 渲染、脚本安装、公共 check
- 服务启用通过 `lib/init/systemd.sh`（`systemctl --root`）
- 检查项按 rootfs 的 `check_*` 助手重写，保留 Alpine 对齐项
