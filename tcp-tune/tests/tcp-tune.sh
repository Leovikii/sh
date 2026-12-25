#!/bin/sh
set -eu

dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
sed -e 's|/etc/|./etc/|g; s|/proc/|./proc/|g; s|/var/run/|./|g; s|/sys/module/|./modules/|g' \
    "$(dirname "$0")/../tcp-tune.sh" > "$dir/detect.sh"
cd "$dir"
sed 's/page_size=$(detect_page_size)/page_size=${TEST_PAGE:-4096}/' detect.sh > run.sh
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

mkdir etc/unrelated
ln -s unrelated etc/tcp-tune
if sh run.sh --apply -y --tcp-mem >out 2>&1; then exit 1; fi
grep -q '备份目录不能是符号链接' out
cmp original "$config"
rm etc/tcp-tune

[ "$(sh run.sh -V)" = 0.1.1 ]
sh run.sh --help | grep -q -- '--version'
if sh run.sh --foo 2>err; then exit 1; fi
grep -q '未知选项' err
if sh run.sh --send 2>err; then exit 1; fi
grep -q '缺少' err
if sh run.sh --yes --tcp-mem; then exit 1; fi
echo 'Uid: 1000 1000 1000 1000' > proc/self/status
printf '1\n\n\n0\n' | sh run.sh > menu
grep -q '仅可预览' menu
if grep -q 'y/N' menu || sh run.sh --apply -y --tcp-mem; then exit 1; fi
echo 'Uid: 0 0 0 0' > proc/self/status
sh run.sh --rtt 160 --receive 1000 --send 100 > new
grep -q '2×BDP 38.147 MiB' new
grep -q '未确认 BBR' new
grep -q '未确认 FQ' new
echo 'reno cubic bbr' > "$proc/tcp_available_congestion_control"
mkdir -p modules/sch_fq
sh run.sh --tcp-mem > plan
if grep -q '未确认' plan; then exit 1; fi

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
cp etc/tcp-tune/latest index
sh run.sh --apply --tcp-mem </dev/null > repeated
if grep -q 'y/N' repeated; then exit 1; fi
cmp index etc/tcp-tune/latest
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

# 切换模拟平台前结束 Debian 的基线周期。
printf 'y\n' | sh run.sh --restore-baseline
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
sh run.sh --tcp-mem > plan
grep -q '可用内存较低' plan
grep -q -- '-> 16384 24576 36864 ' plan

# 同一台 965 MiB 主机，可用内存变化或缺失只影响提示。
echo '4096 131072 6291456' > "$proc/tcp_rmem"
echo '4096 16384 4194304' > "$proc/tcp_wmem"
echo '10284 13712 20568' > "$proc/tcp_mem"
set -- --tcp-mem --rtt 160 --receive 1000 --send 1000
for available in 700000 336832 0 missing; do
    echo 'MemTotal: 988500 kB' > proc/meminfo
    if [ "$available" != missing ]; then echo "MemAvailable: $available kB" >> proc/meminfo; fi
    sh run.sh "$@" > plan
    grep -q 'tcp_rmem .* -> 4096 131072 50331648 ' plan
    grep -q 'tcp_wmem .* -> 4096 16384 50331648 ' plan
    grep -q 'tcp_mem .* -> 16384 24576 36864 ' plan
    case $available in
        0) grep -q '可用内存较低' plan ;;
        missing) grep -q '无法读取可用内存' plan ;;
    esac
done
sh run.sh --apply -y "$@" > out
[ "$(cat "$proc/tcp_mem")" = '16384 24576 36864' ]
sh run.sh --restore
echo 'MemTotal: 195584 kB' > proc/meminfo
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
sh run.sh --apply -y --tcp-mem
grep -Fxq 'net.ipv4.tcp_mem = 40314 53754 80628' "$config"
sh run.sh --restore
cmp original "$config"

printf 'y\n' | sh run.sh --restore-baseline
echo '40314 53754 80628' > "$proc/tcp_mem"
rm etc/openwrt_release "$config"
echo 'ID="immortalwrt"' > etc/os-release
sh run.sh --status | grep -q OpenWrt
echo 'ID=debian' > etc/os-release
printf 'y\n' | sh run.sh --apply --tcp-mem
[ "$(cat "$cc")" = bbr ] && [ "$(cat "$qdisc")" = fq ] || exit 1
[ "$(wc -l < "$config")" -eq 3 ]
[ "$(stat -c %a "$config")" = 644 ]
sh run.sh --restore
[ ! -e "$config" ]
[ "$(cat "$cc")" = cubic ] && [ "$(cat "$qdisc")" = fq_codel ] || exit 1

