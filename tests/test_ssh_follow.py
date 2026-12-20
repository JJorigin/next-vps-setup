"""Exercise the exact embedded listener logic. No real system commands or files."""
import json
from pathlib import Path
import unittest
from unittest.mock import Mock


ROOT = Path(__file__).resolve().parents[1]
LIB = (ROOT / "lib/ssh-follow.sh").read_text(encoding="utf-8")
SOURCE = LIB.split("<<'FOLLOW_PY'\n", 1)[1].split("\nFOLLOW_PY\n", 1)[0]


def line(address, port, inode, options=""):
    return f"LISTEN 0 128 {address}:{port} *:* ino:{inode} sk:42 {options}\n"


class Follow(unittest.TestCase):
    def setUp(self):
        self.api = {"__name__": "fixture"}
        exec(compile(SOURCE, "next-vps-ssh.py", "exec"), self.api)
        self.api["run"] = Mock(side_effect=AssertionError("unexpected real command"))
        self.collect = self.api["collect"]
        self.base = self.collect({"123"}, line("0.0.0.0", 56789, 123))

    def test_native_rule_must_reject_on_the_expected_port_and_address_family(self):
        check = LIB.split("<<'NATIVE_PY'\n", 1)[1].split("\ntry:\n    native_rules", 1)[0]
        exec(compile(check, "native-rules.py", "exec"), self.api)
        match, payload = self.api["match"], self.api["payload"]
        chain = ("chain", {"hook": "input", "type": "filter"})
        def rule(port, proto, source):
            return ("rule", {"expr": [match(payload("tcp", "dport"), port),
                                     match(payload(proto, "saddr"), "@" + source), {"reject": {}}]})
        v4 = rule(56789, "ip", "addr-set-sshd")
        v6 = rule(56789, "ip6", "addr6-set-sshd")
        verify = self.api["native_rules"]
        bans = self.api["addresses"](["192.0.2.7", "2001:db8::7"])
        self.api["objects"] = Mock(return_value=[chain, v4, v6])
        verify(56789, set())
        self.api["objects"].assert_not_called()
        verify(56789, bans)
        for entries in ([chain], [v4, v6], [chain, v4], [chain, v6],
                        [chain, v4, rule(22, "ip6", "addr6-set-sshd")],
                        [chain, v6, rule(56789, "ip", "addr6-set-sshd")]):
            self.api["objects"].return_value = entries
            with self.assertRaises(ValueError):
                verify(56789, bans)

    def test_dynamic_sets_and_explicit_bindings(self):
        rows = (line("0.0.0.0", 22, 1) + line("0.0.0.0", 56789, 2)
                + line("[::]", 22, 3, "v6only:1") + line("[2001:db8::5]", 23, 4, "v6only:1")
                + line("192.0.2.1", 22, 5) + line("127.0.0.1", 443, 6))
        self.assertEqual(self.collect(set("12345"), rows), {
            "ports4": {22, 56789}, "ports6": {22},
            "bound4": {("192.0.2.1", 22)}, "bound6": {("2001:db8::5", 23)}})

    def test_no_foreign_listener_or_forwarding_socket(self):
        self.assertEqual(self.base["ports4"], {56789})
        with self.assertRaises(ValueError):
            self.collect({"12"}, line("0.0.0.0", 22, 123))

    def test_reject_empty_malformed_or_ambiguous_dump(self):
        for entry in ["", "LISTEN 0 128 0.0.0.0:22 *:*", line("[::]", 22, 1),
                      line("[::ffff:127.0.0.1]", 22, 1, "v6only:1"), line("*", 22, 1),
                      line("127.0.0.1%eth0", 22, 1), line("127.0.0.1", 0, 1),
                      line("127.0.0.1", 65536, 1), line("192.0.2.1", "1;bad", 1)]:
            with self.subTest(entry=entry), self.assertRaises(ValueError):
                self.collect({"1"}, entry)

    def test_listener_pid_or_socket_change_stops_read(self):
        for last in [("200", {"123"}), ("100", {"124"})]:
            self.api["owner"] = Mock(side_effect=[("100", {"123"}), last])
            self.api["run"] = Mock(return_value=line("0.0.0.0", 22, 123))
            with self.assertRaises(ValueError):
                self.api["listeners"]()

    def test_new_connection_only_and_distinct_families(self):
        rules = self.api["RULES"]
        self.assertEqual(len(rules), 5)
        self.assertIn("tcp flags & (0x2 | 0x10) != 0x2 return", rules[0])
        for rule in rules[1:]:
            self.assertIn("tcp dport", rule)
            self.assertIn("saddr @addr", rule)
            self.assertTrue(rule.endswith("reject with tcp reset"))

    def table(self):
        return {"family": "inet", "name": self.api["NAME"], "handle": 88}

    def rows(self):
        info = {"family": "inet", "table": self.api["NAME"]}
        rows = [{"table": self.table()}, {"chain": dict(info, name="input", type="filter",
                hook="input", prio=-1, policy="accept")}]
        for name, kind in self.api["ALL"].items():
            values = list(self.base.get(name, ()))
            rows.append({"set": dict(info, name=name, type=kind.split(" . ") if "." in kind else kind,
                                     elem=values)})
        for rule in self.api["expected_rules"]({"|": [2, 16]}):
            rows.append({"rule": dict(info, chain="input", expr=rule)})
        return rows

    def document(self, rows):
        meta = {"metainfo": {"json_schema_version": 1, "version": "arbitrary"}}
        return json.dumps({"nftables": [meta, *rows]}, sort_keys=True, indent=2)

    def read_table(self, rows):
        self.api["run"] = Mock(side_effect=[self.document([{"table": self.table()}]), self.document(rows)])
        return self.api["inspect_table"]()

    def current(self):
        return {**self.base, **{name: set() for name in self.api["ADDR"]}}

    def setup_sync(self):
        self.api.update(inspect_table=Mock(return_value=(self.current(), False)),
                        listeners=Mock(return_value=self.base), persistent=Mock(return_value=set()))

    def test_only_port_sets_changed(self):
        before = self.collect({"1"}, line("[::]", 22, 1, "v6only:1"))
        self.assertEqual(self.api["changes"](self.base, before), [
            "flush set inet f2b-next-vps-ssh ports4",
            "add element inet f2b-next-vps-ssh ports4 { 56789 }",
            "flush set inet f2b-next-vps-ssh ports6"])
        self.assertEqual(self.api["changes"](before, before), [])

    def test_json_set_order_handles_and_flags_syntax(self):
        for mask in (18, {"|": [2, 16]}, {"|": [16, 2]}):
            rows = self.rows()
            rows[2:8] = reversed(rows[2:8])
            rows[2]["set"].update(handle=987, flags=[])
            rows[8]["rule"]["expr"][0]["match"]["left"]["&"][1] = mask
            self.assertEqual(self.read_table(rows), (self.current(), False))

    def test_unsafe_objects_are_never_adopted(self):
        for mutation in ("extra", "duplicate", "missing", "dormant", "timeout", "policy", "order",
                         "wrong family", "priority", "bad flags", "port", "rule", "hook", "foreign"):
            with self.subTest(mutation=mutation):
                rows = self.rows()
                if mutation == "extra":
                    rows.append({"map": rows[2]["set"]})
                elif mutation == "duplicate":
                    rows.append(rows[2])
                elif mutation == "missing":
                    del rows[2]
                elif mutation == "dormant":
                    rows[0]["table"]["flags"] = ["dormant"]
                elif mutation == "timeout":
                    rows[2]["set"]["flags"] = ["timeout"]
                elif mutation == "policy":
                    rows[1]["chain"]["policy"] = "drop"
                elif mutation == "order":
                    rows[8:10] = reversed(rows[8:10])
                elif mutation == "wrong family":
                    rows[6]["set"]["elem"] = ["::1"]
                elif mutation == "priority":
                    rows[1]["chain"]["prio"] = -2
                elif mutation == "bad flags":
                    rows[8]["rule"]["expr"][0]["match"]["left"]["&"][1] = 2
                elif mutation == "port":
                    rows[2]["set"]["elem"] = [65536]
                elif mutation == "rule":
                    rows.pop()
                elif mutation == "hook":
                    rows[1]["chain"]["hook"] = "output"
                elif mutation == "foreign":
                    rows[1]["chain"]["table"] = "other"
                with self.assertRaises(ValueError):
                    self.read_table(rows)
                self.assertTrue(all(not c.kwargs for c in self.api["run"].call_args_list))

    def test_no_partial_reads_accepted(self):
        for raw in ("", "{}", '{"nftables":[]}', '{"nftables":[{"metainfo":{"json_schema_version":2}}]}',
                    '{"nftables":[{"metainfo":{"json_schema_version":1}},{}]}'):
            self.api["run"] = Mock(return_value=raw)
            with self.assertRaises(ValueError):
                self.api["inspect_table"]()

    def test_address_tuple_round_trip(self):
        rows = self.rows()
        rows[4]["set"]["elem"] = [{"concat": ["192.0.2.1", 22]}]
        self.assertEqual(self.read_table(rows)[0]["bound4"], {("192.0.2.1", 22)})

    def test_recover_only_fully_empty_chain(self):
        current, empty = self.read_table(self.rows()[:8])
        self.assertTrue(empty)
        batch = self.api["changes"](self.base, current, empty)
        self.assertEqual(len(batch), 5)
        self.assertTrue(all(cmd.startswith("add rule ") for cmd in batch))

    def test_absent_table_requires_successful_list(self):
        self.api["run"] = Mock(return_value=self.document([]))
        self.assertEqual(self.api["inspect_table"](), (None, False))
        self.api["run"] = Mock(side_effect=OSError("netlink unavailable"))
        with self.assertRaises(OSError):
            self.api["inspect_table"]()

    def test_verify_never_repairs(self):
        self.setup_sync()
        with self.assertRaisesRegex(ValueError, "disagree"):
            self.api["reconcile"]("check", self.api["addresses"](["192.0.2.7"]))
        self.api["run"].assert_not_called()

    def test_race_before_commit_does_not_write(self):
        self.setup_sync()
        self.api["listeners"] = Mock(side_effect=[self.base, {}])
        with self.assertRaisesRegex(ValueError, "before commit"):
            self.api["reconcile"]("sync", self.api["addresses"](["192.0.2.7"]))
        self.api["run"].assert_not_called()

    def test_missing_ip_and_table_one_atomic_write(self):
        active = self.api["addresses"](["192.0.2.7", "2001:db8::7"])
        for before in (None, self.current()):
            self.setup_sync()
            end = self.current()
            for ip in active:
                end[self.api["ADDR"][int(ip.version == 6)]].add(ip)
            self.api["inspect_table"].side_effect = [(before, False), (end, False)]
            self.api["persistent"].return_value = active
            runner = self.api["run"] = Mock()
            self.api["reconcile"]("sync", active)
            runner.assert_called_once()
            self.assertEqual(runner.call_args.args, ("/usr/sbin/nft", "-f", "-"))
            batch = runner.call_args.kwargs["data"]
            self.assertEqual("create table" in batch, before is None)
            self.assertIn("addr-set-sshd { 192.0.2.7 }", batch)
            self.assertIn("addr6-set-sshd { 2001:db8::7 }", batch)
            self.assertNotIn("flush", batch)

    def test_batch_failure_never_falls_back_to_destructive_commands(self):
        self.setup_sync()
        runner = self.api["run"] = Mock(side_effect=OSError("rejected"))
        self.api["inspect_table"].return_value = (None, False)
        with self.assertRaises(OSError):
            self.api["reconcile"]("sync", set())
        runner.assert_called_once()
        self.assertNotIn("delete", runner.call_args.kwargs["data"])

    def test_repair_must_be_verified_after_commit(self):
        self.setup_sync()
        self.api["run"] = Mock()
        active = self.api["addresses"](["192.0.2.1"])
        self.api["persistent"].return_value = active
        with self.assertRaisesRegex(ValueError, "did not converge"):
            self.api["reconcile"]("sync", active)

    def test_before_ssh_start_action_never_calls_client(self):
        runner = Mock(return_value="")
        self.api.update(run=runner, inspect_table=Mock(return_value=(None, False)),
                        listeners=Mock(side_effect=ValueError("no ssh yet")))
        self.api["reconcile"]("prepare", None)
        runner.assert_called_once()
        self.assertIn("create table inet f2b-next-vps-ssh", runner.call_args.kwargs["data"])

    def test_empty_lists_cannot_hide_old_action(self):
        self.api["run"] = Mock(side_effect=["/var/lib/fail2ban/fail2ban.sqlite3", "f2b-next-vps-setup"])
        with self.assertRaisesRegex(ValueError, "expected action"):
            self.api["active_bans"]()

    def test_reject_changed_database(self):
        self.api["run"] = Mock(return_value="/tmp/other.sqlite3")
        with self.assertRaisesRegex(ValueError, "persistent database"):
            self.api["active_bans"]()

    def test_reject_expiring_bans(self):
        self.api["run"] = Mock(side_effect=["/var/lib/fail2ban/fail2ban.sqlite3", "f2b-next-vps-ssh", "600"])
        with self.assertRaisesRegex(ValueError, "not permanent"):
            self.api["active_bans"]()

    def test_legacy_firewall_cannot_silently_lose_enforced_addresses(self):
        self.api["run"] = Mock(side_effect=[self.api["DB"], "f2b-next-vps-setup", "-1", ""])
        self.api["table_exists"] = Mock(return_value=True)
        self.api["objects"] = Mock(return_value=[("set", {"name": "addr-set-sshd", "elem": ["192.0.2.1"]})])
        with self.assertRaisesRegex(ValueError, "legacy firewall"):
            self.api["active_bans"](legacy=True)

    def test_legacy_no_bans_does_not_require_a_lazy_table(self):
        self.api["run"] = Mock(side_effect=[self.api["DB"], "f2b-next-vps-setup", "-1", ""])
        self.api["table_exists"] = Mock(return_value=False)
        self.assertEqual(self.api["active_bans"](legacy=True), set())

    def test_db_read_only(self):
        from unittest.mock import patch
        with patch("sqlite3.connect") as connect:
            connect.return_value.execute.return_value = [("192.0.2.1",)]
            self.assertEqual(self.api["persistent"](), self.api["addresses"](["192.0.2.1"]))
            connect.assert_called_once_with("file:/var/lib/fail2ban/fail2ban.sqlite3?mode=ro", timeout=1, uri=True)

    def test_different_ips_with_same_count_must_fail(self):
        self.setup_sync()
        active = self.api["addresses"](["192.0.2.1"])
        self.api["persistent"].return_value = self.api["addresses"](["192.0.2.2"])
        with self.assertRaisesRegex(ValueError, "permanent and active"):
            self.api["reconcile"]("sync", active)
        self.api["inspect_table"].return_value[0]["addr-set-sshd"].update(self.api["persistent"]())
        with self.assertRaisesRegex(ValueError, "unexpected enforced"):
            self.api["reconcile"]("sync", active)
        self.api["run"].assert_not_called()

    def test_unban_invalidates_snapshot(self):
        from unittest.mock import patch
        self.api.update(active_bans=Mock(return_value=set()), epoch=Mock(side_effect=["old", "new"]),
                        reconcile=Mock())
        with patch("fcntl.flock"), self.assertRaisesRegex(ValueError, "during snapshot"):
            self.api["attempt"](42, "sync")
        self.api["reconcile"].assert_not_called()

    def test_malformed_ip_rejected(self):
        for entry in ("1.2.3.4/32", "::1%lo", "ip.invalid", "192.0.2.7;drop", "127.0.0.1\n"):
            with self.assertRaises(ValueError):
                self.api["addresses"]([entry])

    def test_stable_state_performs_no_write(self):
        self.setup_sync()
        self.assertEqual(self.api["reconcile"]("sync", set()), self.base)
        self.api["run"].assert_not_called()

    def test_no_service_dependencies_on_ssh(self):
        unit = LIB.split("<<'SERVICE'\n", 1)[1].split("\nSERVICE", 1)[0]
        self.assertIn("Type=oneshot", unit)
        for key in ("ExecReload=", "ExecStartPost=", "Requires=", "PartOf=", "Restart=", "RemainAfterExit="):
            self.assertNotIn(key, unit)
        self.assertNotIn("ssh.service.d", LIB)
        self.assertNotIn("flush ruleset", LIB)
        self.assertNotIn("delete table", LIB)
        self.assertNotIn("systemctl restart", LIB)
        self.assertNotIn("systemctl reload", LIB)
        self.assertIn("mode=ro", SOURCE)
        self.assertNotIn("shell=True", SOURCE)


