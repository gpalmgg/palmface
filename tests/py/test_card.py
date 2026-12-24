"""The card under a pty, the dwell rule, no double run, the stdin drain, the poller."""
import json
import os
import pty
import re
import select
import signal
import subprocess
import sys
import threading
import time
import unittest
import uuid

import rows_testlib as rt
from agent_rows import procs


class CardBase(rt.RowsTestCase):
    def setUp(self):
        rt.RowsTestCase.setUp(self)
        self.fds = []
        self.out = {}
        self._focus = None
        self._focus_stop = threading.Event()
        self._focus_thread = None

    def tearDown(self):
        self._focus_stop.set()
        if self._focus_thread:
            self._focus_thread.join(2)
        rt.RowsTestCase.tearDown(self)

    # -------------------------------------------------------------- pty card
    def spawn_card(self, ws, env=None):
        e = dict(self.env)
        if env:
            e.update(env)
        pid, fd = pty.fork()
        if pid == 0:
            try:
                os.execve(sys.executable, [sys.executable, rt.BIN, "card", ws], e)
            finally:
                os._exit(127)
        self.extra_pids.append(pid)
        self.fds.append(fd)
        self.out[pid] = b""
        return pid, fd

    def pump(self, pid, fd, timeout=0.0):
        end = time.time() + timeout
        while True:
            r, _, _ = select.select([fd], [], [], max(0.0, end - time.time()))
            if not r:
                break
            try:
                b = os.read(fd, 4096)
            except OSError:
                break
            if not b:
                break
            self.out[pid] += b
            if time.time() >= end:
                break
        return self.out[pid].decode("utf-8", "replace")

    def read_until(self, pid, fd, text, timeout=10.0):
        end = time.time() + timeout
        while time.time() < end:
            if text in self.pump(pid, fd, 0.1):
                return True
        return text in self.pump(pid, fd, 0.0)

    def card_alive(self, pid):
        try:
            done, _ = os.waitpid(pid, os.WNOHANG)
        except ChildProcessError:
            return False
        return done == 0

    def woke(self, pid):
        return [e for e in self.agent_events() if e.get("event") == "start" and e.get("pid") == pid]

    # -------------------------------------------------------------- fake poller (the test)
    def fake_poller(self):
        with open(os.path.join(self.state_dir, "poller.pid"), "w") as f:
            f.write("%d\n" % os.getpid())

        def run():
            while not self._focus_stop.is_set():
                if self._focus is not None:
                    focused, since = self._focus
                    path = os.path.join(self.state_dir, "focus.json")
                    with open(path + ".t", "w") as f:
                        json.dump({"v": 1, "focused": focused, "since": since, "ts": time.time(),
                                   "pid": os.getpid()}, f)
                    os.replace(path + ".t", path)
                time.sleep(0.03)

        self._focus_thread = threading.Thread(target=run, daemon=True)
        self._focus_thread.start()

    def set_focus(self, ws):
        t = time.time()
        self._focus = (ws, t)
        return t