# 单独开始一次基线周期，覆盖运行值与文件的四种组合。
printf 'y\n' | sh run.sh --restore-baseline
touch etc/openwrt_release
cp original "$config"
chmod 640 "$config"
mkdir tcp-tune.lock
if sh run.sh --apply -y --receive 1000 --rtt 160; then exit 1; fi
rmdir tcp-tune.lock
sed '/^    confirmed=/i\    echo "4096 131072 6291456" > "$proc/tcp_rmem"' run.sh > drift.sh
if sh drift.sh --apply -y --receive 1000 --rtt 160 >out 2>&1; then exit 1; fi
grep -q '系统参数已变化' out
cmp original "$config"
[ ! -e etc/tcp-tune/latest ]
echo '4096 131072 50331648' > "$proc/tcp_rmem"
echo '4096 16384 46305280' > "$proc/tcp_wmem"
echo 'net/ipv4/tcp_rmem = 4096 131072 1048576' > etc/sysctl.conf
echo 'net.ipv4.tcp_rmem = 4096 131072 2097152' > etc/sysctl.d/10-other.conf
sed '/^write_runtime() {/a\    exit 99' run.sh > file-only.sh
sh file-only.sh --apply --yes --receive 1000 --rtt 160 > plan
grep -q 'sysctl.conf 中的 net.ipv4.tcp_rmem' plan
grep -q '10-other.conf 中的 net.ipv4.tcp_rmem' plan
[ "$(stat -c %a "$config")" = 640 ]
[ "$(stat -c %a etc/tcp-tune)" = 700 ]
grep -q '50331648' "$config"
cp "$config" saved
cp etc/tcp-tune/latest index
sh run.sh --apply --receive 1000 --rtt 160 </dev/null > repeated
if grep -q 'y/N' repeated; then exit 1; fi
cmp index etc/tcp-tune/latest
echo '4096 131072 6291456' > "$proc/tcp_rmem"
inode=$(stat -c %i "$config")
sh run.sh --apply -y --receive 1000 --rtt 160
[ "$inode" = "$(stat -c %i "$config")" ]
[ "$(cat "$proc/tcp_rmem")" = '4096 131072 50331648' ]
sh run.sh --apply -y --send 100 --rtt 160
echo '# 手动修改' >> "$config"
cp "$config" edited
cp etc/tcp-tune/latest index
printf 'n\n' | sh run.sh --restore > cancel
grep -q '覆盖或删除' cancel
cmp edited "$config"
cmp index etc/tcp-tune/latest
[ "$(cat "$proc/tcp_wmem")" = '4096 16384 4194304' ]
printf 'y\n' | sh run.sh --restore
cmp saved "$config"
[ "$(cat "$proc/tcp_wmem")" = '4096 16384 46305280' ]
printf 'y\n' | sh run.sh --restore-baseline
cmp original "$config"
[ "$(cat "$proc/tcp_rmem")" = '4096 131072 50331648' ]
[ ! -d etc/tcp-tune/baseline ]

# 第一次修改接收，第二次只修改发送，直接恢复首次基线。
echo '4096 131072 46305280' > "$proc/tcp_rmem"
sed 's/ -> / => /g; s/net\.ipv4\.%s /预览 %s /' run.sh > labels.sh
sh labels.sh --apply -y --receive 1000 --rtt 160
[ "$(cat "$proc/tcp_rmem")" = '4096 131072 50331648' ]
grep -q 'net.ipv4.tcp_rmem = 4096 131072 50331648' "$config"
sh run.sh --apply -y --send 100 --rtt 160
sh run.sh --restore-baseline
cmp original "$config"
[ "$(cat "$proc/tcp_rmem")" = '4096 131072 46305280' ]
[ "$(cat "$proc/tcp_wmem")" = '4096 16384 46305280' ]

# 在第一项运行值写入后注入信号或内核回读异常。
for fault in 'kill -HUP $$' 'kill -INT $$' 'kill -TERM $$' 'echo 1 2 3 > "$path"' 'rm "$path"'; do
    sed "/run awk -v a=/i\\        if [ ! -e injected ]; then touch injected; $fault; fi" run.sh > fault.sh
    if sh fault.sh --apply -y --receive 1000 --send 100 --rtt 160 >out 2>&1; then exit 1; fi
    grep -q '已恢复原值' out
    rm injected
    [ ! -d tcp-tune.lock ] && [ ! -e etc/tcp-tune/latest ] || exit 1
    [ "$(cat "$proc/tcp_rmem")" = '4096 131072 46305280' ]
    cmp original "$config"
