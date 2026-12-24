"""palmface-rows sleep against the stub cmux and the stub claude."""
import os
import re
import unittest
import uuid

import rows_testlib as rt


class Sleep(rt.RowsTestCase):
    def row(self, title="🧪 scratch a", color=None):
        ws = rt.new_uuid()
        self.set_cmux([{"id": ws, "title": title, "custom_color": color}], selected=ws)
        return ws

    def sends(self):
        return [c for c in self.calls() if c["argv"][0] in ("send", "send-key")]

    def test_busy_is_refused_and_untouched(self):
        ws = self.row()
        p = self.start_claude(ws, status="busy")
        rc, out, err = self.agent_row("sleep", "--workspace", ws)
        self.assertEqual(rc, 1)
        self.assertEqual(err.strip().splitlines(), ["busy: working now"])
        self.assertIsNone(p.poll())
        self.assertEqual(self.sends(), [])
        self.assertFalse(any(e.get("event") == "sigterm" for e in self.agent_events()))

    def test_running_command_is_refused(self):
        ws = self.row()
        p = self.start_claude(ws, mode="snapshot-child")
        rc, out, err = self.agent_row("sleep", "--workspace", ws)
        self.assertEqual(rc, 1)
        self.assertEqual(err.strip(), "running a command (a Bash tool call)")
        self.assertIsNone(p.poll())
        self.assertEqual(self.sends(), [])
        self.assertIsNone(self.row_record(ws))

    def test_idle_is_slept(self):
        ws = self.row()
        surface = rt.new_uuid()
        sid = str(uuid.uuid4())
        p = self.start_claude(ws, args=["--model", "opus", "--add-dir", "/tmp/x", "--session-id", sid],
                              surface=surface)
        rc, out, err = self.agent_row("sleep", "--workspace", ws, timeout=60)
        self.assertEqual(rc, 0, err)
        self.assertIsNotNone(rt.wait_until(lambda: p.poll() is not None, 15))
        rec = self.row_record(ws)
        self.assertEqual(rec["sid"], sid)
        self.assertEqual(os.path.realpath(rec["cwd"]), os.path.realpath(self.work))
        self.assertEqual(rec["name"], "🧪 stub name")
        self.assertEqual(rec["flags"], ["--model", "opus", "--add-dir", "/tmp/x"])
        self.assertEqual(rec["state"], "asleep")
        self.assertEqual(rec["title_before"], "🧪 scratch a")
        self.assertEqual(rec["surface"], surface)
        sends = self.sends()
        self.assertEqual([c["argv"][0] for c in sends], ["send", "send-key"])
        line = sends[0]["argv"][-1]
        self.assertEqual(line, "'%s' card '%s'" % (rt.BIN, ws))
        self.assertEqual(sends[1]["argv"][-1], "enter")
        for c in sends:
            self.assertEqual(c["argv"][c["argv"].index("--surface") + 1], surface)
        exit_ts = [e["ts"] for e in self.agent_events() if e.get("event") == "exit" and e.get("pid") == p.pid]
        self.assertTrue(exit_ts)
        self.assertGreater(sends[0]["ts"], exit_ts[0])     # typed only after the claude ended

    def test_asleep_title_is_the_rows_own_name_and_stable(self):
        titles = []
        for session_name in ("stub-3f", "stub-9a"):
            ws = self.row(title="🧪 stub name")
            self.start_claude(ws, name=session_name)
            rc, out, err = self.agent_row("sleep", "--workspace", ws, timeout=60)
            self.assertEqual(rc, 0, err)
            self.assertEqual(out.strip(), "asleep: stub name")
            rec = self.row_record(ws)
            self.assertEqual(rec["name"], session_name)      # the record keeps it; it is just not shown
            from agent_rows.names import display_name
            titles.append(display_name(rec))
        self.assertEqual(titles, ["stub name", "stub name"])

    def test_asleep_line_falls_back_to_the_name_flag_then_the_folder(self):
        ws = self.row()
        self.set_cmux([{"id": ws, "title": "plain", "custom_title": None}], selected=ws)
        self.start_claude(ws, name="stub-3f", args=["--name", "named", "--session-id", str(uuid.uuid4())])
        rc, out, err = self.agent_row("sleep", "--workspace", ws, timeout=60)
        self.assertEqual(rc, 0, err)
        self.assertEqual(out.strip(), "asleep: named")
        ws2 = rt.new_uuid()
        self.set_cmux([{"id": ws2, "title": "plain", "custom_title": None}], selected=ws2)
        self.start_claude(ws2, name="stub-9a")
        rc, out, err = self.agent_row("sleep", "--workspace", ws2, timeout=60)
        self.assertEqual(rc, 0, err)
        self.assertEqual(out.strip(), "asleep: " + os.path.basename(self.work.rstrip("/")))

    def test_waiting_is_slept_without_opt_in(self):
        ws = self.row()
        p = self.start_claude(ws, status="waiting")
        rc, out, err = self.agent_row("sleep", "--workspace", ws)
        self.assertEqual(rc, 0, err)
        self.assertIsNotNone(rt.wait_until(lambda: p.poll() is not None, 15))

    def test_sigterm_ignored_means_no_further_steps(self):
        ws = self.row()
        p = self.start_claude(ws, mode="ignore-term")
        rc, out, err = self.agent_row("sleep", "--workspace", ws, env={"AGENT_ROW_KILL_WAIT_S": "1.5"})
        self.assertEqual(rc, 1)
        self.assertIn("still alive after", err)
        self.assertIn("nothing else was changed", err)
        self.assertIsNone(p.poll())                        # nothing stronger than SIGTERM was sent
        self.assertEqual(self.sends(), [])
        self.assertEqual(self.row_record(ws)["state"], "awake")

    def test_record_written_before_the_kill(self):
        ws = self.row()
        p = self.start_claude(ws, mode="ignore-term")
        self.agent_row("sleep", "--workspace", ws, env={"AGENT_ROW_KILL_WAIT_S": "0.5"})
        ignored = [e for e in self.agent_events() if e.get("event") == "sigterm-ignored"]
        self.assertTrue(ignored)
        rec_path = os.path.join(self.state_dir, "rows", ws + ".json")
        self.assertLess(os.stat(rec_path).st_mtime, ignored[0]["ts"] + 0.5)

    def test_no_claude_in_row(self):
        ws = self.row()
        self.start_claude(rt.new_uuid())
        rc, out, err = self.agent_row("sleep", "--workspace", ws)
        self.assertEqual((rc, err.strip()), (1, "no claude in this row"))

    def test_two_claudes_are_ambiguous(self):
        ws = self.row()
        self.start_claude(ws)
        self.start_claude(ws)
        rc, out, err = self.agent_row("sleep", "--workspace", ws)
        self.assertEqual((rc, err.strip()), (1, "ambiguous: 2 claudes in this row"))

    def test_cmux_unreachable(self):
        ws = self.row()
        p = self.start_claude(ws)
        rc, out, err = self.agent_row("sleep", "--workspace", ws, env={"STUB_CMUX_FAIL": "*"})
        self.assertEqual((rc, err.strip()), (1, "cmux: not reachable (socket mode?)"))
        self.assertIsNone(p.poll())

    def test_flag_refusal(self):
        ws = self.row()
        p = self.start_claude(ws, args=["--append-system-prompt", "be", "nice"])
        rc, out, err = self.agent_row("sleep", "--workspace", ws)
        self.assertEqual((rc, err.strip()), (1, "flags: cannot replay --append-system-prompt"))
        self.assertIsNone(p.poll())

    def test_already_asleep(self):
        ws = self.row()
        self.start_claude(ws)
        card = self.start_claude(rt.new_uuid(), sessions=False)   # any live pid stands in for a card
        self.write_record(ws, state="asleep", card_pid=card.pid)
        rc, out, err = self.agent_row("sleep", "--workspace", ws)
        self.assertEqual((rc, err.strip()), (1, "already asleep"))

    def test_default_workspace_from_env_and_usage(self):
        ws = self.row()
        p = self.start_claude(ws)
        rc, out, err = self.agent_row("sleep")
        self.assertEqual(rc, 2)
        rc, out, err = self.agent_row("sleep", env={"CMUX_WORKSPACE_ID": ws})
        self.assertEqual(rc, 0, err)
        self.assertIsNotNone(rt.wait_until(lambda: p.poll() is not None, 15))

    def test_only_the_cli_calls_the_sleep_logic(self):
        # no timer, loop or idle rule sleeps a session; only the CLI calls cmd_sleep
        src = os.path.join(rt.SRC, "agent_rows")
        callers = []
        for n in sorted(os.listdir(src)):
            if n.endswith(".py"):
                with open(os.path.join(src, n)) as f:
                    text = f.read()
                if re.search(r"\bcmd_sleep\b", text):
                    callers.append(n)
                self.assertNotRegex(text, r"(?m)^[^#\n]*\bSIGKILL\b", n)
        self.assertEqual(callers, ["cli.py", "sleep.py"])


if __name__ == "__main__":
    unittest.main()
