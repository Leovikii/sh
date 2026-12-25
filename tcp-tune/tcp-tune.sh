#!/bin/sh

version=0.1.0
backup_format='备份格式=2'
state=/etc/tcp-tune
config=/etc/sysctl.d/99-tcp-tune.conf
proc=/proc/sys/net/ipv4
lock=/var/run/tcp-tune.lock
openwrt=
if [ -f /etc/openwrt_release ] || [ -f /etc/openwrt_version ]; then
    openwrt=1
elif [ -r /etc/os-release ]; then
    while IFS= read -r line; do
        case $line in ID=*openwrt*|ID=*immortalwrt*) openwrt=1 ;; esac
    done < /etc/os-release
fi

usage() {
    printf '%s\n' \
        'sh tcp-tune.sh    打开菜单' \
        'sh tcp-tune.sh [--apply [-y|--yes]] [--tcp-mem] --rtt MS [--receive MBPS] [--send MBPS]' \
        'RTT 填常见上沿，单位 ms。接收和发送按本机视角填写，单位 Mbps，至少填一项。' \
        'sh tcp-tune.sh [--apply] --tcp-mem    跳过收发缓冲区，调整全局 TCP 内存阈值' \
        '所选方向恢复 Linux 默认最小值和初始值。收发上限及全局阈值容差 5%，收发上限至少为两倍 BDP。' \
        '应用时同时设置默认 BBR + FQ（OpenWrt 除外）。' \
        '菜单默认检查 tcp_mem，命令行需指定 --tcp-mem。-y / --yes 仅与 --apply 同用，跳过确认。' \
        '-V / --version 查看版本。--restore-baseline 恢复首次基线。' \
        '携带参数时默认预览。--apply 确认后应用，--restore 恢复，--status 查看当前状态和备份。'
}

setting_path() {
    case $1 in
        default_qdisc) path=/proc/sys/net/core/default_qdisc ;;
        tcp_congestion_control|tcp_rmem|tcp_wmem|tcp_mem) path=$proc/$1 ;;
        *) return 1 ;;
    esac
}

show_status() {
    for key in tcp_congestion_control default_qdisc tcp_rmem tcp_wmem tcp_mem; do
        setting_path "$key"
        value=$(run cat "$path" 2>/dev/null) || value=不可用
        case $key in
            tcp_mem) unit='（页）' ;;
            tcp_rmem|tcp_wmem) unit='（字节）' ;;
            *) unit= ;;
        esac
        if [ "$value" != 不可用 ] && [ "$key" != default_qdisc ] && [ "$key" != tcp_congestion_control ]; then
            scale=1
            if [ "$key" = tcp_mem ]; then scale=$(detect_page_size) || scale=0; fi
            if [ "$scale" -gt 0 ]; then
                unit="$unit$(printf '%s\n' "$value" | run awk -v n="$scale" '{printf " %.2f / %.2f / %.2f MiB", $1*n/1048576,$2*n/1048576,$3*n/1048576}')"
            fi
        fi
        printf '%-24s %s%s\n' "$key" "$value" "$unit"
    done
    if [ -n "$openwrt" ]; then
        printf '%s\n' 'OpenWrt 保留当前拥塞控制和默认队列。'
    fi
}

menu() {
    while :; do
        printf '\nTCP 调优 %s\n' "$version"
        show_status
        is_root || printf '%s\n' '当前仅可预览，应用需 root 权限。'
        printf '\n1. 开始调优\n'
        can_restore=
        if (latest_backup && [ -n "$previous" ]) 2>/dev/null; then
            can_restore=1
            printf '%s\n' '2. 恢复上次配置'
        fi
        printf '0. 退出\n请选择 '
        IFS= read -r choice || return 0
        case $choice in
            0) return 0 ;;
            1) ;;
            2)
                if [ -n "$can_restore" ]; then
                    (main --restore)
                else
                    printf '%s\n' '请选择菜单中的选项'
                fi
                continue
                ;;
            *) printf '%s\n' '请选择菜单中的选项'; continue ;;
        esac
        printf '%s\n' '按本机实际收发需求填写，代理服务器需考虑上游流量。'
        printf '%s\n' '填写速率的方向将同时校正最小值和初始值。'
        printf '%s\n' '默认检查全局 TCP 内存阈值，两个速率都留空时跳过收发缓冲区。'
        printf '本机接收速率（Mbps，回车跳过） '
        IFS= read -r receive || return 0
        printf '本机发送速率（Mbps，回车跳过） '
        IFS= read -r send || return 0
        rtt=
        if [ -n "$receive$send" ]; then
            printf '常见 RTT 上沿（ms，例如 180） '
            IFS= read -r rtt || return 0
        fi
        adjust_tcp_mem=1
        (configure guided)
        printf '%s\n' '---------- 调优结束 ----------'
    done
}

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

