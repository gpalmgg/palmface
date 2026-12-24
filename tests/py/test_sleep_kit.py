"""The kit's own checks of the sleep look, not ported, counted in tests/py/KIT.tsv.

A card that ends without a wake gives the row its own look back and marks the record awake; sleep
never records a leftover sleep look as the row's own; sleep-pick offers a row whose card is dead.
They run on the stub cmux and the stub claude (and a stub fzf for sleep-pick) through the same
harness as test_card and test_sleep (base classes only, so no test runs twice).
"""
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest
import uuid

import rows_testlib as rt
from test_card import CardBase

GRAY = "#3E4B5E"     # what the stub cmux stores for Charcoal


class SleepKitBase(CardBase):
    def row(self, title="🧪 prove row", color=None):
        ws, other = rt.new_uuid(), rt.new_uuid()
        self.set_cmux([{"id": ws, "title": title, "custom_color": color}, {"id": other}], selected=other)
        return ws

    def cmux_row(self, ws):
        for w in self.cmux_state_now().get("workspaces", []):
            if w["id"] == ws:
                return w
        return None

    def end_card_by_sigterm(self, ws):
        pid, fd = self.spawn_card(ws)
        self.assertTrue(self.read_until(pid, fd, "wakes it"), self.out[pid])
        os.kill(pid, signal.SIGTERM)
        self.assertTrue(self.read_until(pid, fd, "To get it back"), self.out[pid])
        self.assertTrue(rt.wait_until(lambda: not self.card_alive(pid), 10))
        return pid, self.out[pid].decode("utf-8", "replace")


class CardEndedWithoutWake(SleepKitBase):
    def check_ended(self, **kw):
        ws = self.row()
        rec0 = self.write_record(ws, title_custom=True, title_before="🧪 prove row", **kw)
        pid, text = self.end_card_by_sigterm(ws)
        a = self.argvs()
        rec = self.row_record(ws)
        self.assertEqual(rec["state"], "awake")
        self.assertIsNone(rec["card_pid"])
        self.assertEqual(rec["title_before"], "🧪 prove row")     # kept for the next sleep
        self.assertFalse(os.path.exists(os.path.join(self.state_dir, "rows", "asleep", ws)))
        self.assertIn(["workspace-action", "--action", "rename", "--workspace", ws, "--title", "🧪 prove row"], a)
        self.assertIn(["clear-status", "agent_row", "--workspace", ws], a)
        self.assertIn("card ended; the session is not running", text)
        self.assertIn("--resume %s" % rec0["sid"], text)
        self.assertNotIn("still asleep", text)
        w = self.cmux_row(ws)
        self.assertEqual(w["title"], "🧪 prove row")
        return ws, a, w

    def test_sigterm_gives_the_row_its_own_look_back(self):
        ws, a, w = self.check_ended(color_before=None)
        self.assertIn(["workspace-action", "--action", "clear-color", "--workspace", ws], a)
        self.assertIsNone(w["custom_color"])

    def test_sigterm_restores_the_color_the_row_had(self):
        ws, a, w = self.check_ended(color_before="#C0392B")
        self.assertIn(["workspace-action", "--action", "set-color", "--workspace", ws, "--color", "#C0392B"], a)
        self.assertEqual(w["custom_color"], "#C0392B")

    def test_cbreak_and_drain_happen_before_the_prompt_is_printed(self):
        """No input may be discarded after "wakes it" is on screen: tty_on and drain come first,
        and the wait loop runs after the prompt without a second tty_on or drain."""
        from unittest import mock
        from agent_rows import card
        ws = rt.new_uuid()
        self.set_cmux([ws])
        self.write_record(ws)
        events = []
        sigs = dict((s, signal.getsignal(s)) for s in (signal.SIGTERM, signal.SIGHUP))
        env = dict((k, self.env[k]) for k in ("AGENT_ROW_STATE_DIR", "AGENT_ROW_CMUX", "STUB_CMUX_STATE", "STUB_CMUX_LOG"))

        def say(text):
            events.append("say:" + text.strip())

        def run(self_):
            events.append("run")
            return 0

        try:
            with mock.patch.dict(os.environ, env), \
                    mock.patch.object(card.Card, "tty_on", lambda self_: events.append("tty_on")), \
                    mock.patch.object(card.Card, "tty_off", lambda self_: events.append("tty_off")), \
                    mock.patch.object(card.Card, "run", run), \
                    mock.patch.object(card, "drain", lambda fd: events.append("drain")), \
                    mock.patch.object(card, "ensure_poller", lambda: None), \
                    mock.patch.object(card, "_say", say):
                self.assertEqual(card.cmd_card(ws), 0)
        finally:
            for sg, h in sigs.items():
                signal.signal(sg, h)
        prompt = events.index("say:Enter or a click wakes it")
        self.assertLess(events.index("tty_on"), events.index("drain"))
        self.assertLess(events.index("drain"), min(i for i, e in enumerate(events) if e.startswith("say:")))
        self.assertEqual(events.count("tty_on"), 1)
        after = events[prompt + 1:]
        self.assertEqual(after[0], "run")
        self.assertNotIn("tty_on", after)
        self.assertEqual([e for e in after if e == "drain"], ["drain"])   # only the exit-path drain, after run
        self.assertEqual(after.index("drain"), after.index("run") + 1)


