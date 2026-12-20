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