has_tool() {
    command -v "$1" >/dev/null 2>&1 && return 0
    [ -n "$busybox_path" ] || return 1
    case "$newline$busybox_applets$newline" in
        *"$newline$1$newline"*) return 0 ;;
        *) return 1 ;;
    esac
}

require_tools() {
    newline='
'
    busybox_path=$(command -v busybox) || busybox_path=
    [ -n "$busybox_path" ] || [ ! -x /bin/busybox ] || busybox_path=/bin/busybox
    [ -z "$busybox_path" ] || busybox_applets=$("$busybox_path" --list 2>/dev/null)
    missing=
    for tool do
        has_tool "$tool" || missing="$missing $tool"
    done
    [ -z "$missing" ] || fail "此操作缺少命令 $missing"
}

run() {
    if command -v "$1" >/dev/null 2>&1; then
        command "$@"
    else
        "$busybox_path" "$@"
    fi
}

show_file() {
    while IFS= read -r line || [ -n "$line" ]; do
        printf '%s\n' "$line"
    done < "$1"
}

latest_backup() {
    previous=
    [ -e "$state/latest" ] || return 0
    IFS= read -r previous < "$state/latest" || fail '无法读取备份索引'
    case $previous in *[!a-zA-Z0-9.]*) fail '备份索引无效' ;; esac
    case $previous in
        backup.??????) ;;
        *) fail '备份索引无效' ;;
    esac
    validate_backup "$state/$previous"
    [ -s "$state/$previous/applied" ] || fail '上次备份缺少应用配置'
}

validate_backup() {
    if [ ! -f "$1/metadata" ] || [ ! -s "$1/runtime" ]; then fail '备份不完整'; fi
    IFS= read -r schema < "$1/metadata" || fail '无法读取备份元数据'
    [ "$schema" = "$backup_format" ] || fail '不支持此备份格式'
    # 在替换配置或写入任何内核参数前检查整份运行值。
    write_runtime check < "$1/runtime" || fail '备份运行值无效'
}

cleanup() {
    [ -z "$config_tmp" ] || run rm -f "$config_tmp"
    [ -z "$index_tmp" ] || run rm -f "$index_tmp"
    [ -z "$stage" ] || forget "$stage"
    [ -z "$base_tmp" ] || forget "$base_tmp"
    run rmdir "$lock"
}

is_root() {
    while read -r field _ effective _; do
        if [ "$field" = Uid: ]; then
            [ "$effective" = 0 ]
            return
        fi
    done < /proc/self/status
    return 1
}

start_write() {
    stage='' config_tmp='' index_tmp='' base_tmp=''
    is_root || fail '请以 root 运行'
    umask 077
    run mkdir "$lock" 2>/dev/null || fail "无法取得锁，检查 $lock"
    trap cleanup 0
    trap 'exit 1' HUP INT TERM
    [ ! -L "$state" ] || fail '备份目录不能是符号链接'
    run mkdir -p "$state" || fail '无法创建备份目录'
    run chmod 0700 "$state" || fail '无法保护备份目录'
    run mkdir -p -m 0755 "${config%/*}" || fail '无法创建配置目录'
    latest_backup
}

forget() {
    run rm -f "$1/merged" "$1/applied" "$1/metadata" "$1/runtime" "$1/config" || return 1
    run rmdir "$1"
}

publish() {
    if [ -z "$1" ]; then
        run rm -f "$state/latest"
        return
    fi
    index_tmp=$(run mktemp "$state/.latest.XXXXXX") || return 1
    printf '%s\n' "$1" > "$index_tmp" && run mv -f "$index_tmp" "$state/latest" || return 1
    index_tmp=
}

