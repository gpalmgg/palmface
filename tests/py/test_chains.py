"""Unit tests for `palmface-rows chains`.

Fake `chain-*` sessions live on a private tmux server (`tmux -L palmface-rows-chains-test
-f /dev/null`, TMUX/TMUX_PANE removed from every env), created and killed inside each test. A logging
`tmux` wrapper sits first on PATH for the palmface-rows subprocess: it records every call and refuses
(exit 99) any call without `-L palmface-rows-chains-test`, so a call to the default server can never
happen and is caught. cmux is the stub (rows_testlib). Chain log dirs are synthetic, under a temp
chain state root (CHAIN_STATE_ROOT, one dir per chain at <root>/<name>, with the `prompt-dir` file
the view needs). RealChainDir parses one real chain log dir READ-ONLY (ROWS_REAL_CHAIN_DIR; skipped
when unset), opening only the five allowed files and checking the dir's mtimes are unchanged.
ChainLauncher covers the launcher row: the chain's bar on the cmux row that launched it, with
scratch rows in the stub.
"""
import builtins
import json
import os
import shutil
import subprocess
import sys
import unittest

import rows_testlib as rt
from agent_rows import chains

SOCK = "palmface-rows-chains-test"
ALLOWED = ("state", "running", "rounds.tsv", "chain.log", "launcher")
AT1, AT2, AT3 = "2026-12-12T10:00:00", "2026-12-12T11:00:00", "2026-12-12T12:00:00"


def _real_tmux():
    parts = [p for p in os.environ.get("PATH", "").split(os.pathsep)
             if p and not os.path.basename(p.rstrip("/")) == "fakebin"]
    for extra in ("/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"):
        if extra not in parts:
            parts.append(extra)
    return shutil.which("tmux", path=os.pathsep.join(parts))


WRAPPER = r'''#!%(py)s
import json, os, sys
args = sys.argv[1:]
ok = any(args[i] == "-L" and i + 1 < len(args) and args[i + 1] == %(sock)r for i in range(len(args)))
with open(%(log)r, "a") as f:
    f.write(json.dumps({"argv": args, "refused": not ok}) + "\n")
if not ok:
    sys.exit(99)
os.execv(%(real)r, [%(real)r] + args)
'''


class ChainsBase(rt.RowsTestCase):
    def setUp(self):
        super().setUp()
        self.real_tmux = _real_tmux()
        if not self.real_tmux:
            self.skipTest("tmux is not installed")
        self.root = os.path.realpath(self.tmp)
        self.chain_root = os.path.join(self.root, "chain-state")
        os.makedirs(self.chain_root)
        # the fake chains must not carry this session's TMUX, nor your CMUX_* ids or CLAUDE* vars
        self.tmux_env = dict((k, v) for k, v in os.environ.items()
                             if k not in ("TMUX", "TMUX_PANE") and not k.startswith(("CMUX_", "CLAUDE")))
        self.kill_server()
        self.tmux_log = os.path.join(self.tmp, "tmux-log.jsonl")
        wrapper = os.path.join(self.fakebin, "tmux")
        with open(wrapper, "w") as f:
            f.write(WRAPPER % {"py": sys.executable, "sock": SOCK, "log": self.tmux_log,
                               "real": self.real_tmux})
        os.chmod(wrapper, 0o755)
        for k in ("TMUX", "TMUX_PANE"):
            self.env.pop(k, None)
        self.env["AGENT_ROW_TMUX_SOCKET"] = SOCK
        self.env["CHAIN_STATE_ROOT"] = self.chain_root
        self.env["AGENT_ROW_CHAIN_SH"] = os.path.join(self.root, "fake-chain", "chain.sh")
        self.set_cmux([])

    def tearDown(self):
        try:
            self.kill_server()
            self.check_tmux_log()
        finally:
            super().tearDown()

    # ------------------------------------------------------------------ private tmux
    def tmx(self, *args):
        return subprocess.run([self.real_tmux, "-L", SOCK, "-f", "/dev/null"] + list(args),
                              env=self.tmux_env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, timeout=10)

    def kill_server(self):
        if getattr(self, "real_tmux", None):
            self.tmx("kill-server")

    def check_tmux_log(self):
        """Every tmux call palmface-rows made named the private socket; none was refused."""
        try:
            lines = rt.slurp(self.tmux_log).splitlines()
        except OSError:
            return
        for line in lines:
            rec = json.loads(line)
            self.assertFalse(rec["refused"], "a tmux call without -L %s: %r" % (SOCK, rec["argv"]))
            a = rec["argv"]
            self.assertIn("-L", a)
            self.assertEqual(a[a.index("-L") + 1], SOCK)

    def tmux_calls(self):
        try:
            return [json.loads(x) for x in rt.slurp(self.tmux_log).splitlines()]
        except OSError:
            return []

    # ------------------------------------------------------------------ fake chains
    def project(self, name):
        return os.path.join(self.root, "proj-" + name)

    def logdir(self, name):
        return os.path.join(self.chain_root, name)

    def prompt_dir(self, name):
        return os.path.join(self.project(name), "prompts")

    def write_log(self, name, state="N=2 PHASE=build ROUND=1 BEFORE=x UPDATED=2026-12-08T01:00:00",
                  running="12345 since 2026-12-08 01:00:00 s1..s5",
                  log="2026-12-08 01:00:00 s2: build starts\n", launcher=None, prompt_dir=""):
        """The chain's log dir; a None file is removed (launcher: `<UUID> <iso>` as chain.sh run writes it;
        prompt-dir: the chain's prompt directory, by default the project's `prompts`)."""
        d = self.logdir(name)
        os.makedirs(d, exist_ok=True)
        if prompt_dir == "":
            prompt_dir = self.prompt_dir(name)
        for fname, text in (("state", state), ("running", running), ("chain.log", log), ("launcher", launcher),
                            ("prompt-dir", prompt_dir)):
            path = os.path.join(d, fname)
            if text is None:
                if os.path.exists(path):
                    os.unlink(path)
                continue
            with open(path, "w") as f:
                f.write(text if text.endswith("\n") or not text else text + "\n")

    def start_chain(self, name, **kw):
        self.write_log(name, **kw)
        p = self.tmx("new-session", "-d", "-s", "chain-" + name, "-c", self.project(name), "sleep 300")
        self.assertEqual(p.returncode, 0, p.stderr.decode())

    def end_chain(self, name, reason, code):
        """The real ending (chain.sh): the loop logs `<ts> run ends: <reason> (exit N)`, then the tmux
        command appends `chain exited N`, and the session is gone."""
        with open(os.path.join(self.logdir(name), "chain.log"), "a") as f:
            f.write("2026-12-08 02:00:00 run ends: %s (exit %d)\nchain exited %d\n" % (reason, code, code))
        self.tmx("kill-session", "-t", "chain-" + name)

    def set_state(self, name, st):
        with open(os.path.join(self.logdir(name), "state"), "w") as f:
            f.write(st + " BEFORE=x UPDATED=2026-12-08T01:00:00\n")

    def once(self, env=None):
        rc, out, err = self.agent_row("chains", "--once", env=env)
        self.assertEqual(rc, 0, err)
        return out, err

    # ------------------------------------------------------------------ stub views
    def rows(self):
        return self.cmux_state_now().get("workspaces", [])

    def row_by_id(self, ws):
        for w in self.rows():
            if w["id"].upper() == str(ws).upper():
                return w
        return None

    def record(self, session):
        try:
            return json.loads(rt.slurp(os.path.join(self.state_dir, "chains", session + ".json")))
        except (OSError, ValueError):
            return None

    def drop_row(self, ws):
        d = self.cmux_state_now()
        d["workspaces"] = [w for w in d["workspaces"] if w["id"].upper() != ws.upper()]
        with open(self.cmux_state, "w") as f:
            json.dump(d, f)

    def calls_for(self, name, ws):
        out = []
        for a in self.argvs(name):
            if "--workspace" in a and a[a.index("--workspace") + 1].upper() == ws.upper():
                out.append(a)
        return out


