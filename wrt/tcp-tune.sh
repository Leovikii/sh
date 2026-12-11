#!/bin/sh

version=0.1.0-alpha.4
state=/etc/tcp-tune
config=/etc/sysctl.d/99-tcp-tune.conf
proc=/proc/sys/net/ipv4
lock=/var/run/tcp-tune.lock

usage() {
    printf '%s\n' \
        'sh tcp-tune.sh    打开菜单' \
        'sh tcp-tune.sh [--apply] [--tcp-mem] --rtt MS [--receive MBPS] [--send MBPS]' \
        'RTT 填常见上沿，单位 ms。接收和发送按本机视角填写，单位 Mbps，至少填一项。' \
        '--tcp-mem 同时调整本机全局 TCP 内存阈值。' \
        '携带参数时默认生成建议。--apply 确认后应用，--restore 恢复，--status 查看备份。'
}

menu() {
    while :; do
        printf '\nTCP 调优 %s\n1. 开始调优\n' "$version"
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
        printf '常见 RTT 上沿（ms，例如 180） '
        IFS= read -r rtt || return 0
        printf '%s\n' '客户端下载 = 服务端发送，客户端上传 = 服务端接收。'
        printf '本机接收速率（Mbps，回车跳过） '
        IFS= read -r receive || return 0
        printf '本机发送速率（Mbps，回车跳过） '
        IFS= read -r send || return 0
        printf '同时调整本机全局 TCP 内存阈值？ [y/N] '
        IFS= read -r answer || return 0
        adjust_tcp_mem=
        case $answer in y|Y) adjust_tcp_mem=1 ;; esac
        (configure guided)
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
    [ -f "$state/$previous/metadata" ] && [ -s "$state/$previous/runtime" ] || fail '备份不完整'
    IFS= read -r schema < "$state/$previous/metadata" || fail '无法读取备份元数据'
    [ "$schema" = '备份格式=1' ] || fail '不支持此备份格式'
}

cleanup() {
    [ -z "$config_tmp" ] || run rm -f "$config_tmp"
    [ -z "$index_tmp" ] || run rm -f "$index_tmp"
    [ -z "$stage" ] || forget "$stage"
    run rmdir "$lock"
}

is_root() {
    while read -r field real effective rest; do
        if [ "$field" = Uid: ]; then
            [ "$effective" = 0 ]
            return
        fi
    done < /proc/self/status
    return 1
}

start_write() {
    is_root || fail '请以 root 运行'
    umask 077
    run mkdir "$lock" 2>/dev/null || fail "无法取得锁，检查 $lock"
    trap cleanup 0
    trap 'exit 1' HUP INT TERM
    run mkdir -p "$state" "${config%/*}" || fail '无法创建配置目录'
    latest_backup
}

forget() {
    run rm -f "$1/metadata" "$1/runtime" "$1/config" || return 1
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
        case $key in tcp_rmem|tcp_wmem|tcp_mem) ;; *) return 1 ;; esac
        case $low:$initial:$high in *[!0-9:]*) return 1 ;; esac
        [ -n "$low" ] && [ -n "$initial" ] && [ -n "$high" ] && [ -z "$extra" ] || return 1
        printf '%s %s %s\n' "$low" "$initial" "$high" > "$proc/$key" || return 1
    done
}

