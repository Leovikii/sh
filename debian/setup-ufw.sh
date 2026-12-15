#!/bin/bash
set -euo pipefail
export LC_ALL=C
export PATH=/usr/sbin:/usr/bin:/sbin:/bin

die() {
    echo "错误：$*" >&2
    exit 1
}

tcp_ports=(80 443 8443)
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

detect_ssh_ports() {
    local listeners sockets=""
    listeners=$(ss -H -ltnp) || die "无法读取 TCP 监听端口，请检查 iproute2。"
    # 使用套接字激活时，监听进程可能只有 systemd。
    if [[ -d /run/systemd/system ]]; then
        sockets=$(systemctl list-sockets --no-legend --no-pager --full) ||
            die "无法检查 systemd 的 SSH 监听端口。"
    fi
    ssh_ports=$(awk '
        function emit_port(addr) {
            if (sub(/^.*:/, "", addr) && addr ~ /^[0-9]+$/ && addr+0 > 0 && addr+0 <= 65535)
                print addr
        }
        $1 == "LISTEN" && /\("sshd",/ { emit_port($4) }
        $2 ~ /^sshd?[.]socket$/ { emit_port($1) }
    ' <<< "$listeners"$'\n'"$sockets" | sort -nu) || die "解析 SSH 端口失败。"
    [[ -n $ssh_ports ]] || die "未检测到 SSH 监听端口，请检查 ssh.service 或 ssh.socket。"
}

detect_ssh_ports
grep -q . /proc/net/if_inet6 ||
    die "未检测到 IPv6 地址，请先检查系统双栈配置。"

echo "正在安装 UFW…"
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y ufw

# UFW 在 IPV6=yes 时自动为两种地址族生成规则。
config=/etc/default/ufw
sed -i -E 's/^[[:space:]]*IPV6=.*/IPV6=yes/' "$config"
grep -qx 'IPV6=yes' "$config" || die "请检查 $config 中的 IPV6 配置。"

# 安装期间监听端口可能变化，启用前再次确认。
detect_ssh_ports
echo "检测到 SSH TCP 端口：${ssh_ports//$'\n'/, }"
while read -r port; do
    [[ " ${tcp_ports[*]} " == *" $port "* ]] || tcp_ports+=("$port")
done <<< "$ssh_ports"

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
