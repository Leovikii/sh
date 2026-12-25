#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
# 在被测脚本运行时展开临时目录。
# shellcheck disable=SC2016
sed -e 's|/etc/default/ufw|$tmp/config|g; s|/etc/ufw/|$tmp/|g' \
    -e 's|/proc/net/if_inet6|$tmp/config|g; s/EUID/0/g' setup-server.sh > "$tmp/setup-server.sh"

dpkg-query() {
    case ${!#} in
        docker.io|docker-cli|docker-compose|caddy) echo installed ;;
        docker-buildx) [[ -f $tmp/buildx ]] && echo installed ;;
        ufw) [[ -f $tmp/installed ]] && echo installed ;;
        *) return 1 ;;
    esac
}
apt-get() {
    echo "$*" >> "$tmp/log"
    case $* in
        update) ;;
        'install -y --no-remove ufw') touch "$tmp/installed" ;;
        'install -y --no-remove docker-buildx') touch "$tmp/buildx" ;;
        *) return 1 ;;
    esac
}
ss() { echo 'LISTEN 0 128 *:2222 *:* users:(("sshd",pid=1,fd=3))'; }
systemctl() { :; }
docker() { :; }
dockerd() { :; }
ufw() {
    local file=user.rules
    if [[ $1 == status ]]; then
        if [[ -f $tmp/active ]]; then
            echo 'Status: active'
            if grep -q 'DEFAULT_INPUT_POLICY="DROP"' "$tmp/config"; then
                echo 'Default: deny (incoming), allow (outgoing), disabled (routed)'
            else
                echo 'Default: allow (incoming), allow (outgoing), disabled (routed)'
            fi
        else
            echo 'Status: inactive'
        fi
        return
    fi
    echo "$*" >> "$tmp/log"
    case $1 in
        allow)
            [[ $3 == ::/0 ]] && file=user6.rules
            echo "### tuple ### allow $9 $7 $3 any $3 in" >> "$tmp/$file" ;;
        --force) touch "$tmp/active" ;;
        default) sed -i 's/DEFAULT_INPUT_POLICY="ACCEPT"/DEFAULT_INPUT_POLICY="DROP"/' "$tmp/config" ;;
        reload) ;;
        *) return 1 ;;
    esac
}
run() {
    : > "$tmp/log"
    # shellcheck source=/dev/null
    ( source "$tmp/setup-server.sh" ) > "$tmp/output"
}
printf '%s\n' IPV6=yes 'DEFAULT_INPUT_POLICY="DROP"' 'DEFAULT_OUTPUT_POLICY="ACCEPT"' > "$tmp/config"
touch "$tmp/user.rules" "$tmp/user6.rules"
run
[[ $(grep -cx update "$tmp/log") == 1 ]]
grep -qx 'install -y --no-remove ufw' "$tmp/log"
if grep -qx 'VERSION_ID="13"' /etc/os-release; then
    grep -qx 'install -y --no-remove docker-buildx' "$tmp/log"
fi
[[ $(grep -c '^allow ' "$tmp/log") == 12 ]]
grep -qx 'allow from ::/0 to any port 2222 proto tcp' "$tmp/log"
grep -qx -- '--force enable' "$tmp/log"
run
[[ ! -s $tmp/log ]]
sed -i '/allow udp 8443 /s/any ::\/0/any 2001:db8::1/' "$tmp/user6.rules"
run
[[ $(cat "$tmp/log") == 'allow from ::/0 to any port 8443 proto udp' ]]
sed -i 's/allow tcp 443 /allow any 440:445 /; /allow udp 443 /d' "$tmp/user.rules"
rm "$tmp/active"
run
[[ $(cat "$tmp/log") == '--force enable' ]]
sed -i 's/IPV6=yes/IPV6=no/' "$tmp/config"
run
[[ $(cat "$tmp/log") == reload ]]
sed -i 's/DEFAULT_INPUT_POLICY="DROP"/DEFAULT_INPUT_POLICY="ACCEPT"/' "$tmp/config"
run
[[ $(cat "$tmp/log") == 'default deny incoming' ]]
sed -i 's/allow tcp 80 /deny tcp 80 /' "$tmp/user.rules"
set +e
( set -e; run ) 2> "$tmp/error"
code=$?
set -e
[[ $code == 1 && ! -s $tmp/log ]]
grep -q '80/tcp' "$tmp/error"
echo PASS
