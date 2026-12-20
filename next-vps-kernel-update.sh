#!/bin/bash
# next-vps-kernel-update 3.0 -- Debian 13 official-kernel maintenance.
# Save under /root; run with bash and an absolute path. No network tuning.
# Functions may be sourced by the isolated test harness; main is not then run.

VERSION=3.0
BASE=/var/lib/next-vps-kernel-update
STATE=$BASE/state.tsv
WORKER=$BASE/worker.sh
LOG=$BASE/run.log
RESULT=/var/lib/next-vps-kernel-update-result.tsv
UNIT=next-vps-kernel-update.service
UNIT_FILE=/etc/systemd/system/next-vps-kernel-update.service
INIT_RESULT=/var/lib/next-vps-setup-result.tsv
BOOT_DIR=/boot
PROC_DIR=/proc
SYS_DIR=/sys
declare -A S=()
REBOOTING=no
BOOTSTRAP_BASE_ID=
BOOTSTRAP_TEMP=
BOOTSTRAP_TEMP_ID=

# BEGIN EMBEDDED user-interface
# Shared terminal messages; embedded into each downloadable script.
nv_ui_heading() {
    local title=$1
    printf '\n'
    if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR:-} ]]; then printf '\033[1;36m'; fi
    printf '%s\n' '============================================================' "  $title" '============================================================'
    if [[ -t 1 && ${TERM:-dumb} != dumb && -z ${NO_COLOR:-} ]]; then printf '\033[0m'; fi
}
nv_ui_stage_name() {
    case $1 in
        swap) printf '检查和准备交换空间' ;;
        update) printf '更新 Debian 官方软件包和内核' ;;
        configure) printf '配置主机名、时区和 SSH 防护' ;;
        kernel) printf '检查新内核启动状态' ;;
        balloon) printf '检查气球驱动禁用状态' ;;
        final|verify) printf '重启后核验配置和服务' ;;
        install) printf '下载并安装官方内核' ;;
        reboot) printf '等待重启并继续任务' ;;
        purge) printf '核验通过，清理旧内核' ;;
        cleanup) printf '清理本次任务文件' ;;
        done) printf '任务已完成' ;;
        *) printf '检查运行环境' ;;
    esac
}
nv_ui_progress() {
    nv_ui_heading "正在执行：$(nv_ui_stage_name "$1")"
    printf '%s\n' '请等待本阶段完成；不要重复启动或替换脚本。'
}
nv_ui_launch() {
    local title=$1 minutes=$2 receipt=$3 log=$4
    nv_ui_heading "$title · 后台任务已提交"
    printf '%s\n' \
        '  系统会自动重启，SSH 连接会断开。无需重复运行。' \
        "  断线后先等约 $minutes 分钟，用原账号和端口手动连接。" \
        '  任务结束后，首次用 root 登录 SSH（Bash）会显示结果。' \
        '' \
        "  查看结果  cat $receipt" \
        "  查看进度  tail -f $log"
    printf '%s\n\n' '============================================================'
}
nv_ui_stopped() {
    nv_ui_heading '操作已停止 · 本次任务尚未完成'
    printf '%s\n' '请保留下方原因。若已有任务记录，请同时保留原脚本和日志，处理后再恢复。'
    printf '原因：%s\n' "$*"
}
# END EMBEDDED user-interface

# BEGIN EMBEDDED ssh-notice
# BEGIN NEXT_VPS_SSH_NOTICE
# Embedded one-time root SSH login notice. This fragment only defines functions.
# API: nv_notice_install APP success|failure TASK_UUID STAGE NTP_STATUS ENTRY_PATH [SWAP_POLICY]
# Tests may override the root directories and helper functions before render.

