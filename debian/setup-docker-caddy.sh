#!/bin/bash
set -euo pipefail
export LC_ALL=C
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

components=(docker caddy)
declare -A results=([docker]="已安装，跳过" [caddy]="已安装，跳过")
docker_packages=()
caddy_packages=()
status=0

installed() {
    local state
    state=$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null) &&
        [[ $state == installed ]]
}

. /etc/os-release
trixie=false
if [[ $ID == debian && ${VERSION_ID:-} == 13 ]]; then
    trixie=true
fi

# 避免将 Debian 软件包与 Docker CE 或手动安装的引擎混用。
if installed docker-ce || installed docker-ce-cli || installed containerd.io ||
    installed docker-compose-plugin || installed docker-buildx-plugin ||
    { ! installed docker.io && command -v dockerd >/dev/null; }; then
    results[docker]="检测到外部 Docker 组件，跳过 APT 安装"
else
    installed docker.io || docker_packages+=(docker.io)
    if $trixie; then
        for package in docker-cli docker-compose docker-buildx; do
            installed "$package" || docker_packages+=("$package")
        done
    fi
fi
installed caddy || command -v caddy >/dev/null || caddy_packages+=(caddy)

install_missing() {
    local name=$1 package
    shift
    (( $# )) || return 0
    echo "正在安装 $*…"
    results[$name]="安装失败"
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-remove "$@" || return 1
    for package in "$@"; do
        installed "$package" || return 1
    done
    results[$name]="安装成功"
}

(( ${#docker_packages[@]} == 0 )) || results[docker]="缺少 ${docker_packages[*]}"
(( ${#caddy_packages[@]} == 0 )) || results[caddy]="未安装"

if (( ${#docker_packages[@]} + ${#caddy_packages[@]} )); then
    if (( EUID != 0 )); then
        echo "请使用 root 权限安装缺失的组件。" >&2
        status=1
    elif ! apt-get update; then
        echo "更新软件包索引失败，未执行安装。" >&2
        status=1
    else
        install_missing docker "${docker_packages[@]}" || status=1
        install_missing caddy "${caddy_packages[@]}" || status=1
    fi
fi

verify() {
    if ! "$@" >/dev/null 2>&1; then
        echo "验证失败：$*，请检查对应组件及软件源。" >&2
        verification_failed=true
    fi
}

if $trixie; then
    verification_failed=false
    verify dockerd --version
    verify docker --version
    verify docker compose version
    verify docker buildx version
    if $verification_failed; then
        results[docker]+="，命令验证失败"
        status=1
    fi
fi

echo "安装结果："
for name in "${components[@]}"; do
    service="无法查询"
    if [[ -d /run/systemd/system ]]; then
        service=$(systemctl is-active "$name.service" 2>/dev/null) || service=${service:-未知}
    fi
    printf '%s：%s（服务状态：%s）\n' "$name" "${results[$name]}" "$service"
done
exit "$status"