class CardStableName(CardBase):
    """The asleep title comes from the row's own title, never the session-file name."""

    def card_title(self, **kw):
        ws, other = rt.new_uuid(), rt.new_uuid()
        self.set_cmux([{"id": ws, "title": "🧪 scratch a"}, {"id": other}], selected=other)
        self.write_record(ws, **kw)
        pid, fd = self.spawn_card(ws)
        self.assertTrue(self.read_until(pid, fd, "Enter or a click wakes it"), self.out[pid])
        text = self.out[pid].decode("utf-8", "replace")
        return ws, pid, self.argvs(), re.sub("\x1b\\]2;[^\x07]*\x07", "", text)    # the title sequence is not a card line

    def renamed(self, ws, title, argvs):
        return ["workspace-action", "--action", "rename", "--workspace", ws, "--title", title] in argvs

    def test_row_title_wins_over_the_session_file_name(self):
        ws, pid, a, text = self.card_title(title_custom=True, title_before="🧪 stub name", name="stub-3f")
        self.assertTrue(self.renamed(ws, "💤 stub name", a), a)
        self.assertEqual(text.replace("\x1b[3J\x1b[H\x1b[2J", "").splitlines()[0].strip(), "💤 stub name")
        self.assertNotIn("stub-3f", text)

    def test_idempotent_for_a_title_that_already_starts_with_the_sleep_symbol(self):
        ws, pid, a, text = self.card_title(title_custom=True, title_before="💤 stub name", name="stub-3f")
        self.assertTrue(self.renamed(ws, "💤 stub name", a), a)

    def test_name_flag_is_the_fallback(self):
        for flags in (["--name", "named row"], ["--name=named row"]):
            ws, pid, a, text = self.card_title(title_custom=False, title_before="", name="stub-3f", flags=flags)
            self.assertTrue(self.renamed(ws, "💤 named row", a), a)

    def test_folder_is_the_fallback_without_a_custom_title(self):
        ws, pid, a, text = self.card_title(title_custom=False, title_before="🧪 scratch a", name="stub-3f")
        self.assertTrue(self.renamed(ws, "💤 " + os.path.basename(self.work.rstrip("/")), a), a)
        self.assertNotIn("stub-3f", text)


class CardTabTitle(CardBase):
    """The terminal tab must not keep the typed card command (path and UUID)."""

    def titles(self, raw):
        return re.findall("\x1b\\]2;([^\x07]*)\x07", raw.decode("utf-8", "replace"))

    def test_asleep_title_at_start_and_restore_before_the_exec(self):
        ws, other = rt.new_uuid(), rt.new_uuid()
        self.set_cmux([{"id": ws, "title": "🧪 scratch a"}, {"id": other}], selected=other)
        self.write_record(ws, title_custom=True, title_before="🧪 scratch a")
        pid, fd = self.spawn_card(ws)
        self.assertTrue(self.read_until(pid, fd, "Enter or a click wakes it"), self.out[pid])
        self.assertEqual(self.titles(self.out[pid]), ["💤 scratch a"])
        self.assertEqual(self.out[pid].index("💤 scratch a".encode()), self.out[pid].index(b"\x1b]2;") + 4)
        os.write(fd, b"\r")
        self.assertTrue(rt.wait_until(lambda: self.woke(pid), 10), self.pump(pid, fd, 0.2))
        self.pump(pid, fd, 0.3)
        raw = self.out[pid]
        self.assertEqual(self.titles(raw), ["💤 scratch a", "🧪 scratch a"])
        for t in self.titles(raw):
            self.assertNotIn("palmface-rows", t)
            self.assertNotIn(ws, t)
            self.assertNotIn(ws.lower(), t)
            self.assertNotIn("card", t)

    def test_click_dwell_wake_also_restores_the_title_before_the_exec(self):
        ws, other = rt.new_uuid(), rt.new_uuid()
        self.set_cmux([{"id": ws, "title": "🧪 scratch a"}, {"id": other}], selected=other)
        self.write_record(ws, title_custom=True, title_before="🧪 scratch a")
        self.fake_poller()
        self.set_focus(other)
        pid, fd = self.spawn_card(ws, env={"AGENT_ROW_DWELL_S": "0.4", "AGENT_ROW_CARD_TICK_S": "0.05"})
        self.assertTrue(self.read_until(pid, fd, "Enter or a click wakes it"), self.out[pid])
        time.sleep(0.3)
        self.set_focus(ws)
        self.assertTrue(rt.wait_until(lambda: self.woke(pid), 10), self.pump(pid, fd, 0.2))
        self.pump(pid, fd, 0.3)
        self.assertEqual(self.row_record(ws)["woke_by"], "click")
        self.assertEqual(self.titles(self.out[pid]), ["💤 scratch a", "🧪 scratch a"])

    def test_no_title_sequence_when_stdout_is_no_tty(self):
        from agent_rows import card
        import io
        buf = io.StringIO()
        old, sys.stdout = sys.stdout, buf
        try:
            card.set_tab_title("x")
        finally:
            sys.stdout = old
        self.assertEqual(buf.getvalue(), "")


