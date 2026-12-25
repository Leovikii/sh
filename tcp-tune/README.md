# TCP 调优 · 0.1.1

[`tcp-tune.sh`](./tcp-tune.sh) 按带宽、RTT 和内存调整 TCP 缓冲区及全局阈值。应用时恢复所选方向的 Linux 默认最小值和初始值，并设置默认 BBR + FQ。OpenWrt 保留原拥塞控制和队列。

在仓库根目录运行 `sudo sh tcp-tune/tcp-tune.sh`，或单独下载。使用 root 账户时省略 `sudo`。

```sh
curl -fsSLO https://raw.githubusercontent.com/Leovikii/sh/main/tcp-tune/tcp-tune.sh
sudo sh tcp-tune.sh            # 交互调优
sh tcp-tune.sh --status        # 查看状态
sudo sh tcp-tune.sh --restore  # 恢复上次配置
sudo sh tcp-tune.sh --restore-baseline  # 恢复首次基线
```

## 预览与应用

以下示例按本机接收 1000 Mbps、发送 100 Mbps、常见 RTT 上沿 160 ms 计算。只填一个方向时保留另一方向。菜单默认检查全局内存阈值，命令行需显式指定 `--tcp-mem`。

```sh
sh tcp-tune.sh --rtt 160 --receive 1000 --send 100 --tcp-mem
sudo sh tcp-tune.sh --apply --rtt 160 --receive 1000 --send 100 --tcp-mem
```

普通用户可预览。自动部署可在 `--apply` 后加 `-y` 或 `--yes` 跳过确认，仍检查权限、内存和锁内参数变化。查看帮助用 `--help`，核对版本用 `-V`。

- 运行值与 `/etc/sysctl.d/99-tcp-tune.conf` 分别核对。只更新不符的部分，两处都达标时不确认、不轮换备份。
- 预览显示 2×BDP 与目标上限。上限并非预分配量，达到全局压力线时仅提示。其他 sysctl 文件中的冲突需检查启动加载顺序，脚本不会修改这些文件。
- 内存规模按 `MemTotal` 计算。`MemAvailable` 偏低或缺失只提示风险，不阻止应用。降低全局阈值时，如果无法读取当前 TCP 占用或占用已达到目标压力线，仍会拒绝降配。
- 未确认 BBR / FQ 支持时，模块可能尚未加载。应用后主要观察新连接，已有网卡队列不会重新挂载。

## 恢复范围

`--restore` 撤销最近一次有变更的应用，成功后清除该次备份。`--restore-baseline` 恢复首次保存的配置文件，以及各参数首次被脚本处理前的运行值，成功后清除本轮基线和最近备份。缺少首次基线时不会改用最近备份。

备份保存在 `/etc/tcp-tune`，只接受格式 2。恢复会替换整个受管配置文件，原先不存在时会删除它。若文件内容变化或无法比对，需再次确认，默认取消。应用失败或写入中途收到 HUP、INT、TERM 时会尝试回滚，若失败请根据提示保留备份并执行 `--restore`。

[实测记录与调优依据](./docs/README.md) · [开发文档](./docs/dev.md) · [自动化测试](./tests/tcp-tune.sh)