nv_notice_is_root() { [[ ${EUID:-$(id -u)} == 0 ]]; }
nv_notice_owner() { printf '0\n'; }
nv_notice_uuid() { [[ $1 =~ ^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$ ]]; }
nv_notice_id() { stat -c '%d:%i' -- "$1"; }
nv_notice_sha() { sha256sum -- "$1" | awk '{print $1}'; }
nv_notice_warn() { printf '\n[通知未完全清理] %s。请保留现状检查，不要递归删除系统目录。\n' "$*" >&2; }
nv_notice_plain() {
    local mode owner
    owner=$(nv_notice_owner) || return 1
    [[ -f $1 && ! -L $1 && $(stat -c %u -- "$1") == "$owner" && $(stat -c %h -- "$1") == 1 ]] || return 1
    mode=$(stat -c %a -- "$1") || return 1
    [[ $mode =~ ^[0-7]{3,4}$ ]] && (( (8#$mode & 022) == 0 ))
}
nv_notice_safe_dir() {
    local path=$1 mode owner
    owner=$(nv_notice_owner) || return 1
    while :; do
        [[ -d $path && ! -L $path && $(stat -c %u -- "$path") == "$owner" ]] || return 1
        mode=$(stat -c %a -- "$path") || return 1
        [[ $mode =~ ^[0-7]{3,4}$ ]] && (( (8#$mode & 022) == 0 )) || return 1
        [[ $path != / ]] || break
        path=${path%/*}; [[ -n $path ]] || path=/
    done
}
nv_notice_paths() {
    [[ $NV_NOTICE_APP == next-vps-setup || $NV_NOTICE_APP == next-vps-kernel-update ]] || return 1
    [[ $NV_NOTICE_PROFILE_DIR =~ ^/[a-zA-Z0-9_./-]+$ && $NV_NOTICE_DATA_ROOT =~ ^/[a-zA-Z0-9_./-]+$ ]] || return 1
    [[ $NV_NOTICE_PROFILE_DIR != *'/../'* && $NV_NOTICE_DATA_ROOT != *'/../'* && $NV_NOTICE_PROFILE_DIR != */.. && $NV_NOTICE_DATA_ROOT != */.. ]] || return 1
    NV_NOTICE_HOOK=$NV_NOTICE_PROFILE_DIR/$NV_NOTICE_APP-notice.sh
    NV_NOTICE_DIR=$NV_NOTICE_DATA_ROOT/$NV_NOTICE_APP-notice
    NV_NOTICE_PENDING=$NV_NOTICE_DIR/notice.txt
    NV_NOTICE_CLAIMED=$NV_NOTICE_DIR/consumed.txt
    NV_NOTICE_RECEIPT=$NV_NOTICE_DATA_ROOT/$NV_NOTICE_APP-result.tsv
}
nv_notice_terminal() {
    local values task phase status failed octets
    nv_notice_plain "$NV_NOTICE_RECEIPT" && (( $(stat -c %s -- "$NV_NOTICE_RECEIPT") <= 32768 )) || return 1
    octets=$(od -An -tx1 -- "$NV_NOTICE_RECEIPT") || return 1
    if grep -Eq '(^|[[:space:]])00([[:space:]]|$)' <<< "$octets"; then return 1; fi
    values=$(awk -F '\t' '
        NF!=2 {bad=1}
        $1=="task_id" {nt++;task=$2}
        $1=="phase" {np++;phase=$2}
        $1=="result_status" {ns++;status=$2}
        $1=="failed" {nf++;failed=$2}
        END{if(bad||nt!=1||np!=1||ns!=1||nf!=1)exit 1; printf "%s\t%s\t%s\t%s",task,phase,status,failed}' "$NV_NOTICE_RECEIPT") || return 1
    IFS=$'\t' read -r task phase status failed <<< "$values"
    [[ $task == "$NV_NOTICE_TASK" ]] || return 1
    # Keep the serialized legacy hook byte-identical for safe replacement.
    # shellcheck disable=SC1010
    case $NV_NOTICE_KIND in
        success) [[ $phase == done && $status == complete && $failed == no ]] ;;
        failure) [[ $failed == yes ]] ;;
        *) return 1 ;;
    esac
}
nv_notice_validate_dir() {
    local item
    nv_notice_safe_dir "$NV_NOTICE_DIR" && [[ $(stat -c %a -- "$NV_NOTICE_DIR") == 700 && $(nv_notice_id "$NV_NOTICE_DIR") == "$NV_NOTICE_DIR_ID" ]] || return 1
    for item in "$NV_NOTICE_DIR"/* "$NV_NOTICE_DIR"/.[!.]* "$NV_NOTICE_DIR"/..?*; do
        [[ -e $item || -L $item ]] || continue
        case $item in "$NV_NOTICE_PENDING"|"$NV_NOTICE_CLAIMED") ;; *) return 1 ;; esac
        nv_notice_plain "$item" && [[ $(stat -c %a -- "$item") == 600 && $(nv_notice_id "$item") == "$NV_NOTICE_TEXT_ID" && $(nv_notice_sha "$item") == "$NV_NOTICE_TEXT_SHA" ]] || return 1
    done
    [[ ! -e $NV_NOTICE_PENDING || ! -e $NV_NOTICE_CLAIMED ]]
}
nv_notice_cleanup_locked() {
    # Recheck each owned object; no glob or recursive deletion is used.
    nv_notice_plain "$NV_NOTICE_HOOK" && [[ $(nv_notice_id "$NV_NOTICE_HOOK") == "$NV_NOTICE_HOOK_ID" ]] || return 1
    if [[ -e $NV_NOTICE_DIR || -L $NV_NOTICE_DIR ]]; then
        nv_notice_validate_dir || return 1
        if [[ -e $NV_NOTICE_PENDING ]]; then rm -- "$NV_NOTICE_PENDING" || return 1; fi
        if [[ -e $NV_NOTICE_CLAIMED ]]; then rm -- "$NV_NOTICE_CLAIMED" || return 1; fi
        rmdir -- "$NV_NOTICE_DIR" || return 1
        sync -f "$NV_NOTICE_DATA_ROOT" || return 1
    fi
    nv_notice_plain "$NV_NOTICE_HOOK" && [[ $(nv_notice_id "$NV_NOTICE_HOOK") == "$NV_NOTICE_HOOK_ID" ]] || return 1
    rm -- "$NV_NOTICE_HOOK" || return 1
    sync -f "$NV_NOTICE_PROFILE_DIR" || return 1
}
# Frozen renderer input for comparing old hooks as data. V2 hooks never call it.
nv_notice_consume() (
    # Runs as a subshell when the generated hook is sourced by /etc/profile.
    # Non-root, non-SSH, or non-interactive shells do not read/claim the payload.
    nv_notice_is_root || exit 0
    [[ -n ${SSH_CONNECTION:-} && $- == *i* ]] || exit 0
    export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
    nv_notice_paths || exit 0
    nv_notice_safe_dir "$NV_NOTICE_PROFILE_DIR" && nv_notice_safe_dir "$NV_NOTICE_DATA_ROOT" || { nv_notice_warn '通知父目录身份异常'; exit 0; }
    # Lock an existing stable directory inode: there is no lock file to leave.
    exec 8<"$NV_NOTICE_PROFILE_DIR" || { nv_notice_warn '无法打开通知目录'; exit 0; }
    flock -x 8 || { nv_notice_warn '无法取得通知锁'; exit 0; }
    [[ -e $NV_NOTICE_HOOK || -L $NV_NOTICE_HOOK ]] || exit 0
    # A previously sourced, now superseded hook must not consume a new notice.
    [[ $(nv_notice_id "$NV_NOTICE_HOOK") == "$NV_NOTICE_HOOK_ID" ]] || exit 0
    nv_notice_plain "$NV_NOTICE_HOOK" || { nv_notice_warn '通知入口身份异常'; exit 0; }
    # A success hook can be staged before cleanup deletes its worker. Until the
    # durable receipt is final, logging in must not consume or display it.
    nv_notice_terminal || exit 0
    if [[ -e $NV_NOTICE_DIR || -L $NV_NOTICE_DIR ]]; then
        nv_notice_validate_dir || { nv_notice_warn '通知内容或目录已变化，已拒绝显示和删除'; exit 0; }
        if [[ -e $NV_NOTICE_PENDING ]]; then
            # Rename claims delivery under the lock. Later logins only retry
            # cleanup if a previous display/cleanup was interrupted.
            mv -T -- "$NV_NOTICE_PENDING" "$NV_NOTICE_CLAIMED" || { nv_notice_warn '无法标记本次通知'; exit 0; }
            sync -f "$NV_NOTICE_DIR" || { nv_notice_warn '通知标记未能持久保存'; exit 0; }
            cat -- "$NV_NOTICE_CLAIMED" || { nv_notice_warn '通知输出未完成'; exit 0; }
        fi
    fi
    nv_notice_cleanup_locked || nv_notice_warn "通知文件尚未清理完成：$NV_NOTICE_HOOK"
    exit 0
)
nv_notice_lock_dir_ok() {
    local path=$1 mode
    [[ $path =~ ^/[a-zA-Z0-9_./-]+$ && $path != *'/../'* && $path != */.. ]] || return 1
    nv_notice_safe_dir "$path" || return 1
    mode=$(stat -c %a -- "$path") || return 1
    [[ $mode =~ ^[0-7]{3,4}$ ]] && (( (8#$mode & 077) == 0 ))
}
nv_notice_lock() {
    nv_notice_lock_dir_ok "$NV_NOTICE_LOCK_DIR" || return 1
    exec 8<"$NV_NOTICE_LOCK_DIR" || return 1
    command flock -x "$@" 8
}
nv_notice_clock() {
    [[ $NV_NOTICE_APP == next-vps-setup && $NV_NOTICE_KIND == success ]] || return 0
    local current
    # One bounded, local read. Never start an NTP client or wait for a server.
    current=$(/usr/bin/timeout -k 0.1s 0.5s /usr/bin/timedatectl show -p NTPSynchronized --value 2>/dev/null) || current=unknown
    case $current in
        yes) printf '  系统时间已同步。\n' ;;
        no) printf '  登录时尚未同步时间，稍后可用 timedatectl 查看。\n' ;;
        *) printf '  暂时无法查询校时状态，可用 timedatectl 查看。\n' ;;
    esac
}
nv_notice_consume_v2() (
    nv_notice_is_root || exit 0
    [[ -n ${SSH_CONNECTION:-} && $- == *i* ]] || exit 0
    export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
    nv_notice_paths || exit 0
    nv_notice_safe_dir "$NV_NOTICE_PROFILE_DIR" && nv_notice_safe_dir "$NV_NOTICE_DATA_ROOT" || { nv_notice_warn '通知父目录身份异常'; exit 0; }
    # Never wait behind a writer during login. A later login can read the notice.
    nv_notice_lock -n || exit 0
    [[ -e $NV_NOTICE_HOOK || -L $NV_NOTICE_HOOK ]] || exit 0
    [[ $(nv_notice_id "$NV_NOTICE_HOOK") == "$NV_NOTICE_HOOK_ID" ]] || exit 0
    nv_notice_plain "$NV_NOTICE_HOOK" || { nv_notice_warn '通知入口身份异常'; exit 0; }
    nv_notice_terminal || exit 0
    if [[ -e $NV_NOTICE_DIR || -L $NV_NOTICE_DIR ]]; then
        nv_notice_validate_dir || { nv_notice_warn '通知内容或目录已变化，已拒绝显示和删除'; exit 0; }
        if [[ -e $NV_NOTICE_PENDING ]]; then
            mv -T -- "$NV_NOTICE_PENDING" "$NV_NOTICE_CLAIMED" || { nv_notice_warn '无法标记本次通知'; exit 0; }
            sync -f "$NV_NOTICE_DIR" || { nv_notice_warn '通知标记未能持久保存'; exit 0; }
            cat -- "$NV_NOTICE_CLAIMED" || { nv_notice_warn '通知输出未完成'; exit 0; }
            nv_notice_clock
        fi
    fi
    nv_notice_cleanup_locked || nv_notice_warn "通知文件尚未清理完成：$NV_NOTICE_HOOK"
    exit 0
)
nv_notice_render_hook() {
    local format=${1:-3}
    local -a shared=(nv_notice_is_root nv_notice_owner nv_notice_id nv_notice_sha nv_notice_warn nv_notice_plain
        nv_notice_safe_dir nv_notice_paths nv_notice_terminal nv_notice_validate_dir nv_notice_cleanup_locked)
    printf '# next-vps-ssh-notice %s\n' "$format" || return 1
    printf '# app\t%s\n# task\t%s\n# generation\t%s\n# directory_id\t%s\n# text_id\t%s\n# text_sha\t%s\n# hook_id\t%s\n# kind\t%s\n' \
        "$NV_NOTICE_APP" "$NV_NOTICE_TASK" "$NV_NOTICE_GENERATION" "$NV_NOTICE_DIR_ID" "$NV_NOTICE_TEXT_ID" "$NV_NOTICE_TEXT_SHA" "$NV_NOTICE_HOOK_ID" "$NV_NOTICE_KIND" || return 1
    # /etc/profile.d is shared with POSIX login shells. This complete POSIX
    # command returns before a non-Bash shell reads any Bash-specific grammar.
    printf '[ -n "${BASH_VERSION:-}" ] || return 0\n(\n' || return 1
    printf 'NV_NOTICE_APP=%q\nNV_NOTICE_TASK=%q\nNV_NOTICE_GENERATION=%q\nNV_NOTICE_DIR_ID=%q\nNV_NOTICE_TEXT_ID=%q\nNV_NOTICE_TEXT_SHA=%q\nNV_NOTICE_HOOK_ID=%q\nNV_NOTICE_KIND=%q\nNV_NOTICE_PROFILE_DIR=%q\nNV_NOTICE_DATA_ROOT=%q\n' \
        "$NV_NOTICE_APP" "$NV_NOTICE_TASK" "$NV_NOTICE_GENERATION" "$NV_NOTICE_DIR_ID" "$NV_NOTICE_TEXT_ID" "$NV_NOTICE_TEXT_SHA" "$NV_NOTICE_HOOK_ID" "$NV_NOTICE_KIND" "$NV_NOTICE_PROFILE_DIR" "$NV_NOTICE_DATA_ROOT" || return 1
    if [[ $format == 1 ]]; then
        declare -f "${shared[@]}" nv_notice_consume || return 1
        printf 'nv_notice_consume\n)\n'
    else
        printf 'NV_NOTICE_LOCK_DIR=%q\n' "$NV_NOTICE_LOCK_DIR" || return 1
        declare -f "${shared[@]}" nv_notice_lock_dir_ok nv_notice_lock || return 1
        if [[ $format == 2 ]]; then
            # Reproduce a prior hook as data only, without executing it.
            declare -f nv_notice_consume_v2 | sed '/^[[:space:]]*nv_notice_clock;*[[:space:]]*$/d' || return 1
        else
            declare -f nv_notice_clock nv_notice_consume_v2 || return 1
        fi
        printf 'nv_notice_consume_v2\n)\n'
    fi
}
nv_notice_load_existing() {
    local first key value extra format n=0
    nv_notice_plain "$NV_NOTICE_HOOK" || return 1
    IFS= read -r first < "$NV_NOTICE_HOOK" || return 1
    case $first in
        '# next-vps-ssh-notice 1') format=1 ;;
        '# next-vps-ssh-notice 2') format=2 ;;
        '# next-vps-ssh-notice 3') format=3 ;;
        *) return 1 ;;
    esac
    while IFS=$'\t' read -r key value extra; do
        n=$((n+1)); [[ $n != 1 ]] || continue
        ((n<=9)) || break
        [[ -z $extra && -n $value ]] || return 1
        case $n:$key in
            '2:# app') [[ $value == "$NV_NOTICE_APP" ]] || return 1 ;;
            '3:# task') nv_notice_uuid "$value" || return 1; NV_NOTICE_TASK=$value ;;
            '4:# generation') nv_notice_uuid "$value" || return 1; NV_NOTICE_GENERATION=$value ;;
            '5:# directory_id') [[ $value =~ ^[0-9]+:[0-9]+$ ]] || return 1; NV_NOTICE_DIR_ID=$value ;;
            '6:# text_id') [[ $value =~ ^[0-9]+:[0-9]+$ ]] || return 1; NV_NOTICE_TEXT_ID=$value ;;
            '7:# text_sha') [[ $value =~ ^[a-f0-9]{64}$ ]] || return 1; NV_NOTICE_TEXT_SHA=$value ;;
            '8:# hook_id') [[ $value =~ ^[0-9]+:[0-9]+$ ]] || return 1; NV_NOTICE_HOOK_ID=$value ;;
            '9:# kind') [[ $value == success || $value == failure ]] || return 1; NV_NOTICE_KIND=$value ;;
            *) return 1 ;;
        esac
    done < "$NV_NOTICE_HOOK"
    ((n>=9)) && [[ $(nv_notice_id "$NV_NOTICE_HOOK") == "$NV_NOTICE_HOOK_ID" ]] || return 1
    # Compare static source as data; do not source an earlier hook to inspect it.
    cmp -s "$NV_NOTICE_HOOK" <(nv_notice_render_hook "$format") || return 1
    [[ ! -e $NV_NOTICE_DIR && ! -L $NV_NOTICE_DIR ]] || nv_notice_validate_dir
}
nv_notice_stage_name() {
    case $1 in
        swap) printf '准备交换空间' ;; update) printf '更新官方软件包' ;;
        configure) printf '配置系统基础设置' ;; kernel|install) printf '安装官方内核' ;;
        balloon) printf '核验气球驱动保护' ;; reboot) printf '重启并等待启动' ;;
        verify|final) printf '核验重启后的系统状态' ;; purge) printf '清理旧内核' ;;
        cleanup) printf '清理本次任务文件' ;; done) printf '完成核验' ;;
        *) printf '任务执行（%s）' "$1" ;;
    esac
}
nv_notice_text() {
    local kind=$1 stage=$2 entry=$4 swap=${5:-not-recorded} result log title
    result=/var/lib/$NV_NOTICE_APP-result.tsv
    if [[ $NV_NOTICE_APP == next-vps-setup ]]; then log=/var/lib/next-vps-setup/next-vps-setup.log; title='VPS 初始化'
    else log=/var/lib/next-vps-kernel-update/run.log; title='内核维护'; fi
    if [[ $kind == success ]]; then
        printf '\n  ✓ %s已完成，重启核验通过。\n' "$title" || return 1
    else
        printf '\n  ✗ %s已停止\n  出错阶段：%s\n' "$title" "$(nv_notice_stage_name "$stage")" || return 1
    fi
    if [[ $kind == success ]]; then
        case $swap in
            disk) printf '  磁盘 Swap：重启核验通过。\n' || return 1 ;;
            preserve) printf '  Swap：已保留系统原有配置。\n' || return 1 ;;
            skip-space) printf '  ⚠ Swap：磁盘空闲不足，本次跳过新建。\n' || return 1 ;;
            skip-filesystem) printf '  ⚠ Swap：文件系统不支持自动创建，本次跳过新建。\n' || return 1 ;;
        esac
        printf '  查看记录  cat %s\n' "$result" || return 1
    else
        printf '  下一步：查看失败详情。\n    tail -n 100 %s\n' "$log" || return 1
        printf '  文件日志缺失时可查看服务启动记录。\n    journalctl -u %s.service -n 100 --no-pager\n' "$NV_NOTICE_APP" || return 1
        printf '  修复原因后，使用同版本文件恢复：\n    bash %s --resume\n' "$entry" || return 1
        printf '  如入口已被清理，先上传同版本脚本到上述原路径。\n' || return 1
    fi
    return 0
}
nv_notice_install() (
    set -Eeuo pipefail
    export LC_ALL=C
    umask 077
    local kind=${2:-} task=${3:-} stage=${4:-} ntp=${5:-} entry=${6:-} swap=${7:-not-recorded}
    local temp_dir='' temp_hook='' published_dir=no published_hook=no code first
    (( $#==6 || $#==7 )) || { printf 'NOTICE_ERROR: invalid argument count\n' >&2; exit 1; }
    NV_NOTICE_APP=$1
    NV_NOTICE_PROFILE_DIR=${NV_NOTICE_PROFILE_DIR:-/etc/profile.d}
    NV_NOTICE_DATA_ROOT=${NV_NOTICE_DATA_ROOT:-/var/lib}
    NV_NOTICE_LOCK_DIR=${NV_NOTICE_LOCK_DIR:-/root}
    nv_notice_is_root && nv_notice_paths || { printf 'NOTICE_ERROR: root and recognized application required\n' >&2; exit 1; }
    [[ $kind == success || $kind == failure ]] && nv_notice_uuid "$task" || { printf 'NOTICE_ERROR: only terminal states are accepted\n' >&2; exit 1; }
    [[ $stage =~ ^[a-z][a-z0-9_-]{0,31}$ && ( $ntp == synchronized || $ntp == unsynchronized || $ntp == unavailable || $ntp == not-recorded ) ]] || { printf 'NOTICE_ERROR: invalid status fields\n' >&2; exit 1; }
    case $swap in
        not-recorded) ;;
        disk|preserve|skip-space|skip-filesystem)
            [[ $NV_NOTICE_APP == next-vps-setup && $kind == success ]] || exit 1 ;;
        *) exit 1 ;;
    esac
    [[ $entry == /root/*.sh && $entry =~ ^/root/[a-zA-Z0-9_./-]+\.sh$ && $entry != *'/../'* && $entry != *'/./'* ]] || { printf 'NOTICE_ERROR: invalid entry path\n' >&2; exit 1; }
    nv_notice_safe_dir "$NV_NOTICE_PROFILE_DIR" && nv_notice_safe_dir "$NV_NOTICE_DATA_ROOT" || { printf 'NOTICE_ERROR: unsafe parent directory\n' >&2; exit 1; }
    nv_notice_lock -w 5 || { printf 'NOTICE_ERROR: 无法获取 root 通知锁\n' >&2; exit 1; }
    # Coordinate with an old hook reader only while replacing a V1 hook.
    if nv_notice_plain "$NV_NOTICE_HOOK" && IFS= read -r first < "$NV_NOTICE_HOOK" && [[ $first == '# next-vps-ssh-notice 1' ]]; then
        exec 7<"$NV_NOTICE_PROFILE_DIR" || exit 1
        command flock -x -w 5 7 || { printf 'NOTICE_ERROR: 旧版通知仍被占用，已保留\n' >&2; exit 1; }
    fi
    if [[ -e $NV_NOTICE_HOOK || -L $NV_NOTICE_HOOK ]]; then
        nv_notice_load_existing && nv_notice_cleanup_locked || { printf 'NOTICE_ERROR: existing notice identity differs; not overwritten\n' >&2; exit 1; }
    fi
    [[ ! -e $NV_NOTICE_DIR && ! -L $NV_NOTICE_DIR ]] || { printf 'NOTICE_ERROR: unknown notice directory; not adopted\n' >&2; exit 1; }
    # Delete only known temporary objects on ordinary install errors. A power
    # interruption can require inspection; no unrelated path is ever adopted.
    trap 'code=$?; if [[ -n $temp_hook && -f $temp_hook && ! -L $temp_hook ]]; then rm -- "$temp_hook" || true; fi; if [[ -n $temp_dir && -d $temp_dir && ! -L $temp_dir ]]; then [[ ! -f $temp_dir/notice.txt ]] || rm -- "$temp_dir/notice.txt" || true; rmdir -- "$temp_dir" || true; fi; if [[ $published_dir == yes && $published_hook == no ]] && nv_notice_validate_dir; then [[ ! -f $NV_NOTICE_PENDING ]] || rm -- "$NV_NOTICE_PENDING" || true; rmdir -- "$NV_NOTICE_DIR" || true; fi; exit "$code"' EXIT
    # Explicit checks are intentional: the failure trap may invoke this function
    # in an `if`/`||` context, where Bash suppresses errexit inside functions.
    temp_dir=$(mktemp -d "$NV_NOTICE_DATA_ROOT/.$NV_NOTICE_APP-notice.XXXXXX") || exit 1
    [[ $temp_dir == "$NV_NOTICE_DATA_ROOT/.$NV_NOTICE_APP-notice."* && -d $temp_dir && ! -L $temp_dir ]] || exit 1
    temp_hook=$(mktemp "$NV_NOTICE_PROFILE_DIR/.$NV_NOTICE_APP-notice.XXXXXX") || exit 1
    [[ $temp_hook == "$NV_NOTICE_PROFILE_DIR/.$NV_NOTICE_APP-notice."* && -f $temp_hook && ! -L $temp_hook ]] || exit 1
    NV_NOTICE_TASK=$task; NV_NOTICE_KIND=$kind
    NV_NOTICE_GENERATION=$(cat /proc/sys/kernel/random/uuid) || exit 1
    nv_notice_uuid "$NV_NOTICE_GENERATION" || exit 1
    NV_NOTICE_DIR_ID=$(nv_notice_id "$temp_dir") || exit 1
    nv_notice_text "$kind" "$stage" "$ntp" "$entry" "$swap" > "$temp_dir/notice.txt" || exit 1
    chmod 0600 "$temp_dir/notice.txt" || exit 1
    NV_NOTICE_TEXT_ID=$(nv_notice_id "$temp_dir/notice.txt") || exit 1
    NV_NOTICE_TEXT_SHA=$(nv_notice_sha "$temp_dir/notice.txt") || exit 1
    NV_NOTICE_HOOK_ID=$(nv_notice_id "$temp_hook") || exit 1
    nv_notice_render_hook > "$temp_hook" || exit 1
    chmod 0644 "$temp_hook" || exit 1
    sync -f "$temp_dir/notice.txt" && sync -f "$temp_hook" || exit 1
    mv -T -- "$temp_dir" "$NV_NOTICE_DIR" || exit 1
    temp_dir=; published_dir=yes
    sync -f "$NV_NOTICE_DATA_ROOT" || exit 1
    mv -T -- "$temp_hook" "$NV_NOTICE_HOOK" || exit 1
    temp_hook=; published_hook=yes
    sync -f "$NV_NOTICE_PROFILE_DIR" || exit 1
    trap - EXIT
)
# END NEXT_VPS_SSH_NOTICE
# END EMBEDDED ssh-notice
# BEGIN EMBEDDED task-lock
# Shared mutex for the two systemd tasks. The directory inode lasts until reboot.
nv_task_lock() {
    local mode=$1 lock=/run/next-vps-task.lock parent_mode
    [[ -d /run && ! -L /run && $(stat -c %u -- /run) == 0 ]] || die '任务锁的上级目录不安全。'
    parent_mode=$(stat -c %a -- /run) || die '无法检查任务锁的上级目录。'
    [[ $parent_mode =~ ^[0-7]{3,4}$ ]] && (( (8#$parent_mode & 022) == 0 )) || die '任务锁的上级目录可被其他用户修改。'
    if [[ ! -e $lock && ! -L $lock ]]; then
        # A read-only check can proceed when there is no active mutex yet.
        [[ $mode != --check ]] || return 0
        mkdir -m 0700 -- "$lock" 2>/dev/null || [[ -d $lock ]] || die '无法创建运行时任务锁。'
    fi
    [[ -d $lock && ! -L $lock && $(stat -c '%u:%a' -- "$lock") == 0:700 ]] || die '运行时任务锁的归属或权限不安全。'
    exec 9<"$lock" || die '无法打开运行时任务锁。'
    case $mode in
        --worker) flock -x -w 30 9 || die '后台服务未能取得任务锁。请查看 systemd 服务日志。' ;;
        --check) flock -s -n 9 || die '当前有任务正在运行，请稍后再检查。' ;;
        *) flock -x -n 9 || die '已有初始化或内核维护任务正在运行。' ;;
    esac
}

nv_task_check_resume() {
    local unit=$1 active
    active=$(systemctl show "$unit" -p ActiveState --value) || die '无法确认后台服务是否已经停止。'
    case $active in
        inactive|failed) ;;
        *) die '后台服务仍在处理当前任务，请查看状态，稍后再恢复。' ;;
    esac
}

nv_task_show_unit_failure() {
    local unit=$1
    systemctl is-failed --quiet "$unit" || return 1
    printf '结果：后台服务已失败。回执可能尚未更新，请查看服务日志。\n  journalctl -u %s -n 80 --no-pager\n' "$unit"
}

nv_task_require_unit_definition() {
    local unit=$1 expected=$2 fragment dropins
    fragment=$(systemctl show "$unit" -p FragmentPath --value) &&
        dropins=$(systemctl show "$unit" -p DropInPaths --all) ||
        die "无法读取 $unit 的 systemd 生效配置。"
    [[ $fragment == "$expected" && $dropins == DropInPaths= ]] ||
        die "$unit 的来源或覆盖配置与本任务不一致。"
}

# Check the normal Debian SSH boot path without changing its configuration.
nv_task_require_ssh_boot() {
    local unit_dir=${1:-/etc/systemd/system} ssh_dir=${2:-/etc/ssh} state target fragment link socket_state socket_active
    [[ ! -e $ssh_dir/sshd_not_to_be_run && ! -L $ssh_dir/sshd_not_to_be_run ]] ||
        die 'Debian 的 SSH 禁用标记仍存在，自动重启后可能无法登录。'
    systemctl is-active --quiet ssh.service || die 'ssh.service 当前未运行。'
    state=$(systemctl is-enabled ssh.service) && [[ $state == enabled ]] || die 'ssh.service 未设置为开机启动。'
    target=$(systemctl get-default) || die '无法读取 systemd 默认启动目标。'
    [[ $target == multi-user.target || $target == graphical.target ]] || die '默认启动目标不支持自动重启验收。'
    fragment=$(systemctl show ssh.service -p FragmentPath --value) || die '无法读取 SSH 服务单元路径。'
    fragment=$(readlink -e -- "$fragment") || die '无法解析 SSH 服务单元路径。'
    link=$unit_dir/multi-user.target.wants/ssh.service
    [[ -L $link && $(readlink -e -- "$link") == "$fragment" ]] || die '缺少有效的 SSH 开机启动链接。'
    socket_state=$(systemctl is-enabled ssh.socket 2>/dev/null) || true
    if [[ -z $socket_state ]]; then
        socket_state=$(systemctl show ssh.socket -p LoadState --value) || die '无法读取 ssh.socket 的状态。'
    fi
    case $socket_state in disabled|masked|not-found) ;; *) die 'ssh.socket 已启用或无法核验其启动状态。' ;; esac
    if [[ $socket_state != not-found ]]; then
        socket_active=$(systemctl show ssh.socket -p ActiveState --value) || die '无法确认 ssh.socket 的运行状态。'
        [[ $socket_active == inactive || $socket_active == failed ]] || die '此工具要求 ssh.service 直接监听 SSH 端口。'
    fi
}
# END EMBEDDED task-lock

die() { nv_ui_stopped "$*" >&2; exit 1; }
note() { printf '[%s] %s\n' "$(date -u +%FT%TZ)" "$*"; }
publish_login_notice() {
    NV_NOTICE_LOCK_DIR=/root nv_notice_install next-vps-kernel-update "$1" "${S[task_id]}" "${S[phase]}" not-recorded "${S[entry]}"
}
sha() { sha256sum -- "$1" | awk '{print $1}'; }
identity() { stat -c '%d:%i' -- "$1"; }
installed() {
    local state rc
    state=$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null) || {
        rc=$?
        if [[ $rc == 1 && -z $state ]]; then return 1; fi
        die "dpkg-query 无法确认 $1 的状态，退出码 $rc。请先检查软件包数据库。"
    }
    case $state in
        installed) return 0 ;;
        not-installed|config-files) return 1 ;;
        *) die "dpkg-query 返回了异常的软件包状态，请先检查 $1。" ;;
    esac
}
uuid_ok() { [[ $1 =~ ^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$ ]]; }
boot_id() { local v; v=$(cat "$PROC_DIR/sys/kernel/random/boot_id") && uuid_ok "$v" || return 1; printf '%s\n' "$v"; }
plain_file() {
    local mode
    [[ -f $1 && ! -L $1 && $(stat -c %u -- "$1") == 0 && $(stat -c %h -- "$1") == 1 ]] || return 1
    mode=$(stat -c %a -- "$1") || return 1
    [[ $mode =~ ^[0-7]{3,4}$ ]] && (( (8#$mode & 022) == 0 ))
}
safe_dir() {
    local p=$1 mode
    while :; do
        [[ -d $p && ! -L $p && $(stat -c %u -- "$p") == 0 ]] || return 1
        mode=$(stat -c %a -- "$p") || return 1
        (( (8#$mode & 022) == 0 )) || return 1
        [[ $p != / ]] || break
        p=${p%/*}; [[ -n $p ]] || p=/
    done
}
safe_entry() { [[ $1 == /root/*.sh && $1 =~ ^/root/[a-zA-Z0-9_./-]+\.sh$ && $(readlink -e -- "$1") == "$1" ]] && plain_file "$1" && safe_dir "${1%/*}"; }
abi_ok() {
    local meta=$1 abi=$2
    case $meta in
        linux-image-cloud-amd64) [[ $abi =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9]+|\+deb13(\.[0-9]+)?)?-cloud-amd64$ ]] ;;
        linux-image-amd64) [[ $abi =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9]+|\+deb13(\.[0-9]+)?)?-amd64$ ]] ;;
        *) return 1 ;;
    esac
}
version_ok() { [[ $1 =~ ^[0-9][a-zA-Z0-9.+:~_-]*$ ]]; }
# Print package<TAB>ABI<TAB>Debian-package-version. Never sort ABI strings.
parse_dependency() {
    local meta=$1 dep=$2 pkg abi version
    if [[ $dep =~ ^(linux-image-([a-z0-9.+-]+))\ \(=\ ([0-9][a-zA-Z0-9.+:~_-]*)\)$ ]]; then
        pkg=${BASH_REMATCH[1]}; abi=${BASH_REMATCH[2]}; version=${BASH_REMATCH[3]}
        abi_ok "$meta" "$abi" && version_ok "$version" || return 1
        printf '%s\t%s\t%s\n' "$pkg" "$abi" "$version"
    else return 1; fi
}
inventory() { dpkg-query -W -f='${db:Status-Status}\t${Package}\t${Version}\t${Maintainer}\n' 'linux-image*'; }
# Reject mixed/custom/newer images; include both installed and config-only old
# images, so an earlier manual `remove` does not leave package configuration.
select_old() {
    local meta=$1 target=$2 wanted=$3 data=$4 versions=${5:-no} require_target=${6:-yes}
    local status pkg version maintainer abi target_seen=no meta_seen=no
    if [[ -n $target ]]; then
        version_ok "$wanted" || return 1
    else
        [[ $require_target == no ]] || return 1
    fi
    while IFS=$'\t' read -r status pkg version maintainer; do
        case $status in
            installed|config-files) ;;
            not-installed|'') continue ;;
            *) return 1 ;;
        esac
        if [[ $pkg == "$meta" ]]; then [[ $status == installed ]] || return 1; meta_seen=yes; continue; fi
        [[ $pkg != linux-image-amd64 && $pkg != linux-image-cloud-amd64 ]] || return 1
        [[ $pkg == linux-image-* && $maintainer == *'Debian Kernel Team'* ]] || return 1
        abi=${pkg#linux-image-}; abi_ok "$meta" "$abi" && version_ok "$version" || return 1
        [[ -n $target ]] || continue
        if [[ $pkg == "$target" ]]; then
            if [[ $require_target == yes ]]; then
                [[ $status == installed && $version == "$wanted" ]] || return 1
            else
                dpkg --compare-versions "$version" le "$wanted" || return 1
            fi
            target_seen=yes
        else
            dpkg --compare-versions "$version" lt "$wanted" || return 1
            if [[ $versions == yes ]]; then printf '%s=%s\n' "$pkg" "$version"
            else printf '%s\n' "$pkg"; fi
        fi
    done <<< "$data"
    [[ $meta_seen == yes && ( $require_target == no || $target_seen == yes ) ]]
}
check_kernel_inventory() {
    local meta=$1 target=${2:-} wanted=${3:-} require_target=${4:-no} inv
    inv=$(inventory) || die '无法读取本机内核软件包清单。'
    select_old "$meta" "$target" "$wanted" "$inv" no "$require_target" >/dev/null ||
        die '本机存在混装、异常或与目标版本冲突的内核包，请检查软件包清单。'
}
purge_plan_digest() { printf '%s\n' "$1" | sha256sum | awk '{print $1}'; }
purge_plan_names() {
    local entry names=
    local -a entries=()
    IFS=, read -r -a entries <<< "$1" || return 1
    for entry in "${entries[@]}"; do names+=${names:+,}${entry%%=*}; done
    printf '%s\n' "$names"
}
purge_plan_remaining() {
    local candidates=$1 plan=$2 entry pkg version
    local -a entries=()
    local -A approved=() seen=()
    [[ $plan != - ]] || return 1
    IFS=, read -r -a entries <<< "$plan" || return 1
    for entry in "${entries[@]}"; do
        pkg=${entry%%=*}; version=${entry#*=}
        [[ $pkg == linux-image-* && $pkg != "${S[target_pkg]}" ]] &&
            abi_ok "${S[meta]}" "${pkg#linux-image-}" && version_ok "$version" &&
            dpkg --compare-versions "$version" lt "${S[target_version]}" || return 1
        [[ ! -v approved[$pkg] ]] || return 1
        approved[$pkg]=$version
    done
    [[ -n $candidates ]] || return 0
    while IFS='=' read -r pkg version; do
        [[ -n $pkg && ${approved[$pkg]:-} == "$version" && ! -v seen[$pkg] ]] || return 1
        seen[$pkg]=1
        printf '%s\t%s\n' "$pkg" "$version"
    done <<< "$candidates"
}
validate_purge_plan() {
    local plan=$1 expected=$2 op pkg rest n=0
    declare -A allowed=() seen=()
    while IFS= read -r pkg; do [[ -z $pkg ]] || allowed[$pkg]=1; done <<< "$expected"
    while read -r op pkg rest; do
        case $op in
            Inst|Conf|Remv) return 1 ;;
            Purg)
                pkg=${pkg%:amd64}
                [[ -v allowed[$pkg] && ! -v seen[$pkg] ]] || return 1
                seen[$pkg]=1; n=$((n+1)) ;;
        esac
    done <<< "$plan"
    (( n == ${#allowed[@]} && n > 0 ))
}
validate_install_plan() {
    local op pkg rest
    while read -r op pkg rest; do
        case $op in Remv|Purg) return 1 ;; esac
    done <<< "$1"
}
# APT protocol v2 is inspected while APT owns the package transaction locks.
# This closes the gap between the earlier human-readable simulation and dpkg.
validate_purge_protocol() {
    local expected=$1 line pkg old direction new action extra header_done=no n=0
    declare -A allowed=() seen=()
    while IFS=$'\t' read -r pkg old; do
        [[ $pkg =~ ^linux-image-[0-9][a-z0-9.+-]*-amd64$ ]] && version_ok "$old" && [[ ! -v allowed[$pkg] ]] || return 1
        allowed[$pkg]=$old
    done <<< "$expected"
    IFS= read -r line && [[ $line == 'VERSION 2' ]] || return 1
    while IFS= read -r line; do
        if [[ -z $line ]]; then header_done=yes; break; fi
        [[ $line == *=* ]] || return 1
    done
    [[ $header_done == yes ]] || return 1
    while read -r pkg old direction new action extra || [[ -n ${pkg:-}${old:-}${direction:-}${new:-}${action:-}${extra:-} ]]; do
        [[ $pkg =~ ^linux-image-[0-9][a-z0-9.+-]*-amd64$ && -z $extra ]] || return 1
        [[ -v allowed[$pkg] && ! -v seen[$pkg] ]] || return 1
        [[ $old == "${allowed[$pkg]}" && $direction == '>' && $new == - && $action == '**REMOVE**' ]] || return 1
        seen[$pkg]=1; n=$((n+1))
    done
    (( n>0 && n==${#allowed[@]} ))
}
apt_guard() {
    [[ $0 == "$WORKER" && ${APT_HOOK_INFO_FD:-} == 0 ]] || die 'Invalid APT guard invocation.'
    load_state "$STATE" && [[ ${S[phase]} == purge && ${S[failed]} == no ]] || die 'APT guard has no approved purge state.'
    [[ ${S[machine_id]} == "$(cat /etc/machine-id)" && $(sha "$WORKER") == "${S[script_sha]}" ]] || die 'APT guard identity mismatch.'
    boot_ready "${S[boot_before]}" "$(boot_id)" "${S[target_abi]}" "$(uname -r)" || die 'APT guard cannot verify the new boot.'
    require_boot_files "${S[target_abi]}"
    nv_kernel_image_matches "$BOOT_DIR/vmlinuz-${S[target_abi]}" "$(uname -r)" "$(uname -v)" || die 'APT guard cannot confirm the running target kernel build.'
    local parsed expected_target installed_meta installed_target dependency inv candidates expected
    installed "${S[meta]}" && installed "${S[target_pkg]}" || die 'APT guard cannot find the installed target and metapackage.'
    installed_meta=$(dpkg-query -W -f='${Version}' "${S[meta]}") || die 'Cannot read the in-transaction metapackage version.'
    installed_target=$(dpkg-query -W -f='${Version}' "${S[target_pkg]}") || die 'Cannot read the in-transaction target version.'
    [[ $installed_meta == "${S[meta_version]}" && $installed_target == "${S[target_version]}" ]] || die 'Target package versions changed before the actual transaction.'
    dependency=$(dpkg-query -W -f='${Depends}' "${S[meta]}") || die 'Cannot read the in-transaction target dependency.'
    parsed=$(parse_dependency "${S[meta]}" "$dependency") || die 'Invalid in-transaction target dependency.'
    expected_target=$(printf '%s\t%s\t%s' "${S[target_pkg]}" "${S[target_abi]}" "${S[target_version]}")
    [[ $parsed == "$expected_target" ]] || die 'Target dependency changed before the actual transaction.'
    # Re-read the entire inventory while APT owns the transaction locks.
    inv=$(inventory) || die 'Cannot read the in-transaction kernel inventory.'
    candidates=$(select_old "${S[meta]}" "${S[target_pkg]}" "${S[target_version]}" "$inv" yes) || die 'Kernel inventory changed before the actual transaction.'
    expected=$(purge_plan_remaining "$candidates" "${S[purge_plan]}") || die 'Old packages differ from the durable purge plan.'
    validate_purge_protocol "$expected" || die 'Actual APT transaction differs from the approved old-kernel purge.'
}
boot_ready() { uuid_ok "$1" && uuid_ok "$2" && [[ $1 != "$2" && $3 == "$4" ]]; }

state_keys() {
    printf '%s\n' format version task_id machine_id phase failed result_status meta meta_version target_pkg target_abi target_version boot_before verified_boot reboots reboot_retry entry entry_id script_sha config_sha ssh_sha swap_sha swappiness services balloon removed verified_at purge_sha purge_plan
}
value_ok() {
    local key=$1 v=$2
    [[ -n $v && $v != *[[:cntrl:]]* ]] || return 1
    case $key in
        format) [[ $v == 2 ]] ;; version) [[ $v == "$VERSION" ]] ;;
        task_id|boot_before) uuid_ok "$v" ;;
        verified_boot) [[ $v == - ]] || uuid_ok "$v" ;;
        machine_id) [[ $v =~ ^[a-f0-9]{32}$ ]] ;;
        phase) [[ $v == install || $v == reboot || $v == verify || $v == purge || $v == cleanup || $v == 'done' ]] ;;
        failed|reboot_retry) [[ $v == yes || $v == no ]] ;;
        result_status) [[ $v == running || $v == cleanup_pending || $v == complete ]] ;;
        meta) [[ $v == linux-image-cloud-amd64 || $v == linux-image-amd64 ]] ;;
        meta_version|target_version) [[ $v == - ]] || version_ok "$v" ;;
        target_pkg) [[ $v == - || $v =~ ^linux-image-[0-9][a-z0-9.+-]*-amd64$ ]] ;;
        target_abi) [[ $v == - || $v =~ ^[0-9][a-z0-9.+-]*-amd64$ ]] ;;
        reboots) [[ $v == 0 || $v == 1 ]] ;;
        entry) [[ $v == /root/* && $v =~ ^/[a-zA-Z0-9_./-]+$ ]] ;;
        entry_id) [[ $v =~ ^[0-9]+:[0-9]+$ ]] ;;
        script_sha|config_sha|ssh_sha|swap_sha) [[ $v =~ ^[a-f0-9]{64}$ ]] ;;
        purge_sha) [[ $v == - || $v =~ ^[a-f0-9]{64}$ ]] ;;
        purge_plan) [[ $v == - || $v =~ ^linux-image-[0-9][a-z0-9.+-]*-amd64=[0-9][a-zA-Z0-9.+:~_-]*(,linux-image-[0-9][a-z0-9.+-]*-amd64=[0-9][a-zA-Z0-9.+:~_-]*)*$ ]] ;;
        swappiness) [[ $v =~ ^[0-9]{1,3}$ ]] && ((10#$v<=200)) ;;
        services) [[ $v == ssh.service,fail2ban.service || $v == ssh.service,fail2ban.service,x-ui.service ]] ;;
        balloon) [[ $v == module || $v == absent ]] ;;
        removed) [[ $v == - || $v =~ ^linux-image-[a-z0-9.+,-]+$ ]] ;;
        verified_at) [[ $v =~ ^[0-9]{1,12}$ ]] ;;
        *) return 1 ;;
    esac
}
validate_state() {
    local key count=0 plan_sha removed
    while IFS= read -r key; do
        [[ -v S[$key] ]] && value_ok "$key" "${S[$key]}" || return 1
        count=$((count+1))
    done < <(state_keys)
    (( ${#S[@]} == count )) || return 1
    if [[ ${S[target_pkg]} == - ]]; then
        [[ ${S[phase]} == install && ${S[target_abi]} == - && ${S[target_version]} == - && ${S[meta_version]} == - ]] || return 1
    else
        [[ ${S[target_pkg]} == "linux-image-${S[target_abi]}" && ${S[target_version]} != - && ${S[meta_version]} != - ]] || return 1
        abi_ok "${S[meta]}" "${S[target_abi]}" || return 1
    fi
    [[ ${S[phase]} == install || ${S[target_pkg]} != - ]] || return 1
    case ${S[phase]} in
        install) [[ ${S[reboots]} == 0 && ${S[result_status]} == running && ${S[verified_boot]} == - ]] || return 1 ;;
        reboot) [[ ${S[result_status]} == running && ${S[verified_boot]} == - ]] || return 1 ;;
        verify|purge) [[ ${S[reboots]} == 1 && ${S[result_status]} == running && ${S[verified_boot]} == - ]] || return 1 ;;
        cleanup) [[ ${S[result_status]} == cleanup_pending ]] || return 1 ;;
        done) [[ ${S[result_status]} == complete ]] || return 1 ;;
    esac
    [[ ${S[reboot_retry]} == no || ( ${S[phase]} == reboot && ${S[reboots]} == 1 ) ]] || return 1
    if [[ ${S[purge_plan]} == - ]]; then
        [[ ${S[purge_sha]} == - && ${S[removed]} == - ]] || return 1
    else
        [[ ${S[phase]} == purge || ${S[phase]} == cleanup || ${S[phase]} == 'done' ]] || return 1
        plan_sha=$(purge_plan_digest "${S[purge_plan]}") || return 1
        [[ $plan_sha == "${S[purge_sha]}" ]] || return 1
        if [[ ${S[phase]} == purge ]]; then
            [[ ${S[removed]} == - ]] || return 1
        else
            removed=$(purge_plan_names "${S[purge_plan]}") || return 1
            [[ ${S[removed]} == "$removed" ]] || return 1
        fi
    fi
    if [[ ${S[result_status]} != running ]]; then
        [[ ${S[phase]} == cleanup || ${S[phase]} == 'done' ]] || return 1
        [[ ${S[verified_boot]} != - && ${S[reboots]} == 1 && ${S[verified_at]} != 0 ]] || return 1
        [[ ${S[verified_boot]} != "${S[boot_before]}" ]] || return 1
    fi
    [[ ${S[result_status]} != complete || ( ${S[phase]} == 'done' && ${S[failed]} == no ) ]]
}
load_state() {
    local path=$1 line key value octets size
    S=()
    plain_file "$path" && size=$(stat -c %s -- "$path") && [[ $size =~ ^[0-9]{1,5}$ ]] && (( size <= 32768 )) || return 1
    octets=$(od -An -tx1 -- "$path") || return 1
    if grep -Eq '(^|[[:space:]])00([[:space:]]|$)' <<< "$octets"; then return 1; fi
    while IFS= read -r line || [[ -n $line ]]; do
        [[ $line == *$'\t'* ]] || return 1
        key=${line%%$'\t'*}; value=${line#*$'\t'}
        [[ $key =~ ^[a-z_]+$ && $value != *$'\t'* && ! -v S[$key] ]] || return 1
        value_ok "$key" "$value" || return 1
        S[$key]=$value
    done < "$path"
    validate_state
}
save_to() {
    local path=$1 parent=${1%/*} tmp size
    validate_state && safe_dir "$parent" && [[ ! -L $path ]] || die 'Unsafe state destination or invalid state.'
    if [[ $path == "$STATE" ]]; then
        [[ $parent == "$BASE" && $(stat -c %a -- "$parent") == 700 ]] &&
            plain_file "$BASE/owner" && [[ $(cat "$BASE/owner") == "${S[task_id]}" ]] || die 'Unsafe task state staging directory.'
        # Only this private, task-owned pathname can contain an interrupted
        # write. STATE is authoritative until the atomic rename completes.
        tmp=$STATE.next
        if [[ -e $tmp || -L $tmp ]]; then
            plain_file "$tmp" && [[ $(stat -c %a -- "$tmp") == 600 ]] || die 'Unsafe task state staging file.'
            rm -- "$tmp" || return 1
        fi
        (umask 077; set -o noclobber; : > "$tmp") || return 1
    else
        tmp=$(mktemp "$parent/.kernel-update.XXXXXX") || return 1
    fi
    if ! serialize_state > "$tmp" || ! size=$(stat -c %s -- "$tmp") || [[ $size -gt 32768 ]] ||
       ! chmod 0600 "$tmp" || ! sync -f "$tmp"; then
        rm -- "$tmp" || true; return 1
    fi
    if ! mv -T -- "$tmp" "$path"; then rm -- "$tmp" || true; return 1; fi
    sync -f "$parent" || return 1
}
serialize_state() {
    local key
    while IFS= read -r key; do printf '%s\t%s\n' "$key" "${S[$key]}" || return 1; done < <(state_keys)
}
save_state() { save_to "$STATE"; }
receipt_field() {
    local path=$1 key=$2
    awk -F '\t' -v k="$key" '$1==k {n++; if(NF!=2)bad=1; v=$2} END{if(n!=1||bad)exit 1; print v}' "$path"
}
previous_complete() {
    local format size
    plain_file "$RESULT" && size=$(stat -c %s -- "$RESULT") && [[ $size =~ ^[0-9]{1,5}$ ]] && (( size <= 32768 )) || return 1
    format=$(receipt_field "$RESULT" format) || return 1
    [[ ( $format == 1 || $format == 2 ) && $(receipt_field "$RESULT" phase) == 'done' &&
       $(receipt_field "$RESULT" result_status) == complete && $(receipt_field "$RESULT" failed) == no &&
       $(receipt_field "$RESULT" machine_id) == "$(cat /etc/machine-id)" ]] || return 1
    uuid_ok "$(receipt_field "$RESULT" task_id)"
}
check_initialization() {
    local size format
    plain_file "$INIT_RESULT" && size=$(stat -c %s -- "$INIT_RESULT") && [[ $size =~ ^[0-9]{1,5}$ ]] &&
        (( size <= 16384 )) && format=$(receipt_field "$INIT_RESULT" format) &&
        [[ $format =~ ^[3456]$ ]] || die 'A completed, supported next-vps-setup receipt is required.'
    if [[ $format == 6 ]]; then
        local mode
        mode=$(receipt_field "$INIT_RESULT" ssh_protection) && [[ $mode == native || $mode == follow ]] ||
            die '初始化回执中的 SSH 防护模式无效。'
    fi
    [[ $(receipt_field "$INIT_RESULT" phase) == 'done' && $(receipt_field "$INIT_RESULT" result_status) == complete && $(receipt_field "$INIT_RESULT" failed) == no ]] || die 'Initialization has not completed.'
    [[ $(receipt_field "$INIT_RESULT" machine_id) == "$(cat /etc/machine-id)" ]] || die 'Initialization receipt belongs to another machine.'
    [[ ! -e /var/lib/next-vps-setup && ! -L /var/lib/next-vps-setup &&
       ! -e /etc/systemd/system/next-vps-setup.service && ! -L /etc/systemd/system/next-vps-setup.service ]] ||
        die 'An initialization task or a reserved initialization path still exists.'
}
check_os() {
    [[ $(id -u) == 0 ]] || die 'Run as root.'
    nv_notice_lock_dir_ok /root || die 'root 主目录须由 root 独占访问，才能安全保存登录通知。'
    grep -Eq '^ID=(debian|"debian")$' /etc/os-release && grep -Eq '^VERSION_ID=(13|"13")$' /etc/os-release || die 'Debian 13 is required.'
    [[ $(dpkg --print-architecture) == amd64 && -d /run/systemd/system ]] || die 'amd64 and systemd are required.'
    if systemd-detect-virt --container --quiet; then die 'Containers are unsupported.'; fi
    systemd-detect-virt --vm --quiet || die 'A virtual machine is required.'
    local cmd audit held
    for cmd in apt-get apt-cache awk cat chmod cmp cp date df dpkg dpkg-query env fail2ban-client find flock grep hostnamectl id install mktemp modprobe mv od python3 readlink rm rmdir sha256sum sleep sort ss stat swapon sync sysctl systemctl systemd-detect-virt timedatectl uname; do
        command -v "$cmd" >/dev/null || die "Missing prerequisite: $cmd"
    done
    audit=$(dpkg --audit); [[ -z $audit ]] || die 'Incomplete dpkg operations exist; repair them before continuing.'
    held=$(dpkg --get-selections | awk '$2=="hold"{print $1}')
    if grep -Eq '^linux-image($|-)' <<< "$held"; then die 'Held kernel packages exist; no holds were changed.'; fi
    check_initialization
}
check_space() {
    local root_free boot_free var_free available value
    root_free=$(df -k --output=avail -- / | awk 'NR==2{print $1}') &&
        boot_free=$(df -k --output=avail -- "$BOOT_DIR" | awk 'NR==2{print $1}') &&
        var_free=$(df -k --output=avail -- /var/lib | awk 'NR==2{print $1}') &&
        available=$(awk '$1=="MemAvailable:"{print $2}' "$PROC_DIR/meminfo") ||
        die 'Cannot read available resources.'
    for value in "$root_free" "$boot_free" "$var_free" "$available"; do
        [[ $value =~ ^(0|[1-9][0-9]{0,14})$ ]] || die 'Cannot read available resources.'
    done
    (( root_free>=524288 && var_free>=524288 && boot_free>=204800 && available>=131072 )) ||
        die 'Need at least 512 MiB free on / and /var/lib, 200 MiB on /boot, and 128 MiB MemAvailable.'
}
# BEGIN NEXT-VPS OFFICIAL APT VIEW
# This block is embedded unchanged in both standalone delivery scripts.
official_apt_root() { printf '%s-apt\n' "$BASE"; }
official_apt_file_ok() {
    local mode
    [[ -f $1 && ! -L $1 && $(stat -c %u -- "$1") == 0 && $(stat -c %h -- "$1") == 1 ]] || return 1
    mode=$(stat -c %a -- "$1") || return 1
    (( (8#$mode & 022) == 0 ))
}
official_apt_dir_ok() {
    local mode uid apt_uid
    [[ -d $1 && ! -L $1 ]] || return 1
    mode=$(stat -c %a -- "$1") && uid=$(stat -c %u -- "$1") || return 1
    apt_uid=$(id -u _apt) || return 1
    [[ $uid == 0 || ( ${2:-root} == download && $uid == "$apt_uid" ) ]] || return 1
    if [[ ${2:-root} == download ]]; then [[ $mode == 755 || $mode == 700 ]]; else [[ $mode == 755 ]]; fi
}
official_apt_sandbox_test() {
    local uid gid
    uid=$(id -u _apt) && [[ $uid =~ ^[1-9][0-9]*$ ]] || return 1
    gid=$(id -g _apt) && [[ $gid =~ ^[0-9]+$ ]] || return 1
    setpriv --reuid="$uid" --regid="$gid" --clear-groups --inh-caps=-all -- /usr/bin/test "$@"
}
official_apt_keyring_target() {
    local keyring=/usr/share/keyrings/debian-archive-keyring.gpg target link
    target=$keyring
    official_apt_dir_ok "${keyring%/*}" || return 1
    if [[ -L $keyring ]]; then
        # Debian 13 ships this one compatibility link. Other APT files remain
        # subject to the no-symlink rule in official_apt_file_ok.
        [[ $(stat -c %u -- "$keyring") == 0 ]] || return 1
        link=$(readlink -n -- "$keyring" && printf '.') || return 1
        link=${link%.}
        case $link in
            debian-archive-keyring.pgp|/usr/share/keyrings/debian-archive-keyring.pgp)
                target=/usr/share/keyrings/debian-archive-keyring.pgp ;;
            *) return 1 ;;
        esac
    fi
    official_apt_file_ok "$target" && [[ -s $target && -r $target && $(readlink -e -- "$target") == "$target" ]] || return 1
    printf '%s\n' "$target"
}
check_sources() {
    local keyring root mode sandbox_uid
    # Host source files, pins and APT hooks are neither loaded nor changed.
    command -v setpriv >/dev/null || die '系统缺少 setpriv，无法核验 APT 下载沙箱。'
    sandbox_uid=$(id -u _apt) && [[ $sandbox_uid =~ ^[1-9][0-9]*$ ]] || die '系统缺少有效的 APT 下载沙箱用户。'
    keyring=$(official_apt_keyring_target) || die 'Debian 官方密钥文件缺失、权限异常或链接目标不受支持，请保留 ls -l /usr/share/keyrings/debian-archive-keyring.* 的输出供排查。'
    mode=$(stat -c %a -- "$keyring") || die '无法读取 Debian 签名密钥权限。'
    (( (8#$mode & 004) != 0 )) && official_apt_sandbox_test -r "$keyring" || die 'APT 下载沙箱无法读取 Debian 签名密钥，请检查用户和路径权限。'
    [[ $BASE =~ ^/[a-zA-Z0-9_./-]+$ ]] || die 'Unsafe private APT path.'
    root=$(official_apt_root) || return 1
    official_apt_dir_ok "${root%/*}" && official_apt_sandbox_test -x "${root%/*}" ||
        die 'APT 下载沙箱无法访问暂存目录的父路径，请检查 /var/lib 及上级目录权限。'
}
official_apt_sources_content() {
    cat <<'OFFICIAL_SOURCES'
Types: deb
URIs: http://deb.debian.org/debian
Suites: trixie trixie-updates
Components: main
Architectures: amd64
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: http://security.debian.org/debian-security
Suites: trixie-security
Components: main
Architectures: amd64
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
OFFICIAL_SOURCES
}
official_apt_config_content() {
    local root; root=$(official_apt_root)
    cat <<OFFICIAL_CONFIG
Dir "/";
Dir::Etc "$root";
Dir::Etc::main "$root/empty.conf";
Dir::Etc::parts "$root/parts";
Dir::Etc::sourcelist "$root/official.sources";
Dir::Etc::sourceparts "$root/sourceparts";
Dir::Etc::preferences "$root/preferences";
Dir::Etc::preferencesparts "$root/preferencesparts";
Dir::Etc::trusted "/usr/share/keyrings/debian-archive-keyring.gpg";
Dir::Etc::trustedparts "$root/trustedparts";
Dir::Etc::netrc "$root/auth.conf";
Dir::Etc::netrcparts "$root/authparts";
Dir::State "/var/lib/apt";
Dir::State::status "/var/lib/dpkg/status";
Dir::State::extended_states "/var/lib/apt/extended_states";
Dir::State::lists "$root/lists";
Dir::Cache "$root";
Dir::Cache::archives "$root/archives";
Dir::Cache::pkgcache "";
Dir::Cache::srcpkgcache "";
Dir::Log "/var/log/apt";
Dir::Bin::dpkg "/usr/bin/dpkg";
APT::Architecture "amd64";
APT::Architectures { "amd64"; };
APT::Sandbox::User "_apt";
APT::Get::AutomaticRemove "false";
APT::Install-Recommends "false";
APT::Install-Suggests "false";
APT::Protect-Kernels "true";
APT::NeverAutoRemove::KernelCount "2";
APT::Get::AllowUnauthenticated "false";
APT::Get::allow-downgrades "false";
APT::Get::allow-change-held-packages "false";
Acquire::AllowInsecureRepositories "false";
Acquire::AllowDowngradeToInsecureRepositories "false";
Acquire::Check-Valid-Until "true";
Acquire::Languages "none";
Acquire::PDiffs "false";
Acquire::Retries "2";
Acquire::http::Timeout "30";
Acquire::https::Timeout "30";
DPkg::Lock::Timeout "300";
DPkg::Options { "--force-confold"; };
OFFICIAL_CONFIG
}
official_apt_stage_path() { printf '%s/.%s.pending-%s\n' "${1%/*}" "${1##*/}" "${S[task_id]}"; }
official_apt_publish() {
    local path=$1 content=$2 tmp mode bytes
    tmp=$(official_apt_stage_path "$path") || return 1
    if [[ -e $tmp || -L $tmp ]]; then
        official_apt_file_ok "$tmp" || die '更新暂存文件的归属或类型不安全，已保留现场。'
        mode=$(stat -c %a -- "$tmp") && bytes=$(stat -c %s -- "$tmp") || return 1
        [[ $mode == 600 || $mode == 644 ]] && [[ $bytes =~ ^[0-9]+$ ]] &&
            cmp -s -n "$bytes" -- "$tmp" <(printf '%s' "$content") || die '更新暂存文件与本任务配置不匹配，已保留现场。'
    fi
    if [[ -e $path || -L $path ]]; then
        official_apt_file_ok "$path" && cmp -s "$path" <(printf '%s' "$content") || die '本次更新使用的官方源配置已被改动，已停止以避免使用未知配置。'
        if [[ -e $tmp ]]; then rm -- "$tmp" && sync -f "${path%/*}" || return 1; fi
        return 0
    fi
    if [[ ! -e $tmp ]]; then (umask 077; set -o noclobber; : > "$tmp") || return 1; fi
    printf '%s' "$content" > "$tmp" && chmod 0644 "$tmp" && sync -f "$tmp" || return 1
    mv -T --no-copy --update=none-fail -- "$tmp" "$path" || return 1
    sync -f "${path%/*}"
}
official_apt_index_name_ok() {
    [[ $1 =~ ^(deb\.debian\.org_debian_dists_trixie(-updates)?|security\.debian\.org_debian-security_dists_trixie-security)_[a-zA-Z0-9_.%+~-]+$ ]]
}

official_apt_archive_name_ok() {
    local suffix='[.]deb'
    [[ ${2:-final} != partial ]] || suffix+='([.]FAILED)?'
    [[ $1 =~ ^[a-z0-9][a-z0-9.+-]*_[a-zA-Z0-9.+:%~-]+_(all|amd64)$suffix$ ]]
}

official_apt_download_file_ok() {
    local uid mode apt_uid
    [[ -f $1 && ! -L $1 && $(stat -c %h -- "$1") == 1 ]] || return 1
    uid=$(stat -c %u -- "$1") && mode=$(stat -c %a -- "$1") && apt_uid=$(id -u _apt) || return 1
    [[ $apt_uid =~ ^[1-9][0-9]*$ ]] || return 1
    [[ $uid == 0 || $uid == "$apt_uid" ]] || return 1
    [[ $mode =~ ^[0-7]{3,4}$ ]] && (( (8#$mode & 022) == 0 ))
}

official_apt_collect_paths() {
    local root=$1 fd producer failed=no
    local -n collected=$2
    # Wait for find explicitly: process-substitution failures do not otherwise
    # propagate through mapfile/while. Keep names NUL-delimited throughout.
    exec {fd}< <(find -P "$root" -xdev -mindepth 1 -print0) || return 1
    producer=$!
    # shellcheck disable=SC2034  # Populates the caller's array by nameref.
    mapfile -d '' -t collected <&"$fd" || failed=yes
    exec {fd}<&- || failed=yes
    wait "$producer" || failed=yes
    [[ $failed == no ]]
}

official_apt_partial_link_ok() {
    local path=$1 root name target link
    root=$(official_apt_root)
    [[ $path == "$root/lists/partial/"* && -L $path && $(stat -c %u -- "$path") == 0 && $(stat -c %h -- "$path") == 1 ]] || return 1
    name=${path#"$root/lists/partial/"}
    official_apt_index_name_ok "$name" || return 1
    target=$root/lists/$name
    # APT's root controller creates this direct IMS-hit alias. No other
    # symlink, link chain, or path outside this task's final list is accepted.
    link=$(readlink -n -- "$path" && printf '.') || return 1
    link=${link%.}
    [[ $link == "$target" || $link == "../$name" ]] || return 1
    official_apt_file_ok "$target" || return 1
}

official_apt_clear_partial_links() {
    local root path
    root=$(official_apt_root)
    for path in "$root/lists/partial"/* "$root/lists/partial"/.[!.]* "$root/lists/partial"/..?*; do
        [[ -L $path ]] || continue
        official_apt_partial_link_ok "$path" || return 1
        rm -- "$path" || return 1
    done
}

official_apt_check_tree() {
    local root path relative name
    local -a scanned_paths=()
    root=$(official_apt_root)
    official_apt_dir_ok "$root" || return 1
    official_apt_collect_paths "$root" scanned_paths || return 1
    for path in "${scanned_paths[@]}"; do
        relative=${path#"$root"/}
        case $relative in
            owner|apt.conf|empty.conf|official.sources|preferences|auth.conf)
                official_apt_file_ok "$path" || return 1 ;;
            parts|sourceparts|preferencesparts|trustedparts|authparts|lists|archives)
                official_apt_dir_ok "$path" || return 1 ;;
            lists/partial|lists/auxfiles|archives/partial)
                official_apt_dir_ok "$path" download || return 1 ;;
            lists/*)
                name=${relative##*/}
                [[ $name == lock ]] || official_apt_index_name_ok "$name" || return 1
                case $relative in
                    lists/partial/*|lists/auxfiles/*)
                        [[ $relative == "lists/partial/$name" || $relative == "lists/auxfiles/$name" ]] || return 1
                        if [[ -L $path ]]; then official_apt_partial_link_ok "$path" || return 1
                        else
                            official_apt_download_file_ok "$path" || return 1
                        fi ;;
                    *)
                        [[ $relative == "lists/$name" ]] || return 1
                        official_apt_file_ok "$path" || return 1 ;;
                esac ;;
            archives/*)
                name=${relative##*/}
                case $relative in
                    archives/partial/*)
                        [[ $relative == "archives/partial/$name" ]] || return 1
                        [[ $name == lock ]] || official_apt_archive_name_ok "$name" partial || return 1
                        official_apt_download_file_ok "$path" || return 1 ;;
                    *)
                        [[ $relative == "archives/$name" ]] || return 1
                        [[ $name == lock ]] || official_apt_archive_name_ok "$name" || return 1
                        official_apt_file_ok "$path" || return 1 ;;
                esac ;;
            *) return 1 ;;
        esac
    done
    if (( $# )); then
        local -n validated_paths=$1
        # shellcheck disable=SC2034  # Returns the checked paths by nameref.
        validated_paths=("${scanned_paths[@]}")
    fi
}
official_apt_prepare() {
    local root directory content path mode access apt_uid owner owner_stage
    local -a entries=()
    check_sources || return 1
    root=$(official_apt_root) || return 1
    [[ -n ${S[task_id]:-} && ${S[task_id]} =~ ^[a-f0-9-]{36}$ ]] || die 'A task identity is required for private APT.'
    if [[ ! -e $root && ! -L $root ]]; then mkdir -m 0755 -- "$root" || die '无法创建更新暂存目录。'; fi
    official_apt_dir_ok "$root" || die '更新暂存目录的权限或类型不安全，已停止。'
    if [[ ! -e $root/owner && ! -L $root/owner ]]; then
        owner_stage=$(official_apt_stage_path "$root/owner") || return 1
        official_apt_collect_paths "$root" entries || die '无法检查更新暂存目录。'
        if [[ -n ${entries[0]:-} ]]; then
            [[ ${#entries[@]} == 1 && ${entries[0]} == "$owner_stage" ]] || die '更新暂存目录含有无法确认归属的内容。'
        fi
    fi
    official_apt_publish "$root/owner" "${S[task_id]}"$'\n' || die '无法保存更新暂存目录归属。'
    for directory in parts sourceparts preferencesparts trustedparts authparts lists lists/partial lists/auxfiles archives archives/partial; do
        path=$root/$directory
        mode=0755
        access=root
        [[ $directory != */partial ]] || mode=0700
        case $directory in lists/partial|lists/auxfiles|archives/partial) access=download ;; esac
        if [[ ! -e $path && ! -L $path ]]; then mkdir -m "$mode" -- "$path" || die "无法创建 APT 暂存子目录：$path"; fi
        official_apt_dir_ok "$path" "$access" || die "APT 暂存子目录的权限或类型不安全：$path"
    done
    official_apt_publish "$root/empty.conf" '' || die '无法保存 APT 暂存主配置。'
    official_apt_publish "$root/preferences" '' || die '无法保存 APT 暂存优先级配置。'
    official_apt_publish "$root/auth.conf" '' || die '无法保存 APT 暂存认证配置。'
    content=$(official_apt_sources_content) && official_apt_publish "$root/official.sources" "$content"$'\n' ||
        die '无法保存本次更新的官方源。'
    content=$(official_apt_config_content) && official_apt_publish "$root/apt.conf" "$content"$'\n' ||
        die '无法保存本次更新的 APT 配置。'
    official_apt_check_tree || die '更新暂存目录出现未知内容或权限变化，已停止，请保留现场检查。'
    apt_uid=$(id -u _apt) && [[ $apt_uid =~ ^[1-9][0-9]*$ ]] || die '系统缺少有效的 APT 下载沙箱用户。'
    for directory in lists/partial lists/auxfiles archives/partial; do
        path=$root/$directory
        owner=$(stat -c %u -- "$path") || die "无法读取 APT 下载目录归属：$path"
        # APT uses _apt:root for its downloads. Check access before APT can
        # silently fall back to downloading as root.
        if [[ $owner == 0 ]]; then chown --no-dereference "$apt_uid:0" -- "$path" || die "无法设置 APT 下载目录归属：$path"; fi
        official_apt_sandbox_test -x "$path" && official_apt_sandbox_test -w "$path" ||
            die "APT 下载沙箱无法写入暂存目录：$path"
    done
    official_apt_clear_partial_links || die '无法安全清理本次官方索引的中断链接，请保留现场检查。'
}
official_apt_exec() {
    local tool=$1 root; shift
    root=$(official_apt_root) || return 1
    official_apt_file_ok "$root/apt.conf" && cmp -s "$root/apt.conf" <(official_apt_config_content) ||
        die '本次更新的 APT 配置缺失或已改变，已停止。'
    env -u APT_CONFIG -u DPKG_ROOT -u DPKG_ADMINDIR -u DPKG_FORCE -u DPKG_FRONTEND_LOCKED \
        -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY -u all_proxy -u ALL_PROXY \
        APT_CONFIG="$root/apt.conf" DEBIAN_FRONTEND=noninteractive UCF_FORCE_CONFFOLD=1 NEEDRESTART_MODE=l \
        "$tool" "$@"
}
apt_run() { official_apt_prepare && official_apt_exec apt-get "$@"; }
apt_cache() { official_apt_prepare && official_apt_exec apt-cache "$@"; }
official_apt_empty_packages() {
    # APT omits Packages when the authenticated InRelease declares it empty.
    # This is a readiness check only; signature verification remains with APT.
    awk '
        $0=="SHA256:" {in_sha=1; next}
        /^[^[:space:]]/ {in_sha=0}
        in_sha && NF==3 && $3=="main/binary-amd64/Packages" {
            count++
            if($1=="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" && $2=="0") empty++
        }
        END {exit !(count==1 && empty==1)}' "$1"
}
official_apt_ready() {
    local root prefix file found
    root=$(official_apt_root)
    for prefix in deb.debian.org_debian_dists_trixie deb.debian.org_debian_dists_trixie-updates security.debian.org_debian-security_dists_trixie-security; do
        [[ -s $root/lists/${prefix}_InRelease ]] || return 1
        found=no
        for file in "$root/lists/${prefix}_main_binary-amd64_Packages" "$root/lists/${prefix}_main_binary-amd64_Packages."*; do
            [[ ! -s $file ]] || found=yes
        done
        if [[ $found != yes ]]; then
            official_apt_empty_packages "$root/lists/${prefix}_InRelease" || return 1
        fi
    done
}
check_origins() {
    local output; output=$(apt_cache policy) || die '无法读取本次更新的软件源来源。'
    awk '/^[[:space:]]*release / {
        if($0~/a=now([,[:space:]]|$)/)next
        if($0!~/o=Debian(-Security)?([,[:space:]]|$)/ || $0!~/n=trixie(-updates|-security)?([,[:space:]]|$)/)bad=1
        n++
    } END{exit(bad||n==0)}' <<< "$output" || die '软件索引未通过 Debian 13 官方来源检查，已停止。'
}
strict_update() {
    apt_run --error-on=any update || die '无法完整更新 Debian 官方索引，请检查网络和系统时间。'
    official_apt_ready || die 'Debian 官方索引不完整，未继续安装软件包。'
    check_origins
}
official_apt_cleanup() {
    local root retired path
    local -a paths=()
    root=$(official_apt_root) || return 1
    [[ ${S[task_id]:-} =~ ^[a-f0-9-]{36}$ ]] || die '缺少可核验的任务编号，未执行更新暂存目录清理。'
    retired=$root.cleanup-${S[task_id]}
    [[ -e $root || -L $root || -e $retired || -L $retired ]] || return 0
    official_apt_dir_ok "${root%/*}" || die '更新暂存目录父路径不安全，未执行清理。'
    if [[ -e $root || -L $root ]]; then
        [[ ! -e $retired && ! -L $retired ]] || die '发现两个更新暂存目录，未执行清理。'
        official_apt_dir_ok "$root" && official_apt_file_ok "$root/owner" || die '更新暂存目录或归属记录不安全，未执行清理。'
        cmp -s "$root/owner" <(printf '%s\n' "${S[task_id]}") || die '更新暂存目录不属于本次任务，未执行清理。'
        official_apt_check_tree paths || die '更新暂存目录含有未知内容，未执行清理，请保留现场检查。'
        official_apt_clear_partial_links || die '本次官方索引的中断链接未能安全清理，未继续删除。'
        # Reuse the checked paths. Download users may write to partial
        # directories but cannot replace the root-controlled parents.
        for path in "${paths[@]}"; do
            [[ ! -f $path || -L $path || $path == "$root/owner" ]] || rm -- "$path" || return 1
        done
        for path in lists/partial lists/auxfiles lists archives/partial archives parts sourceparts preferencesparts trustedparts authparts; do
            [[ ! -d $root/$path ]] || rmdir -- "$root/$path" || return 1
        done
        # Keep the owner until the verified directory is retired under this
        # task ID. After that rename, an empty retired directory is resumable.
        mv -T --no-copy --update=none-fail -- "$root" "$retired" || return 1
        sync -f "${root%/*}" || return 1
    fi
    official_apt_dir_ok "$retired" && official_apt_collect_paths "$retired" paths || die '待移除的更新暂存目录不安全，未执行清理。'
    if [[ -n ${paths[0]:-} ]]; then
        [[ ${#paths[@]} == 1 && ${paths[0]} == "$retired/owner" ]] && official_apt_file_ok "$retired/owner" ||
            die '待移除的更新暂存目录包含未知内容，未执行清理。'
        cmp -s "$retired/owner" <(printf '%s\n' "${S[task_id]}") || die '待移除的更新暂存目录不属于本次任务。'
        rm -- "$retired/owner" || return 1
    fi
    rmdir -- "$retired" || return 1
    sync -f "${root%/*}"
}
# END NEXT-VPS OFFICIAL APT VIEW
# BEGIN EMBEDDED kernel-identity
# Confirm the running amd64 build, including upgrades that reuse an ABI name.
# File trust/ownership is checked by the caller before this read-only helper.
nv_kernel_image_matches() {
    /usr/bin/python3 -I - "$1" "$2" "$3" <<'NEXT_VPS_KERNEL_IDENTITY'
import os
import stat
import struct
import sys

def check(path, release, version):
    fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
    try:
        metadata = os.fstat(fd)
        if not stat.S_ISREG(metadata.st_mode) or metadata.st_mode & 0o022:
            raise ValueError("unsafe kernel image type or permissions")
        with os.fdopen(fd, "rb", closefd=False) as image:
            header = image.read(0x210)
            if (len(header) != 0x210 or header[0x1fe:0x200] != b"\x55\xaa"
                    or header[0x202:0x206] != b"HdrS"
                    or struct.unpack_from("<H", header, 0x206)[0] < 0x200):
                raise ValueError("unsupported x86 boot header")
            setup_end = ((header[0x1f1] or 4) + 1) * 512
            offset = 0x200 + struct.unpack_from("<H", header, 0x20e)[0]
            if not 0x210 <= offset < min(setup_end, metadata.st_size):
                raise ValueError("invalid kernel version pointer")
            image.seek(offset)
            raw = image.read(min(512, setup_end - offset, metadata.st_size - offset))
            if b"\0" not in raw:
                raise ValueError("unterminated kernel version")
            banner = raw.split(b"\0", 1)[0]
            if not banner or any(byte < 32 or byte > 126 for byte in banner):
                raise ValueError("invalid kernel version text")
            banner = banner.decode("ascii")
            if not (banner.startswith(release + " (") and banner.endswith(") " + version)):
                raise ValueError("running kernel build differs from the target boot image")
    finally:
        os.close(fd)

try:
    check(*sys.argv[1:])
except (OSError, ValueError, struct.error) as error:
    print("KERNEL_IDENTITY_ERROR: " + str(error), file=sys.stderr)
    raise SystemExit(1)
NEXT_VPS_KERNEL_IDENTITY
}
# END EMBEDDED kernel-identity
# BEGIN EMBEDDED ssh-follow
# Shared, standalone payload and read-only verification. Neither SSH nor its
# unit depends on these files. Only Fail2ban may REMOVE banned addresses.
NV_FOLLOW_PY=/etc/fail2ban/next-vps-ssh.py
NV_FOLLOW_ACTION=/etc/fail2ban/action.d/next-vps-ssh.conf
NV_FOLLOW_FILES=("$NV_FOLLOW_PY" "$NV_FOLLOW_ACTION" /etc/systemd/system/next-vps-ssh.{service,path,timer})

nv_follow_content() {
    case $1 in
        "$NV_FOLLOW_ACTION") cat <<'ACTION'
# Managed by next-vps-setup. The standard per-family add is idempotent.
[INCLUDES]
before = nftables.conf

[Definition]
actionstart = /usr/bin/python3 -I -S /etc/fail2ban/next-vps-ssh.py prepare
actioncheck = <nftables> -t -j list set <table_family> <table> <addr_set> >/dev/null
actionrepair = /usr/bin/python3 -I -S /etc/fail2ban/next-vps-ssh.py prepare && /usr/bin/systemctl --no-block start next-vps-ssh.service
# Invalidate snapshots BEFORE removing anything, even if the set is missing.
_remove = /usr/bin/flock -w 12 /run/next-vps-ssh /bin/sh -ec 'umask 077; cat /proc/sys/kernel/random/uuid > /run/next-vps-ssh/epoch; exec "$@"' --
actionunban = %(_remove)s <nftables> destroy element <table_family> <table> <addr_set> \{ <ip> \}
actionflush = %(_remove)s <nftables> flush set <table_family> <table> <addr_set>
actionstop =

[Init]
table = f2b-next-vps-ssh
chain = input
name = sshd
port = dynamic
ACTION
        ;;
        /etc/systemd/system/next-vps-ssh.service) cat <<'SERVICE'
[Unit]
Description=Match Fail2ban to the current SSH listeners
After=ssh.service nftables.service fail2ban.service
StartLimitIntervalSec=0

[Service]
Type=oneshot
ExecStart=/usr/bin/python3 -I -S /etc/fail2ban/next-vps-ssh.py sync
TimeoutStartSec=25s
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=/run
UMask=0077

[Install]
WantedBy=multi-user.target
SERVICE
        ;;
        /etc/systemd/system/next-vps-ssh.path) cat <<'PATH_UNIT'
[Unit]
Description=Detect OpenSSH listener restarts and reloads

[Path]
PathChanged=/run/sshd.pid
TriggerLimitIntervalSec=0

[Install]
WantedBy=multi-user.target
PATH_UNIT
        ;;
        /etc/systemd/system/next-vps-ssh.timer) cat <<'TIMER'
