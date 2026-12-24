"""The kit's own checks for the session namer's shell fronts: cmux/namer/hook.sh,
cmux/namer/applier.sh and cmux/settings.namer.json. Not ported from anywhere.

No real model calls: SESSION_NAMER_CLAUDE_BIN points at tests/py/stub_claude.py, and a fail-loud
fake `claude` (writes REAL-CALLED, exits 99) sits first on PATH. Every run that should name has a
fake non-`-p` `claude` parent, as test_hook.py does (a symlink named claude to /bin/bash running
a small launch script), because hook.py looks at the nearest ancestor process called claude.
SESSION_NAMER_PYTHON points at the python running the tests, so the tests do not depend on the
Command Line Tools' python3 path.

This module runs outside the sandbox (tests/agent-rows.sh, pass 2): hook.py reads `ps`.
"""
import json
import os
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
HOOK_SH = os.path.join(REPO, "cmux", "namer", "hook.sh")
APPLIER_SH = os.path.join(REPO, "cmux", "namer", "applier.sh")
FRAGMENT = os.path.join(REPO, "cmux", "settings.namer.json")
STUB = os.path.join(HERE, "stub_claude.py")
FIX = os.path.join(HERE, "fixtures", "transcripts")
PY = os.path.realpath(sys.executable)

SID = "00000000-0000-4000-8000-0000000000e1"
PROMPT = "Plan the herb garden for the balcony this spring"
SKIP_ENV = ("AUTONOMOUS", "FORGE_SESSION", "SESSION_NAMER_CHILD", "PALMFACE_AUTOPILOT",
            "PALMFACE_HOOKS", "PALMFACE_NAMER", "CLAUDE_CODE_SESSION_ATTENDED",
            "SESSION_NAMER_PYTHON", "SESSION_NAMER_STATE_DIR", "SESSION_NAMER_LOG",
            "SESSION_NAMER_TIMEOUT", "STUB_CLAUDE_REPLY", "STUB_CLAUDE_SLEEP", "STUB_CLAUDE_EXIT",
            "STUB_CLAUDE_LOG", "STUB_CLAUDE_REPLIES", "STUB_CLAUDE_COUNTER")
EXPECTED_ARGV_HEAD = ["-p", "--model", "haiku", "--tools", "", "--disable-slash-commands",
                      "--strict-mcp-config", "--setting-sources", "project", "--settings",
                      '{"disableAllHooks":true}', "--no-session-persistence", "--system-prompt"]

LAUNCH_SH = """\
# Fake claude parent: run as `<dir>/claude launch.sh [-p]` (a symlink to /bin/bash), so ps shows
# argv[0] with basename claude. Runs the script under test as a child, then exits with its status.
/bin/bash "$LAUNCH_TARGET"
exit $?
"""

_SAVED_ENV = {}
_FAKE_DIR = ""
_LAUNCH_CLAUDE = ""
_LAUNCH_SH = ""


def setUpModule():
    global _SAVED_ENV, _FAKE_DIR, _LAUNCH_CLAUDE, _LAUNCH_SH
    _SAVED_ENV = dict(os.environ)
    _FAKE_DIR = tempfile.mkdtemp(prefix="namer-kit-fake-claude-")
    fake = os.path.join(_FAKE_DIR, "claude")
    with open(fake, "w") as fh:
        fh.write('#!/bin/sh\ntouch "%s/REAL-CALLED"\nexit 99\n' % _FAKE_DIR)
    os.chmod(fake, 0o755)
    os.environ["PATH"] = _FAKE_DIR + os.pathsep + os.environ.get("PATH", "")
    for k in SKIP_ENV:
        os.environ.pop(k, None)
    parent_dir = os.path.join(_FAKE_DIR, "parent")        # never on PATH
    os.mkdir(parent_dir)
    _LAUNCH_CLAUDE = os.path.join(parent_dir, "claude")
    os.symlink("/bin/bash", _LAUNCH_CLAUDE)
    _LAUNCH_SH = os.path.join(_FAKE_DIR, "launch.sh")
    with open(_LAUNCH_SH, "w") as fh:
        fh.write(LAUNCH_SH)


