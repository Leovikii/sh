#!/bin/bash
set -euo pipefail
export LC_ALL=C
export PATH=/usr/sbin:/usr/bin:/sbin:/bin

die() {
    echo "错误：$*" >&2
    exit 1
}

tcp_ports=(22 80 443 8443)
udp_ports=(443 8443)
if state=$(dpkg-query -W -f='${db:Status-Status}' ufw 2>/dev/null); then
    case "$state" in
        installed)
            echo "UFW 已安装，跳过安装和配置。"
            exit 0 ;;
        not-installed|config-files) ;;
        *) die "UFW 软件包状态异常（$state），请先检查 dpkg。" ;;
    esac
else
    [[ $? == 1 ]] || die "无法查询 UFW 安装状态。"
fi

(( EUID == 0 )) || die "请使用 root 权限运行。"
if [[ -n ${SSH_CONNECTION:-} ]]; then
    ssh_port=${SSH_CONNECTION##* }
    [[ " ${tcp_ports[*]} " == *" $ssh_port "* ]] ||
        die "当前 SSH 端口 $ssh_port 不在 TCP 放行列表中，请先将它加入 tcp_ports。"
fi
grep -q . /proc/net/if_inet6 ||
    die "未检测到 IPv6 地址，请先检查系统双栈配置。"

echo "正在安装 UFW…"
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y ufw

# UFW 在 IPV6=yes 时自动为两种地址族生成规则。
config=/etc/default/ufw
sed -i -E 's/^[[:space:]]*IPV6=.*/IPV6=yes/' "$config"
grep -qx 'IPV6=yes' "$config" || die "请检查 $config 中的 IPV6 配置。"

ufw default deny incoming
ufw default allow outgoing
for port in "${tcp_ports[@]}"; do
    ufw allow "$port/tcp"
done
for port in "${udp_ports[@]}"; do
    ufw allow "$port/udp"
done
ufw --force enable
ufw status verbose