[Unit]
Description=Recheck SSH protection after missed or coalesced events

[Timer]
OnBootSec=30s
OnUnitInactiveSec=5min
AccuracySec=10s

[Install]
WantedBy=timers.target
TIMER
        ;;
        "$NV_FOLLOW_PY") cat <<'FOLLOW_PY'
# Managed by next-vps-setup. No SSH commands, configuration writes or reloads.
import fcntl
import ipaddress
import json
import os
import re
import sqlite3
import stat
import subprocess
import sys
import time
from pathlib import Path

NAME = "f2b-next-vps-ssh"
TABLE = "inet " + NAME
LOCK = "/run/next-vps-ssh"
NFT = "/usr/sbin/nft"
ADDR = ("addr-set-sshd", "addr6-set-sshd")
TYPES = {"ports4": "inet_service", "ports6": "inet_service",
         "bound4": "ipv4_addr . inet_service", "bound6": "ipv6_addr . inet_service"}
ALL = {**TYPES, ADDR[0]: "ipv4_addr", ADDR[1]: "ipv6_addr"}
CHAIN = "type filter hook input priority -1; policy accept;"
RULES = ["tcp flags & (0x2 | 0x10) != 0x2 return"]
for family, proto, source in ((4, "ip", ADDR[0]), (6, "ip6", ADDR[1])):
    for dest in (f"tcp dport @ports{family}", f"{proto} daddr . tcp dport @bound{family}"):
        RULES.append(f"{dest} {proto} saddr @{source} reject with tcp reset")