def tearDownModule():
    called = os.path.exists(os.path.join(_FAKE_DIR, "REAL-CALLED"))
    os.environ.clear()
    os.environ.update(_SAVED_ENV)
    shutil.rmtree(_FAKE_DIR, ignore_errors=True)
    if called:
        raise AssertionError("REAL-CALLED: a test reached the fail-loud fake claude")


class KitCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="namer-kit-test-")
        self.state = os.path.join(self.tmp, "state")
        self.stub_log = os.path.join(self.tmp, "stub.log")
        self.env = dict(os.environ)
        for k in SKIP_ENV:
            self.env.pop(k, None)
        self.env.update({
            "SESSION_NAMER_PYTHON": PY,
            "SESSION_NAMER_STATE_DIR": self.state,
            "SESSION_NAMER_CLAUDE_BIN": STUB,
            "SESSION_NAMER_TIMEOUT": "10",
            "STUB_CLAUDE_LOG": self.stub_log,
        })

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)
        self.assertFalse(os.path.exists(os.path.join(_FAKE_DIR, "REAL-CALLED")),
                         "the real claude was called")

    def transcript(self):
        dest = os.path.join(self.tmp, "plain.jsonl")
        shutil.copyfile(os.path.join(FIX, "plain.jsonl"), dest)
        return dest

    def payload(self, path=None, title=None, event="UserPromptSubmit"):
        d = {"session_id": SID, "hook_event_name": event, "prompt": PROMPT, "cwd": "/tmp"}
        if path:
            d["transcript_path"] = path
        if title is not None:
            d["session_title"] = title
        return d

    def run_hook_sh(self, payload, env=None, parent="interactive"):
        e = dict(self.env)
        e.update(env or {})
        e["LAUNCH_TARGET"] = HOOK_SH
        argv = [_LAUNCH_CLAUDE, _LAUNCH_SH] + (["-p"] if parent == "print" else [])
        res = subprocess.run(argv, input=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
                             capture_output=True, env=e, timeout=60)
        return res

    def run_applier_sh(self, payload, env=None):
        e = dict(self.env)
        e.update(env or {})
        return subprocess.run(["/bin/bash", APPLIER_SH],
                              input=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
                              capture_output=True, env=e, timeout=30)

    def stub_calls(self):
        if not os.path.exists(self.stub_log):
            return []
        with open(self.stub_log, encoding="utf-8") as fh:
            return [json.loads(line) for line in fh if line.strip()]

    def state_files(self):
        return sorted(os.listdir(self.state)) if os.path.isdir(self.state) else []

    def write_name(self, name="🦉 cmux setup"):
        os.makedirs(self.state, exist_ok=True)
        with open(os.path.join(self.state, SID + ".name"), "w", encoding="utf-8") as fh:
            fh.write(name + "\n")

    def assertNoCall(self, res):
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(res.stdout, b"")
        self.assertEqual(self.stub_calls(), [], "no call to the namer")
        files = [f for f in self.state_files() if not f.startswith(".")]
        self.assertEqual([f for f in files if f.endswith((".json", ".name"))], [],
                         "no marker and no .name")