restore_backup() {
    backup=$1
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

apply_config() {
    updates=$(printf '%s\n' "$plan" | run awk '/^net\.ipv4\.tcp_([rw]mem|mem) / && $5 == "->" {
        sub(/^net\.ipv4\./, "", $1)
        print $1, $6, $7, $8
    }')
    [ -n "$updates" ] || fail '没有可应用的配置'

    config_tmp=$(run mktemp "${config%/*}/.tcp-tune.XXXXXX") || fail '无法创建临时配置'
    original=无
    config_source=/dev/null
    if [ -e "$config" ] || [ -L "$config" ]; then
        [ -f "$config" ] && [ ! -L "$config" ] || fail "配置文件无效 $config"
        original=有
        config_source=$config
    fi
    printf '%s\n' "$updates" | run awk -v source="$config_source" '
        { changes[$1] = "net.ipv4." $1 " = " $2 " " $3 " " $4 }
        END {
            while ((result = (getline line < source)) > 0) {
                key = line
                sub(/^[[:space:]-]*/, "", key)
                sub(/[[:space:]=].*$/, "", key)
                gsub(/\//, ".", key)
                sub(/^net\.ipv4\./, "", key)
                if (!(key in changes)) print line
            }
            if (result < 0) exit 1
            if ("tcp_rmem" in changes) print changes["tcp_rmem"]
            if ("tcp_wmem" in changes) print changes["tcp_wmem"]
            if ("tcp_mem" in changes) print changes["tcp_mem"]
        }
    ' > "$config_tmp" || fail '无法生成配置'
    stage=$(run mktemp -d "$state/backup.XXXXXX") || fail '无法创建备份'
    while IFS=' ' read -r key rest; do
        run awk -v key="$key" 'NF == 3 { print key, $1, $2, $3; found = 1 }
            END { if (!found) exit 1 }' "$proc/$key" >> "$stage/runtime" || fail '无法备份内核值'
    done <<EOF
$updates
EOF
    if [ "$original" = 有 ]; then
        if [ "$(show_file "$config")" = "$(show_file "$config_tmp")" ] &&
            [ "$updates" = "$(show_file "$stage/runtime")" ]; then
            printf '%s\n' '配置已生效'
            return 0
        fi
        run cp -p "$config" "$stage/config" || fail '无法备份原配置'
    fi
    stamp=未知
    if has_tool date; then
        stamp=$(run date -u '+%Y-%m-%dT%H:%M:%SZ') || stamp=未知
    fi
    printf '%s\n' '备份格式=1' "脚本版本=$version" "备份时间=$stamp" "原配置=$original" \
        "配置路径=$config" "RTT(ms)=$rtt" "接收(Mbps)=$receive" "发送(Mbps)=$send" \
        > "$stage/metadata" || fail '无法保存备份元数据'
    snapshot=$stage
    stage=
    publish "${snapshot##*/}" || fail "无法更新备份索引，备份位于 $snapshot"

    if printf '%s\n' "$updates" | write_runtime && run mv -f "$config_tmp" "$config"; then
        config_tmp=
        [ -z "$previous" ] || forget "$state/$previous" || printf '%s\n' '旧备份清理失败' >&2
        printf '%s\n' '已应用 TCP 配置'
    elif run rm -f "$config_tmp" && restore_backup "$snapshot" && publish "$previous"; then
        forget "$snapshot"
        fail '应用失败，已恢复原值'
    else
        fail '应用失败，备份已保留，请运行 --restore'
    fi
}

main() {
case ${1-} in
    '') menu; exit $? ;;
    -h|--help) usage; exit 0 ;;
    -V|--version) printf '%s\n' "$version"; exit 0 ;;
    --status|--restore)
        [ "$#" -eq 1 ] || fail '此操作无需其他参数'
        if [ "$1" = --restore ]; then
            [ ! -d "$state" ] || [ -x "$state" ] || fail '请以 root 恢复备份'
        else
            [ ! -d "$state" ] || [ -x "$state" ] || fail '请以 root 查看备份'
        fi
        latest_backup
        if [ -z "$previous" ]; then
            printf '%s\n' '没有可恢复的备份'
        elif [ "$1" = --status ]; then
            printf '备份目录 %s/%s\n' "$state" "$previous"
            show_file "$state/$previous/metadata" && show_file "$state/$previous/runtime" || fail '无法读取备份'
        else
            require_tools mkdir rmdir rm mktemp cp mv
            start_write
            [ -n "$previous" ] || fail '没有可恢复的备份'
            restore_backup "$state/$previous" || fail '恢复失败，备份已保留'
            publish '' || fail '配置已恢复，无法清理备份索引'
            forget "$state/$previous" || fail '配置已恢复，无法清理备份文件'
            printf '%s\n' '已恢复'
        fi
        exit 0
        ;;
esac

mode=plan rtt= receive= send= adjust_tcp_mem= role= down= up=
while [ "$#" -gt 0 ]; do
    case $1 in
        --apply) mode=apply; shift; continue ;;
        --tcp-mem) adjust_tcp_mem=1; shift; continue ;;
    esac
    if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        printf '缺少 %s 的值\n' "$1" >&2
        exit 2
    fi
    case $1 in
        --role) role=$2 ;;
        --rtt) rtt=$2 ;;
        --receive) receive=$2 ;;
        --send) send=$2 ;;
        --down) down=$2 ;;
        --up) up=$2 ;;
        *) printf '未知选项 %s\n' "$1" >&2; exit 2 ;;
    esac
    shift 2
done

if [ -n "$role$down$up" ]; then
    [ -z "$receive$send" ] || fail '--receive / --send 请与旧版 --role / --down / --up 分开使用'
    case $role in
        client) receive=$down; send=$up ;;
        server) receive=$up; send=$down ;;
        *) printf '%s\n' '--role 必须是 client 或 server' >&2; exit 2 ;;
    esac
fi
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
            if (header[6] == 1) word += $1 * 256 ^ position
            else word = word * 256 + $1
            if (position != width - 1) next
            if (NR % (2 * width)) tag = word
            else if (tag == 6 && word > 0) { printf "%.0f\n", word; exit }
            else if (tag == 0) exit
            word = 0
        }
    '
}

