# Debian 安装脚本

## 一键安装 Docker 和 Caddy

已下载仓库时，在仓库根目录运行 `sudo bash debian/setup-docker-caddy.sh`。使用 root 账户时可省略 `sudo`。

如果系统已安装 `curl`，也可以直接下载运行。

```bash
curl -fsSLO https://raw.githubusercontent.com/Leovikii/sh/main/debian/setup-docker-caddy.sh && sudo bash setup-docker-caddy.sh
```

脚本使用系统已配置的 APT 软件源安装缺失的 `docker.io` 和 `caddy`。已安装的组件会跳过，全部存在时无需更新软件包索引。Docker 按本机引擎检测，仅有客户端时仍会尝试安装引擎。若安装需要卸载其他软件包，APT 会中止该项安装。

安装结束后分别显示安装结果和 systemd 服务状态。安装失败时返回非零退出码。软件包可能自动启动服务，若 Caddy 未启动，请检查 80 端口占用和 `journalctl -u caddy`。

## UFW 首次安装

### 一键下载并运行

```bash
curl -fsSLO https://raw.githubusercontent.com/Leovikii/sh/main/debian/setup-ufw.sh && sudo bash setup-ufw.sh
```

已安装 UFW 时，脚本提示后退出，即使防火墙未启用也不会修改配置。首次安装要求系统已有 IPv6 地址（含回环地址）。

脚本在安装前和启用防火墙前自动检查 OpenSSH 的监听端口，支持多个端口和 systemd 套接字激活。只有检测到 SSH 监听 22 时才会为它放行 22/TCP。未检测到 SSH 监听端口时，脚本会停止。远程操作时，请保留当前会话，另开连接验证登录后再断开。

脚本默认拒绝入站、允许出站，向所有 IPv4 和 IPv6 来源放行以下端口，随后启用 UFW 并显示状态。

| 协议 | 端口 | 脚本配置 |
| --- | --- | --- |
| TCP | SSH 实际监听端口 | 自动检测 |
| TCP | 80、443、8443 | `tcp_ports` |
| UDP | 443、8443 | `udp_ports` |

如果 8443 上的服务只使用 TCP，可在运行前从 `udp_ports` 中移除 8443。脚本保留已有规则，卸载后重装时请检查历史配置。

若安装成功后配置中断，重跑会跳过。请用 `sudo ufw status verbose` 和 `sudo ufw show added` 检查状态与规则，补齐缺失配置后再启用。
