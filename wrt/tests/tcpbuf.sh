#!/bin/sh
set -eu

script=$(dirname "$0")/../tcpbuf.sh
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
sed -e 's|/etc/|./etc/|g; s|/proc/|./proc/|g; s|/var/run/|./|g' \
    -e 's/$(uname -r)/${TEST_KERNEL:-6.12.0}/' "$script" > "$dir/run.sh"
cd "$dir"
mkdir -p etc/sysctl.d proc/self proc/sys/net/ipv4
touch etc/openwrt_release
echo 'Uid: 0 0 0 0' > proc/self/status
echo 'MemTotal: 2097152 kB' > proc/meminfo
proc=proc/sys/net/ipv4/tcp_rmem
auto=proc/sys/net/ipv4/tcp_moderate_rcvbuf
printf 1 > "$auto"
config=etc/sysctl.d/99-tcpbuf.conf
old='8192 262144 6291456'
echo "$old" > "$proc"

run_menu() {
    printf '%b' "$1" | sh run.sh > output
}

run_menu '\n'
grep -Fxq "当前值  $old" output
grep -Fxq '目标值  8192 262144 33554432' output
grep -q '备份并应用' output
if grep -Eq '请选择|注意' output; then exit 1; fi
[ ! -e "$config" ] && [ "$(cat "$proc")" = "$old" ] || exit 1
run_menu 'y\n'
grep -q '已应用' output
run_menu '0\n'
grep -Fxq "备份值  $old" output
grep -Fxq '状态    已生效' output
grep -Fxq '1. 回滚到备份值' output
grep -Fxq '0. 退出' output
if grep -q '备份并应用' output; then exit 1; fi
[ "$(cat "$proc")" = '8192 262144 33554432' ]
grep -Fxq "# original $old" "$config"
echo '8192 262144 67108864' > "$proc"
run_menu '0\n'
grep -q '当前值与配置不一致' output
[ "$(cat "$proc")" = '8192 262144 67108864' ]
run_menu '2\ny\n'
[ "$(cat "$proc")" = '8192 262144 33554432' ]
grep -Fxq "# original $old" "$config"
run_menu '1\n'
[ "$(cat "$proc")" = "$old" ]
[ ! -e "$config" ]
run_menu 'n\n'
grep -q '备份并应用' output

echo "net.ipv4.tcp_rmem = $old" > etc/sysctl.conf
if run_menu 'y\n' 2> error; then exit 1; fi
grep -q 'sysctl.conf' error
[ ! -e "$config" ]
[ "$(cat "$proc")" = "$old" ]
rm etc/sysctl.conf

echo 'MemTotal: 524288 kB' > proc/meminfo
run_menu 'y\n'
grep -q '不超过 512 MiB' output
[ ! -e "$config" ]
echo 'MemTotal: 1048576 kB' > proc/meminfo
TEST_KERNEL=6.16.1 run_menu 'y\n'
grep -q '调高' output
[ "$(cat "$proc")" = '8192 262144 16777216' ]
echo 'MemTotal: 3457464 kB' > proc/meminfo
run_menu '2\ny\n'
[ "$(cat "$proc")" = '8192 262144 50331648' ]
grep -Fxq "# original $old" "$config"
run_menu '1\n'
[ "$(cat "$proc")" = "$old" ]
echo 'MemTotal: 8388608 kB' > proc/meminfo
echo '4096 131072 50331648' > "$proc"
run_menu 'y\n'
grep -q '无需调整' output
[ ! -e "$config" ]
echo '4096 131072 67108864' > "$proc"
rm "$auto"
run_menu '\n'
grep -q '无法读取 TCP 接收缓冲区自动调节状态' output
echo 0 > "$auto"
run_menu '\n'
grep -q '调低' output
grep -q '可能无效' output
[ "$(cat "$proc")" = '4096 131072 67108864' ]
[ ! -e "$config" ]
run_menu 'y\n'
[ "$(cat "$proc")" = '4096 131072 50331648' ]
run_menu '1\n'
[ "$(cat "$proc")" = '4096 131072 67108864' ]
echo 'OK'