class ChainRows(ChainsBase):
    def test_two_chains_two_rows_and_no_duplicates(self):
        """Two chain-* sessions give two rows `⛓️ a`, `⛓️ b`; a second pass creates none."""
        self.start_chain("a")
        self.start_chain("b")
        self.once()
        titles = sorted(w["title"] for w in self.rows())
        self.assertEqual(titles, ["⛓️ a", "⛓️ b"])
        self.once()
        self.assertEqual(len(self.argvs("new-workspace")), 2)
        self.assertEqual(len(self.rows()), 2)
        rec = self.record("chain-a")
        self.assertIsNotNone(rec)
        self.assertIsNotNone(self.row_by_id(rec["workspace"]))
        self.assertEqual(self.row_by_id(rec["workspace"])["title"], "⛓️ a")
        self.assertFalse(rec["ended"])
        nw = [a for a in self.argvs("new-workspace") if a[a.index("--name") + 1] == "⛓️ a"][0]
        self.assertEqual(nw[nw.index("--focus") + 1], "false")
        self.assertEqual(nw[nw.index("--cwd") + 1], self.project("a"))
        cmd = nw[nw.index("--command") + 1]
        self.assertIn(self.env["AGENT_ROW_CHAIN_SH"], cmd)
        self.assertIn(" status ", cmd)
        self.assertIn("--name a", cmd)
        self.assertIn("/bin/zsh %s status %s --name a" % (self.env["AGENT_ROW_CHAIN_SH"], self.prompt_dir("a")), cmd)
        self.assertIn("tail -n 15", cmd)
        self.assertIn(os.path.join(self.logdir("a"), "chain.log"), cmd)
        self.assertIn("while sleep 20", cmd)
        self.assertTrue(self.tmux_calls(), "palmface-rows asked tmux nothing")

    def test_renamed_row_is_not_duplicated(self):
        """You rename the row; the next pass creates no second one."""
        self.start_chain("a")
        self.once()
        ws = self.record("chain-a")["workspace"]
        d = self.cmux_state_now()
        for w in d["workspaces"]:
            if w["id"].upper() == ws.upper():
                w["title"] = w["custom_title"] = "my own chain title"
        with open(self.cmux_state, "w") as f:
            json.dump(d, f)
        self.once()
        self.assertEqual(len(self.argvs("new-workspace")), 1)
        self.assertEqual(len(self.rows()), 1)
        self.assertEqual(self.record("chain-a")["workspace"], ws)
        self.assertEqual(self.row_by_id(ws)["title"], "my own chain title")

    def test_vanished_row_recreated_once(self):
        """A row whose UUID vanished is recreated once; closed again, it stays closed for the run."""
        self.start_chain("a")
        self.once()
        ws1 = self.record("chain-a")["workspace"]
        self.drop_row(ws1)
        self.once()
        self.assertEqual(len(self.argvs("new-workspace")), 2)
        ws2 = self.record("chain-a")["workspace"]
        self.assertNotEqual(ws1.upper(), ws2.upper())
        self.assertEqual(self.row_by_id(ws2)["title"], "⛓️ a")
        self.drop_row(ws2)
        self.once()
        self.once()
        self.assertEqual(len(self.argvs("new-workspace")), 2)
        self.assertEqual(self.rows(), [])

    def test_no_tmux_server_does_nothing(self):
        """With no server on the socket the pass exits 0 and makes no cmux call at all."""
        self.kill_server()
        self.once()
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.rows(), [])
        self.assertTrue(self.tmux_calls())

    def test_progress_only_when_the_total_is_known(self):
        """In the stub: `s999` never sends set-progress; `s1..s5` sends 0.200 once."""
        self.start_chain("a", running="12345 since 2026-12-08 01:00:00 s999")
        self.start_chain("b", running="12346 since 2026-12-08 01:00:00 s1..s5")
        self.start_chain("w", running="12347 since 2026-12-08 01:00:00 saved..s5")
        self.once()
        ws_a = self.record("chain-a")["workspace"]
        ws_b = self.record("chain-b")["workspace"]
        sw = self.calls_for("set-progress", self.record("chain-w")["workspace"])
        self.assertEqual([c[1] for c in sw], ["0.200"])   # resumed from the saved position: a bar too
        self.assertEqual(self.calls_for("set-progress", ws_a), [])
        sp = self.calls_for("set-progress", ws_b)
        self.assertEqual(len(sp), 1)
        self.assertEqual(sp[0][1], "0.200")
        self.assertEqual(sp[0][sp[0].index("--label") + 1], "build 2")
        self.once()
        self.assertEqual(self.calls_for("set-progress", ws_a), [])
        self.assertEqual(len(self.calls_for("set-progress", ws_b)), 1)
        self.assertEqual(len(self.calls_for("set-status", ws_b)), 1)

    def test_status_texts_in_the_stub(self):
        """In the stub: the row's `agent_row` status follows the phase."""
        self.start_chain("a")
        cases = (("N=2 PHASE=build ROUND=1", "build 2"), ("N=2 PHASE=prove ROUND=1", "prove 2 · r1"),
                 ("N=2 PHASE=fix ROUND=2", "fix 2 · r2"), ("N=3 PHASE=review ROUND=1", "review"))
        for st, want in cases:
            with open(os.path.join(self.logdir("a"), "state"), "w") as f:
                f.write(st + " BEFORE=x UPDATED=2026-12-08T01:00:00\n")
            self.once()
            ws = self.record("chain-a")["workspace"]
            status = self.cmux_state_now().get("status", {}).get(ws.upper(), {})
            self.assertEqual(status.get("agent_row"), want)
        self.assertEqual(len(self.argvs("new-workspace")), 1)

    def test_garbage_log_dir_gives_dots(self):
        """Garbage or missing files: status `...`, no set-progress, no error."""
        self.start_chain("a", state="this is not a state file", running="garbage", log=None)
        self.once()
        ws = self.record("chain-a")["workspace"]
        self.assertEqual(self.cmux_state_now()["status"][ws.upper()]["agent_row"], "...")
        self.assertEqual(self.calls_for("set-progress", ws), [])

    def test_chain_end_gate_and_done(self):
        """A chain that ends at a gate gets `⚠️ a` and one notify; done gets `✅ b` and 1.0."""
        self.start_chain("a")
        self.start_chain("b")
        self.once()
        ws_a = self.record("chain-a")["workspace"]
        ws_b = self.record("chain-b")["workspace"]
        self.end_chain("a", "gate: HUMAN GATE in v3-session-prompt.md", 10)
        self.once()
        self.assertEqual(self.row_by_id(ws_a)["title"], "⚠️ a")
        notes = self.calls_for("notify", ws_a)
        self.assertEqual(len(notes), 1)
        self.assertEqual(notes[0][notes[0].index("--desktop") + 1], "false")
        self.assertTrue(self.record("chain-a")["ended"])
        self.assertEqual(self.row_by_id(ws_b)["title"], "⛓️ b")
        self.assertEqual(self.calls_for("notify", ws_b), [])
        self.once()
        self.assertEqual(len(self.calls_for("notify", ws_a)), 1)
        self.assertIsNotNone(self.row_by_id(ws_a))
        # the last session ends: the tmux server is gone, the end is still seen
        self.end_chain("b", "done: every session through s5 ran", 0)
        self.once()
        self.assertEqual(self.row_by_id(ws_b)["title"], "✅ b")
        self.assertEqual(len(self.calls_for("notify", ws_b)), 1)
        self.assertIn("1.000", [a[1] for a in self.calls_for("set-progress", ws_b)])
        self.assertTrue(self.record("chain-b")["ended"])
        self.once()
        self.assertEqual(len(self.calls_for("notify", ws_a)), 1)
        self.assertEqual(len(self.calls_for("notify", ws_b)), 1)
        self.assertEqual(len(self.argvs("new-workspace")), 2)
        self.assertEqual(len(self.rows()), 2)

    def test_row_prefix_for_tests(self):
        """AGENT_ROW_ROW_PREFIX (test-only) replaces `⛓️ ` so an e2e row starts `🧪 scratch`."""
        self.start_chain("a")
        self.once(env={"AGENT_ROW_ROW_PREFIX": "🧪 scratch ⛓️ "})
        self.assertEqual([w["title"] for w in self.rows()], ["🧪 scratch ⛓️ a"])

    def test_stubtest_sessions_are_ignored(self):
        """chain's own stub suite (`chain-stubtest-*`) gets no row and no record."""
        self.start_chain("stubtest-env")
        self.start_chain("a")
        self.once()
        self.assertEqual([w["title"] for w in self.rows()], ["⛓️ a"])
        self.assertIsNone(self.record("chain-stubtest-env"))
        self.tmx("kill-session", "-t", "chain-stubtest-env")
        self.once()
        self.assertEqual(len(self.argvs("new-workspace")), 1)
        self.assertEqual(self.argvs("notify"), [])


