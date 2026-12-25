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

die() {
    echo "错误：$*" >&2
    exit 1
}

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

# 读取 UFW 保存的规则，未启用时也能区分 IPv4 和 IPv6。
missing_rules() {
    local network=$1 file=$2
    awk -v net="$network" -v wanted="${rules[*]}" '
        function covers(list, port, ranges, m, j, r) {
            if (list == "any") return 1
            m = split(list, ranges, ",")
            for (j = 1; j <= m; j++) {
                split(ranges[j], r, ":")
                if (port == r[1] || (r[2] && port >= r[1] && port <= r[2])) return 1
            }
            return 0
        }
        BEGIN { n = split(wanted, ports, " ") }
        /^### tuple ### / && $7 == net && $8 == "any" && $9 == net &&
        ($10 == "in" || $12 == "in") {
            for (i = 1; i <= n; i++) {
                split(ports[i], p, "/")
                if (seen[i] || ($5 != "any" && $5 != p[2])) continue
                if (!covers($6, p[1]+0)) continue
                if ($4 !~ /^allow(_log|_log-all)?$/) {
                    print "UFW 规则冲突：" net " " ports[i] " " $4 > "/dev/stderr"
                    exit 1
                }
                seen[i] = 1
            }
        }
        END { for (i = 1; i <= n; i++) if (!seen[i]) print ports[i] }
    ' "$file"
}

tcp_ports=(80 443 8443)
udp_ports=(443 8443)
ufw_packages=(ufw)
if state=$(dpkg-query -W -f='${db:Status-Status}' ufw 2>/dev/null); then
    case "$state" in
        installed) ufw_packages=() ;;
        not-installed|config-files) ;;
        *) die "UFW 软件包状态异常（$state），请先检查 dpkg。" ;;
    esac
else
    [[ $? == 1 ]] || die "无法查询 UFW 安装状态。"
fi

(( EUID == 0 )) || die "请使用 root 权限运行。"
detect_ssh_ports
grep -q . /proc/net/if_inet6 ||
    die "未检测到 IPv6 地址，请先检查系统双栈配置。"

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

if (( ${#docker_packages[@]} + ${#caddy_packages[@]} + ${#ufw_packages[@]} )); then
    if ! apt-get update; then
        echo "更新软件包索引失败，未执行安装。" >&2
        status=1
    else
        install_missing ufw "${ufw_packages[@]}" || status=1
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

installed ufw || die "UFW 未安装，无法配置。"
detect_ssh_ports
echo "检测到 SSH TCP 端口：${ssh_ports//$'\n'/, }"
rules=()
while read -r port; do
    [[ " ${tcp_ports[*]} " == *" $port "* ]] || rules+=("$port/tcp")
done <<< "$ssh_ports"
for port in "${tcp_ports[@]}"; do rules+=("$port/tcp"); done
for port in "${udp_ports[@]}"; do rules+=("$port/udp"); done

check_ufw() {
    v4=$(missing_rules 0.0.0.0/0 /etc/ufw/user.rules)
    v6=$(missing_rules ::/0 /etc/ufw/user6.rules)
    current=$(ufw status verbose)
}

ufw_complete() {
    [[ $current == "Status: active"* && -z $v4$v6 &&
       $current == *"Default: deny (incoming), allow (outgoing)"* ]]
}

check_ufw
config=/etc/default/ufw
reload=false
if ! grep -qx 'IPV6=yes' "$config"; then
    sed -i -E 's/^[[:space:]]*IPV6=.*/IPV6=yes/' "$config"
    grep -qx 'IPV6=yes' "$config" || die "请检查 $config 中的 IPV6 配置。"
    reload=true
elif ufw_complete; then
    echo "UFW 已启用，默认策略和双栈放行规则已完整，跳过配置。"
    exit "$status"
fi

allow_missing() {
    local network=$1 rule
    while read -r rule; do
        [[ -n $rule ]] || continue
        ufw allow from "$network" to any port "${rule%/*}" proto "${rule#*/}"
    done <<< "$2"
}
allow_missing 0.0.0.0/0 "$v4"
allow_missing ::/0 "$v6"

grep -qx 'DEFAULT_INPUT_POLICY="DROP"' "$config" || ufw default deny incoming
grep -qx 'DEFAULT_OUTPUT_POLICY="ACCEPT"' "$config" || ufw default allow outgoing
if [[ $current == "Status: inactive"* ]]; then
    ufw --force enable
elif $reload; then
    ufw reload
fi
check_ufw
echo "$current"
ufw_complete || die "UFW 未启用或预设配置仍不完整。"
exit "$status"
