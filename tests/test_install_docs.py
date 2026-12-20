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
DOCS = ("README.md", "docs/kernel-update.md")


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
            self.assertIn(f'mv -T --no-copy --update=none-fail -- "$tmp" /root/{name}', block)
            seen.append((path, name, service))
        self.assertCountEqual(seen, [
            ("README.md", "next-vps-setup.sh", "raw"),
            ("README.md", "next-vps-setup.sh", "cdn"),
            ("docs/kernel-update.md", "next-vps-kernel-update.sh", "raw"),
            ("docs/kernel-update.md", "next-vps-kernel-update.sh", "cdn"),
        ])

    def test_download_never_initializes_a_migrating_server(self):
        blocks = [block.strip() for path, block in examples() if path == "README.md"]
        for block in blocks:
            if "curl -fL" in block:
                self.assertTrue(block.endswith("\n)"))
                self.assertNotIn("bash /root/", block)
        upgrade = "bash /root/next-vps-setup.sh --enable-ssh-follow"
        self.assertEqual(blocks.count(upgrade), 2)
        self.assertLess(blocks.index(upgrade), blocks.index("systemctl reboot"))
        self.assertEqual(blocks[blocks.index("systemctl reboot") + 1], upgrade)
        self.assertIn("bash /root/next-vps-setup.sh --check", blocks)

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
            # Take only the download subshell, excluding every bash invocation.
            download, tail = block.split("\n)", 1)
            name = download_name(block)
            if tail.strip():
                self.assertEqual(tail, f" &&\nbash /root/{name} --check\n")
            self.assertIn(name, ("next-vps-setup.sh", "next-vps-kernel-update.sh"))
            data = (ROOT / name).read_bytes()
            snippet = bootstrap + download.replace("/root/", '"$TEST_DIR"/') + "\n)\n"
            for case in ("ok", "corrupt", "failed", "exists", "broken-link"):
                with self.subTest(script=name, case=case), tempfile.TemporaryDirectory(dir="/tmp") as tmp:
                    target = Path(tmp) / name
                    source = Path(tmp) / "source"
                    source.write_bytes(data)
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
                    if case == "ok":
                        self.assertEqual(target.read_bytes(), source.read_bytes())
                        self.assertEqual(target.stat().st_mode & 0o777, 0o700)
                    elif case == "exists":
                        self.assertEqual(target.read_bytes(), b"preserve")
                    elif case == "broken-link":
                        self.assertEqual(os.readlink(target), "missing")
                    else:
                        self.assertFalse(os.path.lexists(target))