class ChainLauncher(ChainsBase):
    """The launcher row: the chain's bar also shows on the cmux row that launched it (progress only)."""

    def setUp(self):
        super().setUp()
        self.L, self.L2, self.other = rt.new_uuid(), rt.new_uuid(), rt.new_uuid()
        self.titles = {self.L: "🧪 scratch launcher", self.L2: "🧪 scratch launcher 2",
                       self.other: "🧪 scratch other"}
        self.set_cmux([{"id": ws, "title": t} for ws, t in self.titles.items()])

    def lw(self, ws, at=AT1):
        return "%s %s" % (ws, at)

    def bars(self, ws):
        """(fraction text, label) of every set-progress sent to a row, in order."""
        return [(a[1], a[a.index("--label") + 1]) for a in self.calls_for("set-progress", ws)]

    def bar_now(self, ws):
        p = self.cmux_state_now().get("progress", {}).get(ws.upper())
        return (p["value"], p["label"]) if p else None

    def only_progress_on(self, ws):
        """Only set/clear-progress ever named the row (no pill, rename, notify or color); its title is yours."""
        every = set(a[0] for a in self.argvs() if "--workspace" in a
                    and a[a.index("--workspace") + 1].upper() == ws.upper())
        self.assertTrue(every <= {"set-progress", "clear-progress"}, every)
        self.assertEqual(self.row_by_id(ws)["title"], self.titles[ws])

    def test_bar_on_the_launcher_row(self):
        """The launcher row gets `x · build N` with the chain row's fraction, and nothing else."""
        self.start_chain("x", launcher=self.lw(self.L))
        self.once()
        ws = self.record("chain-x")["workspace"]
        self.assertEqual(self.bars(self.L), [("0.200", "x · build 2")])
        self.assertEqual([b[0] for b in self.bars(ws)], ["0.200"])
        self.assertEqual(self.bar_now(self.L), (0.2, "x · build 2"))
        rec = self.record("chain-x")
        self.assertEqual((rec["launcher"], rec["launcher_at"], rec["launcher_owned"]), (self.L, AT1, True))
        self.assertEqual(rec["launcher_sent"], [self.L, AT1, 0.2, "x · build 2"])
        self.only_progress_on(self.L)
        self.assertEqual(self.calls_for("set-progress", self.other), [])
        self.assertEqual(self.calls_for("set-progress", self.L2), [])

    def test_unchanged_is_not_resent_a_new_phase_is(self):
        self.start_chain("x", launcher=self.lw(self.L))
        self.once()
        self.once()
        self.assertEqual(len(self.bars(self.L)), 1)
        self.set_state("x", "N=2 PHASE=prove ROUND=1")
        self.once()
        self.once()
        self.assertEqual(self.bars(self.L), [("0.200", "x · build 2"), ("0.400", "x · prove 2 · r1")])
        self.only_progress_on(self.L)

    def test_relaunch_between_passes_sends_again(self):
        """chain.sh run again while the session looks live at both passes: the new launcher_at sends."""
        self.start_chain("x", launcher=self.lw(self.L, AT1))
        self.once()
        self.tmx("kill-session", "-t", "chain-x")
        self.start_chain("x", launcher=self.lw(self.L, AT2))
        self.once()
        self.assertEqual(self.bars(self.L), [("0.200", "x · build 2")] * 2)
        rec = self.record("chain-x")
        self.assertEqual((rec["launcher_at"], rec["ended"]), (AT2, False))
        self.once()
        self.assertEqual(len(self.bars(self.L)), 2)

    def test_no_launcher_file_no_calls_on_other_rows(self):
        self.start_chain("x")
        self.once()
        self.end_chain("x", "done: every session through s5 ran", 0)
        self.once()
        ws = self.record("chain-x")["workspace"].upper()
        named = set(a[a.index("--workspace") + 1].upper() for a in self.argvs() if "--workspace" in a)
        self.assertEqual(named, {ws})
        self.assertIsNone(self.record("chain-x").get("launcher"))

    def test_launcher_row_not_in_ids(self):
        """A launcher row that is closed (not in ids): no call to it, no error, at any point."""
        closed = rt.new_uuid()
        self.start_chain("x", launcher=self.lw(closed))
        out, err = self.once()
        self.assertNotIn("chains:", err)
        self.end_chain("x", "done: every session through s5 ran", 0)
        out, err = self.once()
        self.assertNotIn("chains:", err)
        self.assertEqual([a for a in self.argvs() if closed in a or closed.lower() in a], [])
        rec = self.record("chain-x")
        self.assertEqual((rec["launcher"], rec["ended"]), (closed, True))
        self.assertFalse(rec.get("launcher_owned"))

    def test_until_999_no_bar_anywhere(self):
        """s999: no set-progress on either row, live or at the end (the launch clears its row once)."""
        self.start_chain("x", running="12345 since 2026-12-08 01:00:00 s999", launcher=self.lw(self.L))
        self.once()
        self.once()
        self.end_chain("x", "done: no prompt for s4, the plan has run out", 0)
        self.once()
        self.assertEqual(self.argvs("set-progress"), [])
        self.assertEqual(len(self.calls_for("clear-progress", self.L)), 1)
        self.assertEqual(self.row_by_id(self.record("chain-x")["workspace"])["title"], "✅ x")
        self.only_progress_on(self.L)

    def test_a_newer_999_launch_clears_the_row_once(self):
        """`a · done` stays until the next launch from the row; a 999 launch clears it, once."""
        self.start_chain("a", launcher=self.lw(self.L, AT1))
        self.once()
        self.end_chain("a", "done: every session through s5 ran", 0)
        self.once()
        self.assertEqual(self.bar_now(self.L), (1.0, "a · done"))
        self.once()
        self.assertEqual(self.bar_now(self.L), (1.0, "a · done"))
        self.start_chain("b", running="12346 since 2026-12-12 11:00:00 s999", launcher=self.lw(self.L, AT2))
        self.once()
        self.assertIsNone(self.bar_now(self.L))
        self.once()
        self.assertEqual(len(self.calls_for("clear-progress", self.L)), 1)
        self.assertEqual(self.record("chain-b")["launcher_cleared_at"], AT2)
        self.only_progress_on(self.L)

    def test_end_done_and_end_at_a_gate(self):
        """1.000 `a · done`; 0.990 `b · stopped: needs you`; never a rename, pill or notify there."""
        self.start_chain("a", launcher=self.lw(self.L))
        self.start_chain("b", launcher=self.lw(self.L2))
        self.once()
        self.end_chain("a", "done: every session through s5 ran", 0)
        self.end_chain("b", "gate: HUMAN GATE in v3-session-prompt.md", 10)
        self.once()
        self.assertEqual(self.bars(self.L)[-1], ("1.000", "a · done"))
        self.assertEqual(self.bars(self.L2)[-1], ("0.990", "b · stopped: needs you"))
        self.assertEqual(self.row_by_id(self.record("chain-a")["workspace"])["title"], "✅ a")
        self.assertEqual(self.row_by_id(self.record("chain-b")["workspace"])["title"], "⚠️ b")
        self.once()
        self.assertEqual((len(self.bars(self.L)), len(self.bars(self.L2))), (2, 2))
        self.only_progress_on(self.L)
        self.only_progress_on(self.L2)

    def test_closed_chain_row_does_not_silence_the_launcher_bar(self):
        """You close the ⛓️ row twice (it stays closed): the launcher bar still updates, and ends."""
        self.start_chain("x", launcher=self.lw(self.L))
        self.once()
        self.drop_row(self.record("chain-x")["workspace"])
        self.once()
        self.drop_row(self.record("chain-x")["workspace"])
        self.once()
        self.assertEqual(len(self.argvs("new-workspace")), 2)
        self.set_state("x", "N=2 PHASE=prove ROUND=1")
        self.once()
        self.assertEqual(self.bars(self.L)[-1], ("0.400", "x · prove 2 · r1"))
        self.end_chain("x", "done: every session through s5 ran", 0)
        self.once()
        self.assertEqual(self.bars(self.L), [("0.200", "x · build 2"), ("0.400", "x · prove 2 · r1"),
                                             ("1.000", "x · done")])
        self.assertEqual(self.argvs("notify"), [])
        self.only_progress_on(self.L)

    def test_two_chains_one_row_newest_known_owns_it(self):
        """b launched first, a later (a sorts first by name): a owns; b takes over once when a ends;
        a's end isn't drawn while b still uses the row."""
        self.start_chain("b", running="12345 since 2026-12-12 10:00:00 s1..s5", launcher=self.lw(self.L, AT1))
        self.start_chain("a", running="12346 since 2026-12-12 11:00:00 s1..s4", launcher=self.lw(self.L, AT2))
        self.once()
        self.once()
        self.assertEqual(self.bars(self.L), [("0.250", "a · build 2")])
        self.assertTrue(self.record("chain-a")["launcher_owned"])
        self.assertFalse(self.record("chain-b").get("launcher_owned"))
        self.end_chain("a", "done: every session through s4 ran", 0)
        self.once()
        self.once()
        self.assertEqual(self.bars(self.L), [("0.250", "a · build 2"), ("0.200", "b · build 2")])
        self.end_chain("b", "gate: HUMAN GATE in v3-session-prompt.md", 10)
        self.once()
        self.assertEqual(self.bar_now(self.L), (0.99, "b · stopped: needs you"))
        self.only_progress_on(self.L)

    def test_a_newer_999_launch_does_not_take_a_known_bar(self):
        """A known chain keeps the row while a newer s999 one runs; when it ends, its end isn't drawn
        (the row is in use) and the s999 launch clears the row once."""
        self.start_chain("k", launcher=self.lw(self.L, AT1))
        self.start_chain("n", running="12346 since 2026-12-12 12:00:00 s999", launcher=self.lw(self.L, AT3))
        self.once()
        self.once()
        self.assertEqual(self.bars(self.L), [("0.200", "k · build 2")])
        self.assertEqual(self.calls_for("clear-progress", self.L), [])
        self.end_chain("k", "done: every session through s5 ran", 0)
        self.once()
        self.once()
        self.assertEqual(len(self.bars(self.L)), 1)
        self.assertEqual(len(self.calls_for("clear-progress", self.L)), 1)
        self.assertIsNone(self.bar_now(self.L))

    def test_two_ending_in_one_pass_leave_the_newest_end(self):
        """d launched first, c later (c sorts first by name); both end in one pass: c's end stays."""
        self.start_chain("d", launcher=self.lw(self.L, AT1))
        self.start_chain("c", launcher=self.lw(self.L, AT2))
        self.once()
        self.end_chain("d", "done: every session through s5 ran", 0)
        self.end_chain("c", "gate: HUMAN GATE in v3-session-prompt.md", 10)
        self.once()
        self.assertEqual([b[1] for b in self.bars(self.L)][-2:], ["d · done", "c · stopped: needs you"])
        self.assertEqual(self.bar_now(self.L), (0.99, "c · stopped: needs you"))

    def test_garbage_launcher_files_are_ignored(self):
        bad = ("garbage", self.L, "%s not-a-time" % self.L, "workspace:3 %s" % AT1, "%s %s extra" % (self.L, AT1),
               "%s 2026-12-12 10:00:00" % self.L)
        for i, text in enumerate(bad):
            self.start_chain("g%d" % i, launcher=text)
        out, err = self.once()
        self.assertNotIn("chains:", err)
        self.assertEqual(self.calls_for("set-progress", self.L) + self.calls_for("clear-progress", self.L), [])
        for i in range(len(bad)):
            self.assertIsNone(self.record("chain-g%d" % i).get("launcher"))

    def test_launcher_bar_when_the_chain_row_cannot_be_made(self):
        """cmux fails to make the ⛓️ row: the launcher bar still goes out; the row comes next pass, no resend."""
        self.start_chain("x", launcher=self.lw(self.L))
        self.agent_row("chains", "--once", env={"STUB_CMUX_FAIL": "new-workspace"})
        self.assertEqual(self.bars(self.L), [("0.200", "x · build 2")])
        self.assertFalse(self.record("chain-x").get("workspace"))
        self.once()
        self.assertTrue(self.record("chain-x")["workspace"])
        self.assertEqual(self.bars(self.L), [("0.200", "x · build 2")])
        self.only_progress_on(self.L)

    def test_end_bar_survives_a_failing_chain_row(self):
        """Renaming the ⛓️ row fails at the end: the launcher row still gets its end bar."""
        self.start_chain("x", launcher=self.lw(self.L))
        self.once()
        self.end_chain("x", "done: every session through s5 ran", 0)
        self.agent_row("chains", "--once", env={"STUB_CMUX_FAIL": "workspace-action:rename,rename-workspace"})
        self.assertEqual(self.bars(self.L)[-1], ("1.000", "x · done"))
        self.only_progress_on(self.L)

    def test_failing_launcher_end_bar_still_marks_the_chain_row(self):
        """The launcher end bar fails: the ⛓️ row is still marked ✅."""
        self.start_chain("x", launcher=self.lw(self.L))
        self.once()
        self.end_chain("x", "done: every session through s5 ran", 0)
        self.agent_row("chains", "--once", env={"STUB_CMUX_FAIL": "set-progress"})
        self.assertEqual(self.row_by_id(self.record("chain-x")["workspace"])["title"], "✅ x")
        self.once()                      # the end bar it missed comes on the next pass
        self.assertEqual(self.bars(self.L)[-1], ("1.000", "x · done"))
        self.assertEqual(self.record("chain-x")["end_todo"], [])

    def test_end_steps_cmux_timed_out_on_are_retried_once_each(self):
        """cmux fails the ⛓️ rename and the notify at the end: the next pass does just those, once."""
        self.start_chain("x", launcher=self.lw(self.L))
        self.once()
        self.end_chain("x", "done: every session through s5 ran", 0)
        self.agent_row("chains", "--once", env={"STUB_CMUX_FAIL": "workspace-action:rename,rename-workspace,notify"})
        ws = self.record("chain-x")["workspace"]
        self.assertEqual(self.bars(self.L)[-1], ("1.000", "x · done"))
        self.assertNotEqual(self.row_by_id(ws)["title"], "✅ x")
        self.assertEqual(self.record("chain-x")["end_todo"], ["mark", "notify"])
        self.once()
        self.assertEqual(self.row_by_id(ws)["title"], "✅ x")
        self.assertEqual(self.record("chain-x")["end_todo"], [])
        self.once()
        ok_notifies = [a for a in self.argvs("notify")]
        self.assertEqual(len(self.bars(self.L)), 2)
        self.assertEqual(self.record("chain-x")["end_todo"], [])
        self.assertTrue(len(ok_notifies) >= 1)

    def test_end_steps_give_up_after_the_limit(self):
        """A step that keeps failing is dropped after AGENT_ROW_END_TRIES passes; later passes send nothing."""
        self.start_chain("x", launcher=self.lw(self.L))
        self.once()
        self.end_chain("x", "done: every session through s5 ran", 0)
        env = {"STUB_CMUX_FAIL": "set-progress", "AGENT_ROW_END_TRIES": "2"}
        self.agent_row("chains", "--once", env=env)
        self.assertEqual(self.record("chain-x")["end_todo"], ["launcher", "mark"])
        self.agent_row("chains", "--once", env=env)
        self.assertEqual(self.record("chain-x")["end_todo"], [])
        n = len(self.argvs("set-progress"))
        self.once()
        self.assertEqual(len(self.argvs("set-progress")), n)