def run(*args, data=""):
    return subprocess.run(args, input=data, text=True, stdout=subprocess.PIPE,
                          env={"LC_ALL": "C", "PATH": "/usr/sbin:/usr/bin:/sbin:/bin"},
                          timeout=5, check=True).stdout


def require(ok, message):
    if not ok:
        raise ValueError(message)


def owner():
    pid = run("/usr/bin/systemctl", "show", "ssh.service", "-p", "MainPID", "--value").strip()
    require(re.fullmatch(r"[1-9][0-9]*", pid), "ssh.service has no main PID")
    proc = Path("/proc") / pid
    require(os.readlink(proc / "exe") in ("/usr/sbin/sshd", "/usr/sbin/sshd (deleted)"),
            "unexpected SSH executable")
    require(os.path.samefile(proc / "ns/net", "/proc/self/ns/net"), "unexpected SSH network namespace")
    sockets = set()
    for fd in (proc / "fd").iterdir():
        try:
            link = os.readlink(fd)
        except FileNotFoundError:
            # A just-accepted client may already have been passed to a child.
            continue
        match = re.fullmatch(r"socket:\[([0-9]+)\]", link)
        if match:
            sockets.add(match[1])
    return pid, sockets


def collect(sockets, listing):
    wanted = {key: set() for key in TYPES}
    for line in listing.splitlines():
        fields = line.split()
        inode = re.search(r"\bino:(\d+)\b", line)
        require(inode is not None, "incomplete ss output")
        if inode[1] not in sockets:
            continue
        require(len(fields) >= 6 and fields[0] == "LISTEN", "unknown socket format")
        address, sep, port = fields[3].rpartition(":")
        require(sep and port.isdecimal() and 0 < int(port) <= 65535, "invalid port")
        require("%" not in address, "interface-scoped SSH listener is unsupported")
        ip = ipaddress.ip_address(address.strip("[]"))
        if ip.version == 6:
            require("v6only:1" in fields and ip.ipv4_mapped is None, "ambiguous dual-stack socket")
        if ip.is_unspecified:
            wanted[f"ports{ip.version}"].add(int(port))
        else:
            wanted[f"bound{ip.version}"].add((str(ip), int(port)))
    require(any(wanted.values()), "no TCP listeners owned by the SSH main process")
    return wanted


