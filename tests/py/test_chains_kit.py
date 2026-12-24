"""The kit's own checks of chains.end_kind, not ported, counted in tests/py/KIT.tsv.

end_kind reads the tail of a chain's chain.log and says how the last run ended: "done", "needs you" or
"stopped". These pin the three kinds from the `run ends:` reasons, the `chain exited N` fallback, and
that only the last run counts.
"""
import unittest

import rows_testlib  # noqa: F401  (puts cmux/lib on sys.path)
from agent_rows import chains


def ends(reason, code):
    """The real ending: the loop logs `run ends: <reason> (exit N)`, the tmux command appends `chain exited N`."""
    return "2026-12-12 10:00:01 run ends: %s (exit %d)\nchain exited %d\n" % (reason, code, code)


class EndKindTests(unittest.TestCase):
    def test_the_three_kinds_come_from_the_run_ends_reason(self):
        k = chains.end_kind
        self.assertEqual(k(ends("done: every session through s5 ran", 0)), "done")
        self.assertEqual(k(ends("gate: HUMAN GATE in v3-session-prompt.md", 10)), "needs you")
        self.assertEqual(k(ends("gave up: s2: no handoff", 5)), "stopped")
        self.assertEqual(k(ends("dirty tree before s2", 3)), "stopped")
        # the reason decides, not the exit number that follows it
        self.assertEqual(k(ends("gate: g", 0)), "needs you")
        self.assertEqual(k(ends("done: d", 10)), "done")
        # ended_ok is end_kind == "done"
        self.assertTrue(chains.ended_ok(ends("done: d", 0)))
        self.assertFalse(chains.ended_ok(ends("gate: g", 10)))

    def test_no_reason_line_falls_back_to_the_exit_number(self):
        k = chains.end_kind
        self.assertEqual(k("x s4: handoff written\nchain exited 0\n"), "done")
        self.assertEqual(k("x s4: handoff written\nchain exited 10\n"), "needs you")
        self.assertEqual(k("x s4: handoff written\nchain exited 5\n"), "stopped")
        self.assertEqual(k("chain exited 1"), "stopped")

    def test_only_the_last_run_counts(self):
        k = chains.end_kind
        done = ends("done: every session through s3 ran", 0)
        gate = ends("gate: g", 10)
        # an earlier run's reason does not leak into a later run that logged none
        self.assertEqual(k(done + "x s4: start at 2026-12-12 11:00\nchain exited 10\n"), "needs you")
        self.assertEqual(k(gate + "x s4: start at 2026-12-12 11:00\nchain exited 0\n"), "done")
        self.assertEqual(k(done + "x s4: start at 2026-12-12 11:00\nchain exited 5\n"), "stopped")
        # a run still going (no closing line yet) is not done
        self.assertEqual(k(done + "x s4: start at 2026-12-12 11:00\n"), "stopped")
        # the last run's own reason wins over an earlier one
        self.assertEqual(k(done + ends("gave up: s4", 5)), "stopped")
        self.assertEqual(k(gate + done), "done")

    def test_empty_and_missing_text_is_stopped(self):
        self.assertEqual(chains.end_kind(""), "stopped")
        self.assertEqual(chains.end_kind(None), "stopped")
        self.assertEqual(chains.end_kind("\n\n"), "stopped")


if __name__ == "__main__":
    unittest.main()