write_runtime() {
    while IFS=' ' read -r key low initial high extra; do
        setting_path "$key" || return 1
        case $key in
            tcp_congestion_control|default_qdisc)
                [ -z "$openwrt$initial$high$extra" ] || return 1
                case $low in ''|*[!a-zA-Z0-9_-]*) return 1 ;; esac
                [ "${1-}" != check ] || continue
                current=$(run cat "$path") || return 1
                [ "$current" != "$low" ] || continue
                if ! printf '%s\n' "$low" > "$path" || [ "$(run cat "$path")" != "$low" ]; then
                    printf '无法设置 %s = %s，请检查内核支持和写入权限\n' "$key" "$low" >&2
                    return 1
                fi
                continue ;;
        esac
        case $low$initial$high in *[!0-9]*) return 1 ;; esac
        [ -n "$low" ] && [ -n "$initial" ] && [ -n "$high" ] && [ -z "$extra" ] || return 1
        [ "${1-}" != check ] || continue
        printf '%s %s %s\n' "$low" "$initial" "$high" > "$path" || return 1
        run awk -v a="$low" -v b="$initial" -v c="$high" '
            NR == 1 && NF == 3 && $1 == a && $2 == b && $3 == c { ok=1 }
            END { exit !(ok && NR == 1) }' "$path" || {
            printf '%s 回读校验失败\n' "$key" >&2
            return 1
        }
    done
    [ -z "$key$low$initial$high$extra" ]
}

restore_backup() {
    backup=$1
    [ ! -d "$config" ] || return 1
    original=
    while IFS= read -r line; do
        case $line in 原配置=*) original=${line#*=}; break ;; esac
    done < "$backup/metadata"
    case $original in
        有)
            config_tmp=$(run mktemp "${config%/*}/.tcp-tune.XXXXXX") || return 1
            run cp -p "$backup/config" "$config_tmp" && run mv -f "$config_tmp" "$config" || return 1
            config_tmp=
            ;;
        无) run rm -f "$config" || return 1 ;;
        *) return 1 ;;
    esac
    write_runtime < "$backup/runtime"
}

# 首次修改某个键时记录它的原值，后续修改不覆盖该值。
save_baseline() {
    base=$state/baseline
    if [ ! -d "$base" ]; then
        base_tmp=$(run mktemp -d "$state/base.XXXXXX") || return 1
        for part in runtime metadata config; do
            [ -f "$snapshot/$part" ] || continue
            run cp -p "$snapshot/$part" "$base_tmp/$part" || return 1
        done
        run mv "$base_tmp" "$base" || return 1
        base_tmp=
        return 0
    fi
    run awk '!seen[$1]++' "$base/runtime" "$snapshot/runtime" > "$snapshot/merged" &&
        run mv -f "$snapshot/merged" "$base/runtime"
}

rollback() {
    trap '' HUP INT TERM
    if restore_backup "$snapshot" && publish "$previous"; then
        forget "$snapshot"
        fail '应用失败或中断，已恢复原值'
    fi
    fail "恢复失败，备份已保留在 $snapshot，请运行 --restore"
}