class NeverRecordTheSleepLook(SleepKitBase):
    def test_leftover_gray_look_is_not_recorded(self):
        ws = self.row(title="💤 prove row", color=GRAY)
        self.write_record(ws, state="asleep", card_pid=None, title_before="🧪 prove row",
                          title_custom=True, color_before=None)
        p = self.start_claude(ws)
        rc, out, err = self.agent_row("sleep", "--workspace", ws, timeout=60)
        self.assertEqual(rc, 0, err)
        self.assertIsNotNone(rt.wait_until(lambda: p.poll() is not None, 15))
        rec = self.row_record(ws)
        self.assertEqual(rec["title_before"], "🧪 prove row")
        self.assertTrue(rec["title_custom"])
        self.assertIsNone(rec["color_before"])
        self.assertEqual(rec["state"], "asleep")

    def test_leftover_gray_look_without_an_earlier_record_is_stripped(self):
        ws = self.row(title="💤 x", color=GRAY)
        p = self.start_claude(ws)
        rc, out, err = self.agent_row("sleep", "--workspace", ws, timeout=60)
        self.assertEqual(rc, 0, err)
        self.assertIsNotNone(rt.wait_until(lambda: p.poll() is not None, 15))
        rec = self.row_record(ws)
        self.assertEqual(rec["title_before"], "x")
        self.assertIsNone(rec["color_before"])

    def test_an_ordinary_row_is_recorded_as_it_is(self):
        ws = self.row(title="🧪 prove row", color="#C0392B")
        p = self.start_claude(ws)
        rc, out, err = self.agent_row("sleep", "--workspace", ws, timeout=60)
        self.assertEqual(rc, 0, err)
        self.assertIsNotNone(rt.wait_until(lambda: p.poll() is not None, 15))
        rec = self.row_record(ws)
        self.assertEqual(rec["title_before"], "🧪 prove row")
        self.assertEqual(rec["color_before"], "#C0392B")


class SleepPickOffers(SleepKitBase):
    def pick(self):
        fzfbin = os.path.join(self.tmp, "fzfbin")
        os.makedirs(fzfbin, exist_ok=True)
        saw = os.path.join(self.tmp, "fzf-saw")
        fzf = os.path.join(fzfbin, "fzf")
        with open(fzf, "w") as f:
            f.write("#!/bin/sh\ncat > '%s'\nexit 1\n" % saw)
        os.chmod(fzf, 0o755)
        env = {"PATH": fzfbin + os.pathsep + self.env["PATH"]}
        rc, out, err = self.agent_row("sleep-pick", env=env)
        try:
            seen = rt.slurp(saw)
        except OSError:
            seen = None
        return rc, out, seen

    def test_a_dead_card_with_a_live_claude_is_offered(self):
        ws = self.row()
        self.write_record(ws, state="asleep", card_pid=None)
        self.start_claude(ws)
        rc, out, seen = self.pick()
        self.assertIsNotNone(seen, out)
        self.assertIn(ws, seen)

    def test_a_live_card_is_not_offered(self):
        ws = self.row()
        self.write_record(ws, state="asleep", card_pid=os.getpid())
        self.start_claude(ws)
        rc, out, seen = self.pick()
        self.assertIsNone(seen)
        self.assertIn("no awake rows with a claude", out)


