# Debian 13 内核维护

`next-vps-kernel-update.sh` 3.0 适用于已完成初始化的机器，包括 2.2 和 2.3。保持原官方 cloud 或标准 amd64 系列，只更新内核和必要依赖，保留原初始化记录和已有 Swap。

**任务会自动重启一次，即使内核名称没变也会重启核验。通过后清理旧内核，只保留目标内核与原系列元包，没有备用内核。** 请提前做快照、确认商家控制台可用并预留维护时间。

## 准备

- 本机已完成初始化，SSH 和 Fail2ban 正常并开机自启。若正在[切换 SSH 防护](ssh-follow.md)，先完成重启核验。请勿同时改端口、手动解封或进行其他包管理操作。
- 根分区和 `/var/lib` 各至少 512 MiB 空闲，`/boot` 至少 200 MiB 空闲，可用内存至少 128 MiB。其他系统、控制台和网络条件见[运行前](../README.md#运行前)。
- 使用独立 Debian 官方源、签名校验、索引和缓存。第三方软件请自行确认兼容性。遇到内核被锁定、混装元包或状态不明时停止。

## 检查和启动

以下三种方式任选一种。下载命令自动校验 SHA256 并执行预检，已有同名文件会停止。缺少 curl 时见[准备下载](../README.md#下载脚本)，也可手动上传。

### GitHub

```bash
(
  tmp=$(mktemp /root/.next-vps-kernel-update.XXXXXX) || exit 1
  trap 'rm -f -- "$tmp"' EXIT
  curl -fL --retry 3 --connect-timeout 15 \
    https://raw.githubusercontent.com/JJorigin/next-vps-setup/3.0/next-vps-kernel-update.sh -o "$tmp" &&
  printf '%s  %s\n' 'bf5f9ebcf710f8d451bea536165c4178bc6c4f8c378865503f71c1bbf9d318eb' "$tmp" | sha256sum -c - &&
  chmod 700 "$tmp" &&
  mv -T --no-copy --update=none-fail -- "$tmp" /root/next-vps-kernel-update.sh
) &&
bash /root/next-vps-kernel-update.sh --check
```

### jsDelivr

```bash
(
  tmp=$(mktemp /root/.next-vps-kernel-update.XXXXXX) || exit 1
  trap 'rm -f -- "$tmp"' EXIT
  curl -fL --retry 3 --connect-timeout 15 \
    https://cdn.jsdelivr.net/gh/JJorigin/next-vps-setup@3.0/next-vps-kernel-update.sh -o "$tmp" &&
  printf '%s  %s\n' 'bf5f9ebcf710f8d451bea536165c4178bc6c4f8c378865503f71c1bbf9d318eb' "$tmp" | sha256sum -c - &&
  chmod 700 "$tmp" &&
  mv -T --no-copy --update=none-fail -- "$tmp" /root/next-vps-kernel-update.sh
) &&
bash /root/next-vps-kernel-update.sh --check
```

### 手动上传

从 [3.0 发布页](https://github.com/JJorigin/next-vps-setup/releases/tag/3.0) 将同版 `next-vps-kernel-update.sh` 和 `next-vps-kernel-update.sha256` 上传至 `/root`。切勿覆盖未完成任务的文件。

```bash
cd /root &&
sha256sum -c next-vps-kernel-update.sha256 &&
chmod 700 next-vps-kernel-update.sh &&
bash /root/next-vps-kernel-update.sh --check
```

`CHECK_OK` 代表本机预检通过。正式执行时才获取官方更新。

```bash
bash /root/next-vps-kernel-update.sh
```

重启后核对运行内核、启动文件、SSH、Fail2ban、永久封禁、Swap 和相关服务。Swap 用量可以变化。删除旧内核前在 APT 锁内复核目标和删除清单，不执行全局 `autoremove`。

## 重连和检查

SSH 断开后等约 3～10 分钟再手动重连，较慢时需更久。任务结束后首次直接登录 root 交互式 Bash 会显示一次结果。

```bash
cat /var/lib/next-vps-kernel-update-result.tsv
uname -r
dpkg --audit
```

确认 `phase done`、`failed no`、`result_status complete`，且 `uname -r` 与 `target_abi` 一致。`dpkg --audit` 正常无输出。请实际检查业务连通性。成功后入口与任务文件自动清理，保留维护回执。

## 中断后

`cleanup_pending` 表示清理尚未完成。若任务失败，保留现场和回执，先查日志。

```bash
tail -n 100 /var/lib/next-vps-kernel-update/run.log
```

若缺少旧封禁，请先查手动解封记录及备份。脚本不会自行恢复被解封的地址。删除过程中断时，部分旧内核可能已删除，请勿手动删除内核文件。处理原因后使用相同版本、相同内容的原路径文件恢复，入口已删除时先重新上传。

```bash
bash /root/next-vps-kernel-update.sh --resume
```
