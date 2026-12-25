#!/bin/sh
set -eu

dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
sed -e 's|/etc/|./etc/|g; s|/proc/|./proc/|g; s|/var/run/|./|g' \
    -e 's/page_size=$(detect_page_size)/page_size=${TEST_PAGE:-4096}/' \
    "$(dirname "$0")/../tcp-tune.sh" > "$dir/run.sh"
cd "$dir"
proc=proc/sys/net/ipv4
mkdir -p etc/sysctl.d proc/self proc/net "$proc" proc/sys/net/core proc/sys/kernel
echo '6.12.103' > proc/sys/kernel/osrelease
cc=$proc/tcp_congestion_control
qdisc=proc/sys/net/core/default_qdisc
echo cubic > "$cc"
echo fq_codel > "$qdisc"
echo '4096 131072 46305280' > "$proc/tcp_rmem"
echo '4096 16384 46305280' > "$proc/tcp_wmem"
echo 'Uid: 0 0 0 0' > proc/self/status
printf 'MemTotal: 988160 kB\nMemAvailable: 512000 kB\n' > proc/meminfo
echo '2571 3428 5142' > "$proc/tcp_mem"
config=etc/sysctl.d/99-tcp-tune.conf
echo 'net.ipv4.tcp_rmem = 4096 131072 46305280' > "$config"
echo 'net/core/default_qdisc = fq_codel' >> "$config"
cp "$config" original

TEST_PAGE=16384 sh run.sh --tcp-mem | grep -q -- '-> 4096 6144 9216 '
echo '10284 13712 20568' > "$proc/tcp_mem"
if sh run.sh --tcp-mem --receive 100; then exit 1; fi
printf '1\n\n\ny\n0\n' | sh run.sh
[ "$(cat "$proc/tcp_mem")" = '16384 24576 36864' ]
grep -Fxq 'net.ipv4.tcp_rmem = 4096 131072 46305280' "$config"
grep -Fxq 'net.ipv4.tcp_mem = 16384 24576 36864' "$config"
grep -Fxq 'net.ipv4.tcp_congestion_control = bbr' "$config"
grep -Fxq 'net.core.default_qdisc = fq' "$config"
if grep -q fq_codel "$config"; then exit 1; fi
[ "$(cat "$cc")" = bbr ] && [ "$(cat "$qdisc")" = fq ] || exit 1
sh run.sh --status > status
grep -q '^tcp_congestion_control .*bbr' status
grep -q '^default_qdisc .*fq$' status
grep -q '^tcp_mem .*16384 24576 36864' status
printf 'y\n' | sh run.sh --apply --tcp-mem
sh run.sh --restore
cmp original "$config"
[ "$(cat "$cc")" = cubic ] && [ "$(cat "$qdisc")" = fq_codel ] || exit 1
[ "$(cat "$proc/tcp_mem")" = '10284 13712 20568' ]

printf '1\n100\n1000\n160\nn\n0\n' | sh run.sh > plan
grep -q 'tcp_rmem .* -> 4096 131072 6291456 ' plan
grep -q 'tcp_wmem .* -> 4096 16384 50331648 ' plan
grep -q 'tcp_mem .* -> 16384 24576 36864 ' plan
grep -q 'tcp_congestion_control cubic -> bbr' plan
grep -q 'default_qdisc fq_codel -> fq' plan
cmp original "$config"

# 模拟内核拒绝 FQ，验证前面写入的参数也能恢复。
sed '/printf .*"\$low" > "\$path"/i\                [ "$low" != fq ] || return 1' run.sh > reject.sh
if printf 'y\n' | sh reject.sh --apply --tcp-mem; then exit 1; fi
[ "$(cat "$cc")" = cubic ]
[ "$(cat "$proc/tcp_mem")" = '10284 13712 20568' ]
cmp original "$config"
[ ! -e etc/tcp-tune/latest ]