calculate() {
page_size=
[ -z "$adjust_tcp_mem" ] || page_size=$(detect_page_size)
LC_ALL=C TCP_RTT=$rtt TCP_RECEIVE=$receive TCP_SEND=$send run awk \
    -v adjust_tcp_mem="$adjust_tcp_mem" -v proc="$proc" -v page_size="$page_size" '
function positive(value) {
    return value ~ /^[0-9]+([.][0-9]+)?$/ && length(value) <= 15 && value + 0 > 0
}

function read_buffer(index_, name, speed,    path, i) {
    path = proc "/" name
    if ((getline < path) != 1 || NF != 3 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+$/) {
        printf "无法读取 %s\n", path > "/dev/stderr"
        exit 1
    }
    close(path)
    names[index_] = name
    prefix[index_] = $1 " " $2
    initial[index_] = $2 + 0
    current[index_] = $3 + 0
    window[index_] = speed * rtt * 125
    required[index_] = 2 * window[index_]
    for (i = 1; i <= tier_count; i++) {
        if (tiers[i] * mib >= required[index_]) {
            target[index_] = tiers[i] * mib
            break
        }
    }
    if (target[index_] > current[index_])
        increase += target[index_] - current[index_]
}

function plan_tcp_mem(    path, low_mib, pressure_mib, high_mib, low, pressure, high) {
    if (total < 192 * mib) {
        print "无法生成 tcp_mem（总内存不足或无法读取）"
        return 1
    }
    if (total < 384 * mib) low_mib = 16
    else if (total < 896 * mib) low_mib = 32
    else if (total < 1792 * mib) low_mib = 64
    else low_mib = 96

    pressure_mib = low_mib * 1.5
    high_mib = low_mib * 2
    if (available - increase < 2 * high_mib * mib) {
        print "无法生成 tcp_mem（可用内存不足）"
        return 1
    }
    if (page_size <= 0 || (low_mib * mib) % page_size || (pressure_mib * mib) % page_size) {
        print "无法生成 tcp_mem（无法换算系统页大小）"
        return 1
    }
    low = low_mib * mib / page_size
    pressure = pressure_mib * mib / page_size
    high = high_mib * mib / page_size
    path = proc "/tcp_mem"
    if ((getline < path) != 1 || NF != 3 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+$/) {
        print "无法生成 tcp_mem（无法读取当前阈值）"
        return 1
    }
    close(path)
    printf "net.ipv4.tcp_mem %s %s %s -> %.0f %.0f %.0f （页，%.0f / %.0f / %.0f MiB）\n",
        $1, $2, $3, low, pressure, high, low_mib, pressure_mib, high_mib
    return 0
}

BEGIN {
    rtt = ENVIRON["TCP_RTT"]
    receive = ENVIRON["TCP_RECEIVE"]
    send = ENVIRON["TCP_SEND"]
    if (!positive(rtt) || (receive == "" && send == "") ||
        (receive != "" && !positive(receive)) || (send != "" && !positive(send))) {
        print "RTT 和所填速率必须是正数，接收和发送至少填一项" > "/dev/stderr"
        exit 2
    }

    mib = 1048576
    tier_count = split("4 8 16 32 48 64", tiers)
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
        } else if (target[i] < initial[i]) {
            print names[i] " 目标上限低于当前默认缓冲"
            incomplete = 1
        } else if (target[i] > current[i] && (available == "" || increase > available)) {
            print names[i], (available == "" ? "无法读取可用内存" : "上限增量超过可用内存")
            incomplete = 1
        } else {
            printf "net.ipv4.%s %s %.0f -> %s %.0f （字节）\n",
                names[i], prefix[i], current[i], prefix[i], target[i]
        }
    }
    if (!incomplete && adjust_tcp_mem) incomplete = plan_tcp_mem()
    exit (incomplete ? 1 : 0)
}'
}

start_application() {
    require_tools awk mkdir rmdir rm mktemp cp mv
    start_write
}

configure() {
    require_tools awk
    plan=$(calculate)
    result=$?
    [ -z "$plan" ] || printf '\n%s\n' "$plan"
    [ "$result" -eq 0 ] || return "$result"

    [ "$1" != plan ] || return 0
    printf '\n备份原配置并立即应用上述 TCP 参数？ [y/N] '
    IFS= read -r answer || return 0
    case $answer in y|Y) ;; *) return 0 ;; esac
    start_application
    checked_plan=$(calculate) || fail '无法重新生成配置，请重新开始调优'
    [ "$checked_plan" = "$plan" ] || fail '系统参数已变化，请重新开始调优'
    apply_config
}

main "$@"
