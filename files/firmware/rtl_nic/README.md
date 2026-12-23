# rtl_nic firmware

R3S 的 LAN 口（RTL8168h）需要 `rtl8168h-2.fw`。**所有发行版统一使用仓库内置的
未压缩固件**，原因：

- 内核未开启 `CONFIG_FW_LOADER_COMPRESS`，发行版包（如 Alpine/Chimera 的
  `linux-firmware-rtl_nic` / `firmware-linux-rtl_nic`）只提供 `.fw.zst`，运行时
  `r8169` 固件加载会失败；
- 避免构建期依赖 `git.kernel.org`（GitHub runner 上偶发不可达，曾导致 ubuntu
  构建失败）；
- 各发行版 `adapter_check` 统一断言 `/lib/firmware/rtl_nic/rtl8168h-2.fw`。

- 来源：<https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/rtl_nic/rtl8168h-2.fw>
- 版本：0.0.2
- SHA256：`0b4beab008e308f28296c13188ee23edfeff7d865e398a7ade170495c8cec7e6`
- 许可：见同目录 `LICENCE.rtlwifi-firmware.txt`（允许二进制原样再分发）

更新方式（核对版本/哈希后再替换）：

```sh
curl -fsSL https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/rtl_nic/rtl8168h-2.fw \
  -o files/firmware/rtl_nic/rtl8168h-2.fw
sha256sum files/firmware/rtl_nic/rtl8168h-2.fw
```

package.list 中用仓库相对路径引用：

```text
[fw@files/firmware/rtl_nic/rtl8168h-2.fw] rtl_nic/rtl8168h-2.fw
```