touch etc/openwrt_release
sh run.sh --rtt 160 --receive 1000 --send 100 > plan
grep -q 'tcp_rmem .* -> 4096 131072 50331648 ' plan
grep -q 'tcp_wmem .* -> 4096 16384 4194304 ' plan
sh run.sh --rtt 160 --receive 1000 --send 1000 --tcp-mem > plan
grep -q 'tcp_rmem .* -> 4096 131072 50331648 ' plan
grep -q 'tcp_wmem .* -> 4096 16384 50331648 ' plan
grep -q 'tcp_mem .* -> 16384 24576 36864 ' plan
sh run.sh --rtt 160 --send 500 | grep -q -- '-> 4096 16384 33554432 '
sh run.sh --rtt 131.072 --send 1024 | grep -q -- '-> 4096 16384 33554432 '
sh run.sh --rtt 131.073 --send 1024 | grep -q -- '-> 4096 16384 50331648 '
sh run.sh --rtt 262.144 --send 1024 | grep -q -- '-> 4096 16384 67108864 '
if sh run.sh --rtt 262.145 --send 1024; then exit 1; fi
sh run.sh --rtt 160 --receive 100 > plan
if grep -q tcp_wmem plan; then exit 1; fi
printf 'y\n' | sh run.sh --apply --rtt 160 --receive 100 --send 100
[ "$(cat "$proc/tcp_rmem")" = '4096 131072 6291456' ]
[ "$(cat "$proc/tcp_wmem")" = '4096 16384 4194304' ]
grep -Fxq 'net.ipv4.tcp_rmem = 4096 131072 6291456' "$config"
grep -Fxq 'net.ipv4.tcp_wmem = 4096 16384 4194304' "$config"
sh run.sh --restore
[ "$(cat "$proc/tcp_rmem")" = '4096 131072 46305280' ]
[ "$(cat "$proc/tcp_wmem")" = '4096 16384 46305280' ]
cmp original "$config"
printf 'y\n' | sh run.sh --apply --rtt 160 --send 1000 > wrt
if grep -Eq 'default_qdisc|tcp_congestion_control' wrt; then exit 1; fi
[ "$(cat "$proc/tcp_wmem")" = '4096 16384 50331648' ]
[ "$(cat "$proc/tcp_rmem")" = '4096 131072 46305280' ]
[ "$(cat "$cc")" = cubic ] && [ "$(cat "$qdisc")" = fq_codel ] || exit 1
grep -Fxq 'net/core/default_qdisc = fq_codel' "$config"
sh run.sh --restore
cmp original "$config"
echo '18000 20000 41000' > "$proc/tcp_mem"
if sh run.sh --tcp-mem; then exit 1; fi
echo 'TCP: inuse 20 mem 24576' > proc/net/sockstat
if sh run.sh --tcp-mem; then exit 1; fi
echo 'TCP: inuse 20 mem 1024' > proc/net/sockstat
sh run.sh --tcp-mem | grep -q -- '-> 16384 24576 36864 '
printf 'y\n' | sh run.sh --apply --tcp-mem
[ "$(cat "$proc/tcp_mem")" = '16384 24576 36864' ]
sh run.sh --restore
[ "$(cat "$proc/tcp_mem")" = '18000 20000 41000' ]
printf 'MemTotal: 988160 kB\nMemAvailable: 280000 kB\n' > proc/meminfo
if sh run.sh --tcp-mem; then exit 1; fi

echo '1 2 3' > "$proc/tcp_mem"
for row in '256 4096 6144 9216' '512 8192 12288 18432' '2048 24576 36864 55296' \
           '2176 26112 36864 55296' '2304 27648 36864 55296' '8192 98304 131072 196608'; do
    set -- $row
    printf 'MemTotal: %s kB\nMemAvailable: %s kB\n' "$(($1 * 1024))" "$(($1 * 512))" > proc/meminfo
    sh run.sh --tcp-mem | grep -q -- "-> $2 $3 $4 "
done
printf 'MemTotal: 4096000 kB\nMemAvailable: 2048000 kB\n' > proc/meminfo
echo '6.16.0-rc1' > proc/sys/kernel/osrelease
echo '4096 131072 31129600' > "$proc/tcp_rmem"
sh run.sh --rtt 160 --receive 100 | grep -q '^tcp_rmem 保持'
echo '4096 131072 34406400' > "$proc/tcp_rmem"
sh run.sh --rtt 160 --receive 100 | grep -q '^tcp_rmem 保持'
echo '4096 131072 34406401' > "$proc/tcp_rmem"
sh run.sh --rtt 160 --receive 100 | grep -q -- '-> 4096 131072 32768000 '
echo '4096 16384 4404019' > "$proc/tcp_wmem"
sh run.sh --rtt 160 --send 100 | grep -q '^tcp_wmem 保持'
echo '4096 16384 4404020' > "$proc/tcp_wmem"
sh run.sh --rtt 160 --send 100 | grep -q -- '-> 4096 16384 4194304 '
# 即使在 5% 容差内，收发上限也必须覆盖两倍 BDP。
echo '4096 16384 3999999' > "$proc/tcp_wmem"
sh run.sh --rtt 160 --send 100 | grep -q -- '-> 4096 16384 4194304 '
echo '4096 16384 4000000' > "$proc/tcp_wmem"
sh run.sh --rtt 160 --send 100 | grep -q '^tcp_wmem 保持'
echo '4096 131072 47999999' > "$proc/tcp_rmem"
sh run.sh --rtt 192 --receive 1000 | grep -q -- '-> 4096 131072 50331648 '
echo '4096 8388608 67108864' > "$proc/tcp_wmem"
sh run.sh --rtt 160 --send 100 | grep -q -- '-> 4096 16384 4194304 '
echo '8388608 16384 67108864' > "$proc/tcp_wmem"
sh run.sh --rtt 160 --send 100 | grep -q -- '-> 4096 16384 4194304 '