apply_config() {
    original=无
    [ "$source" = /dev/null ] || original=有
    if [ -n "$files" ]; then
        config_tmp=$(run mktemp "${config%/*}/.tcp-tune.XXXXXX") || fail '无法创建临时配置'
        if [ "$original" = 有 ]; then
            run cp -p "$config" "$config_tmp" || fail '无法保留配置权限'
        else
            run chmod 0644 "$config_tmp" || fail '无法设置配置权限'
        fi
        printf '%s\n' "$files" | run awk -v source="$source" '
            {
                prefix = ($1 == "default_qdisc" ? "net.core." : "net.ipv4.")
                key = prefix $1
                order[NR] = key
                sub(/^[^ ]+ /, "")
                changes[key] = key " = " $0
            }
            END {
                while ((result = (getline line < source)) > 0) {
                    key = line
                    sub(/^[[:space:]-]*/, "", key)
                    sub(/[[:space:]=].*$/, "", key)
                    gsub(/\//, ".", key)
                    if (!(key in changes)) print line
                }
                if (result < 0) exit 1
                for (i = 1; i <= NR; i++) print changes[order[i]]
            }
        ' > "$config_tmp" || fail '无法生成配置'
    fi
    stage=$(run mktemp -d "$state/backup.XXXXXX") || fail '无法创建备份'
    while IFS=' ' read -r key rest; do
        setting_path "$key" || fail '未知内核参数'
        run awk -v key="$key" '
            NF == 1 && (key == "tcp_congestion_control" || key == "default_qdisc") && $1 ~ /^[a-zA-Z0-9_-]+$/ { print key, $1; found = 1 }
            NF == 3 && key ~ /^tcp_[rw]?mem$/ && $0 ~ /^[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+$/ {
                print key, $1, $2, $3; found = 1
            }
            END { if (!found) exit 1 }' "$path" >> "$stage/runtime" || fail '无法备份内核值'
    done <<EOF
$updates
EOF
    if [ "$original" = 有 ]; then
        run cp -p "$config" "$stage/config" || fail '无法备份原配置'
    fi
    expected=${config_tmp:-$config}
    run cp -p "$expected" "$stage/applied" || fail '无法保存应用配置'
    stamp=未知
    if has_tool date; then
        stamp=$(run date -u '+%Y-%m-%dT%H:%M:%SZ') || stamp=未知
    fi
    printf '%s\n' "$backup_format" "脚本版本=$version" "备份时间=$stamp" "原配置=$original" \
        "配置路径=$config" "RTT(ms)=$rtt" "接收(Mbps)=$receive" "发送(Mbps)=$send" \
        > "$stage/metadata" || fail '无法保存备份元数据'
    snapshot=$stage
    stage=
    publish "${snapshot##*/}" || fail "无法更新备份索引，备份位于 $snapshot"

    trap rollback HUP INT TERM
    if [ -n "$runtime" ]; then
        write_runtime <<EOF || rollback
$runtime
EOF
    fi
    if [ -n "$files" ]; then
        run mv -f "$config_tmp" "$config" || rollback
        config_tmp=
    fi
    save_baseline || rollback
    trap 'exit 1' HUP INT TERM
    [ -z "$previous" ] || forget "$state/$previous" || printf '%s\n' '旧备份清理失败' >&2
    printf '%s\n' '已应用 TCP 配置，拥塞控制及缓冲区默认值主要影响新建连接。'
}

restore_selected() {
    require_tools awk cat mkdir rmdir rm mktemp cp mv chmod
    start_write
    selected=$state/$previous
    if [ "$1" = --restore-baseline ]; then
        selected=$state/baseline
        [ -d "$selected" ] || fail '没有可恢复的首次基线'
        validate_backup "$selected"
    elif [ -z "$previous" ]; then
        fail '没有可恢复的备份'
    fi
    if [ -z "$previous" ] ||
        [ ! -f "$config" ] || [ -L "$config" ] || ! has_tool cmp ||
        ! run cmp -s "$state/$previous/applied" "$config"; then
        printf '配置已变更或无法核实，恢复将覆盖或删除整个 %s 并还原运行值。继续？ [y/N] ' "$config"
        IFS= read -r answer || return 0
        case $answer in y|Y) ;; *) return 0 ;; esac
    fi
    restore_backup "$selected" || fail '恢复失败，备份已保留'
    publish '' || fail '配置已恢复，无法清理备份索引'
    [ -z "$previous" ] || forget "$state/$previous" || fail '配置已恢复，无法清理备份文件'
    if [ "$selected" = "$state/baseline" ]; then
        forget "$selected" || fail '首次基线已恢复，无法清理备份文件'
    fi
    printf '%s\n' '已恢复'
}

