# Debian UFW 首次安装

在仓库根目录执行以下命令。通过 SSH 操作时，请先确认服务器实际监听的端口在脚本的 `tcp_ports` 数组内。保留当前会话，另开连接验证登录后再断开。

```bash
sudo SSH_CONNECTION="${SSH_CONNECTION:-}" bash debian/setup-ufw.sh
```

已安装 UFW 时，脚本提示后退出，即使防火墙未启用也不会修改配置。首次安装要求系统已有 IPv6 地址（含回环地址）。传入 `SSH_CONNECTION` 可让脚本检查当前 SSH 端口。

脚本默认拒绝入站、允许出站，向所有 IPv4 和 IPv6 来源放行以下端口，随后启用 UFW 并显示状态。

| 协议 | 端口 | 脚本配置 |
| --- | --- | --- |
| TCP | 22、80、443、8443 | `tcp_ports` |
| UDP | 443、8443 | `udp_ports` |

如果 8443 上的服务只使用 TCP，可在运行前从 `udp_ports` 中移除 8443。脚本保留已有规则，卸载后重装时请检查历史配置。

若安装成功后配置中断，重跑会跳过。请用 `sudo ufw status verbose` 和 `sudo ufw show added` 检查状态与规则，补齐缺失配置后再启用。
