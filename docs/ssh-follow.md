# SSH 端口与 Fail2ban

## 当前保护哪个端口

```bash
ss -lntp | grep sshd
fail2ban-client get sshd actions
fail2ban-client status sshd
```

- 显示 `nftables` 是固定模式。执行 `fail2ban-client get sshd action nftables port`，应与实际 SSH 监听端口一致。没有封禁时，原生规则表可能尚未创建。修改 SSH 端口后须同步调整 Fail2ban。若经常换端口，建议提前切换为自动跟随。
- 显示 `next-vps-ssh` 是自动模式。以[实时检查](#实时检查)为准。初始化回执仅记录当时的端口和配置。

## 切换模式

仅适用于已完成官方 2.2、2.3 或 3.0 初始化且保留受支持配置的机器。原有自定义配置不会被强行覆盖。未完成的旧任务须先用原版完成。请做好整机快照或一致的数据库备份并准备好控制台。

1. 按 [README 下载](../README.md#下载脚本)并校验。若选择手动上传，将 3.0 初始化脚本与同版校验文件上传至 `/root`，不要覆盖原任务。以下文件校验仅用于手动上传。已有机器不运行新装预检。

```bash
cd /root &&
sha256sum -c next-vps-setup.sha256 &&
chmod 700 next-vps-setup.sh
```

2. **只选一条命令。** 如需开启自动跟随，先确认固定防护与当前 SSH 端口一致。

```bash
bash /root/next-vps-setup.sh --enable-ssh-follow
```

如需改回固定防护，确保 SSH 只监听一个端口。将固定保护该端口。

```bash
bash /root/next-vps-setup.sh --disable-ssh-follow
```

3. 只有提示已配置并要求重启时，才在维护窗口手动重启。请勿同时改端口、手动解封、重载防火墙或启动内核维护。

```bash
systemctl reboot
```

4. 重连原端口，**再运行第 2 步选中的同一条命令**。确认旧封禁全部保留且显示“SSH 防护切换完成”。切换保留原回执和数据库，关闭跟随后会清理核验过的跟随组件。切换用的入口文件可自行归档。

重启前的名单保存在仅 root 可读的 `/var/lib/next-vps-ssh-migration.pending`。核验允许新增封禁，缺少任一旧地址会停止并保留清单。请核对备份和手动解封记录，处理后再执行原命令。不要清库、清表或删除清单。若提示没有待验收清单，只能证明当前状态。

## 自动模式换端口

先放行新端口，保留旧窗口和商家控制台。建议暂时同时监听新旧端口，从另一窗口登录新端口并核对防护后再移除旧端口。最后再查一次。脚本不修改商家防火墙。

## 实时检查

```bash
python3 -I -S /etc/fail2ban/next-vps-ssh.py check
```

看到 `CHECK_OK: SSH TCP [56789] permanent bans 2` 表示检查时端口为 56789，数据库、Fail2ban 和 nftables 中的两条永久封禁一致。端口和数量以本机为准。迁移后原 jail 文件和初始化回执仍可能显示旧端口。

出现错误时保留当前 SSH 窗口，查看下面的状态和日志。

```bash
systemctl status next-vps-ssh.path next-vps-ssh.timer --no-pager
journalctl -u next-vps-ssh.service -n 40 --no-pager
fail2ban-client status sshd
nft -n list table inet f2b-next-vps-ssh
```

## 适用范围

两种模式都在同一来源 10 分钟内匹配 5 次失败事件后永久封禁。输错密码也会计入。**固定模式使用原生 nftables 动作，若自己的 IP 被封，现有连接也可能中断。** 请保留商家控制台，不要用管理 IP 试封。固定模式不会定时修复被外部工具清除的规则，请让防火墙保留 `inet f2b-next-vps-setup` 表。

以下行为仅适用于自动跟随模式。

- 适用于 Debian 13 的标准 `ssh.service`、默认 `/run/sshd.pid`、本机网络命名空间和原版 Fail2ban。支持 IPv4、IPv6、指定地址与临时双端口。不支持 `ssh.socket`、独立的第二个 sshd、带接口作用域的地址或不同内外端口的 NAT 映射。
- 以 SSH 主进程实际监听为准。仅编辑配置但未生效时，防护仍跟随正在使用的端口。
- 仅拦截被封来源新建的 SSH TCP 连接。已有连接不会被这条规则主动断开。
- 系统通过 `systemd.path` 触发短时同步，启动后及约每 5 分钟复核。没有额外常驻进程。同步服务平时显示 `inactive (dead)` 属正常现象，事件监听和定时器应为 `active`。
- 从 SSH 开始监听到防护更新有短暂间隔。漏掉事件时要等下一次复核。同步失败不阻止 SSH 登录，旧范围可能继续生效，确认同步前不要把旧端口交给其他服务。

## 自动模式下重载防火墙后

请让其他防火墙工具保留本项目的 `inet f2b-next-vps-ssh` 表。整张表被删除、规则链被清空或封禁地址缺失时，自动复核会先比对 Fail2ban 当前名单和数据库中的永久封禁。两者一致且表结构可识别时，才会补回缺失的防护。同步程序不改写数据库，也不自行解封。

从清表到恢复期间，已封禁的来源可能重新连接。清表本身不会触发 SSH 端口变更事件。若已启用并核验自动跟随，在防火墙重载后可以主动复核，无需等下一次定时器。

```bash
systemctl start next-vps-ssh.service &&
python3 -I -S /etc/fail2ban/next-vps-ssh.py check
```

如果数据库无法读取、名单不一致、表内有额外地址或规则被部分改写，自动复核会报错并保留现场。请查看上面的日志，先确认防火墙和 Fail2ban 的状态。不要为通过检查而清空封禁记录。