class Migration(unittest.TestCase):
    def setUp(self):
        import tempfile
        from unittest.mock import patch
        script = (ROOT / "next-vps-setup.sh").read_text(encoding="utf-8")
        body = script.split("<<'GUARD_PY'\n", 1)[1].split("\ntry:\n    guard(", 1)[0]
        lib = {"__name__": "fixture"}
        exec(compile(SOURCE, "next-vps-ssh.py", "exec"), lib)
        exec(compile(body, "migration.py", "exec"), lib)
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name) / "checkpoint"
        self.rows = lib["addresses"](["192.0.2.1", "2001:db8::3"])
        lib["subprocess"] = Mock()
        lib["subprocess"].check_output.side_effect = lambda *a, **kw: " ".join(map(str, self.rows))
        self.lib = lib
        self.boot = Mock(return_value="boot-a")
        self.target = "native"
        db_patch = patch("sqlite3.connect")
        self.addCleanup(db_patch.stop)
        self.db = db_patch.start().return_value
        self.db.execute.side_effect = lambda *a: [(str(ip),) for ip in self.rows]
        self.migrate = lambda mode: lib["guard"](self.path, mode, self.target, "task", "56789")
        with patch.object(Path, "read_text", self.boot):
            self.migrate("save")
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.boot.return_value = "boot-b"

    def verify(self):
        from unittest.mock import patch
        import os
        meta = self.path.lstat()
        with patch.object(Path, "read_text", self.boot), patch.object(
                Path, "lstat", return_value=Mock(st_mode=meta.st_mode, st_uid=0, st_nlink=meta.st_nlink)):
            self.migrate("verify")

    def test_new_bans_allowed_checkpoint_retained_until_outer_cleanup(self):
        self.rows.update(self.lib["addresses"](["192.0.2.99"]))
        self.verify()
        self.assertTrue(self.path.exists())

    def test_wrong_direction_or_task_is_rejected(self):
        self.target = "follow"
        with self.assertRaisesRegex(ValueError, "不属于"):
            self.verify()

    def test_live_and_persistent_must_agree_before_and_after_reboot(self):
        original = self.path.read_bytes()
        self.db.execute.side_effect = lambda *a: []
        with self.assertRaisesRegex(ValueError, "不一致"):
            self.verify()
        self.assertEqual(self.path.read_bytes(), original)
        self.path.unlink()
        with self.assertRaisesRegex(ValueError, "不一致"):
            self.migrate("save")
        self.assertFalse(self.path.exists())

    def test_empty_replacement_db_or_same_size_substitution_fails(self):
        before = self.path.read_bytes()
        self.rows.clear()
        for additions in ([], ["192.0.2.8", "2001:db8::3"]):
            self.rows.update(self.lib["addresses"](additions))
            with self.assertRaisesRegex(ValueError, "缺少"):
                self.verify()
            self.assertEqual(before, self.path.read_bytes())

    def test_same_boot_keeps_checkpoint(self):
        self.boot.return_value = "boot-a"
        with self.assertRaisesRegex(ValueError, "尚未重启"):
            self.verify()
        self.assertTrue(self.path.exists())

    def test_foreign_checkpoint_never_removed(self):
        self.path.write_bytes(self.path.read_bytes()[:-1])
        with self.assertRaisesRegex(ValueError, "校验失败"):
            self.verify()
        self.assertTrue(self.path.exists())

    def test_checkpoint_symlink_is_rejected(self):
        target = self.path.with_name("original")
        self.path.rename(target)
        self.path.symlink_to(target)
        with self.assertRaisesRegex(ValueError, "权限异常"):
            self.verify()
        self.assertTrue(self.path.is_symlink())
