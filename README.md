# next-vps-setup

**3.0 · Debian 13 VPS 一键初始化**

默认使用轻量模式。Fail2ban 固定保护当前 SSH 端口，不安装端口跟随组件。SSH 账号、密码、认证方式和端口保持不变。

**已安装 2.2 或 2.3？** 请直接看[旧版升级说明](#已有机器)。只更新内核请用[内核维护工具](docs/kernel-update.md)。

## 首次初始化

**仅限刚 DD 好的 Debian 13 amd64 虚拟机。** 用 root 登录，确认系统软件源可信、SSH 端口已放行、商家控制台可用。先备份并核对[运行条件](#运行前)，批量部署前选一台试装。

**默认轻量模式，请整段复制执行。** 命令会安装 curl 和 CA 证书，从 jsDelivr 下载 3.0，校验 SHA256，预检通过后自动开始初始化。按提示输入**主机名**和**当前 SSH 端口**，例如 `56789`。如需自动跟随端口，请改用[手动安装](#新机手动安装)。

```bash
(
  if [ -e /var/lib/next-vps-setup-result.tsv ] || [ -e /var/lib/next-vps-setup ]; then
    echo '已有初始化记录，请先查看任务状态或旧版升级说明。' >&2
    exit 1
  fi
  apt-get --error-on=any update || exit 1
  apt-get install -y --no-install-recommends --no-remove curl ca-certificates || exit 1
  tmp=$(mktemp /root/.next-vps-setup.XXXXXX) || exit 1
  trap 'rm -f -- "$tmp"' EXIT
  curl -fL --retry 3 --connect-timeout 15 \
    https://cdn.jsdelivr.net/gh/JJorigin/next-vps-setup@3.0/next-vps-setup.sh -o "$tmp" &&
  printf '%s  %s\n' 'b8205e87bbf42b8588ab742e159a2ef438d5a1c22785599c1e7ff23b8d166163' "$tmp" | sha256sum -c - &&
  chmod 700 "$tmp" &&
  mv -T --no-copy --update=none-fail -- "$tmp" /root/next-vps-setup.sh
) &&
bash /root/next-vps-setup.sh --check &&
bash /root/next-vps-setup.sh
```

预检失败时请先处理报错。已下载并校验通过的脚本可按[手动安装](#新机手动安装)重试，不要覆盖已有文件。

**后台可能多次重启。SSH 断开后等约 5～10 分钟，再用原账号和端口手动重连。** 慢速机器可能更久，请勿重复安装。任务结束后首次通过 SSH 直接登录 root 交互式 Bash 会显示一次结果。

没有看到提示时，执行 `cat /var/lib/next-vps-setup-result.tsv`。`phase done`、`failed no`、`result_status complete` 同时出现表示完成。回执记录验收时的校时状态，登录时会重新查询。当前状态可用 `timedatectl` 查看。

## 已有机器

**2.2 和 2.3 用户无需重装。** 保持现有防护模式无需执行升级命令，后续可直接使用 [3.0 内核维护工具](docs/kernel-update.md)。旧任务未完成时请用原版本恢复。

**只有切换 SSH 防护模式才需要以下步骤。** 先做整机快照或一致的 Fail2ban 数据库备份，确认商家控制台可用。用 `fail2ban-client get sshd actions` 查看当前模式。`nftables` 表示固定端口，`next-vps-ssh` 表示自动跟随。

### 下载脚本

从 GitHub 下载并校验 3.0，不启动初始化。遇到同名文件会停止，请先核对原任务。

```bash
(
  tmp=$(mktemp /root/.next-vps-setup.XXXXXX) || exit 1
  trap 'rm -f -- "$tmp"' EXIT
  curl -fL --retry 3 --connect-timeout 15 \
    https://raw.githubusercontent.com/JJorigin/next-vps-setup/3.0/next-vps-setup.sh -o "$tmp" &&
  printf '%s  %s\n' 'b8205e87bbf42b8588ab742e159a2ef438d5a1c22785599c1e7ff23b8d166163' "$tmp" | sha256sum -c - &&
  chmod 700 "$tmp" &&
  mv -T --no-copy --update=none-fail -- "$tmp" /root/next-vps-setup.sh
)
```

<details>
<summary>缺少 curl 或需手动上传</summary>

系统软件源可信时，先安装下载工具，再执行上面的下载命令。

```bash
apt-get --error-on=any update &&
apt-get install -y --no-install-recommends --no-remove curl ca-certificates
```

也可从 [3.0 发布页](https://github.com/JJorigin/next-vps-setup/releases/tag/3.0) 下载 `next-vps-setup.sh` 和 `next-vps-setup.sha256`，手动上传至 `/root` 后执行以下校验。请勿覆盖原任务文件。

```bash
cd /root &&
sha256sum -c next-vps-setup.sha256 &&
chmod 700 next-vps-setup.sh
```

</details>

校验通过后，旧版用户按当前模式**只选一组**命令。新机请返回[手动安装](#新机手动安装)。

### 2.2 用户

保留轻量模式无需操作。仅在需要**开启自动跟随**时，先[确认防护端口](docs/ssh-follow.md#当前保护哪个端口)与当前 SSH 端口一致，再执行以下命令。

```bash
bash /root/next-vps-setup.sh --enable-ssh-follow
```

### 2.3 用户

保留自动跟随无需操作。仅在需要**改回轻量模式**时执行，SSH 必须只监听一个端口。从 2.2 开启过跟随的机器也用这条命令。

```bash
bash /root/next-vps-setup.sh --disable-ssh-follow
```

### 切换后核对永久封禁

仅在脚本提示已配置并要求重启时，才在维护窗口执行

```bash
systemctl reboot
```

重连原 SSH 端口后，**再次执行上面选中的同一条切换命令**。看到“SSH 防护切换完成，监听和永久封禁核对通过”才算完成。切换会保留原回执和数据库。期间不要改端口、手动解封、重载防火墙或维护内核。

如果缺少旧封禁，脚本会停止验收。请保留清单、数据库和备份，按[切换说明](docs/ssh-follow.md#切换模式)排查。

## 新机手动安装

<details>
<summary>展开查看轻量模式和可选的自动跟随模式</summary>

先[下载并校验脚本](#下载脚本)。已校验通过可直接用原文件。以下两种方式只选一种。

默认轻量模式

```bash
bash /root/next-vps-setup.sh --check &&
bash /root/next-vps-setup.sh
```

可选自动跟随模式

```bash
bash /root/next-vps-setup.sh --check --with-ssh-follow &&
bash /root/next-vps-setup.sh --with-ssh-follow
```

自动模式通过 systemd 触发短时检查，约每 5 分钟复核，无新增常驻进程。端口生效到规则更新有时间差。换端口后请[核对防护](docs/ssh-follow.md#实时检查)。

</details>

## 运行前

- 适用于 Debian 13 amd64、systemd 虚拟机，使用官方 cloud 或标准内核、`initramfs-tools` 和开机自启的 `ssh.service`。首次初始化要求单一 SSH 端口、未安装 Fail2ban。如有 cloud-init，请等它完成。
- 使用 root 交互终端，确保 `/root` 仅 root 能访问。新装前准备好商家控制台。请勿同时运行其他 APT 任务。
- 一键命令先用系统现有源安装下载工具。初始化脚本随后使用隔离的 Debian 官方源及签名校验，保留原软件源配置。需能直连 `deb.debian.org` 和 `security.debian.org` 的 TCP 80。

## 初始化内容

| 项目 | 设置 |
|---|---|
| 软件和内核 | 更新官方软件包及原系列最新稳定内核，不换第三方内核 |
| 时间 | `Asia/Kuala_Lumpur`（UTC+8），尽力同步 |
| SSH 防护 | 同一来源 10 分钟内匹配 5 次失败事件后永久封禁。使用 nftables，固定模式改端口后需同步调整 Fail2ban |
| 气球驱动 | 禁用模块式 `virtio_balloon` 并重启检查，遇到内建驱动停止 |
| 磁盘 Swap | 保留已有设置。新建时优先级 10、`vm.swappiness=10` |

按 `MemTotal` 向上取整，最低 1 GiB，每档含 64 MiB 容差。512 MiB 配 1 GiB，1.5 GiB 和 2.01 GiB 配 2 GiB，2.5 GiB 配 3 GiB。

根分区需至少 2 GiB 空闲和 10,000 个空闲 inode，`/var/lib` 至少 1 GiB 空闲，`/boot` 至少 200 MiB 空闲，可用内存至少 128 MiB。新建 Swap 需要可写的本地 ext4，`/var/lib` 所在分区需有目标容量加 1 GiB 和 16 MiB 余量。同一分区按较高要求计算。

已有活动 Swap 必须能在重启后恢复。内存不超过 1 GiB 且无活动 Swap 时，无法安全新建会停止。超过 1 GiB 时，满足基础要求但空间不足以创建 Swap 或文件系统明确不支持，可记录原因并跳过。

## 失败后怎么办

保留日志和状态文件。处理原因后，用**原版本、原内容、原路径**的脚本恢复。入口已清理时先重新上传原文件。不要用新脚本接管旧任务。

```bash
tail -n 80 /var/lib/next-vps-setup/next-vps-setup.log
```

```bash
bash /root/next-vps-setup.sh --resume
```

恢复会沿用原防护模式。可用 `--status` 查看任务。切换模式和内核维护请按各自说明处理。

[更新记录](CHANGELOG.md) · [验证范围](docs/kernel-update-audit.md)
