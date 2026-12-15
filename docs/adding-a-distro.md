# 添加一个发行版

本文是 `lib/run-distro.sh` 的适配器契约。新增发行版 = 一个 `meta.conf` + 一个 `package.list` + 按需覆盖 `adapter.sh` 的钩子。

## 1. meta.conf

`distros/<os>/meta.conf` 是可直接被 `sh` source 的 KEY=VALUE，避免引入 TOML 解析器。

```sh
DISTRO_NAME=ubuntu
DISTRO_SUITE=26.04
BOOTSTRAP=ubuntu-base        # 说明用途，具体实现在 adapter_bootstrap
PM=apt
INIT=systemd
NETWORK=networkd             # ifupdown | netifrc | dhcpcd | networkd | nm
ARTIFACT=rootfs              # rootfs | image
SUPPORT_LEVEL=experimental   # production | experimental
EOL=2031-04
```

必填：`DISTRO_NAME`、`BOOTSTRAP`、`PM`、`INIT`、`NETWORK`。
可选：`ARTIFACT`（默认 rootfs）、`SUPPORT_LEVEL`、`EOL`、`SERVICES_BASE`、`SERVICES_SINGBOX`。

## 2. package.list

沿用现有语法：

```
# ========== base ==========
[pm] bash
[fw@https://example.com/fw] rtl_nic/rtl8168h-2.fw
# [dl@]/[fw@] 也接受仓库相对路径（不访问外网），例如：
# [fw@files/firmware/rtl_nic/rtl8168h-2.fw] rtl_nic/rtl8168h-2.fw

# ========== base-net ==========
[pm] dnsmasq

# ========== cloudflared ==========
[dl@https://example.com/cloudflared] cloudflared

# ========== sing-box ==========
[dl@https://example.com/sing-box] sing-box

# ========== yunshu ==========
# 纯内核 Fake-IP 分流。依赖全在 base / base-net 段，本段通常为空 ——
# 但段头必须存在，pkglist_active_sections 的 yunshu 分支会选中它。
```

段：`base`、`base-net`、`cloudflared`、`sing-box`、`yunshu`、`landscape`。
`INFRA` 决定哪些段参与构建，`case` 首命中即停（逗号列表如 `landscape,yunshu` 只取第一个匹配）：

| `INFRA` | 生效的段 | 说明 |
| :--- | :--- | :--- |
| `base`（默认） | `base` `cloudflared` `base-net` | 独立 cloudflared |
| `sing-box` | `base` `sing-box` `base-net` | 内嵌 `cf-in` 接管隧道，不装独立 cloudflared |
| `yunshu` | `base` `base-net` `sing-box` `yunshu` | 本机 podman 运行 YunShu；Tailscale/Cloudflare 走 sing-box，不装独立进程 |
| `landscape` | `base` `landscape` | 自带 DNS/DHCP，必须跳过 `base-net` 否则 53 端口冲突 |

> `base-net` 被 `base` / `sing-box` / `yunshu` 选中。目前只有 alpine
> 的 `package.list` 拆出了这一段，其余发行版把 `dnsmasq` / `nftables` / `tailscale`
> 直接放在 `base` 里。新建发行版时若想拆段，记得同时改
> `pkglist_active_sections` 中对应的分支。

## 3. 钩子

流水线顺序：

```
bootstrap → prepare → packages → deploy → render → scripts → system →
network → services → secrets → check → pack
```

`prepare` 默认会注入 qemu（跨架构）、准备 resolv.conf，并 bind mount `/dev /proc /sys`。

钩子都有默认实现；发行版只在 `adapter.sh` 里覆盖需要的。