def listeners():
    pid, sockets = owner()
    data = run("/usr/bin/ss", "-H", "-lnte")
    after, still_open = owner()
    result = collect(sockets, data)
    require(pid == after and result == collect(still_open, data), "SSH changed during inspection")
    return result


def skeleton():
    commands = [f"create table {TABLE}"]
    commands += [f"add set {TABLE} {name} {{ type {kind}; }}" for name, kind in ALL.items()]
    commands.append(f"add chain {TABLE} input {{ {CHAIN} }}")
    commands += [f"add rule {TABLE} input {rule}" for rule in RULES]
    return commands


def payload(proto, field):
    return {"payload": {"protocol": proto, "field": field}}


def match(left, right, op="=="):
    return {"match": {"op": op, "left": left, "right": right}}


def expected_rules(mask=18):
    # Compare expression trees, not CLI rendering. The SYN guard must be first.
    result = [[match({"&": [payload("tcp", "flags"), mask]}, 2, "!="), {"return": None}]]
    for family, proto, source in ((4, "ip", ADDR[0]), (6, "ip6", ADDR[1])):
        port = payload("tcp", "dport")
        for dst in (match(port, f"@ports{family}"),
                    match({"concat": [payload(proto, "daddr"), port]}, f"@bound{family}")):
            result.append([dst, match(payload(proto, "saddr"), "@" + source),
                           {"reject": {"type": "tcp reset"}}])
    return result


def objects(*args):
    document = json.loads(run(NFT, "-j", "-n", "list", *args))
    require(isinstance(document, dict) and set(document) == {"nftables"}, "invalid nft response")
    rows = document["nftables"]
    require(isinstance(rows, list) and rows and isinstance(rows[0], dict) and
            set(rows[0]) == {"metainfo"} and isinstance(rows[0]["metainfo"], dict) and
            rows[0]["metainfo"].get("json_schema_version") == 1, "unknown nft JSON schema")
    for row in rows[1:]:
        require(isinstance(row, dict) and len(row) == 1, "invalid nft object")
        kind, obj = next(iter(row.items()))
        require(isinstance(obj, dict), "invalid nft data")
        yield kind, obj


def element(name, value):
    if name in ADDR:
        require(isinstance(value, str) and "%" not in value, "invalid address")
        ip = ipaddress.ip_address(value)
        require(ip.version == (4 if name == ADDR[0] else 6), "incorrect IP family")
        return ip
    if name.startswith("bound"):
        require(isinstance(value, dict) and set(value) == {"concat"}, "expected address and port")
        require(isinstance(value["concat"], list) and len(value["concat"]) == 2 and
                isinstance(value["concat"][0], str), "invalid bound tuple")
        address, port = value["concat"]
        ip = ipaddress.ip_address(address)
        require(ip.version == int(name[-1]) and "%" not in str(ip), "incorrect bound address")
        return str(ip), element("ports" + name[-1], port)
    require(type(value) is int and 1 <= value <= 65535, "invalid port in nft set")
    return value


def table_exists(name):
    found = False
    for kind, item in objects("tables"):
        require(kind == "table" and isinstance(item.get("name"), str) and
                isinstance(item.get("family"), str), "invalid table list")
        if item["family"] == "inet" and item["name"] == name:
            found = True
    return found