class HookShTests(KitCase):
    def test_hook_sh_names_through_the_stub_with_the_exact_flag_list(self):
        res = self.run_hook_sh(self.payload(path=self.transcript()))
        self.assertEqual((res.returncode, res.stdout), (0, b""), res.stderr)
        calls = self.stub_calls()
        self.assertEqual(len(calls), 1)
        argv = calls[0]["argv"]
        self.assertEqual(argv[:-1], EXPECTED_ARGV_HEAD)
        self.assertEqual(len(argv), len(EXPECTED_ARGV_HEAD) + 1)
        self.assertTrue(argv[-1])
        self.assertLessEqual(len(calls[0]["stdin"]), 1500)
        self.assertIn(PROMPT, calls[0]["stdin"])
        self.assertIn(SID + ".name", self.state_files())
        with open(os.path.join(self.state, SID + ".name"), encoding="utf-8") as fh:
            self.assertEqual(fh.read().strip(), "🧪 stub name")

    def test_hook_sh_namer_off_makes_no_call(self):
        self.assertNoCall(self.run_hook_sh(self.payload(), env={"PALMFACE_NAMER": "off"}))

    def test_hook_sh_hooks_off_makes_no_call(self):
        self.assertNoCall(self.run_hook_sh(self.payload(), env={"PALMFACE_HOOKS": "off"}))

    def test_hook_sh_palmface_autopilot_on_makes_no_call(self):
        for value in ("on", "1", ""):
            with self.subTest(PALMFACE_AUTOPILOT=value):
                self.assertNoCall(self.run_hook_sh(self.payload(), env={"PALMFACE_AUTOPILOT": value}))
        with self.subTest(PALMFACE_AUTOPILOT="off"):
            res = self.run_hook_sh(self.payload(), env={"PALMFACE_AUTOPILOT": "off"})
            self.assertEqual((res.returncode, res.stdout), (0, b""), res.stderr)
            self.assertEqual(len(self.stub_calls()), 1, "off does not skip")
            self.assertIn(SID + ".name", self.state_files())

    def test_hook_sh_autonomous_makes_no_call(self):
        self.assertNoCall(self.run_hook_sh(self.payload(), env={"AUTONOMOUS": "1"}))

    def test_hook_sh_unattended_session_makes_no_call(self):
        self.assertNoCall(self.run_hook_sh(self.payload(), env={"CLAUDE_CODE_SESSION_ATTENDED": "0"}))

    def test_hook_sh_print_session_makes_no_call(self):
        self.assertNoCall(self.run_hook_sh(self.payload(), parent="print"))

    def test_hook_sh_without_clt_python_exits_quietly_off_the_python_stub(self):
        res = self.run_hook_sh(self.payload(), env={"SESSION_NAMER_PYTHON": "/nonexistent/python3"})
        self.assertNoCall(res)
        self.assertEqual(res.stderr, b"")
        with open(HOOK_SH, encoding="utf-8") as fh:
            code = [ln for ln in fh if not ln.lstrip().startswith("#")]
        stub = re.compile(r"(?<!CommandLineTools)/usr/bin/python3")
        self.assertEqual([ln for ln in code if stub.search(ln)], [],
                         "hook.sh never runs the /usr/bin/python3 stub")

    def test_hook_sh_existing_title_chain_x_makes_no_call(self):
        res = self.run_hook_sh(self.payload(title="chain-x"))
        self.assertNoCall(res)

    def test_hook_sh_skipped_run_under_300ms(self):
        data = json.dumps(self.payload()).encode("utf-8")
        e = dict(self.env)
        e.update({"AUTONOMOUS": "1", "LAUNCH_TARGET": HOOK_SH})
        times = []
        for _ in range(5):
            t = time.monotonic()
            res = subprocess.run([_LAUNCH_CLAUDE, _LAUNCH_SH], input=data, capture_output=True, env=e,
                                 timeout=30)
            times.append(time.monotonic() - t)
            self.assertEqual((res.returncode, res.stdout), (0, b""))
        self.assertLess(statistics.median(times), 0.3, times)
        self.assertEqual(self.stub_calls(), [])


