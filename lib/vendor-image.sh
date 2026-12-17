#!/bin/sh
# vendor-image.sh —— 构建期把容器镜像固化为归档打进 rootfs
#
# 为什么不在运行期 `podman pull`：
#   - 首启/重置后依赖运行时网络，registry 故障或断网时路由器起不来；
#   - 上游 tag 可能漂移，产物不可复现。
# 构建期按 digest 拉取并落盘为容器归档，首次启动 `podman load` 数秒完成，
# 之后 `podman run --pull=never` 保证完全离线。
#
# 归档格式：docker-archive（podman load 兼容性最好）。层会解包存放，归档
# 约 57 MiB，比镜像（压缩后约 25 MiB）大，最终 rootfs 打成 tar.xz 时再压缩；
# oci-archive 保留压缩层更小，但 podman load 兼容性以 docker-archive 最稳。
#
# 归档必须带镜像名：docker-archive 的目标写成
#   docker-archive:<path>:<repo>:<tag>
# 让它写进 manifest.json 的 RepoTags。否则 podman load 出来的镜像没有
# 名字，podman image exists "${YUNSHU_IMAGE}" 永假，--pull=never 首启失败。
#
# 存储位置 /usr/lib/yunshu（不放 /var/lib/yunshu）：
#   /var/lib/yunshu 会 bind 进容器，归档放这里会白白曝露给容器。
#
# 用法（由 vendor 阶段调用，不单独执行）：
#   vendor_image <ref> <dest-dir>
#     ref       docker:// 或裸镜像引用（ghcr.io/allenmagic/yunshu:arm64）
#     dest-dir  归档落盘目录（rootfs 内绝对路径，如 ${ROOTFS}/usr/lib/yunshu）

# 从引用中拆出仓库地址（去掉 :tag / @digest）
_img_repo() {
    _ir_ref_="$1"
    case "${_ir_ref_}" in
        *@*) _ir_ref_="${_ir_ref_%%@*}" ;;
    esac
    case "${_ir_ref_##*/}" in
        *:*) printf '%s\n' "${_ir_ref_%:*}" ;;
        *)   printf '%s\n' "${_ir_ref_}" ;;
    esac
}

# 从引用中取 tag（无 tag 视为 latest）
_img_tag() {
    case "$1" in
        *@*) printf 'latest\n'; return 0 ;;
    esac
    case "${1##*/}" in
        *:*) printf '%s\n' "${1##*:}" ;;
        *)   printf 'latest\n' ;;
    esac
}

# vendor_image <ref> <dest-dir>
vendor_image() {
    _vi_ref_="$1"
    _vi_dest_="$2"

    case "${_vi_ref_}" in
        docker://*) _vi_src_="${_vi_ref_}" ;;
        *)          _vi_src_="docker://${_vi_ref_}" ;;
    esac
    _vi_repo_="$(_img_repo "${_vi_ref_}")"
    _vi_tag_="$(_img_tag "${_vi_ref_}")"

    if is_dry_run; then
        log "[dry-run] vendor yunshu image ${_vi_ref_} -> ${_vi_dest_}/image.tar"
        log "[dry-run]   skopeo copy -> docker-archive:${_vi_dest_}/image.tar:${_vi_repo_}:${_vi_tag_}"
        return 0
    fi

    command -v skopeo >/dev/null 2>&1 || \
        die "缺少 skopeo（安装 skopeo；或设置 YUNSHU_VENDOR=0 跳过）"

    [ -d "${_vi_dest_}" ] || mkdir -p "${_vi_dest_}"

    _vi_tar_="${_vi_dest_}/image.tar"
    _vi_tmp_="${_vi_tar_}.tmp.$$"

    # 解析平台 manifest 的 digest：后续按 digest 拉取，保证可复现
    log "解析镜像 digest: ${_vi_ref_}"
    _vi_digest_=$(skopeo inspect --override-os linux --override-arch arm64 \
        --format '{{.Digest}}' "${_vi_src_}" 2>/dev/null || true)
    case "${_vi_digest_}" in
        sha256:*) : ;;
        *) die "无法解析镜像 digest（skopeo inspect 失败）: ${_vi_ref_}" ;;
    esac

    log "拉取镜像（digest=${_vi_digest_}）"
    # 目标带 <repo>:<tag>：写进 manifest.json 的 RepoTags，podman load 后
    # 镜像才有名字（详见文件头）。docker-archive 不接受 digest 作参考名，
    # 所以这里用 tag；固化的 digest 仍记录在 image.ref 里。
    if ! skopeo copy --retry-times 3 \
        "docker://${_vi_repo_}@${_vi_digest_}" \
        "docker-archive:${_vi_tmp_}:${_vi_repo_}:${_vi_tag_}" \
        > "${_vi_dest_}/.copy.log" 2>&1; then
        sed 's/^/  /' "${_vi_dest_}/.copy.log" >&2 || true
        rm -f "${_vi_tmp_}" "${_vi_dest_}/.copy.log"
        die "skopeo copy 失败: ${_vi_ref_}"
    fi
    rm -f "${_vi_dest_}/.copy.log"
    mv -f "${_vi_tmp_}" "${_vi_tar_}"

    [ -s "${_vi_tar_}" ] || die "镜像归档为空: ${_vi_tar_}"

    # image.ref：记录引用与 digest（check 阶段 / 排障用）
    {
        printf 'ref=%s\n' "${_vi_ref_}"
        printf 'tag=%s\n' "${_vi_tag_}"
        printf 'digest=%s\n' "${_vi_digest_}"
    } > "${_vi_dest_}/image.ref"

    # image.sha256：归档完整性（check 阶段校验）
    ( cd "${_vi_dest_}" && sha256sum image.tar > image.sha256 )
    chmod 0644 "${_vi_tar_}" "${_vi_dest_}/image.ref" "${_vi_dest_}/image.sha256"

    log "  镜像归档: ${_vi_tar_} ($(du -h "${_vi_tar_}" | cut -f1))"
    log "  引用: $(tr '\n' ' ' < "${_vi_dest_}/image.ref")"
}
