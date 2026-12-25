# Debian 脚本维护说明

## 安装逻辑

- 使用系统 APT 源。仅在缺包时更新一次索引，各组件分开安装，使用 `--no-remove` 防止卸载其他软件包。
- Debian 13 安装 `docker.io`、`docker-cli`、`docker-compose` 和 `docker-buildx`，验证引擎、CLI、Compose 和 Buildx 命令。其他 Debian 版本只安装 `docker.io`。检测到 Docker CE 组件或手动安装的引擎时，跳过 Docker 安装。
- Docker 和 Caddy 的 systemd 服务状态仅用于展示。安装或命令验证失败时，脚本返回非零退出码。

## UFW 规则检查

- 安装前和配置前检查 OpenSSH 监听端口，兼容多个端口和 systemd 套接字激活。未检测到 SSH 监听或 IPv6 地址时停止。IPv6 回环地址也有效。
- 修改 `tcp_ports` 或 `udp_ports` 时，同步更新 README 和测试。脚本不会删除旧 SSH 端口规则。
- `missing_rules` 读取 `/etc/ufw/user.rules` 和 `/etc/ufw/user6.rules` 中的 `### tuple ###` 记录，分别判断两种地址族的覆盖情况。升级 UFW 时需核对该格式。
- 限定来源或网卡的规则不算全局放行。优先匹配的全局拒绝或限速规则会导致脚本报错。可用 `sudo ufw show added` 和 `sudo ufw status verbose` 核对。Docker 发布的端口可能绕过 UFW 入站规则。

## 验证

在仓库根目录运行以下命令。测试模拟软件包和防火墙操作，实际联网和 SSH 可达性需在隔离主机上验证。

```bash
bash -n debian/setup-server.sh
shellcheck -x debian/setup-server.sh debian/tests/setup-server-test.sh
bash debian/tests/setup-server-test.sh
```