def inspect_table():
    if not table_exists(NAME):
        return None, False
    table = chain = False
    sets, rules = {}, []
    for kind, item in objects("table", "inet", NAME):
        obj = dict(item)
        obj.pop("handle", None)
        require(obj.pop("family", None) == "inet", "wrong family")
        if kind == "table":
            require(not table and obj == {"name": NAME}, "unexpected table attributes")
            table = True
            continue
        require(obj.pop("table", None) == NAME, "wrong table")
        if kind == "chain":
            require(not chain and obj == dict(name="input", type="filter", hook="input",
                    prio=-1, policy="accept"), "unexpected SSH chain")
            chain = True
        elif kind == "set":
            name = obj.pop("name", None)
            require(isinstance(name, str) and name in ALL and name not in sets, "unknown or duplicate set")
            values = obj.pop("elem", [])
            if obj.get("flags") == []:
                del obj["flags"]
            types = ALL[name].split(" . ")
            require(isinstance(values, list) and obj == {"type": types if len(types) > 1 else types[0]},
                    "unexpected set type or attributes")
            sets[name] = {element(name, value) for value in values}
        elif kind == "rule":
            require(set(obj) == {"chain", "expr"} and obj["chain"] == "input",
                    "unexpected SSH rule")
            rules.append(obj["expr"])
        else:
            raise ValueError("foreign nftables object")
    require(table and chain and sets.keys() == ALL.keys(), "incomplete SSH table")
    # An externally flushed chain is recoverable only with the full owned layout.
    if rules:
        require(any(rules == expected_rules(mask) for mask in (18, {"|": [2, 16]}, {"|": [16, 2]})),
                "unexpected SSH rule expressions or order")
    return sets, not rules


def changes(wanted, current, empty_chain=False):
    batch = skeleton() if current is None else []
    if empty_chain:
        batch += [f"add rule {TABLE} input {rule}" for rule in RULES]
    for name in TYPES:
        values = wanted[name]
        if current is not None:
            if values == current[name]:
                continue
            batch.append(f"flush set {TABLE} {name}")
        if values:
            rows = [f"{v[0]} . {v[1]}" if isinstance(v, tuple) else str(v) for v in sorted(values)]
            batch.append(f"add element {TABLE} {name} {{ " + ", ".join(rows) + " }")
    return batch


def port_numbers(wanted):
    return sorted({v[1] if isinstance(v, tuple) else v for row in wanted.values() for v in row})


DB = "/var/lib/fail2ban/fail2ban.sqlite3"


def persistent():
    from contextlib import closing
    with closing(sqlite3.connect(f"file:{DB}?mode=ro", timeout=1, uri=True)) as db:
        rows = db.execute("SELECT ip FROM bips WHERE jail='sshd' AND bantime=-1")
        return addresses(row[0] for row in rows)


def addresses(rows):
    result = set()
    for value in rows:
        require(isinstance(value, str) and "%" not in value, "invalid ban address")
        result.add(ipaddress.ip_address(value))
    return result


def active_bans(legacy=False):
    # NEVER query the daemon under the action lock. Fail2ban can be waiting
    # for an action itself (including while restoring tickets at startup).
    client = "/usr/bin/fail2ban-client"
    database = run(client, "get", "dbfile").split()
    require(database and database[-1] == DB, "unexpected persistent database")
    action = "nftables" if legacy else "next-vps-ssh"
    table = "f2b-next-vps-setup" if legacy else NAME
    require(run(client, "get", "sshd", "action", action, "table").strip() == table,
            "SSH jail has not activated the expected action")
    require(run(client, "get", "sshd", "bantime").strip() == "-1", "SSH bans are not permanent")
    active = addresses(run(client, "get", "sshd", "banip").split())
    if legacy:
        # A stale or empty replacement DB must not hide old enforced bans.
        # Debian's stock action creates each address family on first use.
        enforced = set()
        if table_exists(table):
            for kind, obj in objects("table", "inet", table):
                if kind == "set":
                    name = obj.get("name")
                    require(name in ADDR, "unexpected legacy address set")
                    enforced.update(element(name, value) for value in obj.get("elem", []))
        require(enforced == active, "legacy firewall and active bans disagree")
    return active


def epoch(fd):
    try:
        token = os.open("epoch", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    except FileNotFoundError:
        return None
    with os.fdopen(token, "rb") as handle:
        meta = os.fstat(token)
        require(stat.S_ISREG(meta.st_mode) and meta.st_uid == 0 and meta.st_nlink == 1,
                "unsafe action epoch")
        value = handle.read(38)
        require(re.fullmatch(rb"[0-9a-f-]{36}\n", value), "incomplete action epoch")
        return value


def missing_bans(current, active):
    enforced = set() if current is None else current[ADDR[0]] | current[ADDR[1]]
    require(enforced <= active, "unexpected enforced bans; manual inspection required")
    return active - enforced


def restore_commands(missing):
    batch = []
    for family, name in ((4, ADDR[0]), (6, ADDR[1])):
        ips = sorted(str(ip) for ip in missing if ip.version == family)
        for start in range(0, len(ips), 512):
            batch.append(f"add element {TABLE} {name} {{ " + ", ".join(ips[start:start+512]) + " }")
    return batch


def reconcile(mode, active):
    current, empty_chain = inspect_table()
    if mode == "prepare":
        # Called from Fail2ban. Its normal action will add this ticket.
        if current is None:
            batch = skeleton()
            try:
                wanted = listeners()
                if wanted == listeners():
                    batch = changes(wanted, None)
            except (OSError, ValueError, subprocess.SubprocessError):
                pass  # The independent boot sync runs after SSH.
            run(NFT, "-f", "-", data="\n".join(batch) + "\n")
        return
    require(current is not None or mode == "sync", "missing SSH protection table")
    wanted = listeners()
    missing = missing_bans(current, active)
    batch = changes(wanted, current, empty_chain) + restore_commands(missing)
    if batch:
        require(mode == "sync", "SSH listeners, rules or enforced bans disagree")
        require(wanted == listeners(), "SSH changed before commit")
    # Check the DB immediately before any write. Never restore based on the DB
    # alone, delete extra addresses, or flush the two address sets here.
    require(persistent() == active, "permanent and active bans disagree")
    if batch:
        run(NFT, "-f", "-", data="\n".join(batch) + "\n")
        current, empty_chain = inspect_table()
        require(current is not None and not empty_chain and not changes(wanted, current)
                and not missing_bans(current, active), "nftables commit did not converge")
        print("SSH protection updated", port_numbers(wanted), "restored bans", len(missing), flush=True)
    return wanted


def attempt(fd, mode):
    before = epoch(fd)
    active = None if mode == "prepare" else active_bans()
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    try:
        require(before == epoch(fd), "unban or flush during snapshot")
        wanted = reconcile(mode, active)
    finally:
        fcntl.flock(fd, fcntl.LOCK_UN)
    if mode == "prepare":
        return
    if mode == "sync":
        time.sleep(0.25)
    require(wanted == listeners() and before == epoch(fd), "SSH or bans changed during verification")
    if mode == "check":
        print("CHECK_OK: SSH TCP", port_numbers(wanted), "permanent bans", len(active))


def main(mode):
    if mode == "legacy":
        active = active_bans(legacy=True)
        require(persistent() == active, "previous permanent and active bans disagree")
        print("Verified previous permanent bans:", len(active))
        return
    require(mode in ("check", "sync", "prepare"), "unexpected mode")
    if mode != "check":
        try:
            os.mkdir(LOCK, 0o700)
        except FileExistsError:
            pass
    fd = os.open(LOCK, os.O_DIRECTORY | os.O_NOFOLLOW | os.O_RDONLY)
    try:
        meta = os.fstat(fd)
        require(meta.st_uid == 0 and stat.S_IMODE(meta.st_mode) == 0o700, "unsafe lock")
        for n in range(10):
            try:
                attempt(fd, mode)
                return
            except (OSError, ValueError, sqlite3.Error, subprocess.SubprocessError):
                if n == 9:
                    raise
                time.sleep(0.4)
    finally:
        os.close(fd)


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except (OSError, ValueError, sqlite3.Error, subprocess.SubprocessError) as error:
        sys.exit(f"SSH protection check failed: {error}")
FOLLOW_PY
        ;;
        *) return 1 ;;
    esac
}