done
sed '/run awk -v a=/i\        echo 1 2 3 > "$path"' run.sh > fault.sh
if sh fault.sh --apply -y --receive 1000 --rtt 160 >out 2>&1; then exit 1; fi
grep -q '备份已保留' out
[ -s etc/tcp-tune/latest ]
printf 'y\n' | sh run.sh --restore
[ "$(cat "$proc/tcp_rmem")" = '4096 131072 46305280' ]

# 基线缺失、快照不完整、格式未知时均不得覆盖当前配置。
sh run.sh --apply -y --receive 1000 --rtt 160
cp "$config" saved
snapshot=etc/tcp-tune/$(cat etc/tcp-tune/latest)
grep -Fxq '备份格式=2' "$snapshot/metadata"
mv etc/tcp-tune/baseline missing
if sh run.sh --restore-baseline </dev/null; then exit 1; fi
mv missing etc/tcp-tune/baseline
mv "$snapshot/applied" missing
if printf 'y\n' | sh run.sh --restore; then exit 1; fi
mv missing "$snapshot/applied"
mv "$snapshot/metadata" saved-meta
echo '备份格式=999' > "$snapshot/metadata"
if sh run.sh --apply -y --send 100 --rtt 160; then exit 1; fi
cmp saved "$config"
[ "$(cat "$proc/tcp_rmem")" = '4096 131072 50331648' ]
mv saved-meta "$snapshot/metadata"
cp "$snapshot/runtime" saved-runtime
printf 'tcp_wmem 4096 16384 4:5\n' >> "$snapshot/runtime"
if sh run.sh --restore </dev/null; then exit 1; fi
cmp saved "$config"
[ "$(cat "$proc/tcp_rmem")" = '4096 131072 50331648' ]
cp saved-runtime "$snapshot/runtime"
printf 'tcp_wmem 4096' >> "$snapshot/runtime"
if sh run.sh --restore </dev/null; then exit 1; fi
cmp saved "$config"
mv saved-runtime "$snapshot/runtime"
sh run.sh --restore-baseline
cmp original "$config"

printf 'MemTotal: 262144 kB\nMemAvailable: 204800 kB\n' > proc/meminfo
echo '4096 6144 9216' > "$proc/tcp_mem"
sh run.sh --receive 1000 --rtt 160 > plan
grep -q '压力线 24.00 MiB' plan
grep -q '50331648' plan

# 检测真实的回退代码。用 od 在缺少 hexdump 时模拟其十进制字节输出。
sed 's/if has_tool getconf; then/if false; then/' detect.sh > fallback.sh
printf 'KernelPageSize: 16 kB\n' > proc/self/smaps
sh fallback.sh --send 100 --rtt 160 | grep -q -- '-> 16384 16384 '
rm proc/self/smaps
if ! command -v hexdump >/dev/null; then
    mkdir bin
    cat > bin/hexdump <<'EOF'
#!/bin/sh
for last do :; done
od -An -v -tu1 "$last" | awk '{for(i=1;i<=NF;i++) print $i}'
EOF
    chmod +x bin/hexdump
    PATH=$PWD/bin:$PATH
fi
for header in 11 12 21 22; do
    case $header in
        11) printf '\177ELF\001\001' > proc/self/exe; printf '\006\000\000\000\000\000\001\000' ;;
        12) printf '\177ELF\001\002' > proc/self/exe; printf '\000\000\000\006\000\001\000\000' ;;
        21) printf '\177ELF\002\001' > proc/self/exe; printf '\006\000\000\000\000\000\000\000\000\000\001\000\000\000\000\000' ;;
        22) printf '\177ELF\002\002' > proc/self/exe; printf '\000\000\000\000\000\000\000\006\000\000\000\000\000\001\000\000' ;;
    esac > proc/self/auxv
    sh fallback.sh --send 100 --rtt 160 | grep -q -- '-> 65536 16384 '
done
: > proc/self/auxv
if sh fallback.sh --send 100 --rtt 160; then exit 1; fi
if busybox_bin=$(which busybox 2>/dev/null); then
    mkdir minimal
    ln -s "$busybox_bin" minimal/busybox
    PATH=$PWD/minimal minimal/busybox sh run.sh --apply -y --send 100 --rtt 160
    PATH=$PWD/minimal minimal/busybox sh run.sh --restore
fi
