# 3.0 验证范围

本轮以 Debian 13 amd64、systemd、ext4 和标准 OpenSSH 服务为基准。两份脚本通过 Bash 语法检查、ShellCheck 警告及错误级扫描、内嵌代码一致性、SHA256 和 313 项本地回归测试。

## 隔离虚拟机

最终核验选取 13 台一次性虚拟机的结果。7 台使用 3.0 初始化，4 台从旧版本起步，另外 2 台分别验证校时提示和本地上传命令。7 台完成 3.0 内核维护。

| 检查 | 结果 |
|---|---|
| 默认固定端口 | 22 和 56789 均验证 IPv4、IPv6 连接与封禁。填错端口在创建任务前停止。未安装跟随脚本、动作文件、服务、路径监听或定时器 |
| Fail2ban | 用测试事件验证第 5 次触发封禁。使用独立网络命名空间实际连接，验证被封来源被拦截，正常来源可访问 |
| 自动跟随 | 单端口、过渡双端口、指定地址、换端口登录和同步故障下的 SSH 登录通过。验证清表修复、并发解封和名单不一致时停止 |
| 旧版兼容 | 从 2.2 开启及关闭跟随，从直接安装的 2.3 和经 2.2 升级的 2.3 返回固定模式。检查 SSH 文件、原回执、数据库 inode、IPv4 和 IPv6 封禁及组件清理 |
| 基础配置与 Swap | 主机名、时区、气球模块、官方包、重启和任务清理通过。约 2.01 GiB 内存新建 2 GiB Swap。旧版 2.0 的 3 GiB 文件、UUID、inode 保留。覆盖空间不足跳过、已有 Swap 重启失效、恢复复用原文件 |
| 内核维护 | 覆盖 cloud 与标准内核。核对启动目标、元包、旧内核删除、SSH、Swap、封禁、任务清理和原回执。人为解封一条旧记录时在删除前停止，恢复记录后续跑通过 |
| 首次登录 | 用测试回执模拟验收未同步，隔离机随后通过回环授时源完成同步。首次 SSH 登录显示已同步，保留原回执并清理通知。另测未同步、查询失败和超时 |
| 使用说明 | 测试文档中的下载和手动上传命令，模拟下载失败、校验不符、同名文件和断开的符号链接。校验不通过时停止 |

## 使用限制

- 核验的是切换或维护前保存的永久封禁名单。名单不能代替备份，无法证明保存前历史记录完整。管理员主动解封时不会被自动重新封禁。
- 固定模式没有周期巡检。自动跟随可能有短暂延迟。两种模式都需要避免其他防火墙工具覆盖项目规则。
- 本地测试未覆盖所有商家镜像、网络限制、异常断电、多实例 SSH 和自定义防火墙。批量部署前请先选同环境机器试装，并核对重连、业务连通性和恢复方式。

## 参考文档

[OpenSSH 监听配置](https://manpages.debian.org/trixie/openssh-server/sshd_config.5.en.html#ListenAddress) · [Fail2ban 配置](https://manpages.debian.org/trixie/fail2ban/jail.conf.5.en.html) · [Fail2ban 原生 nftables 动作](https://github.com/fail2ban/fail2ban/blob/1.1.0/config/action.d/nftables.conf) · [systemd 时间状态查询](https://manpages.debian.org/trixie/systemd/timedatectl.1.en.html) · [Debian APT 签名校验](https://manpages.debian.org/trixie/apt/apt-secure.8.en.html)