class ChainParse(unittest.TestCase):
    """In-process: parse_chain_dir, parse_running, chain_status_text, progress."""

    def run_(self, rng):
        return chains.parse_running("1 since 2026-12-08 01:00:00 " + rng)

    def test_progress_table(self):
        p, r = chains.progress, self.run_
        # A 0.25 "(done 1 of 5)" for N=2 build of s1..s5 would contradict the formula
        # (total = until - from + 1 = 5, done = N - from = 1): 1 of 5 is 0.2. The formula is
        # what is built and asserted here.
        self.assertAlmostEqual(p({"N": 2, "PHASE": "build"}, r("s1..s5")), 0.2)
        self.assertAlmostEqual(p({"N": 2, "PHASE": "prove"}, r("s1..s5")), 0.4)
        self.assertAlmostEqual(p({"N": 2, "PHASE": "fix"}, r("s1..s5")), 0.4)
        self.assertAlmostEqual(p({"N": 5, "PHASE": "prove"}, r("s1..s5")), 0.99)   # capped
        self.assertAlmostEqual(p({"N": 5, "PHASE": "review"}, r("s1..s5")), 0.99)
        self.assertAlmostEqual(p({"N": 1, "PHASE": "build"}, r("s1..s5")), 0.0)
        # from = 2: total 4
        self.assertAlmostEqual(p({"N": 2, "PHASE": "build"}, r("s2..s5")), 0.0)
        self.assertAlmostEqual(p({"N": 3, "PHASE": "build"}, r("s2..s5")), 0.25)
        self.assertAlmostEqual(p({"N": 3, "PHASE": "prove"}, r("s2..s5")), 0.5)
        # no `..`: from = 1
        self.assertAlmostEqual(p({"N": 2, "PHASE": "build"}, r("s3")), 1.0 / 3)
        self.assertAlmostEqual(p({"N": 2, "PHASE": "prove"}, r("s3")), 2.0 / 3)
        # resumed from the saved position: counted from 1, like `s3`
        self.assertAlmostEqual(p({"N": 3, "PHASE": "build"}, r("saved..c5")), 0.4)
        self.assertAlmostEqual(p({"N": 5, "PHASE": "prove"}, r("saved..c5")), 0.99)
        self.assertIsNone(p({"N": 3, "PHASE": "build"}, r("saved..")))
        self.assertIsNone(p({"N": 3, "PHASE": "build"}, r("saved..c999")))
        # a prefix with a digit or a dot still has a known total (M-109)
        self.assertAlmostEqual(p({"N": 3, "PHASE": "build"}, r("v3e-z1..v3e-z7")), 2.0 / 7)
        self.assertAlmostEqual(p({"N": 3, "PHASE": "build"}, r("saved..v3e-z7")), 2.0 / 7)
        self.assertAlmostEqual(p({"N": 3, "PHASE": "build"}, r("p2-1..p2-7")), 2.0 / 7)
        self.assertAlmostEqual(p({"N": 2, "PHASE": "prove"}, r("a.b1..a.b5")), 0.4)
        self.assertIsNone(p({"N": 3, "PHASE": "build"}, r("v3e-z1..p2-7")))
        self.assertIsNone(p({"N": 3, "PHASE": "build"}, r("saved..a.b999")))
        # unknown total
        self.assertIsNone(p({"N": 2, "PHASE": "build"}, r("s999")))
        self.assertIsNone(p({"N": 2, "PHASE": "prove"}, r("s2..s999")))
        # garbage or missing
        self.assertIsNone(p({}, r("s1..s5")))
        self.assertIsNone(p({"N": 2, "PHASE": "build"}, {}))
        self.assertIsNone(p({"N": None, "PHASE": "build"}, r("s1..s5")))
        self.assertIsNone(p({"N": 2, "PHASE": "dancing"}, r("s1..s5")))
        self.assertIsNone(p({"N": 2, "PHASE": "build"}, chains.parse_running("garbage")))
        self.assertIsNone(p(None, None))

    def test_parse_running_and_range(self):
        r = chains.parse_running("27951 since 2026-12-07 20:01:29 s1..s3\n")
        self.assertEqual((r["pid"], r["since"], r["range"], r["from"], r["until"]),
                         (27951, "2026-12-07 20:01:29", "s1..s3", 1, 3))
        r = chains.parse_running("1 since 2026-12-07 20:01:29 s999")
        self.assertEqual((r["from"], r["until"]), (None, 999))
        self.assertEqual(chains.parse_running(""), {})
        self.assertEqual(chains.parse_running("hello world"), {})
        self.assertEqual(chains.parse_range("x..y"), {})
        sv = chains.parse_range("saved..c5")
        self.assertEqual((sv["prefix"], sv["from"], sv["until"]), ("c", None, 5))
        self.assertEqual(chains.parse_range("saved.."), {})
        self.assertEqual(chains.parse_range("foo..c5"), {})
        # a prefix chain.sh accepts may hold digits, `.`, `_` and `-` (M-109): the step number is the
        # trailing digits, and both sides of `..` carry the same prefix
        for rng, pre, frm, until in (("v3e-z1..v3e-z7", "v3e-z", 1, 7), ("saved..v3e-z7", "v3e-z", None, 7),
                                     ("p2-1..p2-7", "p2-", 1, 7), ("saved..p2-7", "p2-", None, 7),
                                     ("a.b1..a.b5", "a.b", 1, 5), ("saved..a.b5", "a.b", None, 5),
                                     ("run_1..run_7", "run_", 1, 7), ("p2-3", "p2-", None, 3),
                                     ("p21..p27", "p", 21, 27)):   # all-digit tail: prefix `p`, 21..27
            got = chains.parse_range(rng)
            self.assertEqual((got.get("prefix"), got.get("from"), got.get("until")), (pre, frm, until), rng)
        for junk in ("v3e-z1..p2-7", "p2-1..p3-7", "c1..d5", "a..b1", "v3e-z1..", "saved..v3e-", "c4.."):
            self.assertEqual(chains.parse_range(junk), {}, junk)

    def test_status_texts(self):
        t = chains.chain_status_text
        self.assertEqual(t({"N": 2, "PHASE": "build", "ROUND": 1}), "build 2")
        self.assertEqual(t({"N": 2, "PHASE": "prove", "ROUND": 1}), "prove 2 · r1")
        self.assertEqual(t({"N": 2, "PHASE": "fix", "ROUND": 2}), "fix 2 · r2")
        self.assertEqual(t({"N": 4, "PHASE": "review", "ROUND": 1}), "review")
        self.assertEqual(t({}), "...")
        self.assertEqual(t(None), "...")
        self.assertEqual(t({"N": None, "PHASE": "build"}), "...")
        self.assertEqual(t({"N": 2, "PHASE": "prove"}), "...")

    def test_ended_ok_reads_the_real_ending(self):
        """chain.sh ends a run with `run ends: <reason> (exit N)` then `chain exited N`."""
        ok = chains.ended_ok
        self.assertTrue(ok("2026-12-12 10:00:00 s5: handoff written\n"
                           "2026-12-12 10:00:01 run ends: done: every session through s5 ran (exit 0)\nchain exited 0\n"))
        self.assertFalse(ok("2026-12-12 10:00:01 run ends: gate: HUMAN GATE in v3-session-prompt.md (exit 10)\n"
                            "chain exited 10\n"))
        self.assertFalse(ok("2026-12-12 10:00:01 run ends: gave up: s2: no handoff (exit 5)\nchain exited 5\n"))
        self.assertFalse(ok("chain exited 10"))
        self.assertTrue(ok("chain exited 0"))                       # no reason in the tail: the exit decides
        self.assertTrue(ok("2026-12-08 run ends: done (exit 0)"))   # one line still works
        self.assertTrue(ok("x run ends: done: no prompt for s4 (exit 0)\nx notify failed\nchain exited 0\n\n"))
        self.assertFalse(ok(""))
        self.assertFalse(ok(None))
        # only the last run counts: an earlier run's done doesn't make a later stopped or gated one ok
        earlier = "x run ends: done: every session through s3 ran (exit 0)\nchain exited 0\n"
        self.assertFalse(ok(earlier + "x s4: start at 2026-12-12 11:00\n"))
        self.assertFalse(ok(earlier + "x s4: start at 2026-12-12 11:00\nchain exited 1\n"))
        self.assertTrue(ok("x run ends: gate: g (exit 10)\nchain exited 10\n" + earlier))

    def test_read_launcher(self):
        import tempfile
        d = tempfile.mkdtemp(prefix="rows-chain-launcher-")
        try:
            self.assertIsNone(chains.read_launcher(d))                      # missing
            u = "0000aaaa-1111-2222-3333-44445555beef"
            for text, want in (("%s 2026-12-12T10:00:00\n" % u.upper(), (u.upper(), "2026-12-12T10:00:00")),
                               ("%s 2026-12-12T10:00:00" % u, (u.upper(), "2026-12-12T10:00:00")),
                               ("garbage\n", None), (u, None), ("%s 2026-12-12 10:00:00" % u, None),
                               ("workspace:3 2026-12-12T10:00:00", None), ("%s 2026-12-12T10:00:00 x" % u, None),
                               ("", None)):
                with open(os.path.join(d, "launcher"), "w") as f:
                    f.write(text)
                self.assertEqual(chains.read_launcher(d), want, text)
            with open(os.path.join(d, "launcher"), "wb") as f:
                f.write(b"\xff\xfe\x00 junk")
            self.assertIsNone(chains.read_launcher(d))
        finally:
            shutil.rmtree(d, ignore_errors=True)

    def test_parse_missing_and_garbage(self):
        import tempfile
        d = tempfile.mkdtemp(prefix="rows-chain-parse-")
        try:
            missing = chains.parse_chain_dir(os.path.join(d, "nope"))
            self.assertEqual(missing, {"state": {}, "running": {}, "last": ""})
            self.assertEqual(chains.chain_status_text(missing["state"]), "...")
            for fname, data in (("state", b"\x00\xff N=x PHASE= garbage=="), ("running", b"\xfe\xfe"),
                                ("chain.log", b"\n\n")):
                with open(os.path.join(d, fname), "wb") as f:
                    f.write(data)
            g = chains.parse_chain_dir(d)
            self.assertIsNone(g["state"].get("N"))
            self.assertNotIn("PHASE", g["state"])
            self.assertEqual(g["running"], {})
            self.assertEqual(g["last"], "")
            self.assertEqual(chains.chain_status_text(g["state"]), "...")
            self.assertIsNone(chains.progress(g["state"], g["running"]))
            os.makedirs(os.path.join(d, "x"), exist_ok=True)
            self.assertEqual(chains._read_text(os.path.join(d, "x")), "")        # not an allowed name
            with open(os.path.join(d, "state"), "w") as f:
                f.write("N=7 PHASE=fix ROUND=3 BEFORE=abc UPDATED=2026-12-08T01:00:00\n")
            with open(os.path.join(d, "chain.log"), "w") as f:
                f.write("one\n2026-12-08 run ends: done (exit 0)\nchain exited 0\n\n")
            ok = chains.parse_chain_dir(d)
            self.assertEqual(ok["last"], "chain exited 0")
            self.assertEqual(ok["state"]["N"], 7)
            self.assertEqual(ok["state"]["ROUND"], 3)
            self.assertEqual(ok["state"]["PHASE"], "fix")
            self.assertTrue(chains.ended_ok(ok["last"]))
        finally:
            shutil.rmtree(d, ignore_errors=True)


