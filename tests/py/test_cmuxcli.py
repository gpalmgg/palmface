"""Cmux.new_workspace waits for the new row to show in list, and names its ref on timeout."""
import os
import unittest
from unittest import mock

import rows_testlib as rt  # noqa: F401  (puts src/ on sys.path)
from agent_rows import cmuxcli


class NewWorkspaceWait(unittest.TestCase):
    def make(self, run_out, lists):
        c = cmuxcli.Cmux(path="/nonexistent/cmux")
        c.run = mock.Mock(return_value=run_out)
        c.list = mock.Mock(side_effect=lists)
        return c

    def test_default_wait_is_long_enough_for_a_loaded_machine(self):
        import inspect
        self.assertGreaterEqual(inspect.signature(cmuxcli.Cmux.new_workspace).parameters["wait_s"].default, 30.0)

    def test_row_that_shows_after_a_lag_is_found(self):
        row = {"id": "AAAAAAAA-0000-0000-0000-000000000001", "ref": "workspace:7", "title": "🧪 stub x"}
        c = self.make("OK workspace:7\n", [[], [], [row]])
        with mock.patch.object(cmuxcli.time, "sleep"):
            self.assertEqual(c.new_workspace("🧪 stub x", wait_s=30.0), row["id"])
        self.assertEqual(c.list.call_count, 3)

    def test_timeout_names_the_ref(self):
        c = self.make("OK workspace:42\n", None)
        c.list = mock.Mock(return_value=[])
        with mock.patch.object(cmuxcli.time, "sleep"):
            with self.assertRaises(cmuxcli.CmuxError) as cm:
                c.new_workspace("🧪 stub x", wait_s=0.0)
        self.assertIn("workspace:42", str(cm.exception))


if __name__ == "__main__":
    unittest.main()
