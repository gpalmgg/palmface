"""Shared setup for the palmface-rows unit tests (tests/py/test_*.py).

Every test gets its own temp dir with: a state dir, a sessions dir, the stub cmux state and log,
the stub claude log, and a bin dir that puts a fail-loud fake `claude` first on PATH (it writes
REAL-CALLED into a marker dir under the system temp dir and exits 99). The env never carries the caller's CMUX_* or
CLAUDE* variables, AGENT_ROW_CMUX always points at tests/py/stub_cmux.py, and tearDown checks the
stub log's hygiene (AC5.3), kills only the processes the test started, and removes only its own
temp dir.
"""
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
import uuid

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
# Where the kit will hold the code under test (later sessions add it): the python package in
# cmux/lib, the command in cmux/bin (cmux/bin/palmface-rows). The stubs live next to the tests.
BIN = os.path.join(REPO, "cmux", "bin", "palmface-rows")
STUB_CMUX = os.path.join(HERE, "stub_cmux.py")
STUB_CLAUDE = os.path.join(HERE, "stub_agent_claude.py")
# The fail-loud marker never goes inside the repo: it lives under the system temp dir ($TMPDIR).
REAL_CALLED_DIR = os.path.join(tempfile.gettempdir(), "palmface-rows-unit-%d" % os.getpid())
REAL_CALLED = os.path.join(REAL_CALLED_DIR, "REAL-CALLED")
SRC = os.path.join(REPO, "cmux", "lib")
if SRC not in sys.path:
    sys.path.insert(0, SRC)


def slurp(path):
    with open(path) as f:
        return f.read()


def new_uuid():
    return str(uuid.uuid4()).upper()


def wait_until(fn, timeout=5.0, step=0.05):
    end = time.time() + timeout
    while time.time() < end:
        v = fn()
        if v:
            return v
        time.sleep(step)
    return fn()


def reap(pid, timeout=3.0):
    """Wait for a child of this test process to end and reap it (a zombie still answers kill 0)."""
    end = time.time() + timeout
    while time.time() < end:
        try:
            done, _ = os.waitpid(pid, os.WNOHANG)
        except ChildProcessError:
            return True
        if done:
            return True
        time.sleep(0.02)
    return False


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


class RowsTestCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="rows-test-")
        self.state_dir = os.path.join(self.tmp, "state")
        self.sessions = os.path.join(self.tmp, "sessions")
        self.fakebin = os.path.join(self.tmp, "fakebin")
        self.work = os.path.join(self.tmp, "work")
        for d in (self.state_dir, self.sessions, self.fakebin, self.work, REAL_CALLED_DIR):
            os.makedirs(d, exist_ok=True)
        fake = os.path.join(self.fakebin, "claude")
        with open(fake, "w") as f:
            f.write("#!/bin/sh\necho called > '%s'\nexit 99\n" % REAL_CALLED)
        os.chmod(fake, 0o755)
        self.cmux_state = os.path.join(self.tmp, "cmux-state.json")
        self.cmux_log = os.path.join(self.tmp, "cmux-log.jsonl")
        self.agent_log = os.path.join(self.tmp, "agent-log.jsonl")
        env = dict((k, v) for k, v in os.environ.items()
                   if not k.startswith(("CMUX_", "CLAUDE", "AGENT_ROW_", "STUB_", "SMOKE_", "PALMFACE_", "CHAIN_")))
        env.update({
            "PATH": self.fakebin + os.pathsep + os.environ.get("PATH", "/usr/bin:/bin"),
            "AGENT_ROW_CMUX": STUB_CMUX,
            "AGENT_ROW_STATE_DIR": self.state_dir,
            "AGENT_ROW_SESSIONS_DIR": self.sessions,
            "AGENT_ROW_SELF": BIN,
            "AGENT_ROW_CLAUDE_BIN": STUB_CLAUDE,
            "AGENT_ROW_POLL_S": "0.1",
            "AGENT_ROW_CARD_TICK_S": "0.05",
            "STUB_CMUX_STATE": self.cmux_state,
            "STUB_CMUX_LOG": self.cmux_log,
            "STUB_AGENT_SESSIONS_DIR": self.sessions,
            "STUB_AGENT_LOG": self.agent_log,
            "STUB_AGENT_MAX_S": "60",
            "PYTHONDONTWRITEBYTECODE": "1",
        })
        self.env = env
        self.procs = []
        self.extra_pids = []

    def tearDown(self):
        for p in self.procs:
            if p.poll() is None:
                p.terminate()
                try:
                    p.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    p.kill()
                    p.wait()
        for pid in self.extra_pids:
            if alive(pid):
                try:
                    os.kill(pid, signal.SIGTERM)
                except OSError:
                    pass
        for pid in self.extra_pids:
            reap(pid, 3)
        for fd in getattr(self, "fds", []):
            try:
                os.close(fd)
            except OSError:
                pass
        self._stop_poller()
        self.check_cmux_hygiene()
        real = os.path.exists(REAL_CALLED)
        shutil.rmtree(self.tmp, ignore_errors=True)
        shutil.rmtree(REAL_CALLED_DIR, ignore_errors=True)
        self.assertFalse(real, "the real claude was called (REAL-CALLED exists)")

    def _stop_poller(self):
        pid_file = os.path.join(self.state_dir, "poller.pid")
        lock = os.path.join(self.state_dir, "poller.lock")
        for path in (pid_file, lock):
            try:
                pid = int(slurp(path).split()[0])
            except (OSError, ValueError, IndexError):
                continue
            if pid != os.getpid() and alive(pid):
                try:
                    os.kill(pid, signal.SIGTERM)
                except OSError:
                    pass
                wait_until(lambda: not alive(pid), 3)

    # ------------------------------------------------------------------ stub cmux
    def set_cmux(self, workspaces, selected=None):
        ws = []
        for i, w in enumerate(workspaces):
            if isinstance(w, str):
                w = {"id": w}
            w = dict(w)
            w.setdefault("ref", "workspace:%d" % (1000030000 + i))
            w.setdefault("title", "🧪 scratch %d" % i)
            w.setdefault("custom_title", w["title"])
            w.setdefault("custom_color", None)
            w["selected"] = (w["id"] == selected)
            ws.append(w)
        with open(self.cmux_state, "w") as f:
            json.dump({"workspaces": ws, "next_ref": 1000030100}, f)

    def cmux_state_now(self):
        try:
            return json.loads(slurp(self.cmux_state))
        except (OSError, ValueError):
            return {}

    def select(self, ws):
        d = self.cmux_state_now()
        for w in d.get("workspaces", []):
            w["selected"] = (w["id"] == ws)
        with open(self.cmux_state + ".t", "w") as f:
            json.dump(d, f)
        os.replace(self.cmux_state + ".t", self.cmux_state)

    def calls(self):
        out = []
        try:
            for line in slurp(self.cmux_log).splitlines():
                out.append(json.loads(line))
        except OSError:
            pass
        return out

    def argvs(self, name=None):
        return [c["argv"] for c in self.calls() if name is None or (c["argv"] and c["argv"][0] == name)]

    def check_cmux_hygiene(self):
        """AC5.3: every notify has --desktop false, every new-workspace --focus false, every
        --workspace a UUID; and no call failed with a hygiene exit (7, 8, 9)."""
        import re
        uu = re.compile(r"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$")
        for c in self.calls():
            a = c["argv"]
            self.assertNotIn(c.get("rc"), (7, 8, 9), "stub hygiene exit for %r" % (a,))
            if a and a[0] == "notify":
                self.assertIn("--desktop", a)
                self.assertEqual(a[a.index("--desktop") + 1], "false")
            if a and a[0] == "new-workspace":
                self.assertEqual(a[a.index("--focus") + 1], "false")
            for i, t in enumerate(a):
                if t in ("--workspace", "--surface"):
                    self.assertRegex(a[i + 1], uu)

    # ------------------------------------------------------------------ stub claude
    def start_claude(self, ws, args=None, status="idle", name="🧪 stub name", mode="", surface=None,
                     cwd=None, sessions=True):
        env = dict(self.env)
        env["CMUX_WORKSPACE_ID"] = ws
        if surface:
            env["CMUX_SURFACE_ID"] = surface
        env["STUB_AGENT_STATUS"] = status
        env["STUB_AGENT_NAME"] = name
        env["STUB_AGENT_MODE"] = mode
        if not sessions:
            env.pop("STUB_AGENT_SESSIONS_DIR", None)
        argv = [STUB_CLAUDE] + list(args if args is not None else ["--model", "opus", "--session-id", str(uuid.uuid4())])
        p = subprocess.Popen(argv, env=env, cwd=cwd or self.work, stdin=subprocess.DEVNULL,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.procs.append(p)
        if sessions:
            wait_until(lambda: os.path.exists(os.path.join(self.sessions, "%d.json" % p.pid)), 5)
        if mode and ("child" in mode):
            wait_until(lambda: any(e.get("event") == "child" and e.get("pid") == p.pid for e in self.agent_events()), 5)
        return p

    def agent_events(self):
        out = []
        try:
            for line in slurp(self.agent_log).splitlines():
                out.append(json.loads(line))
        except (OSError, ValueError):
            pass
        return out

    # ------------------------------------------------------------------ the CLI
    def agent_row(self, *args, env=None, timeout=60):
        e = dict(self.env)
        if env:
            e.update(env)
        p = subprocess.run([sys.executable, BIN] + list(args), env=e, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
        return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")

    def row_record(self, ws):
        try:
            return json.loads(slurp(os.path.join(self.state_dir, "rows", ws.upper() + ".json")))
        except (OSError, ValueError):
            return None

    def write_record(self, ws, **kw):
        rec = {"v": 1, "workspace": ws.upper(), "sid": str(uuid.uuid4()), "cwd": self.work,
               "name": "🧪 stub name", "flags": ["--model", "opus"], "state": "asleep",
               "slept_at": "2026-12-07T21:00:00", "title_before": "🧪 scratch a", "title_custom": True,
               "color_before": None, "card_pid": None, "surface": None}
        rec.update(kw)
        d = os.path.join(self.state_dir, "rows")
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, ws.upper() + ".json"), "w") as f:
            json.dump(rec, f)
        return rec