class CardWake(CardBase):
    def test_start_grays_and_enter_wakes(self):
        ws, other = rt.new_uuid(), rt.new_uuid()
        self.set_cmux([{"id": ws, "title": "🧪 scratch a"}, {"id": other}], selected=other)
        rec = self.write_record(ws, flags=["--model", "opus"])
        pid, fd = self.spawn_card(ws)
        self.assertTrue(self.read_until(pid, fd, "Enter or a click wakes it"), self.out[pid])
        a = self.argvs()
        self.assertIn(["workspace-action", "--action", "set-color", "--workspace", ws, "--color", "Charcoal"], a)
        self.assertIn(["workspace-action", "--action", "rename", "--workspace", ws, "--title", "💤 scratch a"], a)
        self.assertIn(["set-status", "agent_row", "sleep", "--workspace", ws], a)
        marker = os.path.join(self.state_dir, "rows", "asleep", ws)
        self.assertEqual(rt.slurp(marker).strip(), str(pid))
        text = self.out[pid].decode("utf-8", "replace")
        self.assertLessEqual(len([l for l in text.splitlines() if l.strip()]), 8)
        os.write(fd, b"\r")
        started = rt.wait_until(lambda: self.woke(pid), 10)
        self.assertTrue(started, self.pump(pid, fd, 0.2))
        self.assertEqual(started[0]["argv"], ["--resume", rec["sid"], "--model", "opus"])
        self.assertEqual(os.path.realpath(started[0]["cwd"]), os.path.realpath(self.work))
        self.assertEqual(self.row_record(ws)["state"], "awake")
        self.assertFalse(os.path.exists(marker))
        a = self.argvs()
        self.assertIn(["workspace-action", "--action", "clear-color", "--workspace", ws], a)
        self.assertIn(["workspace-action", "--action", "rename", "--workspace", ws, "--title", "🧪 scratch a"], a)
        self.assertIn(["clear-status", "agent_row", "--workspace", ws], a)

    def test_typed_text_never_wakes(self):
        ws, other = rt.new_uuid(), rt.new_uuid()
        self.set_cmux([ws, other], selected=other)
        self.write_record(ws)
        self.fake_poller()
        self.set_focus(other)
        pid, fd = self.spawn_card(ws)
        self.assertTrue(self.read_until(pid, fd, "wakes it"))
        os.write(fd, b"x")
        time.sleep(0.3)
        os.write(fd, b"claude --resume abc\r")        # e.g. a cmux autoResume line
        time.sleep(1.0)
        self.assertEqual(self.woke(pid), [])
        self.assertTrue(self.card_alive(pid))

    def test_exec_failure_prints_the_resume_line_and_stays_asleep(self):
        ws, other = rt.new_uuid(), rt.new_uuid()
        self.set_cmux([ws, other], selected=other)
        rec = self.write_record(ws)
        pid, fd = self.spawn_card(ws, env={"AGENT_ROW_CLAUDE_BIN": os.path.join(self.tmp, "no-such-claude")})
        self.assertTrue(self.read_until(pid, fd, "wakes it"))
        os.write(fd, b"\r")
        self.assertTrue(self.read_until(pid, fd, "claude --resume %s --model opus" % rec["sid"]), self.out[pid])
        self.assertTrue(rt.reap(pid, 5))
        self.assertEqual(self.row_record(ws)["state"], "asleep")
        grays = [a for a in self.argvs("workspace-action") if "set-color" in a and "Charcoal" in a]
        self.assertEqual(len(grays), 2)

    def test_no_record_means_no_card(self):
        ws = rt.new_uuid()
        self.set_cmux([ws])
        rc, out, err = self.agent_row("card", ws)
        self.assertEqual((rc, out.strip()), (1, "no sleeping session for this row"))

    def test_restores_custom_color_and_clears_dynamic_title(self):
        ws, other = rt.new_uuid(), rt.new_uuid()
        self.set_cmux([ws, other], selected=other)
        self.write_record(ws, color_before="#C0392B", title_custom=False, title_before="zsh")
        pid, fd = self.spawn_card(ws)
        self.assertTrue(self.read_until(pid, fd, "wakes it"))
        os.write(fd, b"\r")
        self.assertTrue(rt.wait_until(lambda: self.woke(pid), 10))
        a = self.argvs()
        self.assertIn(["workspace-action", "--action", "set-color", "--workspace", ws, "--color", "#C0392B"], a)
        self.assertIn(["workspace-action", "--action", "clear-name", "--workspace", ws], a)


