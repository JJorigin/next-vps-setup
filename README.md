# next-vps-setup

**2.3 · 一键初始化 Debian 13 VPS，保留现有 SSH 账号、密码、认证方式和端口。**

| 你的机器 | 操作 |
|---|---|
| 刚装好 Debian 13 | [首次初始化](#首次初始化) |
| 已用 2.2 初始化，想让 Fail2ban 自动跟随 SSH 端口 | [从 2.2 升级](#从-22-升级) |
| 只想升级官方内核并清理旧内核 | [内核维护](docs/kernel-update.md) |
| 旧任务失败或尚未完成 | [用原版本恢复](#失败后怎么办) |

## 运行前

适用于 Debian 13 amd64、systemd 虚拟机，使用 Debian 官方 cloud 或标准内核、`initramfs-tools` 和开机自启的 `ssh.service`。请用 root 操作，确认 `/root` 仅 root 可访问，备份数据，准备好商家控制台，并放行当前 SSH 端口。

- 首次初始化需要单个 SSH 端口、交互终端和未安装 Fail2ban 的新系统。请先等待 cloud-init 完成。使用 `ssh.socket`、多实例 sshd、不同内外端口映射或每次启动重写 hosts 的镜像，请先核对[适用范围](docs/ssh-follow.md)。
- 初始化和内核维护均使用独立的 Debian 官方软件源及签名校验，保留系统原有源配置。需能直连 `deb.debian.org` 和 `security.debian.org` 的 TCP 80。请勿与其他 APT 任务同时运行。
- **批量装机前，先选一台同配置机器完成安装、重连和业务检查。** 两个工具均可能重启系统，SSH 需要手动重连。

## 下载 2.3

首次初始化和从 2.2 升级使用同一份脚本。已有 `curl` 和 CA 证书可跳过这一步。若系统源可信且可用，缺少时执行

```bash
apt-get --error-on=any update &&
apt-get install -y --no-install-recommends --no-remove curl ca-certificates
```

下列下载方式任选一种。命令只下载并校验文件，不执行初始化。校验失败或目标文件已存在时停止，先检查原因。也可以从 [GitHub Release](https://github.com/JJorigin/next-vps-setup/releases/tag/2.3) 下载脚本和校验文件，上传至 `/root` 后执行 `cd /root && sha256sum -c next-vps-setup.sha256 && chmod 700 next-vps-setup.sh`。请勿使用 `curl | bash`。

**GitHub 下载**

```bash
(
  tmp=$(mktemp /root/.next-vps-setup.XXXXXX) || exit 1
  trap 'rm -f -- "$tmp"' EXIT
  curl -fL --retry 3 --connect-timeout 15 \
    https://raw.githubusercontent.com/JJorigin/next-vps-setup/2.3/next-vps-setup.sh -o "$tmp" &&
  printf '%s  %s\n' '4cf99237c86e1df9c489837d2e34a172920e5f3f8f4bd60ec752c6849544decf' "$tmp" | sha256sum -c - &&
  chmod 700 "$tmp" &&
  mv -T --no-copy --update=none-fail -- "$tmp" /root/next-vps-setup.sh
)
```

**jsDelivr 下载**

```bash
(
  tmp=$(mktemp /root/.next-vps-setup.XXXXXX) || exit 1
  trap 'rm -f -- "$tmp"' EXIT
  curl -fL --retry 3 --connect-timeout 15 \
    https://cdn.jsdelivr.net/gh/JJorigin/next-vps-setup@2.3/next-vps-setup.sh -o "$tmp" &&
  printf '%s  %s\n' '4cf99237c86e1df9c489837d2e34a172920e5f3f8f4bd60ec752c6849544decf' "$tmp" | sha256sum -c - &&
  chmod 700 "$tmp" &&
  mv -T --no-copy --update=none-fail -- "$tmp" /root/next-vps-setup.sh
)
```

## 从 2.2 升级

**已完成官方 2.2 初始化的机器无需重新初始化。** 如果不需要自动跟随 SSH 端口，可以继续使用现有配置。此升级只切换 SSH 防护，保留原初始化回执、永久封禁数据库、主机名、Swap 和内核。

1. 确认 SSH 和 Fail2ban 正常，原版 SSH 防护配置未改动，没有待恢复的任务。先做整机快照或一致的数据库备份，保留控制台。按上方说明下载 2.3，执行

```bash
bash /root/next-vps-setup.sh --enable-ssh-follow
```

2. 看到 **已配置** 后，在维护窗口执行下方命令。此时仍使用旧规则。迁移期间请勿修改端口、手动解封或重载防火墙。

```bash
systemctl reboot
```

3. 重新连接原 SSH 端口，再执行一次核验

```bash
bash /root/next-vps-setup.sh --enable-ssh-follow
```

应看到 **迁移前的 N 条永久封禁全部保留** 和 **当前监听和永久封禁核对通过**。新增加的封禁允许保留。脚本核对通过后清理迁移临时名单，原始回执仍记录当初的端口。迁移入口可自行归档。

如提示缺少旧记录、清单不存在或配置冲突，请先查看[迁移和恢复说明](docs/ssh-follow.md)。不要清空数据库、手动删表或重新初始化。

## 首次初始化

[下载脚本](#下载-23)后，先查看内存、SSH 端口、内核系列和 Swap 计划。预检不安装软件、不创建 Swap、不重启，也不验证网络连通性。

```bash
bash /root/next-vps-setup.sh --check
```

看到 `CHECK_OK` 且计划符合预期后开始安装。输入主机名和当前 SSH 端口，端口仅用于核验。

```bash
bash /root/next-vps-setup.sh
```

**任务在后台执行，期间可能多次重启。SSH 断开后先等约 5～10 分钟，再手动重连。** 下载和磁盘写入较慢时需要更久。完成或失败后，下一次通过 SSH 直接登录 root 的交互式 Bash 会显示一次结果。也可以查看

```bash
cat /var/lib/next-vps-setup-result.tsv
```

同时出现 `phase done`、`failed no`、`result_status complete` 表示完成。成功后清理本次入口、临时任务和私有 APT 缓存，保留系统配置和回执。

### 初始化内容

| 项目 | 设置 |
|---|---|
| 软件和内核 | 更新官方软件包和原系列最新稳定内核，不换第三方内核 |
| 主机名与时间 | 自填主机名，时区 `Asia/Kuala_Lumpur`（UTC+8）。网络校时失败时提醒并继续 |
| SSH 防护 | 同一来源 10 分钟内匹配 5 次失败事件后永久封禁。Fail2ban 使用 nftables，仅拦截被封来源新建的 SSH 连接 |
| 气球驱动 | 禁用模块式 `virtio_balloon` 并重启检查，遇到内建驱动时停止 |
| 磁盘 Swap | 保留已有 Swap。新建时 `vm.swappiness=10`、优先级 10 |

### Swap 容量和空间

按 `MemTotal` 向上取整至 GiB，至少 1 GiB。每档允许多出 64 MiB，含边界。例如 512 MiB、890 MiB 配 1 GiB，1.5 GiB、2.01 GiB 配 2 GiB，2.5 GiB 配 3 GiB。

初始要求根分区至少 2 GiB 空闲和 10,000 个空闲 inode，`/var/lib` 至少 1 GiB 空闲，`/boot` 至少 200 MiB 空闲，可用内存至少 128 MiB。新建 Swap 需要 `/var/lib` 所在分区为本地可写 ext4，空闲空间至少为目标容量加 1 GiB 余量和 16 MiB 准备空间。同一分区按较高要求计算。

已有 Swap 请确保重启后仍会启用。内存不超过 1 GiB 且没有活动 Swap 时，无法安全创建会停止。超过 1 GiB 时，满足基础要求但空间不足以创建 Swap 或文件系统不支持时，会记录跳过原因。

## 修改 SSH 端口

2.3 初始化或迁移完成后无需再运行同步脚本。先放行新端口并保留旧连接，让 SSH 同时监听新旧端口。用新窗口登录新端口，确认下方检查包含新端口后，再移除旧端口并复查。

```bash
python3 -I -S /etc/fail2ban/next-vps-ssh.py check
```

端口变化由 systemd 触发短时同步，约每 5 分钟复核一次，无新增常驻进程。同步有短暂延迟，外部清表后到恢复前有防护空窗。[查看支持范围与故障处理](docs/ssh-follow.md)

## 失败后怎么办

保留原文件和日志。**使用同一版本、相同内容、原路径的脚本**，先查看原因，修复后再恢复。只执行对应任务的命令。

| 任务 | 查看日志 | 恢复 |
|---|---|---|
| 初始化 | `tail -n 80 /var/lib/next-vps-setup/next-vps-setup.log` | `bash /root/next-vps-setup.sh --resume` |
| 2.2 迁移 | [查看迁移说明](docs/ssh-follow.md) | `bash /root/next-vps-setup.sh --enable-ssh-follow` |
| 内核维护 | `tail -n 80 /var/lib/next-vps-kernel-update/run.log` | `bash /root/next-vps-kernel-update.sh --resume` |

初始化或内核维护可用原脚本加 `--status` 查看进度。若清理中断且入口已删除，先将相同文件重新上传到原路径。

[内核维护与下载](docs/kernel-update.md) · [更新记录](CHANGELOG.md) · [验证范围](docs/kernel-update-audit.md)