class ApplierShTests(KitCase):
    def test_applier_without_jq_or_python_prints_one_title_line(self):
        empty = tempfile.mkdtemp(prefix="namer-kit-nopath-", dir=self.tmp)
        self.write_name("🦉 cmux setup")
        res = self.run_applier_sh(self.payload(), env={"PATH": empty})
        self.assertEqual(res.returncode, 0, res.stderr)
        lines = res.stdout.decode("utf-8").splitlines()
        self.assertEqual(len(lines), 1, res.stdout)
        self.assertEqual(json.loads(lines[0]), {"hookSpecificOutput": {
            "hookEventName": "UserPromptSubmit", "sessionTitle": "🦉 cmux setup"}})

    def test_applier_namer_off_prints_nothing(self):
        self.write_name()
        res = self.run_applier_sh(self.payload(), env={"PALMFACE_NAMER": "off"})
        self.assertEqual((res.returncode, res.stdout), (0, b""))

    def test_applier_hooks_off_prints_nothing(self):
        self.write_name()
        res = self.run_applier_sh(self.payload(), env={"PALMFACE_HOOKS": "off"})
        self.assertEqual((res.returncode, res.stdout), (0, b""))

    def test_applier_palmface_autopilot_on_prints_nothing(self):
        self.write_name()
        res = self.run_applier_sh(self.payload(), env={"PALMFACE_AUTOPILOT": "on"})
        self.assertEqual((res.returncode, res.stdout), (0, b""))


    def test_applier_bare_path_replaces_a_title_carried_from_another_session(self):
        empty = tempfile.mkdtemp(prefix="namer-kit-nopath-", dir=self.tmp)
        self.write_name("🦉 cmux setup")
        with open(os.path.join(self.state, "other-a.name"), "w", encoding="utf-8") as fh:
            fh.write("🌱 garden plan\n")
        odd = '🐝 say "hi" \\ now\tthen'
        with open(os.path.join(self.state, "other-b.json"), "wb") as fh:
            fh.write((json.dumps({"state": "done", "ts": 1, "tries": 1, "by": "hook", "name": odd},
                                 ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8"))
        want = {"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "sessionTitle": "🦉 cmux setup"}}
        for title in ("🌱 garden plan", odd):
            with self.subTest(title=title):
                res = self.run_applier_sh(self.payload(title=title), env={"PATH": empty})
                self.assertEqual(res.returncode, 0, res.stderr)
                lines = res.stdout.decode("utf-8").splitlines()
                self.assertEqual(len(lines), 1, res.stdout)
                self.assertEqual(json.loads(lines[0]), want)
        for title in ("chain-x", "🦉 cmux setup"):
            with self.subTest(title=title):
                res = self.run_applier_sh(self.payload(title=title), env={"PATH": empty})
                self.assertEqual((res.returncode, res.stdout), (0, b""))

    def test_applier_bare_path_escapes_quotes_backslashes_and_tabs_in_the_name(self):
        empty = tempfile.mkdtemp(prefix="namer-kit-nopath-", dir=self.tmp)
        name = 'a "quoted" \\ name\there'
        self.write_name(name)
        res = self.run_applier_sh(self.payload(event="SessionStart"), env={"PATH": empty})
        self.assertEqual(res.returncode, 0, res.stderr)
        lines = res.stdout.decode("utf-8").splitlines()
        self.assertEqual(len(lines), 1, res.stdout)
        self.assertEqual(json.loads(lines[0]), {"hookSpecificOutput": {
            "hookEventName": "SessionStart", "sessionTitle": name}})


class SettingsFragmentTests(unittest.TestCase):
    def test_settings_fragment_hook_is_async_and_named_once(self):
        with open(FRAGMENT, encoding="utf-8") as fh:
            frag = json.load(fh)
        self.assertEqual(list(frag), ["hooks"])
        found = [h for groups in frag["hooks"].values() for g in groups for h in g["hooks"]
                 if "hook.sh" in h["command"]]
        self.assertEqual(len(found), 1, "hook.sh is registered exactly once")
        self.assertIs(found[0].get("async"), True)


if __name__ == "__main__":
    unittest.main()
