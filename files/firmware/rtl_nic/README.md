# rtl_nic firmware

R3S 的 LAN 口（RTL8168h）需要 `rtl8168h-2.fw`。部分发行版没有拆分出
`linux-firmware-rtl_nic` 包，因此固件随仓库内置，避免构建期依赖
`git.kernel.org`（GitHub runner 上偶发不可达，曾导致 ubuntu 构建失败）。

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