class Dwell(CardBase):
    def test_dwell_rule(self):
        ws, other = rt.new_uuid(), rt.new_uuid()
        self.set_cmux([ws, other], selected=ws)
        self.write_record(ws)
        self.fake_poller()
        self.set_focus(ws)                       # focused from the start (you just pressed 💤)
        time.sleep(0.1)
        pid, fd = self.spawn_card(ws, env={"AGENT_ROW_DWELL_S": "0.6", "AGENT_ROW_CARD_TICK_S": "0.05"})
        self.assertTrue(self.read_until(pid, fd, "wakes it"))
        time.sleep(2.0)
        self.assertEqual(self.woke(pid), [], "woke while focused from the start")
        # skimming: away, back for 0.3 s, away again: never wakes
        self.set_focus(other)
        time.sleep(0.3)
        self.set_focus(ws)
        time.sleep(0.3)
        self.set_focus(other)
        time.sleep(1.5)
        self.assertEqual(self.woke(pid), [], "a 0.3 s visit woke it")
        # a click that stays: no wake at 0.3 s, a wake at or after 0.6 s
        t1 = self.set_focus(ws)
        time.sleep(0.3)
        self.assertEqual(self.woke(pid), [], "woke before the dwell")
        started = rt.wait_until(lambda: self.woke(pid), 5)
        self.assertTrue(started)
        self.assertGreaterEqual(started[0]["ts"] - t1, 0.6)
        self.assertEqual(self.row_record(ws)["woke_by"], "click")


class NoDoubleRun(CardBase):
    def test_live_elsewhere_keeps_sleeping(self):
        ws, other = rt.new_uuid(), rt.new_uuid()
        self.set_cmux([ws, other], selected=other)
        sid = str(uuid.uuid4())
        live = self.start_claude(other, args=["--session-id", sid])
        self.write_record(ws, sid=sid)
        pid, fd = self.spawn_card(ws)
        self.assertTrue(self.read_until(pid, fd, "wakes it"))
        os.write(fd, b"\r")
        self.assertTrue(self.read_until(pid, fd, "already running elsewhere"), self.out[pid])
        time.sleep(0.5)
        self.assertTrue(self.card_alive(pid))
        self.assertEqual(self.woke(pid), [])
        starts = [e for e in self.agent_events() if e.get("event") == "start"]
        self.assertEqual([e["pid"] for e in starts], [live.pid])
        self.assertEqual(self.row_record(ws)["state"], "asleep")


class Drain(CardBase):
    def test_typed_bytes_do_not_reach_claude(self):
        ws, other = rt.new_uuid(), rt.new_uuid()
        self.set_cmux([ws, other], selected=other)
        self.write_record(ws)
        self.fake_poller()
        self.set_focus(other)
        pid, fd = self.spawn_card(ws)
        self.assertTrue(self.read_until(pid, fd, "wakes it"))
        os.write(fd, b"hello")                   # before the trigger
        time.sleep(0.3)
        os.write(fd, b"\r")                      # the trigger
        time.sleep(0.08)
        os.write(fd, b"world\r")                 # after the trigger, before the exec
        self.assertTrue(rt.wait_until(lambda: self.woke(pid), 10))
        got = rt.wait_until(lambda: [e for e in self.agent_events()
                                     if e.get("event") == "stdin" and e.get("pid") == pid], 5)
        self.assertTrue(got)
        self.assertEqual(got[0]["data"], "")