main() {
yes=
require_tools awk cat
case ${1-} in
    '') menu; exit $? ;;
    -h|--help) usage; exit 0 ;;
    -V|--version) printf '%s\n' "$version"; exit 0 ;;
    --restore|--restore-baseline)
        [ "$#" -eq 1 ] || fail '此操作无需其他参数'
        restore_selected "$1"
        exit $?
        ;;
    --status)
        [ "$#" -eq 1 ] || fail '此操作无需其他参数'
        show_status
        [ ! -d "$state" ] || [ -x "$state" ] || { printf '%s\n' '请以 root 查看备份'; exit 0; }
        latest_backup
        if [ -d "$state/baseline" ]; then printf '%s\n' '可用 --restore-baseline 恢复首次基线'; fi
        if [ -z "$previous" ]; then
            printf '%s\n' '没有上次配置备份'
        else
            printf '备份目录 %s/%s\n' "$state" "$previous"
            show_file "$state/$previous/metadata" || fail '无法读取备份'
            show_file "$state/$previous/runtime" || fail '无法读取备份'
        fi
        exit 0
        ;;
esac

mode=plan rtt='' receive='' send='' adjust_tcp_mem=''
while [ "$#" -gt 0 ]; do
    case $1 in
        -y|--yes) yes=1; shift; continue ;;
        --apply) mode=apply; shift; continue ;;
        --tcp-mem) adjust_tcp_mem=1; shift; continue ;;
        --rtt|--receive|--send) ;;
        *) printf '未知选项 %s\n' "$1" >&2; exit 2 ;;
    esac
    if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        printf '缺少 %s 的值\n' "$1" >&2
        exit 2
    fi
    case $1 in
        --rtt) rtt=$2 ;;
        --receive) receive=$2 ;;
        --send) send=$2 ;;
    esac
    shift 2
done

[ -z "$yes" ] || [ "$mode" = apply ] || fail '--yes 仅与 --apply 同用'
configure "$mode"
}

detect_page_size() {
    if has_tool getconf; then
        size=$(run getconf PAGESIZE 2>/dev/null)
        case $size in ''|0|*[!0-9]*) ;; *) printf '%s\n' "$size"; return ;; esac
    fi
    if [ -r /proc/self/smaps ]; then
        size=$(run awk '/^KernelPageSize:/ && $3 == "kB" && $2 > 0 { print $2 * 1024; exit }' /proc/self/smaps)
        if [ -n "$size" ]; then printf '%s\n' "$size"; return; fi
    fi
    has_tool hexdump || return 1
    elf=$(run hexdump -n 6 -v -e '1/1 "%u "' /proc/self/exe 2>/dev/null) || return 1
    run hexdump -v -e '1/1 "%u\n"' /proc/self/auxv 2>/dev/null | run awk -v elf="$elf" '
        BEGIN {
            split(elf, header, " ")
            if (header[1] != 127 || header[2] != 69 || header[3] != 76 || header[4] != 70 ||
                (header[5] != 1 && header[5] != 2) || (header[6] != 1 && header[6] != 2)) exit 1
            width = 4 * header[5]
        }
        {
            position = (NR - 1) % width
            if (header[6] == 1) {
                # 部分 BusyBox awk 未启用幂运算。
                if (!position) factor = 1
                word += $1 * factor
                factor *= 256
            } else word = word * 256 + $1
            if (position != width - 1) next
            if (NR % (2 * width)) tag = word
            else if (tag == 6 && word > 0) { printf "%.0f\n", word; exit }
            else if (tag == 0) exit
            word = 0
        }
    '
}

