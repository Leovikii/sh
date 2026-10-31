# OMV 离线访问实测 · 2026-11-01

用户确认：OMV 服务器关机后，系统和 Dolphin 没有卡住。以下为同次会话的本机状态与日志核查，凭据未记录。

## 实际配置

| 项目 | 值 |
| --- | --- |
| 共享 | `//10.9.6.2/OMV` |
| 本地入口 | `/mnt/omv` |
| 文件系统 | Linux 内核 CIFS / SMB 3.x |
| 本机访问身份 | UID `1000` / GID `1000` |
| 挂载选项 | `rw,nosuid,nodev,vers=3,soft,echo_interval=5` |
| 文件权限选项 | `file_mode=0664,dir_mode=0775` |
| systemd 选项 | `_netdev,nofail,x-systemd.mount-timeout=15s,x-systemd.automount,x-systemd.idle-timeout=60s` |
| 凭据 | 通过 root 专用文件读取，未写入本记录 |

## 现场状态

首次核查时：

- 挂载表中 `/mnt/omv` 只有 `systemd-1` 提供的 `autofs` 入口，没有实际 CIFS 挂载。
- `mnt-omv.automount` 为 `active/waiting`，`TimeoutIdleUSec=1min`。
- `mnt-omv.mount` 为 `failed/failed`，原因是服务器不可达。
- 本次开机日志统计为 26 次访问触发请求、25 条连接失败消息，没有成功挂载或卸载记录。此为首次快照，后续访问会改变计数。
- 多次连接尝试约 6～7 秒后返回 `mount error(113)`；内核记录 `cifs_mount failed w/return code = -113`。

典型日志链路（省略时间、PID）：

```text
mnt-omv.automount: Got automount request for /mnt/omv
Mounting /mnt/omv...
mount error(113): could not connect to 10.9.6.2
mnt-omv.mount: Mount process exited, code=exited, status=32/n/a
mnt-omv.mount: Failed with result 'exit-code'.
```

## 已证实的结论

本次成功的是“服务器已离线时访问目录”：按需入口触发连接，CIFS 客户端连接失败后返回错误，Dolphin 和系统仍可使用。脚本的作用是保存这些系统配置；运行时由 systemd、autofs 和 CIFS 处理，无需脚本轮询服务器。

没有证据表明本次由“空闲自动卸载”解除了故障，因为本次开机没有成功挂载或卸载记录。15 秒挂载超时作为连接上限存在，但约 6～7 秒的失败由客户端先返回，不能归因于 systemd 超时触发。

## 尚未验证

- 已连接且正在播放、复制或写入时，服务器突然断电。
- `soft,echo_interval=5` 对上述中途断线的实际等待时间及错误返回。
- 成功挂载后空闲 60 秒是否实际卸载，以及占用文件时的行为。
- 服务器恢复后的再次按需挂载，以及旧文件句柄是否需要重开。

不得把本次结果扩展为“任何断线都不会卡住”或“文件读写最多等待 15 秒”。

## 后续检查

不访问共享内容即可检查挂载状态：

```bash
findmnt -C -rn -M /mnt/omv -o SOURCE,TARGET,FSTYPE
systemctl show mnt-omv.mount mnt-omv.automount \
  -p Id -p ActiveState -p SubState -p TimeoutIdleUSec
journalctl -b -u mnt-omv.mount -u mnt-omv.automount --no-pager -n 40
```

服务器恢复后，再主动访问目录验证挂载；这会触发网络请求。不要通过 `ls`、`stat` 或路径存在性检查来采集纯状态快照，这些操作本身可能触发挂载。

## 同日清理记录

已移除仓库中旧挂载工具、测试和入口链接。本机旧配置注释、锁文件、备份及旧侧栏备份已清理归档；当前 fstab 及 SMB 备份中不再包含旧挂载条目，Dolphin 无旧网络书签。

恢复归档位于 `/var/backups/sh-smb-cleanup-20261101-004532`，仅管理员可访问。`//10.9.6.2/OMV` 的 SMB 配置、凭据和 `/mnt/omv` 均保留，核查时按需入口仍为 `active/waiting`，空闲超时为 1 分钟。清理没有改变 SMB 参数或触发远程目录访问。
