#!/bin/sh

key=net.ipv4.tcp_rmem
proc=/proc/sys/net/ipv4/tcp_rmem
config=/etc/sysctl.d/99-tcpbuf.conf
lock=/var/run/tcpbuf.lock

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

read_values() {
    awk 'NR == 1 && NF == 3 && $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ {
        print $1, $2, $3
        ok = 1
    }
    END { if (!ok) exit 1 }' "$1"
}

write_values() {
    printf '%s\n' "$1" > "$proc" && [ "$(read_values "$proc")" = "$1" ]
}

backup() {
    awk -v key="$key" '
        NR == 1 && $0 ~ /^# original [0-9]+ [0-9]+ [0-9]+$/ {
            original = $3 " " $4 " " $5
        }
        NR == 2 && $1 == key && $2 == "=" && NF == 5 &&
            $3 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/ && $5 ~ /^[0-9]+$/ {
            configured = $3 " " $4 " " $5
        }
        END { if (NR != 2 || !original || !configured) exit 1; print original "|" configured }
    ' "$config"
}

check_state() {
    [ "$(read_values "$proc")" = "$current" ] && [ ! -L "$config" ] ||
        fail '当前值或配置路径已变化，请重新运行。'
    if [ -n "$saved" ]; then
        [ "$(backup)" = "$saved" ] || fail '配置已变化，请重新运行。'
    else
        [ ! -e "$config" ] || fail '配置已变化，请重新运行。'
    fi
}

optimize() {
    for file in /etc/sysctl.d/*.conf /etc/sysctl.conf; do
        [ "$file" != "$config" ] || continue
        [ -f "$file" ] || continue
        grep -Eq '^[[:space:]]*-?net[./]ipv4[./]tcp_rmem[[:space:]=]' "$file"
        case $? in
            0) fail "$file 已设置 $key，请先检查现有配置。" ;;
            1) ;;
            *) fail "无法检查 $file" ;;
        esac
    done

    printf '确认%s并应用目标值？[y/N，默认退出] ' "${action}"
    IFS= read -r answer || return 0
    case "$answer" in y|Y|yes|YES) ;; *) return 0 ;; esac
    check_state
    tmp=$(mktemp /etc/sysctl.d/.tcpbuf.XXXXXX) || fail '无法创建临时文件。'
    printf '# original %s\n%s = %s\n' "$original" "$key" "$target" > "$tmp" ||
        fail '保存备份和配置失败。'
    if [ -z "$saved" ]; then
        mv "$tmp" "$config" || fail '保存备份失败。'
        tmp=
    fi
    if write_values "$target" && { [ -z "$tmp" ] || mv "$tmp" "$config"; }; then
        tmp=
        printf '已应用，原值保存在 %s 首行。\n' "$config"
    else
        if [ "$(read_values "$proc")" = "$current" ] || write_values "$current"; then
            [ -n "$saved" ] || rm "$config" || fail "无法移除 $config"
            fail '应用失败，已恢复原值。'
        fi
        fail "应用失败，备份保留在 $config，请检查并回滚。"
    fi
}

rollback() {
    check_state
    write_values "$original" || fail '恢复失败，已保留备份。'
    rm "$config" || fail '已恢复运行值，但无法删除持久化配置，重启后可能再次生效。'
    printf '已回滚到 %s。\n' "$original"
}

[ -f /etc/openwrt_release ] || fail '仅支持 OpenWrt。'
awk '/^Uid:/ { root = ($3 == 0) } END { exit !root }' /proc/self/status || fail '请以 root 运行。'
umask 077
mkdir "$lock" 2>/dev/null || fail "无法取得锁，请检查 $lock"
tmp=
trap '[ -z "$tmp" ] || rm -f "$tmp"; rmdir "$lock"' EXIT
trap 'exit 1' HUP INT TERM

current=$(read_values "$proc") || fail "无法读取 $key"
printf '\nOpenWrt TCP 接收缓冲区优化\n'
awk -F"'" '/^DISTRIB_DESCRIPTION=/{print "系统版本  " $2}' /etc/openwrt_release
printf '内核版本  %s\n' "$(uname -r)"
ram=$(awk '/^MemTotal:/ && $2 ~ /^[0-9]+$/ && $2 > 0 {print $2; exit}' /proc/meminfo)
awk -v ram="$ram" 'BEGIN {if (ram) printf "系统内存  %.1f MiB\n", ram/1024}'
printf '\n%s（字节）\n当前值  %s\n' "$key" "$current"
[ ! -L "$config" ] || fail "拒绝操作符号链接 $config"
saved=
original=$current
if [ -e "$config" ]; then
    [ -f "$config" ] && saved=$(backup) || fail "无法识别备份，请检查 $config"
    original=${saved%|*}
    configured=${saved#*|}
    printf '配置值  %s\n备份值  %s\n' "$configured" "$original"
    if [ "$current" = "$configured" ]; then
        printf '状态    已生效\n'
    else
        printf '状态    当前值与配置不一致\n'
    fi
fi

target=
action=备份
if [ -z "$ram" ]; then
    printf '无法读取系统内存，跳过调整。\n'
elif [ "$ram" -le 524288 ]; then
    printf '系统内存不超过 512 MiB，保留原值。\n'
else
    limit=$(awk -v kb="$ram" 'BEGIN { print (kb >= 3145728 ? 50331648 : kb * 16) }')
    high=${current##* }
    if [ "$high" -eq "$limit" ]; then
        printf '当前上限与目标值相同，无需调整。\n'
    else
        target="${current% *} $limit"
        printf '目标值  %s\n' "$target"
        awk -v a="$high" -v b="$limit" 'BEGIN {
            printf "接收上限%s  %.2f MiB → %.2f MiB\n", (a>b ? "调低" : "调高"), a/1048576, b/1048576
        }'
        case "$(cat /proc/sys/net/ipv4/tcp_moderate_rcvbuf 2>/dev/null)" in
            1) ;;
            0) printf '注意：TCP 接收缓冲区自动调节已关闭，调整上限可能无效。\n' ;;
            *) printf '注意：无法读取 TCP 接收缓冲区自动调节状态。\n' ;;
        esac
    fi
fi
if [ -z "$saved" ]; then
    [ -n "$target" ] || exit 0
    optimize
    exit $?
fi
printf '\n1. 回滚到备份值\n'
action=保留首次备份
[ -z "$target" ] || printf '2. 应用目标值（保留首次备份）\n'
printf '0. 退出\n'
while :; do
    printf '请选择 '
    IFS= read -r choice || exit 0
    case "$choice" in
        0) exit 0 ;;
        1) rollback; exit 0 ;;
        2) if [ -n "$target" ]; then optimize; exit $?; fi ;;
        *) printf '请选择菜单中的操作。\n' ;;
    esac
done