nv_follow_verify_files() {
    local path part expected resolved meta
    for path in "${NV_FOLLOW_FILES[@]}"; do
        [[ -f $path && ! -L $path ]] && resolved=$(readlink -e -- "$path") &&
            meta=$(stat -c '%u:%g:%a:%h' -- "$path") &&
            [[ $resolved == "$path" && $meta == 0:0:644:1 ]] || return 1
        expected=$(nv_follow_content "$path") && cmp -s -- "$path" <(printf '%s\n' "$expected") || return 1
        part=${path%/*}
        while [[ -n $part ]]; do
            meta=$(stat -c '%u:%a' -- "$part") && [[ $meta =~ ^0:[0-7][0145][0145]$ ]] || return 1
            part=${part%/*}
        done
    done
}
nv_follow_units() {
    local unit state
    for unit in next-vps-ssh.{service,path,timer}; do
        nv_task_require_unit_definition "$unit" "/etc/systemd/system/$unit"
        if [[ $1 == active ]]; then
            state=$(systemctl is-enabled "$unit") && [[ $state == enabled ]] || return 1
            if [[ $unit != *.service ]]; then systemctl is-active --quiet "$unit" || return 1; fi
        fi
    done
}
nv_follow_check() {
    nv_follow_verify_files && nv_follow_units active &&
        /usr/bin/python3 -I -S "$NV_FOLLOW_PY" check
}

# Native mode uses only Fail2ban's packaged action. Inspect it in memory
# during setup / maintenance. No helper or scheduler is installed.
nv_native_check() {
    local port=$1 actual
    [[ $port =~ ^[1-9][0-9]{0,4}$ ]] && (( 10#$port <= 65535 )) &&
        actual=$(fail2ban-client get sshd action nftables port) &&
        [[ $actual == "$port" ]] || return 1
    # Append a read-only check to the stock-mode verifier. Keep the installed
    # follow payload byte-identical to 2.3 for in-place migration.
    {
        nv_follow_content "$NV_FOLLOW_PY" || exit 1
        cat <<'NATIVE_PY'

def native_rules(port, bans):
    if not bans:
        return  # Fail2ban creates the table lazily.
    needed = {ip.version for ip in bans}
    hooked = False
    for kind, obj in objects("chain", "inet", "f2b-next-vps-setup", "f2b-chain"):
        if kind == "chain":
            hooked = obj.get("hook") == "input" and obj.get("type") == "filter"
        elif kind == "rule":
            expr = obj.get("expr", [])
            require(len(expr) == 3 and "reject" in expr[-1], "unexpected native SSH rule")
            require(expr[0] in [match(payload("tcp", "dport"), p) for p in (port, {"set": [port]})],
                    "wrong native SSH port")
            for family, proto, name in ((4, "ip", ADDR[0]), (6, "ip6", ADDR[1])):
                if expr[1] == match(payload(proto, "saddr"), "@" + name):
                    needed.discard(family)
                    break
            else:
                raise ValueError("unexpected SSH source set")
    require(hooked and not needed, "missing native SSH enforcement")


try:
    native_rules(int(sys.argv[2]), persistent())
except Exception as error:
    sys.exit(f"固定端口的 nftables 规则未通过核验。{error}")
NATIVE_PY
    } | /usr/bin/python3 -I -S - legacy "$port" >/dev/null
}

# Private, single-purpose checkpoint across a planned reboot. Never modify
# Fail2ban's DB or silently reinstate an address an operator has unbanned.
nv_ban_guard() {
    /usr/bin/python3 -I -S - "$1" "$2" "$3" "${S[task_id]}" "$4" <<'GUARD_PY'
import hashlib, ipaddress, json, os, stat, subprocess, sys, tempfile
from pathlib import Path


def guard(path, operation, target, task, port):
    def require(ok, msg):
        if not ok:
            raise ValueError(msg)
    require(operation in ("save", "verify", "inspect"), "未知核验操作")
    boot = Path("/proc/sys/kernel/random/boot_id").read_text().strip()
    identity = [task, target, port]
    old = set()
    if os.path.lexists(path):
        meta = path.lstat()
        require(stat.S_ISREG(meta.st_mode) and meta.st_uid == 0 and meta.st_nlink == 1
                and stat.S_IMODE(meta.st_mode) == 0o600, "清单权限异常")
        digest, _, body = path.read_bytes().partition(b"\n")
        require(hashlib.sha256(body).hexdigest().encode() == digest, "清单校验失败")
        record = json.loads(body)
        require(isinstance(record, list) and len(record) == 3 and record[0] == identity
                and isinstance(record[1], str) and isinstance(record[2], list),
                "清单不属于本次操作。若是 2.3 未完成的迁移，请先用原版核验。")
        old = {str(ipaddress.ip_address(ip)) for ip in record[2]}
        if operation == "inspect":
            print("same" if record[1] == boot else "changed")
            return
        if operation == "verify":
            require(record[1] != boot, "尚未重启")
    else:
        require(operation == "save", "缺少重启前的封禁清单")
    raw = subprocess.check_output(["/usr/bin/fail2ban-client", "get", "sshd", "banip"],
                                  timeout=10, text=True)
    active = {str(ipaddress.ip_address(ip)) for ip in raw.split()}
    # Read the durable list again immediately before committing or accepting
    # the checkpoint. Never accept a transient empty response during startup.
    import sqlite3
    from contextlib import closing
    with closing(sqlite3.connect("file:/var/lib/fail2ban/fail2ban.sqlite3?mode=ro", uri=True, timeout=1)) as db:
        rows = db.execute("SELECT ip FROM bips WHERE jail='sshd' AND bantime=-1")
        require(active == {str(ipaddress.ip_address(r[0])) for r in rows}, "运行名单与永久封禁记录不一致")
    require(old <= active, f"缺少 {len(old-active)} 条旧封禁。请核对手动解封记录和备份，保留清单。")
    if operation == "verify":
        print(f"重启前的 {len(old)} 条永久封禁全部保留。")
        return
    data = json.dumps([identity, boot, sorted(active)]).encode()
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".next-vps-bans-", delete=False) as f:
        tmp = Path(f.name)
        try:
            f.write(hashlib.sha256(data).hexdigest().encode() + b"\n" + data)
            f.flush()
            os.fsync(f.fileno())
            os.replace(tmp, path)
        finally:
            tmp.unlink(missing_ok=True)
    fd = os.open(path.parent, os.O_DIRECTORY | os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)
    print(f"已记录 {len(active)} 条永久封禁。")


try:
    guard(Path(sys.argv[1]), *sys.argv[2:])
except Exception as error:
    sys.exit(f"SSH 封禁核验停止。{error}")
GUARD_PY
}
# END EMBEDDED ssh-follow

candidate() { apt_cache policy "$1" | awk '$1=="Candidate:"{n++;v=$2} END{if(n!=1||v=="(none)")exit 1; print v}'; }
indexed_version() {
    local pkg=$1 version=$2 output; output=$(apt_cache policy "$pkg") || return 1
    awk -v v="$version" '
        $1=="***" && NF==3 {active=($2==v);next}
        NF==2 && $2~/^[0-9]+$/ {active=($1==v);next}
        active && $1~/^[0-9]+$/ && $2~/^(https?:\/\/|mirror\+file:)/ && $3~/^trixie(-security|-updates)?\// {found=1}
        END{exit !found}' <<< "$output"
}
choose_meta() {
    local meta other running
    running=$(uname -r)
    case $running in *-cloud-amd64) meta=linux-image-cloud-amd64; other=linux-image-amd64 ;; *-amd64) meta=linux-image-amd64; other=linux-image-cloud-amd64 ;; *) die 'Unrecognized running kernel.' ;; esac
    abi_ok "$meta" "$running" && installed "$meta" && ! installed "$other" || die 'Kernel family or metapackage is missing, mixed or unsupported.'
    [[ $(receipt_field "$INIT_RESULT" kernel_meta) == "$meta" ]] || die 'Kernel family differs from the initialization receipt.'
    installed "linux-image-$running" || die 'The running kernel package is not installed.'
    [[ $(dpkg-query -W -f='${Maintainer}' "linux-image-$running") == *'Debian Kernel Team'* ]] || die 'The running kernel is not a recognized Debian kernel.'
    check_kernel_inventory "$meta"
    printf '%s\n' "$meta"
}
target_from_index() {
    local version dep record
    version=$(candidate "${S[meta]}"); version_ok "$version" && indexed_version "${S[meta]}" "$version" || die 'Metapackage candidate has no official index.'
    record=$(apt_cache show "${S[meta]}=$version")
    dep=$(awk '/^Depends: /{sub(/^Depends: /,"");print}' <<< "$record" | sort -u)
    local parsed; parsed=$(parse_dependency "${S[meta]}" "$dep") || die 'Unsupported metapackage dependency structure.'
    IFS=$'\t' read -r 'S[target_pkg]' 'S[target_abi]' 'S[target_version]' <<< "$parsed"
    S[meta_version]=$version
    indexed_version "${S[target_pkg]}" "${S[target_version]}" || die 'Target kernel version has no official index.'
    local current; current=$(dpkg-query -W -f='${Version}' "${S[meta]}")
    dpkg --compare-versions "$current" le "$version" || die 'A kernel metapackage downgrade would be required.'
}
balloon_mode() {
    local v; v=$(grep -E '^(CONFIG_VIRTIO_BALLOON=|# CONFIG_VIRTIO_BALLOON is not set$)' "$BOOT_DIR/config-$1") || return 1
    case $v in CONFIG_VIRTIO_BALLOON=m) echo module ;; '# CONFIG_VIRTIO_BALLOON is not set') echo absent ;; *) return 1 ;; esac
}
ssh_hash() { /usr/sbin/sshd -T | sort | sha256sum | awk '{print $1}'; }
ssh_listening() {
    local configured listeners
    configured=$(/usr/sbin/sshd -T | awk '$1=="listenaddress"{n=split($2,a,":");print a[n]}' | sort -u) || return 1
    listeners=$(ss -H -lntp | awk '/"sshd"/{n=split($4,a,":");print a[n]}' | sort -u) || return 1
    [[ -n $configured && $configured == "$listeners" ]]
}
swap_hash() {
    local rows
    rows=$(swapon --show=NAME,SIZE,PRIO --noheadings --raw --bytes) || return
    { if [[ -n $rows ]]; then printf '%s\n' "$rows"; fi; } |
        sort | sha256sum | awk '{print $1}'
}
config_hash() {
    local file metadata link
    for file in /etc/hostname /etc/localtime /etc/passwd /etc/shadow /etc/group /etc/gshadow \
        /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf /etc/sysctl.conf /etc/sysctl.d/*.conf \
        /etc/modprobe.d/*.conf /etc/fail2ban/jail.d/99-next-vps-setup.local \
        "${NV_FOLLOW_FILES[@]}" /etc/fail2ban/jail.d/zz-next-vps-ssh.local \
        /etc/systemd/system/var-lib-nextvpssetup-swapfile.swap /var/lib/nextvpssetup/owner.tsv; do
        [[ -e $file || -L $file ]] || continue
        # Hash the mask itself. Reading /dev/null as a regular file is invalid.
        if [[ $file == /etc/sysctl.d/*.conf && -L $file ]]; then
            link=$(readlink -n -- "$file" && printf '.') || return 1
            if [[ $link == /dev/null. ]]; then
                metadata=$(stat -c '%u:%g:%a' -- "$file") || return 1
                printf 'masked\0%s\0%s\0' "$file" "$metadata" || return 1
                continue
            fi
        fi
        [[ -f $file && -r $file ]] || return 1
        sha256sum --zero -- "$file" || return 1
        metadata=$(stat -c '%u:%g:%a' -- "$file") || return 1
        printf '%s\0' "$metadata" || return 1
        if [[ -L $file ]]; then readlink -- "$file" || return 1; fi
    done | sha256sum | awk '{print $1}'
}
check_follow_if_installed() {
    local path
    path=/var/lib/next-vps-ssh-migration.pending
    if [[ -e $path || -L $path ]]; then
        die '请先用原切换命令完成 SSH 防护核验。'
    fi
    for path in "${NV_FOLLOW_FILES[@]}" /etc/fail2ban/jail.d/zz-next-vps-ssh.local; do
        if [[ -e $path || -L $path ]]; then nv_follow_check; return; fi
    done
    local ports
    plain_file /etc/fail2ban/jail.d/99-next-vps-setup.local &&
        ports=$(/usr/sbin/sshd -T | awk '$1=="listenaddress"{n=split($2,a,":");print a[n]}' | sort -u) &&
        nv_native_check "$ports"
}
snapshot() {
    /usr/sbin/sshd -t
    nv_task_require_ssh_boot /etc/systemd/system /etc/ssh
    systemctl is-active --quiet fail2ban.service || die 'Fail2ban must already be running.'
    ssh_listening && fail2ban-client status sshd >/dev/null || die 'SSH listeners or the SSH jail are not ready.'
    check_follow_if_installed || die 'SSH 监听、Fail2ban 防护端口或封禁记录不一致，未启动内核维护。'
    S[services]=ssh.service,fail2ban.service
    if systemctl is-active --quiet x-ui.service; then S[services]=${S[services]},x-ui.service; fi
    S[ssh_sha]=$(ssh_hash); S[swap_sha]=$(swap_hash); S[config_sha]=$(config_hash)
    S[swappiness]=$(sysctl -n vm.swappiness)
    S[balloon]=$(balloon_mode "$(uname -r)") || die 'Balloon driver is built-in or its kernel configuration is unknown.'
    [[ ! -d $SYS_DIR/module/virtio_balloon ]] || die 'Balloon driver is loaded.'
    if [[ ${S[balloon]} == module ]]; then
        local probe; probe=$(modprobe -n -v virtio_balloon)
        [[ $probe == 'install /bin/false' || $probe == 'install /bin/false '* ]] || die 'Existing balloon load prevention is ineffective.'
    fi
}
verify_preserved() {
    local services unit ready attempt current_config current_ssh current_swap current_swappiness
    current_config=$(config_hash) || die '无法完整读取持久配置，已停止旧内核清理。'
    [[ $current_config == "${S[config_sha]}" ]] || die 'Persistent settings changed; inspect them before deleting old kernels.'
    /usr/sbin/sshd -t
    current_ssh=$(ssh_hash) || die '无法完整读取 SSH 有效配置，已停止旧内核清理。'
    [[ $current_ssh == "${S[ssh_sha]}" ]] || die 'Effective SSH policy changed.'
    current_swap=$(swap_hash) || die '无法读取当前 Swap 状态，已停止旧内核清理。'
    [[ $current_swap == "${S[swap_sha]}" ]] || die 'Swap 的路径、容量或优先级与更新前不一致，请保留日志核对。'
    current_swappiness=$(sysctl -n vm.swappiness) || die '无法读取当前 swappiness，已停止旧内核清理。'
    [[ $current_swappiness == "${S[swappiness]}" ]] || die "swappiness 与更新前不一致：原值 ${S[swappiness]}，当前值 $current_swappiness。"
    IFS=, read -r -a services <<< "${S[services]}"
    for ((attempt=0; attempt<30; attempt++)); do
        ready=yes
        for unit in "${services[@]}"; do systemctl is-active --quiet "$unit" || ready=no; done
        ssh_listening || ready=no
        fail2ban-client status sshd >/dev/null 2>&1 || ready=no
        if [[ $ready == yes ]]; then check_follow_if_installed || ready=no; fi
        [[ $ready != yes ]] || break
        sleep 2
    done
    [[ $ready == yes ]] || die 'A previously active critical service did not recover; no automatic service changes were made.'
    nv_task_require_ssh_boot /etc/systemd/system /etc/ssh
    local mode
    mode=$(balloon_mode "${S[target_abi]}") || die '无法读取目标内核的气球驱动配置。'
    [[ ( $mode == module || $mode == absent ) && ! -d $SYS_DIR/module/virtio_balloon ]] || die 'Balloon protection failed.'
    if [[ $mode == module ]]; then
        local probe; probe=$(modprobe -n -v virtio_balloon)
        [[ $probe == 'install /bin/false' || $probe == 'install /bin/false '* ]] || die 'Balloon module load prevention is ineffective.'
    fi
}
require_boot_files() {
    local abi=$1 stem path
    for stem in vmlinuz initrd.img config; do
        path=$BOOT_DIR/$stem-$abi
        plain_file "$path" && [[ -s $path && -r $path ]] ||
            die "目标内核启动文件缺失、为空或权限异常，请先检查 $path。"
    done
}
verify_installed_target() {
    local parsed pkg abi version audit meta_version dependency target_version
    meta_version=$(dpkg-query -W -f='${Version}' "${S[meta]}") || die 'Cannot read the installed metapackage version.'
    installed "${S[meta]}" && [[ $meta_version == "${S[meta_version]}" ]] || die 'Installed kernel metapackage changed during this task.'
    dependency=$(dpkg-query -W -f='${Depends}' "${S[meta]}") || die 'Cannot read the installed metapackage dependency.'
    parsed=$(parse_dependency "${S[meta]}" "$dependency") || die 'Installed metapackage dependency is unsupported.'
    IFS=$'\t' read -r pkg abi version <<< "$parsed"
    [[ $pkg == "${S[target_pkg]}" && $abi == "${S[target_abi]}" && $version == "${S[target_version]}" ]] || die 'Installed kernel dependency differs from the recorded target.'
    target_version=$(dpkg-query -W -f='${Version}' "$pkg") || die 'Cannot read the target kernel package version.'
    installed "$pkg" && [[ $target_version == "$version" ]] || die 'Target kernel package is not fully installed at the required version.'
    require_boot_files "$abi"
    audit=$(dpkg --audit) || die 'Cannot inspect the dpkg database.'
    [[ -z $audit ]] || die 'dpkg reports incomplete packages.'
    check_kernel_inventory "${S[meta]}" "$pkg" "$version" yes
}
verify_target() {
    local abi=${S[target_abi]}
    boot_ready "${S[boot_before]}" "$(boot_id)" "$abi" "$(uname -r)" || die 'The planned new boot and target kernel have not both been verified.'
    verify_installed_target
    plain_file "$BOOT_DIR/vmlinuz-$abi" && nv_kernel_image_matches "$BOOT_DIR/vmlinuz-$abi" "$(uname -r)" "$(uname -v)" || die 'The running kernel build differs from the target boot image.'
    # A rebooted task keeps its approved target. A newer archive candidate
    # must not invalidate local verification or an interrupted purge.
    if [[ ${S[phase]} != cleanup ]]; then apt_run check; fi
    verify_preserved
    if [[ ${S[phase]} != cleanup ]]; then
        nv_ban_guard "$BASE/sshd.bans" verify kernel - || die '重启后原有封禁未通过核验，停止清理。'
    fi
}

unit_content() {
    cat <<'EOF'
[Unit]
Description=next-vps-kernel-update and verified old-kernel cleanup
Wants=network-online.target
After=network-online.target ssh.service fail2ban.service
ConditionPathExists=/var/lib/next-vps-kernel-update/state.tsv

[Service]
Type=oneshot
ExecStart=/bin/bash /var/lib/next-vps-kernel-update/worker.sh --worker
TimeoutStartSec=infinity
Restart=no
StandardInput=null
StandardOutput=append:/var/lib/next-vps-kernel-update/run.log
StandardError=append:/var/lib/next-vps-kernel-update/run.log
UMask=0077

[Install]
WantedBy=multi-user.target
EOF
}
verify_owned() {
    local f
    safe_dir "$BASE" && [[ $(stat -c %a -- "$BASE") == 700 ]] || die 'Unsafe task directory.'
    plain_file "$BASE/owner" && [[ $(cat "$BASE/owner") == "${S[task_id]}" ]] || die 'Task ownership mismatch.'
    plain_file "$WORKER" && [[ $(sha "$WORKER") == "${S[script_sha]}" ]] || die 'Worker payload changed.'
    for f in "$BASE"/* "$BASE"/.[!.]* "$BASE"/..?*; do
        [[ -e $f || -L $f ]] || continue
        case $f in
            "$WORKER"|"$STATE"|"$LOG"|"$BASE/owner"|"$BASE/sshd.bans") plain_file "$f" || die 'Unsafe task file.' ;;
            "$STATE.next") plain_file "$f" && [[ $(stat -c %a -- "$f") == 600 ]] || die 'Unsafe task state staging file.' ;;
            *) die "Unknown task residual: $f" ;;
        esac
    done
}
bootstrap_temp_cleanup() {
    [[ -n ${BOOTSTRAP_TEMP:-} ]] || return 0
    [[ $BOOTSTRAP_TEMP == "$BASE"/.bootstrap-* && -n ${BOOTSTRAP_TEMP_ID:-} ]] || return 1
    if [[ -e $BOOTSTRAP_TEMP || -L $BOOTSTRAP_TEMP ]]; then
        plain_file "$BOOTSTRAP_TEMP" && [[ $(identity "$BOOTSTRAP_TEMP") == "$BOOTSTRAP_TEMP_ID" ]] || return 1
        rm -- "$BOOTSTRAP_TEMP" || return 1
    fi
    BOOTSTRAP_TEMP=; BOOTSTRAP_TEMP_ID=
}
bootstrap_temp_create() {
    [[ -z ${BOOTSTRAP_TEMP:-} ]] || die 'A bootstrap temporary file is already tracked.'
    BOOTSTRAP_TEMP=$(mktemp "$BASE/.bootstrap-$1.XXXXXX") || return 1
    BOOTSTRAP_TEMP_ID=$(identity "$BOOTSTRAP_TEMP") || return 1
}
write_owner() {
    [[ ! -e $BASE/owner && ! -L $BASE/owner ]] || die 'An owner marker already exists; it was not overwritten.'
    bootstrap_temp_create owner
    if ! printf '%s\n' "${S[task_id]}" > "$BOOTSTRAP_TEMP" || ! chmod 0600 "$BOOTSTRAP_TEMP" || ! sync -f "$BOOTSTRAP_TEMP"; then
        bootstrap_temp_cleanup || true; die 'Cannot prepare the task owner marker.'
    fi
    if ! mv -T -- "$BOOTSTRAP_TEMP" "$BASE/owner"; then bootstrap_temp_cleanup || true; die 'Cannot publish the task owner marker.'; fi
    BOOTSTRAP_TEMP=; BOOTSTRAP_TEMP_ID=
    sync -f "$BASE"
}
copy_worker() {
    local entry=$1
    [[ ! -e $WORKER && ! -L $WORKER ]] || die 'A worker already exists; it was not overwritten.'
    bootstrap_temp_create worker
    if ! cp -- "$entry" "$BOOTSTRAP_TEMP" || ! chmod 0700 "$BOOTSTRAP_TEMP" ||
       [[ $(sha "$BOOTSTRAP_TEMP") != "${S[script_sha]}" || $(sha "$entry") != "${S[script_sha]}" ]] || ! sync -f "$BOOTSTRAP_TEMP"; then
        bootstrap_temp_cleanup || true; die 'Cannot prepare an identical task worker.'
    fi
    if ! mv -T -- "$BOOTSTRAP_TEMP" "$WORKER"; then bootstrap_temp_cleanup || true; die 'Cannot publish the task worker.'; fi
    BOOTSTRAP_TEMP=; BOOTSTRAP_TEMP_ID=
    sync -f "$BASE"
}
bootstrap_pending() {
    [[ ${S[phase]} == install && ${S[result_status]} == running && ${S[reboots]} == 0 &&
       ${S[target_pkg]} == - && ${S[target_abi]} == - && ${S[target_version]} == - && ${S[meta_version]} == - ]]
}
write_unit() {
    local tmp bytes
    [[ ! -e $UNIT_FILE && ! -L $UNIT_FILE ]] || die 'A maintenance service already exists.'
    safe_dir "${UNIT_FILE%/*}" || die 'Unsafe maintenance service directory.'
    tmp=${UNIT_FILE%/*}/.next-vps-kernel-update.${S[task_id]}.pending
    if [[ -e $tmp || -L $tmp ]]; then
        plain_file "$tmp" && bytes=$(stat -c %s -- "$tmp") && [[ $bytes =~ ^[0-9]{1,5}$ ]] &&
            cmp -s -n "$bytes" -- "$tmp" <(unit_content) ||
            die '已有内核维护服务暂存文件无法确认归属，已保留现场。'
    else
        (umask 077; set -o noclobber; : > "$tmp") || die 'Cannot create the maintenance service staging file.'
    fi
    if ! unit_content > "$tmp" || ! chmod 0644 "$tmp" || ! sync -f "$tmp"; then
        die 'Cannot prepare maintenance service; the task-owned staging file was retained.'
    fi
    mv -T --no-copy --update=none-fail -- "$tmp" "$UNIT_FILE" || die 'Cannot publish maintenance service without overwriting its destination.'
    sync -f "${UNIT_FILE%/*}"
}
launch() {
    trap 'on_error "$?"' ERR
    trap 'code=$?; if ((code!=0)); then on_error "$code"; fi' EXIT
    trap 'on_error 143' TERM; trap 'on_error 129' HUP; trap 'on_error 130' INT
    plain_file "$UNIT_FILE" && cmp -s "$UNIT_FILE" <(unit_content) || die 'Maintenance service identity mismatch.'
    systemctl daemon-reload
    nv_task_require_unit_definition "$UNIT" "$UNIT_FILE"
    systemctl enable "$UNIT"; systemctl reset-failed "$UNIT"
    save_to "$RESULT"
    systemctl start --no-block "$UNIT"
    flock -u 9; exec 9<&-
    trap - ERR EXIT TERM HUP INT
    nv_ui_launch "next-vps-setup $VERSION · 内核维护" '3–10' "$RESULT" "$LOG"
}
install_target() {
    local plan
    strict_update
    target_from_index; save_state
    plan=$(apt_run -s --no-remove --no-install-recommends install "${S[meta]}=${S[meta_version]}")
    printf '%s\n' "$plan"; validate_install_plan "$plan" || die 'The install simulation would remove packages.'
    check_kernel_inventory "${S[meta]}" "${S[target_pkg]}" "${S[target_version]}"
    apt_run -y --no-remove --no-install-recommends install "${S[meta]}=${S[meta_version]}"
    verify_installed_target
    apt_run check
    balloon_mode "${S[target_abi]}" >/dev/null || die 'Target kernel has built-in/unknown balloon support; old kernels were not deleted.'
    local current_config
    current_config=$(config_hash) || die '无法完整读取持久配置，已停止自动重启。'
    [[ $current_config == "${S[config_sha]}" ]] || die 'Persistent configuration changed during installation; inspect before rebooting.'
    S[phase]=reboot; save_state
}
purge_old() {
    local inv old plan pkg version current_inventory candidates approved approved_plan
    verify_target
    inv=$(inventory) || die 'Cannot read the kernel inventory for purge.'
    candidates=$(select_old "${S[meta]}" "${S[target_pkg]}" "${S[target_version]}" "$inv" yes) || die 'Unknown, mixed, equal-version or newer kernel found; no purge was started.'
    approved_plan=${S[purge_plan]}
    if [[ -n $candidates ]]; then
        if [[ $approved_plan == - ]]; then approved_plan=${candidates//$'\n'/,}; fi
        approved=$(purge_plan_remaining "$candidates" "$approved_plan") || die 'The remaining old packages differ from the original purge plan.'
        local -a selectors=()
        old=
        while IFS=$'\t' read -r pkg version; do
            selectors+=("?exact-name($pkg)")
            old+=${old:+$'\n'}$pkg
        done <<< "$approved"
        plan=$(apt_run -s purge "${selectors[@]}")
        printf '%s\n' "$plan"
        validate_purge_plan "$plan" "$old" || die 'Purge simulation includes operations outside the exact old-kernel list.'
        verify_target
        current_inventory=$(inventory) || die 'Cannot re-read the kernel package inventory after simulation.'
        [[ $current_inventory == "$inv" ]] || die 'Kernel package inventory changed after simulation.'
        # The plan and its hash are one durable state update. Retrying after
        # partial removal keeps the original plan and only targets survivors.
        if [[ ${S[purge_plan]} == - ]]; then
            S[purge_plan]=$approved_plan
            S[purge_sha]=$(purge_plan_digest "$approved_plan") || die 'Cannot hash the approved purge plan.'
            save_state
        fi
        # APT owns its transaction locks. Its hooks maintain initramfs and GRUB.
        apt_run -o "DPkg::Pre-Install-Pkgs::=$WORKER --apt-guard" \
            -o "DPkg::Tools::Options::$WORKER::Version=2" -o "DPkg::Tools::Options::$WORKER::InfoFD=0" \
            -y purge "${selectors[@]}"
    fi
    verify_target
    inv=$(inventory) || die 'Cannot read the final kernel inventory.'
    old=$(select_old "${S[meta]}" "${S[target_pkg]}" "${S[target_version]}" "$inv") || die 'Final kernel inventory is unsupported.'
    [[ -z $old ]] || die 'Old installed kernel packages remain.'
    if [[ $approved_plan != - ]]; then
        purge_plan_remaining '' "$approved_plan" || die 'The recorded purge plan is invalid.'
        S[removed]=$(purge_plan_names "$approved_plan") || die 'Cannot read the approved old package names.'
    fi
    S[verified_boot]=$(boot_id); S[verified_at]=$(date +%s)
    S[phase]=cleanup; S[result_status]=cleanup_pending; save_state; save_to "$RESULT"
}
cleanup() {
    local inv remaining
    [[ ${S[result_status]} == cleanup_pending ]] || die 'No verified cleanup receipt.'
    verify_target; verify_owned
    inv=$(inventory) || die 'Cannot read the kernel inventory for cleanup.'
    remaining=$(select_old "${S[meta]}" "${S[target_pkg]}" "${S[target_version]}" "$inv") || die 'Cleanup inventory is unsupported.'
    [[ -z $remaining ]] || die 'Old kernels appeared after verification; cleanup was stopped.'
    save_to "$RESULT"
    # The hook is staged now but cannot display success until RESULT is final.
    publish_login_notice success
    if [[ -e $UNIT_FILE || -L $UNIT_FILE ]]; then
        plain_file "$UNIT_FILE" && cmp -s "$UNIT_FILE" <(unit_content) || die 'Maintenance unit changed; not deleting it.'
        # A reload after unlink would drop the running oneshot's infinite
        # startup timeout; keep its in-memory definition until it exits.
        systemctl --no-reload disable "$UNIT"; rm -- "$UNIT_FILE"; sync -f "${UNIT_FILE%/*}"
    fi
    if [[ -e ${S[entry]} || -L ${S[entry]} ]]; then
        safe_entry "${S[entry]}" && [[ $(identity "${S[entry]}") == "${S[entry_id]}" && $(sha "${S[entry]}") == "${S[script_sha]}" ]] || die 'Entry changed; it was not deleted.'
        rm -- "${S[entry]}"
        sync -f "${S[entry]%/*}"
    fi
    verify_owned
    official_apt_cleanup
    [[ ! -e $STATE.next ]] || rm -- "$STATE.next"
    [[ ! -e $BASE/sshd.bans ]] || rm -- "$BASE/sshd.bans"
    rm -- "$STATE" "$BASE/owner" "$WORKER"
    [[ ! -e $LOG ]] || rm -- "$LOG"
    rmdir -- "$BASE"
    S[phase]='done'; S[result_status]=complete; S[failed]=no; save_to "$RESULT"
    nv_ui_heading '内核维护已完成 · 新内核启动核验通过'
    note "当前内核：${S[target_abi]}；已清理旧内核；结果：$RESULT"
}
on_error() {
    local code=${1:-1}
    trap - ERR EXIT TERM HUP INT
    # Only the parent owns the durable receipt and the login notification.
    (( BASH_SUBSHELL == 0 )) || exit "$code"
    if [[ $REBOOTING == yes && $code == 143 ]]; then exit 0; fi
    (( code!=0 )) || code=1
    bootstrap_temp_cleanup || printf '%s\n' 'Bootstrap temporary file identity changed; it was retained for inspection.' >&2
    # Before the owner is published, only remove our own still-empty directory.
    # A killed process or an unknown residual is never adopted on a later run.
    if [[ -n ${BOOTSTRAP_BASE_ID:-} && -d $BASE && ! -L $BASE &&
          $(identity "$BASE") == "$BOOTSTRAP_BASE_ID" && ! -e $BASE/owner && ! -L $BASE/owner ]]; then
        rmdir -- "$BASE" 2>/dev/null || true
    fi
    nv_ui_heading '内核维护未完成 · 已停止自动执行' >&2
    printf '出错阶段：%s\n查看原因：tail -n 100 %s\n修复后恢复：bash %s --resume\n' "$(nv_ui_stage_name "${S[phase]:-unknown}")" "$LOG" "${S[entry]:-/root/next-vps-kernel-update.sh}" >&2
    if [[ -n ${S[phase]:-} ]]; then
        if [[ ${S[result_status]:-} == complete ]]; then S[phase]=cleanup; S[result_status]=cleanup_pending; fi
        S[failed]=yes
        if [[ -e $STATE ]] && safe_dir "$BASE" && [[ $(stat -c %a -- "$BASE") == 700 ]] &&
           plain_file "$BASE/owner" && [[ $(cat "$BASE/owner") == "${S[task_id]}" ]] && plain_file "$STATE"; then
            save_state || true
        fi
        if save_to "$RESULT"; then
            publish_login_notice failure || printf '%s\n' '提醒：首次登录通知未能保存，请查看维护结果文件。' >&2
        fi
    fi
    exit "$code"
}
worker() {
    local current_boot
    [[ $0 == "$WORKER" ]] || die 'Invalid worker path.'
    load_state "$STATE" || die 'Invalid task state.'
    [[ ${S[machine_id]} == "$(cat /etc/machine-id)" && ${S[failed]} == no ]] || die 'Wrong machine or a failed task requires explicit --resume.'
    trap 'on_error "$?"' ERR
    trap 'code=$?; if ((code!=0)); then on_error "$code"; fi' EXIT
    trap 'on_error 143' TERM; trap 'on_error 129' HUP; trap 'on_error 130' INT
    check_os; verify_owned
    plain_file "$UNIT_FILE" && cmp -s "$UNIT_FILE" <(unit_content) || die '后台内核维护服务文件与本任务不一致。'
    nv_task_require_unit_definition "$UNIT" "$UNIT_FILE"
    while :; do
        nv_ui_progress "${S[phase]}"
        case ${S[phase]} in
            install) install_target ;;
            reboot)
                # Do not call the stage in a conditional: that disables errexit inside it.
                current_boot=$(boot_id) || die 'Cannot read the current boot ID.'
                if [[ ${S[reboots]} == 0 || ( ${S[boot_before]} == "$current_boot" && ${S[reboot_retry]} == yes ) ]]; then
                    verify_installed_target; verify_preserved
                    nv_ban_guard "$BASE/sshd.bans" save kernel -
                    S[boot_before]=$current_boot; S[reboots]=1; S[reboot_retry]=no; save_state
                    nv_ui_heading '即将自动重启 · 旧内核暂时保留'
                    note '新内核启动核验通过后才会清理旧版本。请稍后使用原 SSH 账号和端口手动重连。'
                    sync; REBOOTING=yes; systemctl reboot
                    return 0
                fi
                [[ $current_boot != "${S[boot_before]}" ]] || die 'Reboot has not occurred. Inspect the task and use the original script with --resume to retry the pending reboot.'
                S[phase]=verify; S[reboot_retry]=no; save_state ;;
            verify) verify_target; note "Running kernel build: $(uname -v)"; S[phase]=purge; save_state ;;
            purge) purge_old ;;
            cleanup) cleanup; return 0 ;;
            done) return 0 ;;
            *) die 'Unknown task phase.' ;;
        esac
    done
}
print_status() {
    nv_ui_heading "next-vps-setup $VERSION · 内核维护状态"
    printf '当前阶段：%s\n目标内核：%s\n软件包版本：%s\n已请求重启：%s 次\n' "$(nv_ui_stage_name "${S[phase]}")" "${S[target_abi]}" "${S[target_version]}" "${S[reboots]}"
    if [[ ${S[failed]} == yes ]]; then
        printf '结果：任务未完成，已停止。请先查看日志：\n  tail -n 100 %s\n' "$LOG"
    elif [[ ${S[result_status]} == complete ]]; then
        printf '%s\n' '结果：新内核启动核验和旧内核清理均已完成。'
    elif nv_task_show_unit_failure "$UNIT"; then :
    elif [[ ${S[result_status]} == cleanup_pending ]]; then
        printf '%s\n' '结果：内核核验通过，任务文件尚未清理完成。请使用同一版本 --resume。'
    else printf '%s\n' '结果：尚未完成。后台可能仍在执行，请查看日志。'; fi
}
print_previous_status() {
    local version meta abi
    previous_complete &&
        version=$(receipt_field "$RESULT" version) && [[ $version =~ ^(1\.(1(\.1)?|[2-5])|2\.[0123])$ ]] &&
        meta=$(receipt_field "$RESULT" meta) && abi=$(receipt_field "$RESULT" target_abi) &&
        abi_ok "$meta" "$abi" || return 1
    printf '旧版内核维护回执（%s）\n结果：已完成。\n当时核验的内核：%s\n' "$version" "$abi"
}
check_new_task_paths() {
    local apt_root
    apt_root=$(official_apt_root)
    [[ ! -e $BASE && ! -L $BASE && ! -e $UNIT_FILE && ! -L $UNIT_FILE ]] || die 'Task paths already exist; nothing was overwritten.'
    [[ ! -e $apt_root && ! -L $apt_root ]] || die 'An existing private APT directory requires inspection; it was not changed.'
    [[ ! -L $RESULT ]] || die 'Result path is a symlink.'
    if [[ -e $RESULT ]]; then previous_complete || die 'An incomplete, invalid or foreign result requires inspection.'; fi
}
prepare() {
    local entry=$1 meta=$2
    safe_entry "$entry" || die 'Use an absolute, root-owned regular file under /root.'
    check_new_task_paths
    S=([format]=2 [version]="$VERSION" [task_id]="$(cat "$PROC_DIR/sys/kernel/random/uuid")" [machine_id]="$(cat /etc/machine-id)"
       [phase]=install [failed]=no [result_status]=running [meta]="$meta" [meta_version]=- [target_pkg]=- [target_abi]=- [target_version]=-
       [boot_before]="$(boot_id)" [verified_boot]=- [reboots]=0 [reboot_retry]=no [entry]="$entry" [entry_id]="$(identity "$entry")" [script_sha]="$(sha "$entry")"
       [config_sha]=- [ssh_sha]=- [swap_sha]=- [swappiness]=0 [services]='ssh.service,fail2ban.service' [balloon]=absent [removed]=- [verified_at]=0 [purge_sha]=- [purge_plan]=-)
    snapshot
    # Replace an earlier completed receipt before launching the new task, so
    # even a failed worker copy cannot leave the earlier success as this result.
    trap 'on_error "$?"' ERR
    trap 'code=$?; if ((code!=0)); then on_error "$code"; fi' EXIT
    trap 'on_error 143' TERM; trap 'on_error 129' HUP; trap 'on_error 130' INT
    save_to "$RESULT"
    mkdir -m 0700 -- "$BASE"; BOOTSTRAP_BASE_ID=$(identity "$BASE")
    write_owner
    save_state
    copy_worker "$entry"
    verify_owned
    write_unit; launch
}
resume_task() {
    local entry=$1 recovery=no f bootstrap=no current_boot
    if [[ -e $STATE ]]; then
        load_state "$STATE" || die 'Invalid existing state.'
        if [[ ${S[phase]} == cleanup && ${S[result_status]} == cleanup_pending ]]; then recovery=yes; fi
    else
        load_state "$RESULT" || die 'No recoverable task.'
        if [[ ${S[result_status]} == cleanup_pending ]]; then recovery=yes
        elif bootstrap_pending; then bootstrap=yes
        else die 'No recoverable task.'; fi
    fi
    [[ ${S[machine_id]} == "$(cat /etc/machine-id)" ]] || die 'Task belongs to another machine.'
    safe_entry "$entry" && [[ $entry == "${S[entry]}" && $(sha "$entry") == "${S[script_sha]}" ]] || die 'Resume requires the same payload at its original /root path.'
    trap 'on_error "$?"' ERR
    trap 'code=$?; if ((code!=0)); then on_error "$code"; fi' EXIT
    trap 'on_error 143' TERM; trap 'on_error 129' HUP; trap 'on_error 130' INT
    if bootstrap_pending; then bootstrap=yes; fi
    if [[ $bootstrap == yes ]]; then
        if [[ ! -e $BASE && ! -L $BASE ]]; then
            [[ ! -e $UNIT_FILE && ! -L $UNIT_FILE ]] || die 'A service without its bootstrap directory requires inspection.'
            mkdir -m 0700 -- "$BASE"; BOOTSTRAP_BASE_ID=$(identity "$BASE")
            write_owner
        fi
        safe_dir "$BASE" && [[ $(stat -c %a -- "$BASE") == 700 ]] || die 'Unsafe bootstrap recovery directory.'
        plain_file "$BASE/owner" && [[ $(cat "$BASE/owner") == "${S[task_id]}" ]] || die 'Unowned or foreign bootstrap data was not adopted.'
        for f in "$BASE"/* "$BASE"/.[!.]* "$BASE"/..?*; do
            [[ -e $f || -L $f ]] || continue
            case $f in
                "$WORKER"|"$STATE"|"$LOG"|"$BASE/owner") plain_file "$f" || die 'Unsafe bootstrap recovery file.' ;;
                "$STATE.next") plain_file "$f" && [[ $(stat -c %a -- "$f") == 600 ]] || die 'Unsafe task state staging file.' ;;
                *) die 'Unknown bootstrap residual; it was not changed.' ;;
            esac
        done
        if [[ -e $WORKER || -L $WORKER ]]; then
            plain_file "$WORKER" && [[ $(sha "$WORKER") == "${S[script_sha]}" ]] || die 'Bootstrap worker changed; it was not overwritten.'
        else save_state; copy_worker "$entry"; fi
    elif [[ $recovery == yes ]]; then
        if [[ ! -e $BASE && ! -L $BASE ]]; then mkdir -m 0700 -- "$BASE"; fi
        safe_dir "$BASE" || die 'Unsafe recovery directory.'
        for f in "$BASE"/* "$BASE"/.[!.]* "$BASE"/..?*; do
            [[ -e $f || -L $f ]] || continue
            case $f in
                "$WORKER"|"$STATE"|"$LOG"|"$BASE/owner"|"$BASE/sshd.bans") plain_file "$f" || die 'Unsafe recovery file.' ;;
                "$STATE.next") plain_file "$f" && [[ $(stat -c %a -- "$f") == 600 ]] || die 'Unsafe task state staging file.' ;;
                *) die 'Unknown recovery residual.' ;;
            esac
        done
        if [[ -e $BASE/owner ]]; then [[ $(cat "$BASE/owner") == "${S[task_id]}" ]] || die 'Recovery owner differs.'; fi
        if [[ -e $WORKER ]]; then [[ $(sha "$WORKER") == "${S[script_sha]}" ]] || die 'Recovery worker differs.'; fi
        [[ -e $BASE/owner ]] || write_owner
        [[ -e $WORKER ]] || copy_worker "$entry"
        S[entry_id]=$(identity "$entry")
    fi
    verify_owned
    # Re-upload after interrupted cleanup has a new inode; only explicit resume
    # with the recorded path and identical payload may adopt that new inode.
    S[entry_id]=$(identity "$entry")
    if [[ ${S[phase]} == reboot && ${S[reboots]} == 1 ]]; then
        current_boot=$(boot_id) || die 'Cannot read the current boot ID.'
        S[reboot_retry]=no
        if [[ $current_boot == "${S[boot_before]}" ]]; then S[reboot_retry]=yes; fi
    fi
    S[failed]=no; save_state; save_to "$RESULT"
    [[ -e $UNIT_FILE || -L $UNIT_FILE ]] || write_unit
    launch
}
main() {
    if [[ -z ${BASH_VERSION:-} ]]; then printf '%s\n' 'Run with bash.' >&2; exit 2; fi
    set -Eeuo pipefail
    export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C SYSTEMD_PAGER=cat SYSTEMD_COLORS=0
    unset APT_CONFIG UCF_FORCE_CONFFNEW UCF_FORCE_CONFFMISS
    umask 077
    local mode=${1:-start} entry meta
    (( $#<=1 )) || die 'Use no argument, --check, --status, --resume or --help.'
    case $mode in
        --help) printf '%s\n' "next-vps-kernel-update $VERSION" 'bash /root/next-vps-kernel-update.sh [--check|--status|--resume]' '自动重启一次；新启动核验后删除旧内核，仅保留目标内核和元包。'; return ;;
        start|--check|--status|--resume|--worker|--apt-guard) ;;
        *) die 'Unknown argument.' ;;
    esac
    [[ $(id -u) == 0 ]] || die 'Run as root.'
    if [[ $mode == --apt-guard ]]; then apt_guard; return; fi
    if [[ $mode == --status ]]; then
        if [[ -e $STATE || -L $STATE ]]; then load_state "$STATE" || die 'Invalid task state.'
        elif ! load_state "$RESULT"; then
            print_previous_status || die 'No valid task or result.'
            return
        fi
        [[ ${S[machine_id]} == "$(cat /etc/machine-id)" ]] || die 'Wrong machine.'
        print_status; return
    fi
    if [[ $mode != --worker ]]; then check_os; fi
    safe_dir /var/lib || die 'Unsafe /var/lib.'
    nv_task_lock "$mode"
    if [[ $mode == --worker ]]; then worker; return; fi
    if [[ $mode == --resume && -e $UNIT_FILE ]]; then nv_task_check_resume "$UNIT"; fi
    [[ $0 == /* && ! -L $0 && -f $0 ]] || die 'Use an absolute regular file path, not a symlink or stdin.'
    entry=$(readlink -e -- "$0") || die 'Save the script as a real local file.'
    safe_entry "$entry" || die 'Run an absolute root-owned /root copy.'
    if [[ $mode == --resume ]]; then resume_task "$entry"; return; fi
    if [[ -e $STATE || -L $STATE ]]; then
        load_state "$STATE" || die 'Invalid existing state.'
        [[ ${S[machine_id]} == "$(cat /etc/machine-id)" ]] || die 'Existing task belongs to another machine.'
        print_status
        if [[ $mode == --check ]]; then return 1; fi
        return 0
    fi
    check_sources; meta=$(choose_meta); check_space
    if [[ $mode == --check ]]; then
        check_new_task_paths
        S[meta]=$meta; snapshot
        printf 'CHECK_OK: meta=%s. 本机条件已通过；正式执行时将使用隔离的 Debian 官方索引确定目标。\n' "$meta"
        return
    fi
    nv_ui_heading "next-vps-setup $VERSION · 官方内核维护"
    printf '%s\n\n' '将更新原系列官方内核，自动重启一次，核验后删除全部旧内核。' '清理后没有旧内核可回退。请先备份，并确认能使用商家控制台。' '现有 SSH、交换空间和业务配置保持不变。'
    prepare "$entry" "$meta"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