class CardEndedThenResumedByHand(SleepKitBase):
    def test_second_sleep_and_wake_restore_the_rows_own_look(self):
        ws = self.row()
        sid = str(uuid.uuid4())
        p1 = self.start_claude(ws, args=["--model", "opus", "--session-id", sid])
        rc, out, err = self.agent_row("sleep", "--workspace", ws, timeout=60)
        self.assertEqual(rc, 0, err)
        self.assertIsNotNone(rt.wait_until(lambda: p1.poll() is not None, 15))
        self.end_card_by_sigterm(ws)
        self.assertEqual(self.row_record(ws)["state"], "awake")
        w = self.cmux_row(ws)
        self.assertEqual((w["title"], w["custom_color"]), ("🧪 prove row", None))
        # the owner runs the printed line
        p2 = self.start_claude(ws, args=["--resume", sid, "--model", "opus"])
        rc, out, err = self.agent_row("sleep", "--workspace", ws, timeout=60)
        self.assertEqual(rc, 0, err)
        self.assertIsNotNone(rt.wait_until(lambda: p2.poll() is not None, 15))
        rec = self.row_record(ws)
        self.assertEqual(rec["title_before"], "🧪 prove row")
        self.assertIsNone(rec["color_before"])
        mark = len(self.calls())
        pid, fd = self.spawn_card(ws)
        self.assertTrue(self.read_until(pid, fd, "wakes it"), self.out[pid])
        os.write(fd, b"\r")
        self.assertTrue(rt.wait_until(lambda: self.woke(pid), 10), self.pump(pid, fd, 0.2))
        a = [c["argv"] for c in self.calls()[mark:]]
        self.assertIn(["workspace-action", "--action", "rename", "--workspace", ws, "--title", "🧪 prove row"], a)
        self.assertIn(["workspace-action", "--action", "clear-color", "--workspace", ws], a)
        w = self.cmux_row(ws)
        self.assertEqual((w["title"], w["custom_color"]), ("🧪 prove row", None))


# The poller lock. Held with flock on poller.lock for the poller's whole life, so a poller that
# looks while the holder has taken the lock but not yet written its pid still gets False (the old
# O_EXCL lock read that empty file as stale and a second poller took it). Each check runs the real
# poller._take_lock in separate processes.
HOLDER = """
import os, sys, time
sys.path.insert(0, sys.argv[1])
from agent_rows import poller
lock, mode = sys.argv[2], sys.argv[3]
if mode == "pause":     # stop at the step between taking the lock and writing the pid (either lock code)
    def slow(*a, **k):
        print("paused", flush=True)
        time.sleep(30)
    os.fdopen = slow
    os.ftruncate = slow
got = poller._take_lock(lock)
print("got %s" % got, flush=True)
if mode == "hold":
    time.sleep(60)
"""
TAKER = """
import os, sys
sys.path.insert(0, sys.argv[1])
from agent_rows import poller, state
lock = sys.argv[2]
got = poller._take_lock(lock)
print("%s %s" % (got, state.read_pid_file(lock) == os.getpid()), flush=True)
"""


class PollerLock(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="palmface-lock.")
        self.lock = os.path.join(self.d, "poller.lock")
        self.kids = []
        self.env = {"PATH": "/usr/bin:/bin", "AGENT_ROW_STATE_DIR": self.d, "PYTHONDONTWRITEBYTECODE": "1"}

    def tearDown(self):
        for k in self.kids:
            if k.poll() is None:
                k.kill()
            k.wait()
            k.stdout.close()
        shutil.rmtree(self.d, ignore_errors=True)

    def start(self, code, *args):
        k = subprocess.Popen([sys.executable, "-I", "-B", "-c", code, rt.SRC, self.lock] + list(args),
                             stdout=subprocess.PIPE, env=self.env, universal_newlines=True)
        self.kids.append(k)
        return k

    def line(self, k):
        return k.stdout.readline().strip()

    def take(self):
        k = self.start(TAKER)
        out = self.line(k)
        k.wait()
        return out

    def test_a_second_poller_is_refused_while_the_first_has_not_written_its_pid(self):
        h = self.start(HOLDER, "pause")
        self.assertEqual(self.line(h), "paused", "the holder never reached the pause")
        self.assertEqual(os.path.getsize(self.lock), 0)     # the lock exists and names nobody yet
        self.assertEqual(self.take(), "False False")
        self.assertEqual(os.path.getsize(self.lock), 0)     # the refused caller left it alone

    def test_a_second_poller_is_refused_while_the_first_runs(self):
        h = self.start(HOLDER, "hold")
        self.assertEqual(self.line(h), "got True")
        self.assertEqual(int(open(self.lock).read()), h.pid)
        self.assertEqual(self.take(), "False False")
        self.assertEqual(int(open(self.lock).read()), h.pid)

    def test_an_empty_or_dead_pid_lock_with_no_holder_is_taken(self):
        for text in ("", "999999\n", "garbage"):
            with open(self.lock, "w") as f:
                f.write(text)
            self.assertEqual(self.take(), "True True", repr(text))
            os.unlink(self.lock)

    def test_the_lock_is_free_when_the_holder_exits(self):
        h = self.start(HOLDER, "once")
        self.assertEqual(self.line(h), "got True")
        h.wait()
        self.assertEqual(self.take(), "True True")          # the file is left behind, but nobody holds it

    def test_the_lock_is_free_when_the_holder_is_killed(self):
        h = self.start(HOLDER, "hold")
        self.assertEqual(self.line(h), "got True")
        h.send_signal(signal.SIGKILL)
        h.wait()
        self.assertEqual(self.take(), "True True")

