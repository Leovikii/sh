# OpenWrt 工具

## `tcpbuf.sh`

根据 OpenWrt 的 `MemTotal` 调整本机 TCP 接收缓冲区上限，仅修改 `net.ipv4.tcp_rmem` 第三项。适用于路由器本机的 TCP 连接（如代理下载），普通 NAT 转发通常不受影响。

内存不超过 512 MiB 时保留原值。其余设备按 `min(MemTotal / 64, 48 MiB)` 计算目标值，不限制内核版本。该值是单连接自动调节上限，实际收益取决于线路和负载。

### 下载与运行

以 root 身份运行。

```sh
wget -O tcpbuf.sh https://raw.githubusercontent.com/Leovikii/sh/main/wrt/tcpbuf.sh
sh tcpbuf.sh
```

当前上限与目标相同时无需调整。两者不同时，脚本显示调高或调低的幅度。输入 `y` 确认应用，直接回车退出。首次应用将原值写入 `/etc/sysctl.d/99-tcpbuf.conf` 第一行注释，保存配置后立即生效并校验。

已有备份时，脚本显示当前值、配置值、备份值及生效状态。选择 `1` 直接回滚到首次备份并删除配置文件，选择 `0` 退出。若当前值与目标不同，还可选择 `2` 确认应用新目标并保留首次备份。固件升级可能清除该文件及其中的备份。

若未开启 `tcp_moderate_rcvbuf`，脚本只提示，不改动该开关。若其他 sysctl 配置已设置 `tcp_rmem`，脚本会提示冲突文件并停止应用。

## `overlay.sh`

### 功能

自动识别 OpenWrt 25.12+ 的根磁盘、rootfs 分区及 overlay 文件系统，完成只读诊断、依赖安装、分区扩展和 ext2/ext3/ext4/f2fs 在线扩容。

### 下载

```sh
wget -O overlay.sh https://raw.githubusercontent.com/Leovikii/sh/main/wrt/overlay.sh
```

中国大陆网络可使用 CDN 加速：

```sh
wget -O overlay.sh https://cdn.jsdelivr.net/gh/Leovikii/sh@main/wrt/overlay.sh
```

### 运行

```sh
chmod +x overlay.sh && ./overlay.sh
```

## `eximg.sh`

### 功能

在 Debian/Ubuntu 环境中复制或解压 OpenWrt 镜像，扩展镜像容量，修复 GPT 备份分区表并将第二分区扩展到镜像末尾。

### 下载

```sh
wget -O eximg.sh https://raw.githubusercontent.com/Leovikii/sh/main/wrt/eximg.sh
```

### 运行

```sh
chmod +x eximg.sh && sudo ./eximg.sh <镜像文件> <目标容量GB>
```