calculate() {
page_size=$(detect_page_size) || fail '无法检测系统页大小'
LC_ALL=C TCP_RTT=$rtt TCP_RECEIVE=$receive TCP_SEND=$send run awk \
    -v adjust_tcp_mem="$adjust_tcp_mem" -v proc="$proc" -v page_size="$page_size" '
function positive(value) {
    return value ~ /^[0-9]+([.][0-9]+)?$/ && length(value) <= 15 && value + 0 > 0
}

function read_buffer(index_, name, speed,    path, i, cap, release, version, estimate, required) {
    path = proc "/" name
    if ((getline < path) != 1 || NF != 3 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+$/) {
        printf "无法读取 %s\n", path > "/dev/stderr"
        exit 1
    }
    close(path)
    names[index_] = name
    prefix[index_] = $1 " " $2
    # Linux tcp_init() 的最小值为 PAGE_SIZE，初始值与带宽无关。
    defaults[index_] = page_size " " (name == "tcp_rmem" ? 131072 : 16384)
    current[index_] = $3 + 0
    cap = 4 * mib
    if (name == "tcp_rmem") {
        if ((getline release < "/proc/sys/kernel/osrelease") != 1 || release !~ /^[0-9]+[.][0-9]+/) {
            print "无法估算 tcp_rmem（无法读取内核版本）"
            exit 1
        }
        split(release, version, /[.]/)
        cap = (version[1] > 6 || (version[1] == 6 && version[2] + 0 >= 16) ? 32 : 6) * mib
    }
    if (total <= 0) {
        print "无法估算收发上限（无法读取总内存）"
        exit 1
    }
    estimate = (total / 128 < cap ? total / 128 : cap)
    required = 2 * speed * rtt * 125
    printf "%s 2×BDP %.3f MiB\n", name, required / mib
    for (i = 1; i <= tier_count; i++) {
        if (tiers[i] * mib >= required) {
            target[index_] = mem_target(current[index_], tiers[i] * mib, estimate, required)
            break
        }
    }
    if (target[index_]) {
        caps += target[index_]
        printf "@%s|%s %.0f|%s %.0f\n", name, prefix[index_], current[index_], defaults[index_], target[index_]
        printf "%s 目标上限 %.2f MiB\n", name, target[index_] / mib
    }
    if (target[index_] > current[index_])
        increase += target[index_] - current[index_]
}

function mem_target(value, tier, estimate, required,    goal) {
    goal = (tier > estimate ? tier : int(estimate))
    if (value < required) return goal
    return (value * 100 >= goal * 95 && value * 100 <= goal * 105 ? value + 0 : goal)
}

function tcp_pages_used(    line, fields, n, i) {
    while ((getline line < "/proc/net/sockstat") > 0) {
        if (line !~ /^TCP:/) continue
        n = split(line, fields)
        for (i = 2; i < n; i++)
            if (fields[i] == "mem" && fields[i+1] ~ /^[0-9]+$/) return fields[i+1] + 0
    }
    return -1
}

function plan_tcp_mem(    path, low_mib, base, pages, low, pressure, high, used) {
    if (total < 192 * mib) {
        print "无法生成 tcp_mem（总内存不足或无法读取）"
        return 1
    }
    if (total < 384 * mib) low_mib = 16
    else if (total < 896 * mib) low_mib = 32
    else if (total < 1792 * mib) low_mib = 64
    else low_mib = 96

    base = low_mib * mib / page_size
    pages = total / page_size
    path = proc "/tcp_mem"
    if ((getline < path) != 1 || NF != 3 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+$/) {
        print "无法生成 tcp_mem（无法读取当前阈值）"
        return 1
    }
    close(path)
    # 用 MemTotal 近似内核启动时可用于缓冲区的页数。
    low = mem_target($1, base, pages * 3 / 64, 0)
    pressure = mem_target($2, base * 1.5, pages / 16, 0)
    high = mem_target($3, base * 2.25, pages * 3 / 32, 0)
    pressure_bytes = pressure * page_size
    printf "@tcp_mem|%s %s %s|%.0f %.0f %.0f\n", $1,$2,$3,low,pressure,high
    if ($1 == low && $2 == pressure && $3 == high) {
        print "tcp_mem 保持当前值（页）", $1, $2, $3
        return 0
    }
    if (($1 < low || $2 < pressure || $3 < high) && available - increase < 2 * high * page_size) {
        print "无法生成 tcp_mem（可用内存不足）"
        return 1
    }
    if ($1 > low || $2 > pressure || $3 > high) {
        used = tcp_pages_used()
        if (used < 0 || used >= pressure) {
            print "拒绝降低 tcp_mem（无法读取 TCP 占用或已达到目标压力阈值）"
            return 1
        }
        print "注意：将降低部分或全部 tcp_mem 阈值"
    }
    printf "net.ipv4.tcp_mem %s %s %s -> %.0f %.0f %.0f （页，%g / %g / %g MiB）\n",
        $1, $2, $3, low, pressure, high, low * page_size / mib, pressure * page_size / mib, high * page_size / mib
    return 0
}

BEGIN {
    rtt = ENVIRON["TCP_RTT"]
    receive = ENVIRON["TCP_RECEIVE"]
    send = ENVIRON["TCP_SEND"]
    if (receive == "" && send == "") {
        if (!adjust_tcp_mem || rtt != "") {
            print "请填写收发速率，或单独使用 --tcp-mem" > "/dev/stderr"
            exit 2
        }
    } else if (!positive(rtt) || (receive != "" && !positive(receive)) ||
               (send != "" && !positive(send))) {
        print "RTT 和所填速率必须是正数，接收和发送至少填一项" > "/dev/stderr"
        exit 2
    }

    mib = 1048576
    tier_count = split("4 8 16 32 48 64", tiers)
    if (page_size !~ /^[0-9]+$/ || page_size < 4096 || mib % page_size) {
        print "无法确认系统页大小，未生成调优方案" > "/dev/stderr"
        exit 1
    }
    while ((getline < "/proc/meminfo") > 0) {
        if ($1 == "MemTotal:") total = $2 * 1024
        if ($1 == "MemAvailable:") available = $2 * 1024
    }
    close("/proc/meminfo")

    if (receive != "") read_buffer(++count, "tcp_rmem", receive)
    if (send != "") read_buffer(++count, "tcp_wmem", send)

    for (i = 1; i <= count; i++) {
        if (!target[i]) {
            print names[i] " 所需上限超过 64 MiB 档位"
            incomplete = 1
        } else if (target[i] == current[i] && prefix[i] == defaults[i]) {
            printf "%s 保持当前上限 %.0f （字节）\n", names[i], current[i]
        } else if (target[i] > current[i] && (available == "" || increase > available)) {
            print names[i], (available == "" ? "无法读取可用内存" : "上限增量超过可用内存")
            incomplete = 1
        } else {
            if (prefix[i] != defaults[i]) print "注意：将恢复 " names[i] " 的 Linux 默认最小值和初始值"
            if (target[i] < current[i]) print "注意：将降低 " names[i] " 上限"
            printf "net.ipv4.%s %s %.0f -> %s %.0f （字节）\n",
                names[i], prefix[i], current[i], defaults[i], target[i]
        }
    }
    if (!incomplete && adjust_tcp_mem) incomplete = plan_tcp_mem()
    if (!incomplete && caps) {
        if (!adjust_tcp_mem && (getline < (proc "/tcp_mem")) == 1 && NF == 3)
            pressure_bytes = $2 * page_size
        if (pressure_bytes && caps >= pressure_bytes)
            printf "注意：所选方向上限合计 %.2f MiB 达到或超过全局压力线 %.2f MiB。上限并非预分配量，小内存设备请关注并发占用。\n", caps/mib, pressure_bytes/mib
    }
    exit (incomplete ? 1 : 0)
}' || return $?
if [ -z "$openwrt" ]; then
    for key in tcp_congestion_control default_qdisc; do
        setting_path "$key"
        current=$(run cat "$path") || fail "无法读取 $key"
        case $current in ''|*[!a-zA-Z0-9_-]*) fail "$key 当前值无效" ;; esac
        case $key in
            tcp_congestion_control) name=net.ipv4.tcp_congestion_control target=bbr ;;
            default_qdisc) name=net.core.default_qdisc target=fq ;;
        esac
        printf '@%s|%s|%s\n' "$key" "$current" "$target"
        if [ "$current" = "$target" ]; then
            printf '%s 保持 = %s\n' "$name" "$target"
        else
            if [ "$target" = bbr ]; then
                run awk '{for(i=1;i<=NF;i++) if ($i=="bbr") found=1} END {exit !found}' "$proc/tcp_available_congestion_control" 2>/dev/null ||
                    printf '%s\n' '未确认 BBR 支持，模块可能尚未加载。'
            elif [ ! -d /sys/module/sch_fq ]; then
                printf '%s\n' '未确认 FQ 支持，模块可能内置或尚未加载。'
            fi
            printf '%s %s -> %s\n' "$name" "$current" "$target"
        fi
    done
    printf '%s\n' '检查 BBR 和 FQ 默认值。现有网卡队列保持不变。'
