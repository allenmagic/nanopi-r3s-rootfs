#!/bin/sh
# yunshu dinit 启动脚本：启动容器并等待 tun0 就绪
# （对应 systemd ExecStart + ExecStartPost，最多等 60s；超时不视为启动失败）
[ -f /etc/yunshu/yunshu.env ] && . /etc/yunshu/yunshu.env
VPN_IFACE="${VPN_IFACE:-tun0}"

/etc/yunshu/run-container.sh start || exit 1

_i_=0
while [ "${_i_}" -lt 60 ]; do
    ip link show "${VPN_IFACE}" >/dev/null 2>&1 && exit 0
    sleep 1
    _i_=$((_i_ + 1))
done
exit 0
