# Debian 服务器初始化

安装 Docker、Caddy 和 UFW。重复运行会补齐缺少的软件包和防火墙规则。

脚本会启用 UFW，默认拒绝入站、允许出站，并向**所有 IPv4 和 IPv6 来源**开放以下端口。

- **TCP**　自动检测的 SSH 端口、80、443、8443
- **UDP**　443、8443

## 使用

需要 OpenSSH 正在监听，且系统有 IPv6 地址。请提前放行其他必要端口。**已有的 SSH 来源限制可能失效。**

```bash
curl -fsSLO https://raw.githubusercontent.com/Leovikii/sh/main/debian/setup-server.sh && sudo bash setup-server.sh
```

已下载仓库时，在仓库根目录运行 `sudo bash debian/setup-server.sh`。

远程操作时，请保留当前 SSH 会话，另开连接确认能登录后再断开。
