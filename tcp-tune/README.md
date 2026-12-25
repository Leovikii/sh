# TCP 调优

[`tcp-tune.sh`](./tcp-tune.sh) 按带宽、RTT 和内存调整 TCP 缓冲区及全局阈值。应用时恢复所选方向的 Linux 默认最小值和初始值，并设置默认 BBR + FQ。OpenWrt 保留原拥塞控制和队列。

在仓库根目录运行 `sudo sh tcp-tune/tcp-tune.sh`，或单独下载。使用 root 账户时省略 `sudo`。

```sh
curl -fsSLO https://raw.githubusercontent.com/Leovikii/sh/main/tcp-tune/tcp-tune.sh
sudo sh tcp-tune.sh            # 交互调优
sh tcp-tune.sh --status        # 查看状态
sudo sh tcp-tune.sh --restore  # 恢复上次配置
```

[实测记录与调优依据](./docs/README.md) · [自动化测试](./tests/tcp-tune.sh)