class RealChainDir(unittest.TestCase):
    """One real chain log dir, parsed READ-ONLY. The path comes from ROWS_REAL_CHAIN_DIR (the
    session found it with `ls`, never through tmux); skipped when unset or absent. Nothing of the
    dir's content is printed: only a type check on N."""

    def snapshot(self, d):
        listing = sorted(os.listdir(d))
        return listing, os.stat(d).st_mtime, dict((n, os.stat(os.path.join(d, n)).st_mtime) for n in listing)

    def test_real_dir_read_only(self):
        d = os.environ.get("ROWS_REAL_CHAIN_DIR")
        if not d or not os.path.isdir(d):
            self.skipTest("ROWS_REAL_CHAIN_DIR unset or absent")
        real = os.path.realpath(d)
        before = self.snapshot(real)
        opened = []

        def under(path):
            if not isinstance(path, str):
                return False
            p = os.path.realpath(path)
            return p == real or p.startswith(real + os.sep)

        orig_open, orig_read = builtins.open, chains._read_text

        def guarded_open(file, *a, **kw):
            if under(file):
                base = os.path.basename(file)
                opened.append(base)
                assert base in ALLOWED, "opened a file that is not one of the five"
                mode = a[0] if a else kw.get("mode", "r")
                assert not any(c in mode for c in "wax+"), "opened for writing"
            return orig_open(file, *a, **kw)

        def guarded_read(path, *a, **kw):
            assert os.path.basename(path) in ALLOWED, "read a file that is not one of the five"
            return orig_read(path, *a, **kw)

        builtins.open, chains._read_text = guarded_open, guarded_read
        try:
            result = chains.parse_chain_dir(d)
            chains.read_launcher(d)
        finally:
            builtins.open, chains._read_text = orig_open, orig_read
        self.assertIsInstance(result["state"].get("N"), int)
        self.assertTrue(set(opened) <= set(ALLOWED))
        self.assertEqual(before, self.snapshot(real))


if __name__ == "__main__":
    unittest.main()