fi
}

prepare_plan() {
    raw=$(calculate)
    result=$?
    if [ "$1" = preview ]; then
        printf '%s\n' "$raw" | run awk '!/^@/'
    fi
    [ "$result" -eq 0 ] || return "$result"
    source=/dev/null
    if [ -e "$config" ] || [ -L "$config" ]; then
        if [ ! -f "$config" ] || [ -L "$config" ]; then fail "配置文件无效 $config"; fi
        source=$config
        [ -r "$config" ] || source=''
    fi
    plan=$(printf '%s\n' "$raw" | run awk -F'|' -v source="$source" '
        BEGIN {
            rc = -1
            while (source != "" && (rc = (getline line < source)) > 0) {
                sub(/^[[:space:]-]*/, "", line)
                key = line
                sub(/[[:space:]=].*$/, "", key)
                gsub(/\//, ".", key)
                sub(/^[^[:space:]=]+[[:space:]=]+/, "", line)
                sub(/[[:space:]]+$/, "", line)
                gsub(/[[:space:]]+/, " ", line)
                saved[key] = line
                count[key]++
            }
        }
        /^@/ {
            name = substr($1,2)
            key = (name == "default_qdisc" ? "net.core." : "net.ipv4.") name
            if (rc < 0) disk = "unknown"
            else disk = (count[key] != 1 || saved[key] != $3) ? "file" : ""
            print name "|" $2 "|" $3 "|" disk
        }') || fail '无法核对持久化参数'
    updates='' runtime='' files=''
    while IFS='|' read -r key old new disk; do
        [ -n "$key" ] || continue
        if [ "$disk" = unknown ]; then
            if is_root; then fail "无法读取 $config"; fi
            printf '无法核实 %s 持久化值，请以 root 查看\n' "$key"
        fi
        [ "$old" != "$new" ] || [ -n "$disk" ] || continue
        updates="$updates${updates:+$newline}$key $new"
        if [ "$old" != "$new" ]; then
            runtime="$runtime${runtime:+$newline}$key $new"
        fi
        if [ "$disk" = file ]; then
            files="$files${files:+$newline}$key $new"
            [ "$1" != preview ] || printf '待持久化 %s = %s\n' "$key" "$new"
        fi
    done <<EOF
$plan
EOF
}

check_conflicts() {
    set --
    for file in /etc/sysctl.d/*.conf /etc/sysctl.conf; do
        if [ "$file" = "$config" ] || [ ! -f "$file" ] || [ ! -r "$file" ]; then continue; fi
        set -- "$@" "$file"
    done
    [ "$#" -gt 0 ] || return 0
    run awk -v plan="$plan" '
        BEGIN {
            n = split(plan, rows, "\n")
            for (i=1; i<=n; i++) {
                split(rows[i], fields, /[|]/)
                key = (fields[1]=="default_qdisc" ? "net.core." : "net.ipv4.") fields[1]
                wanted[key] = fields[3]
            }
        }
        {
            sub(/^[[:space:]-]*/, "")
            gsub(/\//, ".")
            gsub(/=/, " ")
            key=$1
            $1=""
            sub(/^ /,"")
            if (key in wanted && $0 != wanted[key])
                print "注意：" FILENAME " 中的 " key " 值不同，加载顺序可能影响重启结果"
        }' "$@"
}

configure() {
    prepare_plan preview || return $?
    check_conflicts
    if [ -z "$updates" ]; then printf '%s\n' '配置已生效'; return 0; fi
    [ "$1" != plan ] || return 0
    if ! is_root; then
        [ "$1" = guided ] && return 0
        fail '请以 root 运行'
    fi
    if [ -z "$yes" ]; then
        printf '\n备份原配置并立即应用上述 TCP 参数？ [y/N] '
        IFS= read -r answer || return 0
        case $answer in y|Y) ;; *) return 0 ;; esac
    fi
    require_tools awk cat mkdir rmdir rm mktemp cp mv chmod
    start_write
    if [ -n "$previous" ] || [ -e "$state/baseline" ]; then validate_backup "$state/baseline"; fi
    confirmed=$plan
    prepare_plan locked || fail '无法重新生成配置，请重新开始调优'
    [ "$confirmed" = "$plan" ] || fail '系统参数已变化，请重新开始调优'
    apply_config
}

main "$@"