class Poller(CardBase):
    def poll_procs(self):
        out = []
        for p, _, a in procs.table():
            if rt.BIN in a and " poll" in a and procs.env_has(p, "AGENT_ROW_STATE_DIR", self.state_dir):
                out.append(p)
        return out

    def test_one_shared_poller_and_its_exit(self):
        a, b = rt.new_uuid(), rt.new_uuid()
        self.set_cmux([a, b], selected=a)
        self.write_record(a)
        self.write_record(b)
        env = {"AGENT_ROW_POLL_S": "0.2"}
        pa, fa = self.spawn_card(a, env=env)
        pb, fb = self.spawn_card(b, env=env)
        self.assertTrue(self.read_until(pa, fa, "wakes it"))
        self.assertTrue(self.read_until(pb, fb, "wakes it"))
        pid_file = os.path.join(self.state_dir, "poller.pid")
        focus_file = os.path.join(self.state_dir, "focus.json")

        def settled():
            # The poller writes its pid file only after Python has started and it holds the lock; a
            # second poller that lost the lock may still be exiting. Settled = the pid file names
            # exactly the one poller process there is.
            try:
                pid = int(rt.slurp(pid_file))
            except (OSError, ValueError):
                return None
            return pid if self.poll_procs() == [pid] else None

        rt.wait_until(settled, 10)

        def read_focus():
            try:
                return json.loads(rt.slurp(focus_file))
            except (OSError, ValueError):
                return None

        rt.wait_until(read_focus, 10)
        pollers = self.poll_procs()
        self.assertEqual(len(pollers), 1, pollers)
        self.assertEqual(int(rt.slurp(pid_file)), pollers[0])
        focus = json.loads(rt.slurp(focus_file))
        self.assertEqual(focus["focused"], a)
        for p in (pa, pb):
            os.kill(p, signal.SIGTERM)
            rt.reap(p, 3)
        t0 = time.time()
        lock = os.path.join(self.state_dir, "poller.lock")
        gone = rt.wait_until(lambda: not procs.alive(pollers[0]) and not os.path.exists(pid_file)
                             and not os.path.exists(lock), 5)
        if not gone:
            asleep = os.path.join(self.state_dir, "rows", "asleep")
            log = os.path.join(self.state_dir, "poller.log")
            self.fail("poller alive=%s pid_file=%s lock=%s asleep=%s log=%r" % (
                procs.alive(pollers[0]), os.path.exists(pid_file), os.path.exists(lock),
                sorted(os.listdir(asleep)) if os.path.isdir(asleep) else None,
                rt.slurp(log)[-800:] if os.path.exists(log) else None))
        self.assertLess(time.time() - t0, 3 * 0.2 + 0.5)   # 3 periods (+ process exit slack)

    def test_failing_cmux_falls_back_to_enter(self):
        ws, other = rt.new_uuid(), rt.new_uuid()
        self.set_cmux([ws, other], selected=other)
        self.write_record(ws)
        pid, fd = self.spawn_card(ws, env={"STUB_CMUX_FAIL": "identify", "AGENT_ROW_FOCUS_STALE_S": "3", "AGENT_ROW_FOCUS_WARN_S": "0"})
        self.assertTrue(self.read_until(pid, fd, "click-wake is unavailable", 8), self.out[pid])
        self.assertFalse(os.path.exists(os.path.join(self.state_dir, "focus.json")))
        os.write(fd, b"\r")
        self.assertTrue(rt.wait_until(lambda: self.woke(pid), 10))


if __name__ == "__main__":
    unittest.main()
