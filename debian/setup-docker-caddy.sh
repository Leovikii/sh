#!/bin/bash
set -euo pipefail
export LC_ALL=C
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

components=(docker caddy)
declare -A packages=([docker]=docker.io [caddy]=caddy)
declare -A results
missing=()
status=0

installed() {
    local state
    state=$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null) &&
        [[ $state == installed ]]
}

present() {
    case "$1" in
        docker) installed docker.io || installed docker-ce || command -v dockerd >/dev/null ;;
        caddy)  installed caddy || command -v caddy >/dev/null ;;
    esac
}

for name in "${components[@]}"; do
    if present "$name"; then
        results[$name]="已安装，跳过"
    else
        missing+=("$name")
        results[$name]="未安装"
    fi
    echo "$name：${results[$name]}"
done

if (( ${#missing[@]} )); then
    if (( EUID != 0 )); then
        echo "请使用 root 权限安装缺失的组件。" >&2
        status=1
    elif ! apt-get update; then
        echo "更新软件包索引失败，未执行安装。" >&2
        status=1
    else
        for name in "${missing[@]}"; do
            package=${packages[$name]}
            echo "正在安装 $package…"
            if DEBIAN_FRONTEND=noninteractive apt-get install -y --no-remove "$package" &&
                installed "$package"; then
                results[$name]="安装成功"
            else
                results[$name]="安装失败"
                status=1
            fi
        done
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