| 钩子 | 默认实现 | 常见覆盖场景 |
|------|----------|--------------|
| `adapter_bootstrap` | 报错（必须实现） | mmdebstrap / 导出容器 rootfs / 解包 OCI 层 / 下载 minirootfs |
| `adapter_prepare` | qemu + resolv.conf + /dev /proc /sys bind mount | 一般无需覆盖 |
| `adapter_install_packages` | `pkglist_install` | Gentoo `ROOT=` emerge、Nix 声明式 |
| `adapter_deploy_config` | 复制 `mode/base/` + 对应 `mode/<infra>/`（`sing-box` / `yunshu` / `l3`） | 一般无需覆盖 |
| `adapter_render_config` | `render_placeholders` | NixOS 构建期生成 |
| `adapter_install_scripts` | 安装 `scripts/*` 到 `/usr/local/bin` | 一般无需覆盖 |
| `adapter_setup_system` | 无（发行版差异大） | root 密码、SSH、hostname、串口 getty |
| `adapter_configure_network` | 报错（必须实现） | ifupdown / netifrc / dhcpcd / networkd / NM |
| `adapter_enable_services` | 按 `SERVICES_*` + init helper | OpenRC runlevel 不同时覆盖 |
| `adapter_inject_secrets` | 调用 `tools/inject-secrets.sh`（若有） | NixOS activation 期 |
| `adapter_check` | 公共检查 + 汇总 | 追加 SELinux/firewalld 等检查 |
| `adapter_pack` | `lib/slim-rootfs.sh`（`PACK=1`） | 整镜像目标 |
| `adapter_build_image` | 报错 | `ARTIFACT=image` 时使用 |

钩子可以调用 `in_root` 在目标 rootfs 内执行命令；dry-run 下只打印。

## 4. 哪些逻辑放 lib，哪些留 distro

**放 lib：**
- package.list 解析、`[dl@]/[fw@]` 下载
- 占位符替换、sing-box API Secret 生成
- 运行时脚本安装
- 公共 check 函数
- init 系统的启用/检查封装
- `mode/base/` 配置部署（按 `INIT` 选择 `mode/base/init/<init>`）

**留 distro：**
- bootstrap 命令、镜像源
- 包名
- 网络后端的具体配置
- SELinux / firewalld / NetworkManager 等默认栈处理
- 供应商配置目录（如 openSUSE 的 `/usr/etc`）与 unit 默认行为（如 dnsmasq `Type=dbus`）
- 发行版特有 check 项
- 生命周期、支持级别

**不要硬抽象：** 差异过大时整段覆盖钩子；`ARTIFACT=image` 允许完全绕过 rootfs 流水线。

## 5. 新增发行版的步骤

1. `mkdir distros/<os>`，写 `meta.conf` + `package.list`
2. `sh build.sh <os> --dry-run`，确认包列表和阶段正确
3. 实现 `adapter_bootstrap` + `adapter_configure_network` + `adapter_setup_system`
4. 用 `adapter_enable_services` / `adapter_check` 补齐服务与检查
5. 真实构建：`sudo ./build.sh <os>`，再跑启动/回归
6. 在 meta 里标 `SUPPORT_LEVEL` / `EOL`

## 6. 整镜像目标（NixOS 等）

`meta.conf` 设置 `ARTIFACT=image`，实现：

```sh
adapter_build_image() {
    nix build .#routerImage
    cp result/sd-image/*.img.gz "$OUTPUT"
}
```

流水线会直接调用它并退出，不执行 rootfs 阶段。CI/img 仓库需要按 `ARTIFACT` 区分产物。

## 7. 测试

- `tests/test_pkglist.sh`：包列表解析（含「每个 distro 必须有 yunshu 段」的守卫）
- `tests/test_render.sh`：占位符与 API Secret
- `tests/test_meta.sh`：meta 字段
- `tests/test_pipeline.sh`：dry-run 阶段顺序
- `tests/test_services.sh`：`infra_is_*` 判定与服务列表裁剪
- `tests/test_ruleset.sh`：sing-box 规则资产
- `tests/test_vpndomains.sh`：`gen-vpn-domains` 的归一化与幂等
- 新发行版至少保证 `sh build.sh <os> --dry-run` 通过
