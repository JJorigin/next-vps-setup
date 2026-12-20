# next-vps-setup

**3.0 · Debian 13 VPS 一键初始化**

默认让 Fail2ban 保护你填写并核验通过的 SSH 端口。保留原有 SSH 账号、密码、认证方式和端口。固定端口模式不安装跟随脚本、事件监听或定时器。

| 你的情况 | 操作 |
|---|---|
| 刚装好系统，SSH 端口固定 | [下载脚本](#下载脚本) → [首次初始化](#首次初始化) |
| 新机经常换 SSH 端口 | [下载脚本](#下载脚本) → [可选的自动跟随](#可选的自动跟随) |
| 已用 2.2 或 2.3 初始化 | [2.2 和 2.3 用户升级说明](#已有机器) |
| 只要更新官方内核和清理旧内核 | [内核维护](docs/kernel-update.md) |

## 运行前

- 适用于 Debian 13 amd64、systemd 虚拟机，使用官方 cloud 或标准内核、`initramfs-tools` 和开机自启的 `ssh.service`。首次初始化要求单一 SSH 端口、未安装 Fail2ban、cloud-init 已完成。请先查看[适用范围](docs/ssh-follow.md#适用范围)。
- 使用 root 交互终端，确保 `/root` 仅 root 能访问。备份数据，准备好商家控制台，确认当前 SSH 端口已放行。批量装机前请先选同配置机器试装和重连。
- 需要直连 `deb.debian.org` 和 `security.debian.org` 的 TCP 80。脚本使用隔离的 Debian 官方源和签名校验，保留原软件源。请勿同时运行其他 APT 任务。

## 下载脚本

新装和切换 SSH 防护使用同一个脚本。下面任选一种方式。**下载不会启动初始化，也不会覆盖同名文件。** 已有文件时先确认是否有未完成的任务。

若缺少 `curl` 或 CA 证书，且系统软件源可信，可先执行

```bash
apt-get --error-on=any update &&
apt-get install -y --no-install-recommends --no-remove curl ca-certificates
```

### GitHub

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

### jsDelivr

```bash
(
  tmp=$(mktemp /root/.next-vps-setup.XXXXXX) || exit 1
  trap 'rm -f -- "$tmp"' EXIT
  curl -fL --retry 3 --connect-timeout 15 \
    https://cdn.jsdelivr.net/gh/JJorigin/next-vps-setup@3.0/next-vps-setup.sh -o "$tmp" &&
  printf '%s  %s\n' 'b8205e87bbf42b8588ab742e159a2ef438d5a1c22785599c1e7ff23b8d166163' "$tmp" | sha256sum -c - &&
  chmod 700 "$tmp" &&
  mv -T --no-copy --update=none-fail -- "$tmp" /root/next-vps-setup.sh
)
```

### 手动上传

也可从 [3.0 发布页](https://github.com/JJorigin/next-vps-setup/releases/tag/3.0) 下载 `next-vps-setup.sh` 和 `next-vps-setup.sha256`，上传至 `/root` 后校验。此方式无需 curl。

```bash
cd /root &&
sha256sum -c next-vps-setup.sha256 &&
chmod 700 next-vps-setup.sh
```

## 首次初始化

**仅用于新系统。** 下载成功后先检查 SSH、内存、Swap 计划和内核系列。预检不安装软件、不安排重启，也不测试网络。希望以后自动跟随端口时，请直接使用[可选的自动跟随](#可选的自动跟随)。

```bash
bash /root/next-vps-setup.sh --check
```

看到 `CHECK_OK` 并确认计划后，执行下方命令。输入主机名和**当前 SSH 端口**，例如 `56789`。端口与配置或监听不符时会停止。

```bash
bash /root/next-vps-setup.sh
```

**后台任务可能多次重启。SSH 断开后请等约 5～10 分钟再手动连接。** 下载或磁盘慢时可能更久。任务结束后，首次通过 SSH 直接登录 root 交互式 Bash 会显示一次结果。也可查看

```bash
cat /var/lib/next-vps-setup-result.tsv
```

`phase done`、`failed no`、`result_status complete` 三项同时满足代表完成。成功后清理本次入口、临时任务和私有 APT 缓存。回执保存验收当时的状态，登录提示重新查询校时状态。若显示尚未同步，稍后运行 `timedatectl` 查看，校时延迟不影响初始化完成。

## 可选的自动跟随

**新装时二选一。** 如要自动跟随，请用下面这组命令代替上面的预检和安装。核对 `CHECK_OK` 后再执行第二段。

```bash
bash /root/next-vps-setup.sh --check --with-ssh-follow
```

```bash
bash /root/next-vps-setup.sh --with-ssh-follow
```

自动模式通过 systemd 触发短时检查，约每 5 分钟复核，无新增常驻进程。端口生效到规则更新有时间差。[查看防护与换端口说明](docs/ssh-follow.md)

## 已有机器

**2.2 和 2.3 用户无需重新初始化。** 3.0 是按需运行的工具。保留现有防护无需操作，后续可直接用 [3.0 内核维护工具](docs/kernel-update.md)。旧任务尚未完成时，先用原版处理。

| 原配置 | 想保留原模式 | 想切换模式 |
|---|---|---|
| 2.2 固定端口 | 无需操作 | 开启自动跟随 |
| 2.3 自动跟随，含从 2.2 开启的机器 | 无需操作 | 关闭跟随，保护当前单一端口 |

如需切换，先做整机快照或一致的数据库备份，确认商家控制台可用。按上方[下载脚本](#下载脚本)完成下载，**不要执行首次初始化**。以下命令只选一条。

开启自动跟随

```bash
bash /root/next-vps-setup.sh --enable-ssh-follow
```

关闭自动跟随

```bash
bash /root/next-vps-setup.sh --disable-ssh-follow
```

只有提示已配置并要求重启时，才在维护窗口执行

```bash
systemctl reboot
```

重连原 SSH 端口后，**再次执行刚才选中的同一条命令**。看到旧封禁全部保留和“SSH 防护切换完成”后再改端口或维护内核。切换保留原回执与 Fail2ban 数据库。期间请勿手动解封或重载防火墙。

缺少旧地址会停止验收。请保留清单、数据库和备份，按[切换说明](docs/ssh-follow.md#切换模式)排查。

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
