"""procs.py: the claude of a row by CMUX_WORKSPACE_ID, descendants, live session ids."""
import os
import unittest
import uuid
from unittest import mock

import rows_testlib as rt
from agent_rows import procs


class Procs(rt.RowsTestCase):
    def setUp(self):
        rt.RowsTestCase.setUp(self)
        self.patch = mock.patch.dict(os.environ, {"AGENT_ROW_SESSIONS_DIR": self.sessions})
        self.patch.start()

    def tearDown(self):
        self.patch.stop()
        rt.RowsTestCase.tearDown(self)

    def test_find_claude_by_workspace_env(self):
        a, b = rt.new_uuid(), rt.new_uuid()
        pa = self.start_claude(a)
        self.start_claude(b)
        hits = procs.find_claude(a)
        self.assertEqual([h[0] for h in hits], [pa.pid])
        self.assertEqual(hits[0][1]["status"], "idle")
        self.assertEqual(procs.find_claude(rt.new_uuid()), [])

    def test_two_matches_are_both_returned(self):
        a = rt.new_uuid()
        self.start_claude(a)
        self.start_claude(a)
        self.assertEqual(len(procs.find_claude(a)), 2)

    def test_dead_pid_with_a_session_file_is_ignored(self):
        a = rt.new_uuid()
        p = self.start_claude(a, mode="ignore-term")
        p.kill()
        p.wait()
        # the stub could not remove its file: it is stale now
        self.assertTrue(os.path.exists(os.path.join(self.sessions, "%d.json" % p.pid)))
        self.assertEqual(procs.find_claude(a), [])

    def test_descendants_and_running_command(self):
        a = rt.new_uuid()
        p = self.start_claude(a, mode="child")
        kids = procs.descendants(p.pid)
        self.assertEqual(len(kids), 1)
        self.assertTrue(any("stub-mcp-child" in c for c in procs.commands_of(kids)))
        self.assertFalse(procs.running_command(p.pid))
        q = self.start_claude(a, mode="snapshot-child")
        self.assertTrue(procs.running_command(q.pid))
        self.assertGreater(procs.rss_kb([q.pid] + procs.descendants(q.pid)), 0)

    def test_argv_and_env_value(self):
        a, s = rt.new_uuid(), rt.new_uuid()
        p = self.start_claude(a, args=["--model", "sonnet", "--add-dir", "/tmp/x"], surface=s)
        argv = procs.argv_of(p.pid)
        self.assertEqual(argv[-4:], ["--model", "sonnet", "--add-dir", "/tmp/x"])
        self.assertEqual(procs.env_value(p.pid, "CMUX_SURFACE_ID"), s)
        self.assertTrue(procs.env_has(p.pid, "CMUX_WORKSPACE_ID", a))
        self.assertIn(os.getpid(), procs.ancestors(p.pid))

    def test_is_live_sid(self):
        sid = str(uuid.uuid4())
        p = self.start_claude(rt.new_uuid(), args=["--session-id", sid])
        self.assertTrue(procs.is_live_sid(sid))
        self.assertFalse(procs.is_live_sid(sid, exclude=[p.pid]))
        self.assertFalse(procs.is_live_sid(str(uuid.uuid4())))
        p.terminate()
        p.wait()
        self.assertFalse(procs.is_live_sid(sid))

    def test_is_live_sid_by_resume_args(self):
        sid = str(uuid.uuid4())
        self.start_claude(rt.new_uuid(), args=["--resume", sid], sessions=False)
        self.assertTrue(rt.wait_until(lambda: procs.is_live_sid(sid), 3))


if __name__ == "__main__":
    unittest.main()
