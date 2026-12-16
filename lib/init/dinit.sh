#!/bin/sh
# init/dinit.sh
#
# dinit（Chimera Linux）服务启用 = 在 /etc/dinit.d/boot.d/ 建符号链接。
# boot 服务通过 waits-for.d: /etc/dinit.d/boot.d 拉起所有链接项。
# 模板服务名形如 svc@arg，服务描述文件名是去掉 @arg 的部分：
#   /etc/dinit.d/boot.d/agetty-service@ttyS2 -> /usr/lib/dinit.d/agetty-service

init_enable() {
    _svc_="$1"
    if is_dry_run; then
        log "[dry-run] dinit enable ${_svc_}"
        return 0
    fi
    # 模板服务：svc@arg -> 服务描述文件名 svc
    _file_="${_svc_%@*}"
    _target_=""
    for _d_ in /etc/dinit.d /usr/lib/dinit.d /usr/local/lib/dinit.d; do
        if [ -f "${ROOTFS}${_d_}/${_file_}" ]; then
            _target_="${_d_}/${_file_}"
            break
        fi
    done
    if [ -z "${_target_}" ]; then
        warn "dinit 服务不存在: ${_svc_}（未找到 ${_file_}）"
        return 0
    fi
    mkdir -p "${ROOTFS}/etc/dinit.d/boot.d"
    rm -f "${ROOTFS}/etc/dinit.d/boot.d/${_svc_}"
    ln -s "${_target_}" "${ROOTFS}/etc/dinit.d/boot.d/${_svc_}"
}

init_is_enabled() {
    _svc_="$1"
    # 链接目标可能是 /usr/lib/dinit.d/...（宿主机不存在），只能用 -L 判定
    [ -L "${ROOTFS}/etc/dinit.d/boot.d/${_svc_}" ]
}
