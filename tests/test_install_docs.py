"""Check public commands without network access or running a delivery script."""

import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
DOCS = ("README.md", "docs/kernel-update.md", "docs/ssh-follow.md")


def download_name(block):
    return re.search(r'mv -T .* /root/([^/\s]+\.sh)$', block, re.M).group(1)


def examples():
    for path in DOCS:
        for block in re.findall(r"(?ms)^```bash\n(.*?)^```$",
                                (ROOT / path).read_text(encoding="utf-8")):
            yield path, block


class InstallDocsTests(unittest.TestCase):
    def test_all_download_examples_pin_release_and_actual_sha256(self):
        seen = []
        for path, block in examples():
            if "curl -fL" not in block:
                continue
            name = download_name(block)
            self.assertIn(name, ("next-vps-setup.sh", "next-vps-kernel-update.sh"))
            data = (ROOT / name).read_bytes()
            version = re.search(rb"(?m)^VERSION=([0-9]+\.[0-9]+)$", data).group(1).decode()
            digest = hashlib.sha256(data).hexdigest()
            service = "raw" if "raw.githubusercontent.com" in block else "cdn"
            base = (f"https://raw.githubusercontent.com/JJorigin/next-vps-setup/{version}"
                    if service == "raw" else f"https://cdn.jsdelivr.net/gh/JJorigin/next-vps-setup@{version}")
            self.assertIn(f'{base}/{name} -o "$tmp" &&', block)
            self.assertIn(f"""'{digest}' "$tmp" | sha256sum -c - &&""", block)
            self.assertLess(block.index("sha256sum"), block.index("chmod 700"))
            if path == "README.md" and service == "cdn":
                update = "apt-get --error-on=any update || exit 1"
                install = "apt-get install -y --no-install-recommends --no-remove curl ca-certificates || exit 1"
                self.assertLess(block.index(update), block.index(install))
                self.assertLess(block.index(install), block.index("curl -fL"))
                self.assertTrue(block.endswith(f"\n) &&\nbash /root/{name} --check &&\nbash /root/{name}\n"))
            elif path == "README.md":
                self.assertNotIn("bash /root/", block)
                self.assertTrue(block.strip().endswith("\n)"))
            self.assertIn(f'mv -T --no-copy --update=none-fail -- "$tmp" /root/{name}', block)
            seen.append((path, name, service))
        self.assertCountEqual(seen, [
            ("README.md", "next-vps-setup.sh", "raw"),
            ("README.md", "next-vps-setup.sh", "cdn"),
            ("docs/kernel-update.md", "next-vps-kernel-update.sh", "raw"),
            ("docs/kernel-update.md", "next-vps-kernel-update.sh", "cdn"),
        ])

    def test_migration_only_offers_explicit_switch_and_manual_reboot(self):
        blocks = [block.strip() for path, block in examples() if path == "docs/ssh-follow.md"]
        for flag in ("--enable-ssh-follow", "--disable-ssh-follow"):
            cmd = "bash /root/next-vps-setup.sh " + flag
            self.assertEqual(blocks.count(cmd), 1)
            self.assertLess(blocks.index(cmd), blocks.index("systemctl reboot"))
        self.assertNotIn("bash /root/next-vps-setup.sh", blocks)
        self.assertNotIn("bash /root/next-vps-setup.sh --check", blocks)

    @unittest.skipUnless(os.name == "posix" and shutil.which("bash"), "requires Bash")
    def test_local_upload_checks_before_execution(self):
        seen = []
        for path, block in examples():
            if "sha256sum -c next-vps-" not in block:
                continue
            base = "next-vps-kernel-update" if path == "docs/kernel-update.md" else "next-vps-setup"
            name = base + ".sh"
            digest = base + ".sha256"
            data = (ROOT / name).read_bytes()
            checksum = (ROOT / digest).read_text()
            self.assertEqual(checksum.strip(), hashlib.sha256(data).hexdigest() + "  " + name)
            cmd = block.strip()
            prefix = f"cd /root &&\nsha256sum -c {digest} &&\nchmod 700 {name}"
            self.assertTrue(cmd.startswith(prefix))
            suffix = cmd[len(prefix):]
            if path != "docs/kernel-update.md":
                self.assertFalse(suffix)
            else:
                self.assertEqual(suffix, f" &&\nbash /root/{name} --check")
            seen.append((path, suffix.endswith("--with-ssh-follow")))
            for case in ("ok", "missing", "missing-hash", "corrupt"):
                with self.subTest(path=path, case=case), tempfile.TemporaryDirectory() as tmp:
                    target = Path(tmp, name)
                    if case != "missing":
                        target.write_bytes(data if case != "corrupt" else b"incomplete")
                        target.chmod(0o600)
                    if case != "missing-hash":
                        Path(tmp, digest).write_text(checksum)
                    # Never invoke real delivery code from this fixture.
                    snippet = 'bash() { touch checked; }\n' + cmd.replace("/root", '"$TEST_DIR"')
                    proc = subprocess.run(["bash", "--noprofile", "--norc", "-c", snippet],
                                          capture_output=True, timeout=5,
                                          env={"TEST_DIR": tmp, "PATH": "/usr/bin:/bin"})
                    self.assertEqual(proc.returncode == 0, case == "ok", proc.stderr)
                    self.assertEqual(Path(tmp, "checked").exists(), bool(suffix) and case == "ok")
                    if target.exists():
                        self.assertEqual(target.stat().st_mode & 0o777, 0o700 if case == "ok" else 0o600)
        self.assertCountEqual(seen, [(DOCS[0], False), (DOCS[1], False), (DOCS[2], False)])

    def test_readme_separates_new_and_existing_servers(self):
        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        upgrade = readme.split("## 已有机器\n", 1)[1].split("\n## ", 1)[0]
        self.assertNotIn("bash /root/next-vps-setup.sh\n", upgrade)
        self.assertNotIn("--check", upgrade)
        first = next(block for path, block in examples() if path == "README.md")
        self.assertIn("apt-get --error-on=any update", first)
        self.assertNotIn("--with-ssh-follow", first)
        for version, option in (("2.2", "--enable-ssh-follow"), ("2.3", "--disable-ssh-follow")):
            section = upgrade.split(f"### {version} 用户\n", 1)[1].split("\n### ", 1)[0]
            self.assertEqual(re.findall(r"(?m)^bash .*", section),
                             ["bash /root/next-vps-setup.sh " + option])
        self.assertIn("再次执行", upgrade)
        self.assertIn("systemctl reboot", upgrade)
        for option in ("", " --with-ssh-follow"):
            self.assertIn(f"bash /root/next-vps-setup.sh --check{option} &&\n"
                          f"bash /root/next-vps-setup.sh{option}\n", readme)

    @unittest.skipUnless(os.name == "posix" and shutil.which("bash"), "requires Bash")
    def test_documented_shell_syntax(self):
        for path, block in examples():
            with self.subTest(document=path, command=block.splitlines()[0]):
                proc = subprocess.run(["bash", "-n"], input=block, text=True, capture_output=True, timeout=5)
                self.assertEqual(proc.returncode, 0, proc.stderr)

    @unittest.skipUnless(os.name == "posix" and shutil.which("bash"), "requires Bash")
    def test_download_guard_handles_corruption_failure_and_existing_files(self):
        if os.geteuid() == 0:
            self.skipTest("run documentation fixtures as a regular user")
        # Debian 13 uses mv --no-copy --update=none-fail. Older test hosts
        # still exercise the checksums, collisions and cleanup in /tmp.
        supports_flags = "none-fail" in subprocess.check_output(
            ["mv", "--help"], text=True, env={"LC_ALL": "C", "PATH": "/usr/bin:/bin"})
        bootstrap = r'''
apt-get() {
    case "$1" in
        --error-on=any) [[ $CASE != update-error ]] ;;
        install) [[ $CASE != install-error ]] ;;
        *) return 93 ;;
    esac
}
bash() {
    printf '%s\n' "${2:-init}" >> "$TEST_DIR"/calls
    [[ $CASE != check-error ]]
}
curl() {
    [[ ${!#} == "$TEST_DIR"/.next-vps-* ]] || return 93
    case "$CASE" in
        failed) printf 'partial' > "${!#}"; return 22 ;;
        corrupt) printf 'wrong' > "${!#}" ;;
        *) cp -- "$SOURCE" "${!#}" ;;
    esac
}
'''
        if not supports_flags:
            bootstrap += r'''
mv() {
    [[ $1 == -T && $2 == --no-copy && $3 == --update=none-fail && $4 == -- ]] || return 93
    [[ ! -e $6 && ! -L $6 ]] || return 1
    command mv -T -- "$5" "$6"
}
'''
        for _, block in examples():
            if "curl -fL" not in block:
                continue
            # Neither package management nor the delivery scripts may run.
            tail = block.split("\n)", 1)[1]
            name = download_name(block)
            one_click = "apt-get " in block
            if tail.strip():
                final = f" &&\nbash /root/{name}" if one_click else ""
                self.assertEqual(tail, f" &&\nbash /root/{name} --check{final}\n")
            self.assertIn(name, ("next-vps-setup.sh", "next-vps-kernel-update.sh"))
            data = (ROOT / name).read_bytes()
            snippet = bootstrap + block.replace("/root/", '"$TEST_DIR"/').replace("/var/lib/", '"$TEST_DIR"/')
            cases = ["ok", "corrupt", "failed", "exists", "broken-link"]
            if one_click:
                cases += ["receipt", "pending", "update-error", "install-error", "check-error"]
            for case in cases:
                with self.subTest(script=name, case=case), tempfile.TemporaryDirectory(dir="/tmp") as tmp:
                    target = Path(tmp) / name
                    source = Path(tmp) / "source"
                    source.write_bytes(data)
                    if case == "receipt":
                        Path(tmp, "next-vps-setup-result.tsv").touch()
                    if case == "pending":
                        Path(tmp, "next-vps-setup").mkdir()
                    if case == "exists":
                        target.write_bytes(b"preserve")
                    if case == "broken-link":
                        target.symlink_to("missing")
                    proc = subprocess.run(
                        ["bash", "--noprofile", "--norc", "-c", snippet], capture_output=True, timeout=5,
                        env={"CASE": case, "SOURCE": str(source), "TEST_DIR": tmp, "LC_ALL": "C",
                             "PATH": "/usr/bin:/bin"})
                    self.assertEqual(proc.returncode == 0, case == "ok", proc.stderr)
                    self.assertEqual(list(Path(tmp).glob(".next-vps-*")), [])
                    calls = Path(tmp, "calls")
                    expected = []
                    if tail.strip() and case in ("ok", "check-error"):
                        expected.append("--check")
                        if one_click and case == "ok":
                            expected.append("init")
                    self.assertEqual(calls.read_text().splitlines() if calls.exists() else [], expected)
                    if case in ("ok", "check-error"):
                        self.assertEqual(target.read_bytes(), source.read_bytes())
                        self.assertEqual(target.stat().st_mode & 0o777, 0o700)
                    elif case == "exists":
                        self.assertEqual(target.read_bytes(), b"preserve")
                    elif case == "broken-link":
                        self.assertEqual(os.readlink(target), "missing")
                    else:
                        self.assertFalse(os.path.lexists(target))
