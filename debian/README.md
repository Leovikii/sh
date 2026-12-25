# Debian 工具

TCP 调优脚本和使用说明已移至 [`tcp-tune/`](../tcp-tune/)。

## 一键安装 Docker、Caddy 并配置 UFW

在仓库根目录运行 `sudo bash debian/setup-server.sh`。使用 root 账户时可省略 `sudo`。

**运行前请确认**：脚本会启用 UFW，默认拒绝入站、允许出站，并向所有来源开放下表端口。已有的来源限制可能因此失去作用。请先为其他需要保留的服务添加放行规则。远程操作时，请保留当前会话，另开连接验证登录后再断开。

如果系统已安装 `curl`，也可以直接下载运行。

```bash
curl -fsSLO https://raw.githubusercontent.com/Leovikii/sh/main/debian/setup-server.sh && sudo bash setup-server.sh
```

## Docker 和 Caddy

Debian 13 上，脚本显式安装 `docker.io`（引擎）、`docker-cli`（命令行）、`docker-compose`（Compose V2）、`docker-buildx`（镜像构建）和 `caddy`。即使 APT 关闭了推荐依赖，也能补齐这些组件。其他 Debian 版本沿用 `docker.io` 和 `caddy` 的安装方式。三个组件共用一次 APT 索引更新，全部存在时跳过更新。

脚本使用系统已配置的 APT 源，不添加第三方源。检测到 Docker CE 相关包或手动安装的引擎时，会跳过 Docker 安装，缺失组件请从原渠道补齐。Docker 和 Caddy 分开安装，若需要卸载其他软件包，APT 会中止该项安装。

Debian 13 上还会验证 `dockerd --version`、`docker --version`、`docker compose version` 和 `docker buildx version`。安装或命令验证失败时返回非零退出码。脚本单独显示 systemd 服务状态，不主动启停服务。软件包可能自动启动服务，若 Caddy 未启动，请检查 80 端口占用和 `journalctl -u caddy`。

## UFW 双栈规则

脚本在安装前和配置前自动检查 OpenSSH 的监听端口，支持多个端口和 systemd 套接字激活。只有检测到 SSH 监听 22 时才会放行 22/TCP。未检测到 SSH 监听端口或 IPv6 地址（含回环地址）时，脚本会停止。

脚本默认拒绝入站、允许出站，向所有 IPv4 和 IPv6 来源放行以下端口，随后启用 UFW 并显示状态。

| 协议 | 端口 | 脚本配置 |
| --- | --- | --- |
| TCP | SSH 实际监听端口 | 自动检测 |
| TCP | 80、443、8443 | `tcp_ports` |
| UDP | 443、8443 | `udp_ports` |

如果 8443 上的服务只使用 TCP，可在运行前从 `udp_ports` 中移除 8443。脚本保留已有规则，卸载后重装时请检查历史配置。

已安装 UFW 时跳过安装，重跑会从 `/etc/ufw/user.rules` 和 `user6.rules` 分别检查 IPv4、IPv6 入站规则，只补缺少的端口和协议。仅限特定来源或网卡的规则不算全局放行。遇到优先匹配的全局拒绝或限速规则时，脚本报错退出，请用 `sudo ufw show added` 核对。

脚本还会开启 IPv6 支持、补齐默认策略并启用 UFW。只有 UFW 已启用、双栈规则和默认策略均完整时，才提示并跳过配置。脚本不会删除旧 SSH 端口的放行规则。请用 `sudo ufw status verbose` 核对最终状态。Docker 发布的容器端口可能绕过 UFW 入站规则。