# 仅前两项异常，上限在容差内，保留原上限并支持恢复。
echo '8192 262144 34406401' > "$proc/tcp_rmem"
echo '1024 8192 4404019' > "$proc/tcp_wmem"
sh run.sh --tcp-mem > plan
if grep -Eq 'tcp_[rw]mem' plan; then exit 1; fi
if TEST_PAGE=0 sh run.sh --rtt 160 --send 100; then exit 1; fi
TEST_PAGE=65536 sh run.sh --rtt 160 --send 100 | grep -q -- '-> 65536 16384 4404019 '
TEST_PAGE=16384 sh run.sh --rtt 160 --receive 100 | grep -q -- '-> 16384 131072 32768000 '
printf 'MemTotal: 8388608 kB\nMemAvailable: 4194304 kB\n' > proc/meminfo
echo '7.0.0' > proc/sys/kernel/osrelease
printf 'y\n' | sh run.sh --apply --rtt 160 --receive 100 --send 100
[ "$(cat "$proc/tcp_rmem")" = '4096 131072 34406401' ]
[ "$(cat "$proc/tcp_wmem")" = '4096 16384 4404019' ]
grep -Fxq 'net.ipv4.tcp_rmem = 4096 131072 34406401' "$config"
grep -Fxq 'net.ipv4.tcp_wmem = 4096 16384 4404019' "$config"
sh run.sh --rtt 160 --receive 100 | grep -q '^tcp_rmem 保持'
sh run.sh --restore
[ "$(cat "$proc/tcp_rmem")" = '8192 262144 34406401' ]
[ "$(cat "$proc/tcp_wmem")" = '1024 8192 4404019' ]
cmp original "$config"
echo '4096 131072 268435456' > "$proc/tcp_rmem"
sh run.sh --rtt 160 --receive 100 | grep -q -- '-> 4096 131072 33554432 '
echo '6.15.9' > proc/sys/kernel/osrelease
sh run.sh --rtt 160 --receive 100 | grep -q -- '-> 4096 131072 6291456 '
printf 'MemTotal: 4096000 kB\nMemAvailable: 2048000 kB\n' > proc/meminfo
echo '45600 67200 100801' > "$proc/tcp_mem"
sh run.sh --tcp-mem | grep -q -- '-> 45600 67200 96000 '
echo '45599 67200 100800' > "$proc/tcp_mem"
sh run.sh --tcp-mem | grep -q -- '-> 48000 67200 100800 '
echo '96000 128000 192000' > "$proc/tcp_mem"
printf 'y\n' | sh run.sh --apply --tcp-mem
[ "$(cat "$proc/tcp_mem")" = '48000 64000 96000' ]
sh run.sh --tcp-mem | grep -q '^tcp_mem 保持'
sh run.sh --restore
[ "$(cat "$proc/tcp_mem")" = '96000 128000 192000' ]

printf 'MemTotal: 3457024 kB\nMemAvailable: 1024000 kB\n' > proc/meminfo
echo '40314 53754 80628' > "$proc/tcp_mem"
printf 'y\n' | sh run.sh --apply --tcp-mem
[ ! -e etc/tcp-tune/latest ]
cmp original "$config"

rm etc/openwrt_release "$config"
echo 'ID="immortalwrt"' > etc/os-release
sh run.sh --status | grep -q OpenWrt
echo 'ID=debian' > etc/os-release
printf 'y\n' | sh run.sh --apply --tcp-mem
[ "$(cat "$cc")" = bbr ] && [ "$(cat "$qdisc")" = fq ] || exit 1
[ "$(wc -l < "$config")" -eq 2 ]
sh run.sh --restore
[ ! -e "$config" ]
[ "$(cat "$cc")" = cubic ] && [ "$(cat "$qdisc")" = fq_codel ] || exit 1
