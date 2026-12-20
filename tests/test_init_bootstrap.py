"""Rootless initialization bootstrap fault tests; delivery main is never run.

Only function definitions are copied into an isolated fixture. System-changing
commands are denied; initialize_task receives a real PTY and controlled input.
Every writable path belongs to TemporaryDirectory, never /root or /var/lib.
"""

from __future__ import annotations

import os
from pathlib import Path
import pty
import shutil
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "next-vps-setup.sh"
TASK = "11111111-1111-4111-8111-111111111111"
BOOT = "22222222-2222-4222-8222-222222222222"


@unittest.skipUnless(os.name == "posix" and shutil.which("bash"), "requires Linux/WSL Bash")
class InitBootstrapTests(unittest.TestCase):
    def setUp(self) -> None:
        if os.geteuid() == 0:
            self.skipTest("rootless temporary-directory tests only")
        self.tmp = tempfile.TemporaryDirectory(prefix="next-init-bootstrap-", dir="/tmp")
        self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.danger_log = self.root / "forbidden.log"
        self.calls = self.root / "calls.log"
        self.task = self.root / "task"
        self.state = self.task / "state.tsv"
        self.result = self.root / "result.tsv"
        self.entry = self.root / "uploaded.sh"
        self.entry.write_text("#!/bin/bash\n# identical isolated payload\n")
        self.library = self.root / "init-functions.sh"
        source = SCRIPT.read_text(encoding="utf-8")
        start = source.index("\ndie() {") + 1
        stop = source.rindex('\nmain "$@"')
        self.library.write_text(source[start:stop], encoding="utf-8")
        for name in (
            "apt", "apt-get", "apt-cache", "dpkg", "dpkg-query", "systemctl",
            "systemd-run", "reboot", "shutdown", "poweroff", "update-initramfs",
            "update-grub", "grub-install", "modprobe", "swapon", "swapoff",
            "sysctl", "mount", "umount", "hostnamectl", "timedatectl",
            "fail2ban-client", "install",
        ):
            path = self.bin / name
            path.write_text('#!/bin/bash\nprintf "%s\\n" "$0 $*" >> "$DANGER_LOG"\nexit 97\n')
            path.chmod(0o700)

    def tearDown(self) -> None:
        if self.danger_log.exists():
            self.fail("a forbidden host command was attempted:\n" + self.danger_log.read_text())

    def run_shell(self, body: str, *, terminal: bool = False, check: bool = True) -> subprocess.CompletedProcess[str]:
        bootstrap = r'''
set -Eeuo pipefail
source "$INIT_LIBRARY"
declare -A S=()
BASE=$FIXTURE_ROOT/task
STATE_FILE=$BASE/state.tsv
WORKER=$BASE/worker.sh
RESULT=$FIXTURE_ROOT/result.tsv
UNIT_FILE=$FIXTURE_ROOT/unit.service
UNIT=fixture-init.service
JAIL=$FIXTURE_ROOT/jail.local
BALLOON_CONF=$FIXTURE_ROOT/balloon.conf
KIB_PER_GIB=1048576
BYTES_PER_GIB=1073741824
SWAP_TOLERANCE_KIB=65536
SWAP_RESERVE_KIB=$KIB_PER_GIB
SWAP_PREPARE_KIB=16384
VERSION=fixture
IN_REBOOT=no
BOOTSTRAP_BASE_ID= BOOTSTRAP_TEMP= BOOTSTRAP_TEMP_ID=
stat() {
    if [[ ${1:-} == -c && ${2:-} == %u && ${!#} == "$FIXTURE_ROOT"* ]]; then printf '0\n'
    else command stat "$@"; fi
}
cat() {
    case ${1:-} in
        /etc/machine-id) printf 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n' ;;
        /proc/sys/kernel/random/uuid) printf '11111111-1111-4111-8111-111111111111\n' ;;
        *) /bin/cat "$@" ;;
    esac
}
uname() { [[ ${1:-} == -r ]] || return 94; printf '6.12.113+deb13-cloud-amd64\n'; }
safe_entry_path() { [[ $1 == /root/next-vps-setup.sh ]]; }
safe_state_parent() { [[ $1 == "$FIXTURE_ROOT" || $1 == "$FIXTURE_ROOT"/* ]]; }
file_sha() {
    if [[ $1 == /root/next-vps-setup.sh ]]; then sha256sum -- "$FIXTURE_ROOT/uploaded.sh" | awk '{print $1}'
    else sha256sum -- "$1" | awk '{print $1}'; fi
}
file_identity() {
    if [[ $1 == /root/next-vps-setup.sh ]]; then stat -c '%d:%i' -- "$FIXTURE_ROOT/uploaded.sh"
    else stat -c '%d:%i' -- "$1"; fi
}
mv() {
    if [[ $# == 6 && $1 == -T && $2 == --no-copy && $3 == --update=none-fail && $4 == -- ]]; then
        [[ $5 == "$FIXTURE_ROOT"/* && $6 == "$FIXTURE_ROOT"/* && ! -e $6 && ! -L $6 ]] || return 96
        command mv -T -- "$5" "$6"
    else command mv "$@"; fi
}
cp() {
    [[ $# == 3 && $1 == -- && $2 == /root/next-vps-setup.sh && $3 == "$BASE"/.bootstrap-worker.* ]] || return 95
    [[ -f $STATE_FILE && $(awk -F '\t' '$1=="task_id"{print $2}' "$STATE_FILE") == "${S[task_id]}" ]] || return 96
    /bin/cp -- "$FIXTURE_ROOT/uploaded.sh" "$3"
}
fresh_fail2ban_preflight() { :; }
cloud-init() { [[ $1 == status ]] || return 1; printf 'status: disabled\n'; }
if [[ -z $TEST_REAL_SSH_PARSER ]]; then check_ssh() { [[ $1 == 56789 ]]; }; fi
check_sources() { :; }
check_resources() { :; }
installed() { [[ $1 == linux-image-6.12.113+deb13-cloud-amd64 ]]; }
dpkg-query() { printf 'Debian Kernel Team <debian-kernel@lists.debian.org>\n'; }
memtotal() { printf '2097152\n'; }
swap_plan() { printf 'disk\n'; }
detect_ntp() { printf 'systemd-timesyncd.service\n'; }
boot_id() { printf '22222222-2222-4222-8222-222222222222\n'; }
ssh_policy_sha() { printf '%064d\n' 0; }
nv_ui_heading() { :; }
nv_ui_stopped() { printf 'STOP: %s\n' "$*" >&2; }
nv_ui_stage_name() { printf '%s' "$1"; }
publish_login_notice() { printf 'notice:%s\n' "$1" >> "$CALLS"; }
launch_worker() {
    [[ -f $STATE_FILE && -f $WORKER && -f $BASE/owner ]]
    [[ $(awk -F '\t' '$1=="failed"{print $2}' "$RESULT") == no ]]
    [[ $(awk -F '\t' '$1=="result_status"{print $2}' "$RESULT") == running ]]
    printf 'LAUNCH\n' >> "$CALLS"
}
'''
        env = os.environ.copy()
        env.update({
            "INIT_LIBRARY": str(self.library), "FIXTURE_ROOT": str(self.root),
            "TEST_REAL_SSH_PARSER": "yes" if getattr(self, "real_parser", False) else "",
            "DANGER_LOG": str(self.danger_log), "CALLS": str(self.calls),
            "LC_ALL": "C", "PATH": f"{self.bin}:/usr/bin:/bin",
        })
        args = ["bash", "-c", bootstrap + "\n" + body]
        if terminal:
            master, slave = pty.openpty()
            try:
                proc = subprocess.Popen(args, stdin=slave, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, cwd=self.root, text=True)
                os.close(slave)
                slave = -1
                os.write(master, b"fixture-vps\n56789\n")
                stdout, stderr = proc.communicate(timeout=20)
                result = subprocess.CompletedProcess(args, proc.returncode, stdout, stderr)
            finally:
                if slave >= 0:
                    os.close(slave)
                os.close(master)
        else:
            result = subprocess.run(args, env=env, cwd=self.root, text=True, capture_output=True, timeout=20)
        if check:
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result

    def read_state(self, path: Path) -> dict[str, str]:
        return dict(line.split("\t", 1) for line in path.read_text().splitlines())

    def initialize(self, injection: str = "", *, check: bool = True) -> subprocess.CompletedProcess[str]:
        return self.run_shell(injection + "\ninitialize_task /root/next-vps-setup.sh\n", terminal=True, check=check)

    def resume(self, *, check: bool = True) -> subprocess.CompletedProcess[str]:
        return self.run_shell(r'''
if [[ -f $STATE_FILE ]]; then parse_state "$STATE_FILE"; else parse_state "$RESULT"; fi
prepare_bootstrap_recovery /root/next-vps-setup.sh
''', check=check)

    def test_interactive_bootstrap_publishes_verified_worker_and_pending_receipt(self) -> None:
        self.initialize()
        self.assertEqual((self.task / "worker.sh").read_bytes(), self.entry.read_bytes())
        self.assertEqual((self.task / "worker.sh").stat().st_mode & 0o777, 0o700)
        self.assertEqual((self.task / "owner").read_text(), TASK + "\n")
        self.assertEqual(self.read_state(self.state), self.read_state(self.result))
        self.assertEqual(self.read_state(self.result)["phase"], "swap")
        self.assertEqual(self.read_state(self.result)["swap_bytes"], "2147483648")
        self.assertEqual(self.calls.read_text(), "LAUNCH\n")

    def test_headless_check_previews_the_same_plan_without_preparing_any_task(self) -> None:
        sample = r'''
configured_ssh_port() { printf '56789\n'; }
memtotal() { printf '2107568\n'; }
swap_plan() { [[ $1 == 2107568 && $2 == 2147483648 ]] || return 72; printf 'disk\n'; }
'''
        before = set(self.root.iterdir())
        review = self.run_shell(sample + "\ninitialize_task /root/next-vps-setup.sh --check")
        self.assertIn("CHECK_OK", review.stdout)
        self.assertIn("计划创建 2 GiB", review.stdout)
        self.assertEqual(set(self.root.iterdir()), before)
        self.initialize(sample)
        self.assertEqual(self.read_state(self.state)["format"], "6")
        self.assertEqual(self.read_state(self.state)["ssh_protection"], "native")
        self.assertEqual(self.read_state(self.state)["mem_kib"], "2107568")
        self.assertEqual(self.read_state(self.state)["swap_bytes"], "2147483648")

    def test_reject_conflicting_or_duplicated_modes_before_start(self):
        for args in ("--with-ssh-follow --resume", "--with-ssh-follow --with-ssh-follow",
                     "--check --enable-ssh-follow", "--disable-ssh-follow --enable-ssh-follow",
                     "--status --with-ssh-follow", "--enable-ssh-follow --with-ssh-follow"):
            with self.subTest(args=args):
                out = self.run_shell("main " + args, check=False)
                self.assertNotEqual(out.returncode, 0)
                self.assertNotIn("Root is required", out.stderr)
                self.assertFalse(self.result.exists())

    def test_follow_mode_saved_and_strictly_validated(self):
        self.run_shell("initialize_task /root/next-vps-setup.sh start follow", terminal=True)
        self.assertEqual(self.read_state(self.state)["ssh_protection"], "follow")
        self.run_shell('parse_state "$STATE_FILE"; [[ ${S[ssh_protection]} == follow ]]')
        original = self.state.read_text()
        for replacement in ("", "auto", "native extra"):
            self.state.write_text(original.replace("ssh_protection\tfollow", "ssh_protection\t" + replacement))
            self.assertNotEqual(self.run_shell('parse_state "$STATE_FILE"', check=False).returncode, 0)

    def test_check_rejects_partial_reads_without_creating_a_task(self) -> None:
        for cmd in ("configured_ssh_port() { echo 56789; return 9; }",
                    "swap_plan() { echo disk; return 61; }", "memtotal() { echo 2107568; return 65; }",
                    "detect_ntp() { echo -; return 1; }"):
            with self.subTest(cmd=cmd):
                out = self.run_shell("configured_ssh_port() { echo 56789; }\n" + cmd +
                                     "\ninitialize_task /root/next-vps-setup.sh --check", check=False)
                self.assertNotEqual(out.returncode, 0)
                self.assertNotIn("CHECK_OK", out.stdout)
                self.assertFalse(self.task.exists())
                self.assertFalse(self.result.exists())

    def test_20_rounding_is_read_only_and_only_for_completed_receipts(self) -> None:
        self.initialize()
        self.run_shell(r'''
parse_state "$STATE_FILE"
S[mem_kib]=2107568; S[format]=4; S[swap_bytes]=3221225472
serialize_state > "$RESULT"
if parse_state "$RESULT"; then exit 91; fi
S[phase]=done; S[result_status]=complete; S[ntp_status]=unsynchronized
S[target_kernel]=6.12.113+deb13-cloud-amd64; S[reboot_count]=1; S[balloon]=module
S[verified_boot]=33333333-3333-4333-8333-333333333333
S[verified_at]=1790000000; S[config_hashes]=$(printf '%064d' 0)
S[swap_status]=verified; S[swap_uuid]=aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa
S[swap_identity]=44444444-4444-4444-8444-444444444444:37
S[packages]=curl=8.14.1-2,
serialize_state > "$RESULT"
parse_state "$RESULT"
[[ $(swap_summary) == *"3 GiB"* ]]
S[format]=5
if validate_state; then exit 92; fi
S[swap_bytes]=2147483648
validate_state
S[format]=4
if validate_state; then exit 93; fi
''')

    def test_resume_uses_original_memtotal_when_live_reading_changes_bucket(self) -> None:
        self.initialize("memtotal() { printf '2162688\n'; }")
        self.run_shell(r'''
parse_state "$STATE_FILE"
memtotal() { printf '2162692\n'; }
swap_plan() { [[ $1 == 2162688 && $2 == 2147483648 ]] || return 90; printf 'skip-space\n'; }
phase_swap
parse_state "$STATE_FILE"
[[ ${S[mem_kib]} == 2162688 && ${S[swap_bytes]} == 2147483648 && ${S[swap_status]} == skipped ]]
''')

    def test_preservation_after_reboot_requires_existing_swap_and_active_on_small_vms(self) -> None:
        for memory, state, success in ((524288, "active", True), (1048576, "configured", False),
                                       (1048580, "configured", True), (2107568, "none", False),
                                       (2107568, "error", False), (2107568, "active", True)):
            with self.subTest(memory=memory, state=state):
                body = f"S[mem_kib]={memory}\nS[swap_status]=preserved-config\nanswer={state}\n" + r'''
swap_inventory() { [[ $1 == new ]] || return 95; if [[ $answer == error ]]; then echo active; return 3; fi; echo "$answer"; }
verify_preserved_swap
'''
                self.assertEqual(self.run_shell(body, check=False).returncode == 0, success)

    def test_active_swap_cannot_disappear_behind_a_disabled_unit(self) -> None:
        self.initialize()
        proc = self.run_shell(r'''
parse_state "$STATE_FILE"
swap_plan() { echo preserve; }
swap_inventory() { echo active; }
phase_swap
parse_state "$STATE_FILE"
swap_inventory() { echo configured; }
verify_preserved_swap
''', check=False)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("Swap", proc.stderr)
        self.assertEqual(self.read_state(self.state)["phase"], "update")

    def test_configured_only_swap_is_distinct_after_resume(self) -> None:
        self.initialize()
        self.run_shell(r'''
parse_state "$STATE_FILE"
swap_plan() { [[ $3 == commit ]] || return 97; echo preserve-config; }
phase_swap
parse_state "$STATE_FILE"
[[ ${S[swap_status]} == preserved-config && ${S[swap_policy]} == preserve ]]
swap_inventory() { echo configured; }
verify_preserved_swap
''')

    def test_subshell_failure_only_publishes_one_failure(self) -> None:
        proc = self.initialize('launch_worker() { trap \'on_worker_error "$?"\' ERR; test_output=$(false); }',
                               check=False)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls.read_text(), "notice:failure\n")

    def test_reserved_table_preflight_uses_exclusive_dry_run(self) -> None:
        proc = self.run_shell(r'''
nft() { printf '%s\n' "$*"; }
fail2ban_table_preflight native
fail2ban_table_preflight follow
''')
        self.assertEqual(proc.stdout.splitlines(), [
            "--check create table inet f2b-next-vps-setup",
            "--check create table inet f2b-next-vps-ssh",
        ])

    def test_reserved_table_conflict_or_inspection_failure_stops(self) -> None:
        for name in ("f2b-next-vps-setup", "f2b-next-vps-ssh"):
            with self.subTest(name=name):
                proc = self.run_shell("blocked=" + name + r'''
nft() { [[ $5 != "$blocked" ]]; }
if [[ $blocked == f2b-next-vps-setup ]]; then fail2ban_table_preflight native; else fail2ban_table_preflight follow; fi
''', check=False)
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn("inet " + name, proc.stderr)

    def test_failing_fail2ban_query_cannot_validate_partial_output(self) -> None:
        proc = self.run_shell(r'''
wait_fail2ban() { :; }
systemctl() { echo enabled; }
S[ssh_port]=56789
nft() { :; }
plain_root_file() { [[ $1 == /var/lib/fail2ban/fail2ban.sqlite3 ]]; }
fail2ban-client() {
    case "$*" in
        'status sshd') return 0 ;;
        'get sshd maxretry') echo 5; return 1 ;;
        'get sshd findtime') echo 600 ;;
        'get sshd bantime') echo -1 ;;
        'get sshd action next-vps-ssh port') echo dynamic ;;
        'get sshd action next-vps-ssh table') echo f2b-next-vps-ssh ;;
        'get sshd journalmatch') echo '_SYSTEMD_UNIT=ssh.service + _COMM=sshd-session' ;;
        'get dbfile') echo /var/lib/fail2ban/fail2ban.sqlite3 ;;
        *) echo 'UNEXPECTED'; return 96 ;;
    esac
}
verify_fail2ban follow
''', check=False)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("无法完整读取 Fail2ban", proc.stderr)

    def test_native_action_requires_exact_live_port_before_ban_checks(self):
        for port, status in [("22", 0), ("56789", 1), ("56789,22", 0), ("", 0), ("56789", 0)]:
            with self.subTest(port=port, status=status):
                proc = self.run_shell(r'''
NV_FOLLOW_PY=fixture
nv_follow_content() { echo 'import sys; persistent = lambda: set()'; }
fail2ban-client() {
    [[ $* == 'get sshd action nftables port' ]] || return 98
    echo "$answer"
    return "$status"
}
''' + f"answer='{port}' status={status}\nnv_native_check 56789", check=False)
                self.assertEqual(proc.returncode == 0, port == "56789" and status == 0)

    def test_listenaddress_and_current_session_must_match(self):
        # Use the real parser, replacing only the absolute executable in the fixture.
        self.real_parser = True
        original = self.library.read_text()
        self.library.write_text(original.replace("/usr/sbin/sshd", "sshd_fixture"))
        for extra, live, session, good in [
            ("", 56789, 56789, True), ("listenaddress [::]:22", 56789, 56789, False),
            ("", 22, 56789, False), ("", 56789, 22, False)]:
            with self.subTest(extra=extra, live=live, session=session):
                proc = self.run_shell(f"extra='{extra}' live={live} session={session}\n" + r'''
nv_task_require_ssh_boot() { :; }
sshd_fixture() {
    [[ $1 == -t ]] && return 0
    printf 'port 22\nlistenaddress 127.0.0.1:56789\nlistenaddress [::1]:56789\n%s\n' "$extra"
}
ss() { printf 'LISTEN 0 128 [::1]:%s [::]:* users:(("sshd",pid=123,fd=1))\n' "$live"; }
SSH_CONNECTION="::1 55555 ::1 $session"
check_ssh 56789
''', check=False)
                self.assertEqual(proc.returncode == 0, good, proc.stderr)

    def test_cleanup_rechecks_entry_after_apt_cleanup(self) -> None:
        proc = self.run_shell(r'''
S=([result_status]=cleanup_pending [entry_path]="$FIXTURE_ROOT/uploaded.sh")
S[entry_identity]=$(file_identity "${S[entry_path]}")
S[entry_sha]=$(file_sha "${S[entry_path]}")
safe_entry_path() { [[ $1 == "$FIXTURE_ROOT/uploaded.sh" ]]; }
verify_configuration() { :; }
snapshot_result() { :; }
verify_task_files() { :; }
write_state_to() { :; }
official_apt_cleanup() { printf 'replacement' > "$FIXTURE_ROOT/uploaded.sh"; }
mkdir "$BASE"
touch "$STATE_FILE" "$BASE/owner" "$WORKER"
cleanup_success
''', check=False)
        self.assertTrue(self.entry.exists())
        self.assertEqual(self.entry.read_text(), "replacement")
        self.assertIn("Entry file was replaced", proc.stderr)
        self.assertTrue(self.state.exists())

    def test_mixed_kernel_meta_stops_before_task_creation(self) -> None:
        proc = self.initialize('installed() { return 0; }', check=False)
        self.assertNotEqual(proc.returncode, 0)
        self.assertFalse(self.result.exists())
        self.assertFalse(self.task.exists())

    def test_failed_dpkg_query_cannot_be_treated_as_healthy_or_missing(self) -> None:
        for output in ("", "installed", "install ok installed"):
            proc = self.run_shell(f"OUTPUT='{output}'\n" + r'''
source "$INIT_LIBRARY"
die() { printf '%s\n' "$*" >&2; exit 77; }
dpkg-query() { printf '%s' "$OUTPUT"; return 2; }
if installed fail2ban; then :; fi
''', check=False)
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("dpkg-query", proc.stderr)

    def test_boot_identity_requires_a_successful_read(self) -> None:
        self.run_shell(r'''
source "$INIT_LIBRARY"
cat() { printf '11111111-1111-4111-8111-111111111111\n'; return 1; }
if value=$(boot_id); then exit 83; fi
[[ -z $value ]]
''')

    def test_cloud_init_recoverable_error_warns_and_allows_completed_instance(self) -> None:
        proc = self.run_shell(r'''
cloud-init() {
    if [[ $1 == status ]]; then echo 'status: done'; return 2; fi
    echo false
}
cloud_init_preflight
''')
        self.assertIn("可恢复", proc.stderr)

    def test_cloud_init_pending_or_error_stops_before_persisting_task(self) -> None:
        for status, exit_code in (("not started", 0), ("running", 2), ("error", 1),
                                  ("done", 1), ("disabled", 1), ("done", 127)):
            with self.subTest(status=status, rc=exit_code):
                proc = self.run_shell(
                    f"cloud-init() {{ printf 'status: {status}\\n'; return {exit_code}; }}\n"
                    "configured_ssh_port() { echo 56789; }\ninitialize_task /root/next-vps-setup.sh --check",
                    check=False,
                )
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn("cloud-init", proc.stderr)
                self.assertFalse(self.task.exists())
                self.assertFalse(self.result.exists())

    def test_effective_cloud_init_hosts_policy_takes_precedence_over_system_config(self) -> None:
        fixture = r'''
cloud-init() {
    case $* in
        'status --long') printf 'status: done\nextended_status: degraded done\n'; return 2 ;;
        'query combined_cloud_config.manage_etc_hosts') printf '%s\n' "$EFFECTIVE" ;;
        'query merged_system_cfg.manage_etc_hosts') printf '%s\n' "$SYSTEM" ;;
        *) return 1 ;;
    esac
}
cloud_init_preflight
'''
        proc = self.run_shell("EFFECTIVE=' yes '; SYSTEM=false\n" + fixture, check=False)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("/etc/hosts", proc.stderr)
        self.run_shell("EFFECTIVE=false; SYSTEM=true\n" + fixture)

    def test_copy_failure_keeps_initial_state_without_partial_worker_and_resumes(self) -> None:
        proc = self.initialize('cp() { printf partial > "$3"; return 73; }', check=False)
        self.assertNotEqual(proc.returncode, 0)
        self.assertFalse((self.task / "worker.sh").exists())
        self.assertEqual(list(self.task.glob(".bootstrap-*")), [])
        self.assertFalse((self.root / "unit.service").exists())
        for path in (self.state, self.result):
            saved = self.read_state(path)
            self.assertEqual(saved["task_id"], TASK)
            self.assertEqual(saved["failed"], "yes")
            self.assertEqual(saved["result_status"], "running")
        self.assertEqual(self.calls.read_text(), "notice:failure\n")
        self.resume()
        self.assertEqual((self.task / "worker.sh").read_bytes(), self.entry.read_bytes())
        self.assertEqual(self.read_state(self.result)["failed"], "no")

    def test_mkdir_failure_records_initial_receipt_and_resumes_without_task_directory(self) -> None:
        proc = self.initialize("mkdir() { return 73; }", check=False)
        self.assertNotEqual(proc.returncode, 0)
        self.assertFalse(self.task.exists())
        self.assertEqual(self.read_state(self.result)["failed"], "yes")
        self.resume()
        self.assertTrue((self.task / "worker.sh").exists())

    def test_initial_state_failure_recovers_from_result_and_owned_directory(self) -> None:
        proc = self.initialize("save_state() { return 74; }", check=False)
        self.assertNotEqual(proc.returncode, 0)
        self.assertTrue((self.task / "owner").exists())
        self.assertFalse(self.state.exists())
        self.assertFalse((self.task / "worker.sh").exists())
        self.assertEqual(self.read_state(self.result)["failed"], "yes")
        self.resume()
        self.assertTrue(self.state.exists())

    def test_interrupted_state_write_preserves_committed_state_and_resumes(self) -> None:
        self.initialize("cp() { return 73; }", check=False)
        stage = self.task / ".state-pending"
        stage.write_text("incomplete scratch data")
        stage.chmod(0o600)
        self.assertEqual(self.read_state(self.state)["task_id"], TASK)
        self.resume()
        self.assertFalse(stage.exists())
        self.assertEqual(self.read_state(self.state)["task_id"], TASK)

    def test_partial_config_is_reused_and_leaves_no_staging_file(self) -> None:
        self.initialize()
        self.run_shell(r'''
parse_state "$STATE_FILE"
config=$FIXTURE_ROOT/new.conf
stage=$FIXTURE_ROOT/.next-vps-setup-config.${S[task_id]}.new.conf
printf 'sett' > "$stage"
chmod 0600 "$stage"
publish_config "$config" 'setting=1'
[[ $(cat "$config") == 'setting=1' && ! -e $stage ]]
''')

    def test_final_index_loss_replans_without_recreating_swap(self) -> None:
        self.initialize()
        self.run_shell(r'''
parse_state "$STATE_FILE"
S[phase]=final; S[target_kernel]=6.12.113+deb13-cloud-amd64
S[boot_before]=55555555-5555-4555-8555-555555555555
S[reboot_count]=3; S[reboot_wait]=none; S[balloon]=module
S[mem_kib]=524288; S[swap_bytes]=1073741824; S[swap_policy]=disk; S[swap_uuid]=33333333-3333-4333-8333-333333333333
S[swap_status]=active; S[swap_identity]=44444444-4444-4444-8444-444444444444:12345
official_apt_ready() { return 0; }
prepare_resume_plan
[[ ${S[phase]} == final && ${S[reboot_count]} == 3 ]]
official_apt_ready() { return 1; }
prepare_resume_plan
[[ ${S[phase]} == update && ${S[target_kernel]} == - && ${S[balloon]} == pending ]]
[[ ${S[reboot_count]} == 0 && ${S[boot_before]} == - ]]
[[ ${S[swap_status]} == active && ${S[swap_identity]} == 44444444-4444-4444-8444-444444444444:12345 ]]
''')

    def test_swap_publishes_the_same_inode_after_interruption_before_rename(self) -> None:
        self.initialize()
        fixture = r'''
parse_state "$STATE_FILE"
SWAP_DIR=$FIXTURE_ROOT/final-swap
swap_mount_field() {
    [[ $1 == UUID ]] || return 97
    printf '44444444-4444-4444-8444-444444444444\n'
}
'''
        before = self.run_shell(fixture + r'''
S[mem_kib]=524288; S[swap_bytes]=1073741824; S[swap_policy]=disk; S[swap_status]=building
S[swap_uuid]=33333333-3333-4333-8333-333333333333
save_state
mkdir -m 0700 -- "$BASE/swap-staged"
printf 'format\t1\n' > "$BASE/swap-staged/owner.tsv"
mv() {
    if [[ ${!#} == "$SWAP_DIR" ]]; then return 73; fi
    command mv "$@"
}
publish_swap_directory
''', check=False)
        self.assertNotEqual(before.returncode, 0)
        staged = self.task / "swap-staged" / "swapfile"
        inode = staged.stat().st_ino
        self.assertEqual(self.read_state(self.state)["swap_identity"], f"44444444-4444-4444-8444-444444444444:{inode}")
        self.run_shell(fixture + r'''
mv() {
    if [[ ${!#} == "$SWAP_DIR" ]]; then
        [[ $* == "-T --no-copy --update=none-fail -- $BASE/swap-staged $SWAP_DIR" ]] || return 92
        [[ ! -e $SWAP_DIR && ! -L $SWAP_DIR ]] || return 93
        command mv -T -- "$BASE/swap-staged" "$SWAP_DIR"
    else command mv "$@"; fi
}
publish_swap_directory
''')
        self.assertFalse(staged.exists())
        self.assertEqual((self.root / "final-swap" / "swapfile").stat().st_ino, inode)

    def test_memtotal_requires_one_positive_kib_field(self) -> None:
        body = r'''
source "$INIT_LIBRARY"
definition=$(declare -f memtotal)
eval "${definition//\/proc\/meminfo/$FIXTURE_ROOT/meminfo}"
memtotal
'''
        path = self.root / "meminfo"
        good = "MemTotal:    2107568 kB\n"
        path.write_text(good + "MemAvailable: 100000 kB\n")
        self.assertEqual(self.run_shell(body).stdout, "2107568\n")
        for content in ("", good * 2, "MemTotal: 0 kB\n", "MemTotal: 1024 MB\n",
                        "MemTotal: -1 kB\n", "MemTotal: 1024 kB extra\n", "MemTotal: 01 kB\n"):
            with self.subTest(content=content):
                path.write_text(content)
                proc = self.run_shell(body, check=False)
                self.assertNotEqual(proc.returncode, 0)
                self.assertEqual(proc.stdout, "")

    def test_sysctl_mask_hides_only_same_name_and_read_failures_stop(self) -> None:
        body = r'''
definition=$(declare -f swap_check_tuning_conflicts)
definition=${definition//\/etc\//$FIXTURE_ROOT/etc/}
definition=${definition//\/usr\//$FIXTURE_ROOT/usr/}
definition=${definition//\/run\//$FIXTURE_ROOT/run/}
definition=${definition//\/sys\/module\//$FIXTURE_ROOT/sys/module/}
eval "$definition"
'''
        local = self.root / "etc/sysctl.d"
        vendor = self.root / "usr/lib/sysctl.d"
        local.mkdir(parents=True)
        vendor.mkdir(parents=True)
        mask = local / "50-memory.conf"
        mask.symlink_to("/dev/null")
        (vendor / mask.name).write_text("vm.swappiness=60\n")
        call = "\nswap_check_tuning_conflicts new\n"
        self.run_shell(body + call)
        self.assertNotEqual(self.run_shell(body + "readlink() { printf /dev/null; return 23; }" + call,
                                           check=False).returncode, 0)
        (vendor / "51-memory.conf").write_text("-vm/swappiness = 77\n")
        self.assertNotEqual(self.run_shell(body + call, check=False).returncode, 0)
        (vendor / "51-memory.conf").unlink()
        mask.unlink()
        self.assertNotEqual(self.run_shell(body + call, check=False).returncode, 0)
        mask.symlink_to("/dev/null\n")
        self.assertNotEqual(self.run_shell(body + call, check=False).returncode, 0)

    def test_partial_swap_write_stops_before_format_and_activation(self) -> None:
        self.initialize()
        result = self.run_shell(r'''
parse_state "$STATE_FILE"
SWAP_DIR=$FIXTURE_ROOT/disk
SWAP_FILE=$SWAP_DIR/swapfile
mkdir "$SWAP_DIR"
S[swap_status]=building
S[swap_uuid]=33333333-3333-4333-8333-333333333333
S[swap_identity]=44444444-4444-4444-8444-444444444444:12345
save_state
swap_filesystem_check() { :; }
swap_check_paths() { :; }
swap_check_tuning_conflicts() { :; }
swap_usable_kib() { :; }
swap_require_owned_file() { :; }
swap_free_kib() { printf '4194304\n'; }
swap_allocated_kib() { printf '0\n'; }
swap_inventory() { printf 'none\n'; }
dd() { printf 'partial' > "$SWAP_FILE"; return 28; }
mkswap() { printf 'unexpected-format\n' >> "$DANGER_LOG"; return 97; }
phase_swap
''', check=False)
        self.assertEqual(result.returncode, 28, result.stderr)
        self.assertEqual((self.root / "disk/swapfile").read_bytes(), b"partial")
        self.assertEqual(self.read_state(self.state)["swap_status"], "building")

    def test_prepared_swap_is_reused_and_verified_before_enabling_at_boot(self) -> None:
        self.initialize()
        self.run_shell(r'''
parse_state "$STATE_FILE"
SWAP_UNIT=fixture.swap
SWAP_UNIT_FILE=$FIXTURE_ROOT/fixture.swap
SWAP_SYSCTL=$FIXTURE_ROOT/fixture.conf
SWAP_FILE=$FIXTURE_ROOT/swapfile
S[swap_status]=prepared
S[swap_uuid]=33333333-3333-4333-8333-333333333333
S[swap_identity]=44444444-4444-4444-8444-444444444444:12345
swap_filesystem_check() { :; }
swap_check_paths() { :; }
swap_check_tuning_conflicts() { :; }
swap_usable_kib() { [[ $1 == 2147483648 ]]; }
swap_verify_file() { :; }
swap_free_kib() { printf '%s\n' "$SWAP_RESERVE_KIB"; }
swap_inventory() { printf 'none\n'; }
dd() { printf 'unexpected-write\n' >> "$DANGER_LOG"; return 97; }
mkswap() { printf 'unexpected-format\n' >> "$DANGER_LOG"; return 97; }
publish_config() { printf 'config:%s\n' "$1" >> "$CALLS"; }
systemctl() { printf 'unit:%s\n' "$*" >> "$CALLS"; }
verify_swap_definition() { :; }
verify_live_swap() { printf 'live-verified\n' >> "$CALLS"; }
sysctl() { printf 'sysctl:%s\n' "$*" >> "$CALLS"; }
verify_swap() { :; }
phase_swap
''')
        calls = self.calls.read_text().splitlines()
        self.assertLess(calls.index("unit:start fixture.swap"), calls.index("live-verified"))
        self.assertLess(calls.index("live-verified"), calls.index("unit:enable fixture.swap"))
        self.assertLess(calls.index("unit:enable fixture.swap"), calls.index("sysctl:-w vm.swappiness=10"))
        self.assertEqual(self.read_state(self.state)["swap_status"], "active")
        self.assertEqual(self.read_state(self.state)["phase"], "update")

    def test_only_a_completed_legacy_initializer_receipt_is_readable(self) -> None:
        self.initialize()
        self.run_shell(r'''
parse_state "$STATE_FILE"
S[format]=3
unset 'S[swap_bytes]'
S[swap_policy]=skip; S[swap_status]=skipped
S[phase]=done; S[result_status]=complete; S[ntp_status]=unsynchronized
S[target_kernel]=6.12.113+deb13-cloud-amd64; S[reboot_count]=1
S[verified_boot]=33333333-3333-4333-8333-333333333333
S[verified_at]=1790000000
S[config_hashes]=$(printf '%064d' 0)
S[packages]=curl=8.14.1-2,
serialize_state > "$RESULT"
parse_state "$RESULT"
S[phase]=final; S[result_status]=running
serialize_state > "$RESULT"
if parse_state "$RESULT"; then exit 95; fi
''')

    def test_owner_temporary_failure_removes_only_its_empty_directory(self) -> None:
        proc = self.initialize(r'''
mktemp() {
    [[ $1 != "$BASE"/.bootstrap-owner.* ]] || return 73
    command mktemp "$@"
}
''', check=False)
        self.assertNotEqual(proc.returncode, 0)
        self.assertFalse(self.task.exists())
        self.resume()
        self.assertTrue((self.task / "owner").exists())

    def test_unit_failure_retains_full_worker_and_recovers(self) -> None:
        proc = self.initialize("publish_config() { return 75; }", check=False)
        self.assertNotEqual(proc.returncode, 0)
        worker = self.task / "worker.sh"
        before = (worker.read_bytes(), worker.stat().st_ino)
        self.resume()
        self.assertEqual((worker.read_bytes(), worker.stat().st_ino), before)

    def test_recovery_refuses_unknown_owner_and_preserves_state_identity(self) -> None:
        self.initialize("cp() { return 73; }", check=False)
        owner = self.task / "owner"
        original = owner.read_bytes()
        before = (self.state.read_bytes(), self.state.stat().st_ino)
        for contents in (None, b"33333333-3333-4333-8333-333333333333\n"):
            with self.subTest(contents=contents):
                if owner.exists():
                    owner.unlink()
                if contents is not None:
                    owner.write_bytes(contents)
                self.assertNotEqual(self.resume(check=False).returncode, 0)
                self.assertEqual((self.state.read_bytes(), self.state.stat().st_ino), before)
                if contents is None:
                    self.assertFalse(owner.exists())
                else:
                    self.assertEqual(owner.read_bytes(), contents)
        owner.write_bytes(original)

    def test_recovery_refuses_unknown_file_and_changed_worker(self) -> None:
        self.initialize("cp() { return 73; }", check=False)
        unknown = self.task / "unknown-user-file"
        unknown.write_text("must remain")
        self.assertNotEqual(self.resume(check=False).returncode, 0)
        self.assertEqual(unknown.read_text(), "must remain")
        self.assertFalse((self.task / "worker.sh").exists())
        unknown.unlink()
        worker = self.task / "worker.sh"
        worker.write_text("changed worker must remain")
        self.assertNotEqual(self.resume(check=False).returncode, 0)
        self.assertEqual(worker.read_text(), "changed worker must remain")

    def test_state_parent_requires_trusted_ancestors_before_locking(self) -> None:
        parent = self.root / "state-parent"
        parent.mkdir(mode=0o755)
        child = parent / "child"
        child.mkdir(mode=0o755)
        # Only the fixture's /tmp ancestor is modeled as a trusted system
        # directory. No host permissions are changed by this rootless test.
        metadata = r'''
source "$INIT_LIBRARY"
stat() {
    if [[ ${1:-} == -c && ${2:-} == %a && ${!#} == /tmp ]]; then printf '755\n'
    elif [[ ${1:-} == -c && ${2:-} == %u && ${!#} == "$FIXTURE_ROOT"* ]]; then
        if [[ ${!#} == "${NONROOT_PATH:-}" ]]; then printf '12345\n'; else printf '0\n'; fi
    else command stat "$@"; fi
}
'''
        self.run_shell(metadata + '\nsafe_state_parent "$FIXTURE_ROOT/state-parent/child"\n')
        parent.chmod(0o777)
        self.assertNotEqual(self.run_shell(metadata + '\nsafe_state_parent "$FIXTURE_ROOT/state-parent/child"\n', check=False).returncode, 0)
        parent.chmod(0o755)
        self.assertNotEqual(self.run_shell(metadata + '\nNONROOT_PATH=$FIXTURE_ROOT/state-parent; safe_state_parent "$FIXTURE_ROOT/state-parent/child"\n', check=False).returncode, 0)
        alias = self.root / "parent-link"
        alias.symlink_to(parent, target_is_directory=True)
        self.assertNotEqual(self.run_shell(metadata + '\nsafe_state_parent "$FIXTURE_ROOT/parent-link/child"\n', check=False).returncode, 0)
        source = SCRIPT.read_text(encoding="utf-8")
        self.assertLess(source.index("safe_state_parent /var/lib"), source.index('nv_task_lock "$mode"'))


if __name__ == "__main__":
    unittest.main(verbosity=2)
