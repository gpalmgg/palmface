"""Unit tests for the naming hook: cmux/namer/hook.py, cmux/namer/applier.sh,
namer.append_title and the marker helpers.

No real model calls, ever: SESSION_NAMER_CLAUDE_BIN points at tests/py/stub_claude.py,
and a fail-loud fake `claude` (writes REAL-CALLED, exits 99) sits first on PATH.
Hooks run as subprocesses on stdin JSON with env-overridden dirs. Fixtures from
tests/py/fixtures/transcripts/ are only ever copied into a temp dir.

The hook's `-p` rule looks at the NEAREST ancestor process named claude, so each
hook run here has a fake parent: /bin/bash through a symlink named `claude`
(argv[0] basename `claude`), running launch.sh, with or without `-p`. A symlink
to the Python interpreter does not work on this machine: the framework build
re-execs itself and ps then shows Python.app, not claude. The fake parent also
keeps the tests independent of the chain session (itself a `claude -p`).

This module runs outside the sandbox (tests/agent-rows.sh, pass 2): hook.py reads `ps`, which
the sandbox cannot execute.
"""
import hashlib
import json
import os
import resource
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
SRC = os.path.join(REPO, "cmux", "namer")
HOOK = os.path.join(SRC, "hook.py")
APPLIER = os.path.join(SRC, "applier.sh")
NAMER_PY = os.path.join(SRC, "namer.py")
STUB = os.path.join(HERE, "stub_claude.py")
FIX = os.path.join(HERE, "fixtures", "transcripts")
SETTINGS_FRAGMENT = os.path.join(REPO, "cmux", "settings.namer.json")
PY = os.path.realpath(sys.executable)

sys.path.insert(0, SRC)
import namer  # noqa: E402

SID = "00000000-0000-4000-8000-0000000000c2"
SID_B = "00000000-0000-4000-8000-0000000000b2"
SID_OTHER = "00000000-0000-4000-8000-0000000000d2"
STUB_NAME = "🧪 stub name"
PROMPT = "Plan the herb garden for the balcony this spring"
SKIP_ENV = ("AUTONOMOUS", "FORGE_SESSION", "SESSION_NAMER_CHILD", "PALMFACE_AUTOPILOT")
ABSENT = object()

_SAVED_ENV = {}
_FAKE_DIR = ""
_LAUNCH_CLAUDE = ""
_LAUNCH_SH = ""

LAUNCH_SH = """\
# Fake claude parent for hook tests: run as `<dir>/claude launch.sh [-p|--print]`
# (a symlink to /bin/bash), so ps shows argv[0] with basename claude.
if [ -n "${LAUNCH_BARRIER:-}" ]; then
  while [ ! -e "$LAUNCH_BARRIER" ]; do sleep 0.01; done
fi
"$LAUNCH_PY" "$LAUNCH_TARGET"
exit $?
"""


def setUpModule():
    global _SAVED_ENV, _FAKE_DIR, _LAUNCH_CLAUDE, _LAUNCH_SH
    _SAVED_ENV = dict(os.environ)
    _FAKE_DIR = tempfile.mkdtemp(prefix="hook-fake-claude-")
    fake = os.path.join(_FAKE_DIR, "claude")
    with open(fake, "w") as fh:
        fh.write('#!/bin/sh\ntouch "%s/REAL-CALLED"\nexit 99\n' % _FAKE_DIR)
    os.chmod(fake, 0o755)
    os.environ["PATH"] = _FAKE_DIR + os.pathsep + os.environ.get("PATH", "")
    os.environ["SESSION_NAMER_CLAUDE_BIN"] = STUB
    for k in ("STUB_CLAUDE_REPLY", "STUB_CLAUDE_SLEEP", "STUB_CLAUDE_EXIT", "STUB_CLAUDE_LOG",
              "SESSION_NAMER_STATE_DIR", "SESSION_NAMER_LOG", "SESSION_NAMER_TIMEOUT",
              "PALMFACE_HOOKS", "PALMFACE_NAMER", "CLAUDE_CODE_SESSION_ATTENDED",
              "SESSION_NAMER_PYTHON") + SKIP_ENV:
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


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read_bytes(path):
    with open(path, "rb") as fh:
        return fh.read()


def title_line(sid, name):
    return ('{"type":"custom-title","customTitle":"%s","sessionId":"%s"}\n' % (name, sid)).encode("utf-8")


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="hook-test-")
        self.state = os.path.join(self.tmp, "state")
        self.log = os.path.join(self.tmp, "namer-log.jsonl")
        self.stub_log = os.path.join(self.tmp, "stub.log")
        self.env = dict(os.environ)
        for k in SKIP_ENV:
            self.env.pop(k, None)
        self.env.update({
            "SESSION_NAMER_STATE_DIR": self.state,
            "SESSION_NAMER_LOG": self.log,
            "SESSION_NAMER_CLAUDE_BIN": STUB,
            "SESSION_NAMER_TIMEOUT": "10",
            "STUB_CLAUDE_LOG": self.stub_log,
        })

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)
        self.assertFalse(os.path.exists(os.path.join(_FAKE_DIR, "REAL-CALLED")),
                         "the real claude was called")

    # ------------------------------------------------------------ helpers
    def copy_fx(self, name, dest=None):
        dest = dest or os.path.join(self.tmp, name + ".jsonl")
        shutil.copyfile(os.path.join(FIX, name + ".jsonl"), dest)
        return dest

    def header_only(self, sid=SID):
        """A transcript Claude Code has created but holding no user line yet."""
        path = os.path.join(self.tmp, "header-only.jsonl")
        with open(path, "w", encoding="utf-8") as fh:
            fh.write('{"type":"mode","mode":"default","sessionId":"%s"}\n' % sid)
            fh.write('{"type":"permission-mode","permissionMode":"default","sessionId":"%s"}\n' % sid)
        return path

    def payload(self, sid=SID, path=None, prompt=PROMPT, title=ABSENT, event="UserPromptSubmit"):
        d = {"session_id": sid, "transcript_path": path or os.path.join(self.tmp, "missing.jsonl"),
             "cwd": "/tmp", "hook_event_name": event, "permission_mode": "default"}
        if prompt is not None:
            d["prompt"] = prompt
        if title is not ABSENT:
            d["session_title"] = title
        return d

    def run_hook(self, payload, parent="interactive", env=None, hook=HOOK, raw=None):
        e = dict(self.env)
        e.update(env or {})
        if parent is None:
            argv = [PY, hook]
        else:
            e.update({"LAUNCH_PY": PY, "LAUNCH_TARGET": hook})
            argv = [_LAUNCH_CLAUDE, _LAUNCH_SH] + {"interactive": [], "print": ["-p"],
                                                  "print-long": ["--print"]}[parent]
        data = raw if raw is not None else json.dumps(payload, ensure_ascii=False).encode("utf-8")
        res = subprocess.run(argv, input=data, capture_output=True, env=e, timeout=60)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(res.stdout, b"", "path (b): the hook prints nothing (L-002)")
        return res

    def run_applier(self, payload, env=None):
        e = dict(self.env)
        e.update(env or {})
        res = subprocess.run(["/bin/bash", APPLIER], input=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
                             capture_output=True, env=e, timeout=30)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(res.stderr, b"")
        return res

    def stub_calls(self):
        if not os.path.exists(self.stub_log):
            return []
        with open(self.stub_log, encoding="utf-8") as fh:
            return [json.loads(line) for line in fh if line.strip()]

    def marker(self, sid=SID):
        path = namer.marker_path(self.state, sid)
        if not os.path.exists(path):
            return None
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)

    def write_marker(self, sid, rec, age_s=0):
        os.makedirs(self.state, exist_ok=True)
        path = namer.marker_path(self.state, sid)
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(json.dumps(rec, ensure_ascii=False, separators=(",", ":")) + "\n")
        if age_s:
            t = time.time() - age_s
            os.utime(path, (t, t))
        return path

    def write_name(self, sid, name, age_s=0):
        os.makedirs(self.state, exist_ok=True)
        path = namer.name_path(self.state, sid)
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(name + "\n")
        if age_s:
            t = time.time() - age_s
            os.utime(path, (t, t))
        return path

    def logged(self, who="hook"):
        if not os.path.exists(self.log):
            return []
        with open(self.log, encoding="utf-8") as fh:
            return [r for r in (json.loads(line) for line in fh if line.strip()) if r.get("who") == who]

    def decisions(self):
        return [r["decision"] for r in self.logged("hook")]

    def assertSkipped(self, decision, sid=SID):
        self.assertIsNone(self.marker(sid), "a skip writes no marker")
        self.assertFalse(os.path.exists(namer.name_path(self.state, sid)))
        self.assertEqual(self.stub_calls(), [], "a skip never calls the namer")
        self.assertEqual(self.decisions()[-1], decision)

    def assertNamed(self, name=STUB_NAME, sid=SID, tries=1, decision="named"):
        m = self.marker(sid)
        self.assertIsNotNone(m)
        self.assertEqual((m["state"], m["tries"], m["by"], m.get("name")), ("done", tries, "hook", name))
        self.assertEqual(namer.read_name(self.state, sid), name)
        self.assertEqual(self.decisions()[-1], decision)


# =============================================================== AC7.1 skips
class SkipRuleTests(Case):
    def test_env_vars_skip_before_reading_anything(self):
        for k in SKIP_ENV:
            with self.subTest(var=k):
                tr = self.copy_fx("plain")
                before = read_bytes(tr)
                res = self.run_hook(self.payload(path=tr), env={k: "1"})
                self.assertEqual(res.stderr, b"")
                self.assertSkipped("skip-env")
                self.assertFalse(os.path.exists(self.state), "no state dir is even created")
                self.assertEqual(read_bytes(tr), before)

    def test_env_var_set_but_empty_still_skips(self):
        for k in ("AUTONOMOUS", "PALMFACE_AUTOPILOT"):
            with self.subTest(var=k):
                self.run_hook(self.payload(path=self.copy_fx("plain")), env={k: ""})
                self.assertSkipped("skip-env")

    def test_session_title_with_no_marker_anywhere_is_never_touched(self):
        # L-005: a chain title or his /rename name
        self.write_name(SID_OTHER, "🦉 cmux setup")
        for title in ("chain-x", "blossom", "river hub"):
            with self.subTest(title=title):
                tr = self.copy_fx("plain")
                before = read_bytes(tr)
                self.run_hook(self.payload(path=tr, title=title))
                self.assertSkipped("skip-titled")
                self.assertEqual(read_bytes(tr), before)

    def test_session_title_that_is_our_own_name(self):
        self.write_marker(SID, {"state": "done", "ts": int(time.time()), "tries": 1, "by": "hook",
                                "name": "🦉 cmux setup"})
        self.write_name(SID, "🦉 cmux setup")
        self.run_hook(self.payload(path=self.copy_fx("plain"), title="🦉 cmux setup"))
        self.assertEqual(self.stub_calls(), [])
        self.assertEqual(self.decisions()[-1], "skip-titled")

    def test_first_user_line_not_cli(self):
        tr = self.copy_fx("sdk-cli")
        before = read_bytes(tr)
        self.run_hook(self.payload(path=tr))
        self.assertSkipped("skip-entrypoint")
        self.assertEqual(read_bytes(tr), before)

    def test_print_parent_and_no_transcript(self):
        self.run_hook(self.payload(), parent="print")
        self.assertSkipped("skip-print")

    def test_print_parent_long_flag(self):
        self.run_hook(self.payload(), parent="print-long")
        self.assertSkipped("skip-print")

    def test_print_parent_and_transcript_without_user_line(self):
        # c1: an async hook can find the transcript already created with 0 user lines
        tr = self.header_only()
        before = read_bytes(tr)
        self.run_hook(self.payload(path=tr), parent="print")
        self.assertSkipped("skip-print")
        self.assertEqual(read_bytes(tr), before)

    def test_short_opener_writes_no_marker_and_next_prompt_names(self):
        self.run_hook(self.payload(prompt="fix it"))
        self.assertSkipped("skip-short")
        self.run_hook(self.payload(prompt=PROMPT))
        self.assertNamed()
        self.assertEqual(len(self.stub_calls()), 1)

    def test_slash_only_and_bare_path_openers(self):
        tr = self.copy_fx("bare-path")
        for prompt in ("/probe", "/tmp/example/notes.txt", "cd /tmp/example."):
            with self.subTest(prompt=prompt):
                self.run_hook(self.payload(path=tr, prompt=prompt))
                self.assertSkipped("skip-short")


# ============================================================ naming (path b)
class NamingTests(Case):
    def test_interactive_parent_names_a_fixture_copy(self):
        tr = self.copy_fx("plain")
        pre = read_bytes(tr)
        self.run_hook(self.payload(path=tr))
        self.assertNamed()
        after = read_bytes(tr)
        self.assertEqual(after, pre + title_line(SID, STUB_NAME))
        self.assertEqual(len(self.stub_calls()), 1)

    def test_missing_transcript_gets_only_the_name_file(self):
        missing = os.path.join(self.tmp, "not-yet.jsonl")
        self.run_hook(self.payload(path=missing))
        self.assertNamed()
        self.assertFalse(os.path.exists(missing), "the transcript is never created")

    def test_source_is_the_cleaned_stdin_prompt_when_the_transcript_lacks_it(self):
        tr = self.header_only()
        self.run_hook(self.payload(path=tr, prompt="/probe make the card warmer for winter"))
        self.assertNamed()
        stdin = self.stub_calls()[0]["stdin"]
        self.assertIn("make the card warmer for winter", stdin)
        self.assertNotIn("/probe", stdin)

    def test_pasted_prompt_is_unwrapped(self):
        paste = ('\n\n<pasted_content id="p1">\nPacking list for a weekend hike: tent, stove, map\n'
                 '</pasted_content id="p1">\n')
        self.run_hook(self.payload(prompt=paste))
        self.assertNamed()
        stdin = self.stub_calls()[0]["stdin"]
        self.assertIn("Packing list for a weekend hike", stdin)
        self.assertNotIn("pasted_content", stdin)

    def test_transcript_opener_wins_over_the_stdin_prompt(self):
        self.run_hook(self.payload(path=self.copy_fx("short-then-real"), prompt="something else entirely now"))
        self.assertNamed()
        self.assertNotIn("something else entirely", self.stub_calls()[0]["stdin"])

    def test_absent_and_empty_session_title_both_mean_unset(self):
        self.run_hook(self.payload(sid=SID, title=ABSENT))
        self.assertNamed(sid=SID)
        self.run_hook(self.payload(sid=SID_B, title=""))
        self.assertNamed(sid=SID_B)
        self.assertEqual(len(self.stub_calls()), 2)

    def test_telegram_opener_gets_the_fixed_name_without_a_call(self):
        tr = self.copy_fx("telegram")
        pre = read_bytes(tr)
        self.run_hook(self.payload(path=tr))
        self.assertNamed(name=namer.TELEGRAM_NAME, decision="named-telegram")
        self.assertEqual(self.stub_calls(), [])
        self.assertEqual(read_bytes(tr), pre + title_line(SID, namer.TELEGRAM_NAME))

    def test_print_parent_does_not_skip_once_a_cli_user_line_exists(self):
        # judgement call (c2 handoff): the -p rule only decides while the
        # transcript holds no user line; after that the entrypoint rule decides
        self.run_hook(self.payload(path=self.copy_fx("plain")), parent="print")
        self.assertNamed()

    def test_direct_run_on_a_cli_transcript_names(self):
        # the prove flow runs hook.py straight from a (headless) chain shell
        self.run_hook(self.payload(path=self.copy_fx("plain")), parent=None)
        self.assertNamed()

    def test_after_clear_transcript_names_from_the_stdin_prompt(self):
        self.run_hook(self.payload(path=self.copy_fx("clear-then-prompt")))
        self.assertNamed()

    def test_log_lines_hold_the_fields_and_never_prompt_text(self):
        self.run_hook(self.payload(prompt="Sketch zanzibar quokka itinerary for the autumn trip"))
        self.run_hook(self.payload(sid=SID_B, title="chain-x"))
        recs = self.logged("hook")
        self.assertEqual([r["decision"] for r in recs], ["named", "skip-titled"])
        for r in recs:
            self.assertTrue({"ts", "sid", "event", "decision", "session_title", "elapsed_ms"} <= set(r))
            self.assertEqual(r["event"], "UserPromptSubmit")
        with open(self.log, encoding="utf-8") as fh:
            text = fh.read()
        self.assertNotIn("zanzibar", text)
        self.assertNotIn("quokka", text)

    def test_default_state_dir_follows_home(self):
        home = os.path.join(self.tmp, "home")
        os.mkdir(home)
        env = {"HOME": home}
        e = dict(self.env)
        e.pop("SESSION_NAMER_STATE_DIR")
        self.env = e
        self.run_hook(self.payload(), env=env)
        self.assertTrue(os.path.isfile(os.path.join(home, ".claude", "palmface", "state", "session-names", SID + ".json")))


# ================================================================ carry-over
class CarryOverTests(Case):
    """/clear carries the old title into the new session ."""

    def test_title_equal_to_another_sessions_name_file_is_unset(self):
        self.write_name(SID_OTHER, "🦉 cmux setup")
        tr = self.copy_fx("clear-then-prompt")
        self.run_hook(self.payload(path=tr, title="🦉 cmux setup"))
        self.assertNamed()
        self.assertTrue(read_bytes(tr).endswith(title_line(SID, STUB_NAME)))

    def test_title_equal_to_another_sessions_marker_name_is_unset(self):
        self.write_marker(SID_OTHER, {"state": "done", "ts": int(time.time()), "tries": 1,
                                      "by": "hook", "name": "📬 inbox triage"})
        self.run_hook(self.payload(title="📬 inbox triage"))
        self.assertNamed()

    def test_carried_title_still_counts_after_a_failed_try(self):          # P-2-1-3
        self.write_name(SID_OTHER, "🦉 cmux setup")
        self.write_marker(SID, {"state": "failed", "ts": int(time.time()), "tries": 1, "by": "hook"})
        self.run_hook(self.payload(title="🦉 cmux setup"))
        self.assertEqual(len(self.stub_calls()), 1)
        self.assertEqual(self.decisions()[-1], "named")

    def test_failed_try_then_carried_title_retries_up_to_three_tries(self):
        self.write_name(SID_OTHER, "🦉 cmux setup")
        self.env["STUB_CLAUDE_EXIT"] = "1"
        for want in ("failed", "failed", "failed"):
            self.run_hook(self.payload(title="🦉 cmux setup"))
            self.assertEqual(self.decisions()[-1], want)
        self.assertEqual(len(self.stub_calls()), 3)
        self.run_hook(self.payload(title="🦉 cmux setup"))     # tries used up
        self.assertEqual(self.decisions()[-1], "skip-marker")
        self.assertEqual(len(self.stub_calls()), 3)

    def test_carried_title_is_kept_once_this_session_has_its_own_name(self):
        self.write_name(SID_OTHER, "🦉 cmux setup")
        self.write_marker(SID, {"state": "done", "ts": int(time.time()), "tries": 1, "by": "hook",
                                "name": "🌱 garden plan"})
        self.run_hook(self.payload(title="🦉 cmux setup"))
        self.assertEqual(self.stub_calls(), [])
        self.assertEqual(self.decisions()[-1], "skip-titled")

    def test_rename_title_wins_after_a_failed_try(self):                   # L-005
        self.write_name(SID_OTHER, "🦉 cmux setup")
        self.write_marker(SID, {"state": "failed", "ts": int(time.time()), "tries": 1, "by": "hook"})
        self.run_hook(self.payload(title="my own rename"))
        self.assertEqual(self.stub_calls(), [])
        self.assertEqual(self.decisions()[-1], "skip-titled")

    def test_title_unlike_any_stored_name_is_kept(self):
        self.write_name(SID_OTHER, "🦉 cmux setup")
        self.run_hook(self.payload(title="🦉 cmux setup two"))
        self.assertSkipped("skip-titled")


# =================================================================== markers
class MarkerTests(Case):
    def test_two_runs_at_the_same_moment_make_one_call(self):          # AC8.1
        barrier = os.path.join(self.tmp, "go")
        e = dict(self.env)
        e.update({"LAUNCH_PY": PY, "LAUNCH_TARGET": HOOK, "LAUNCH_BARRIER": barrier,
                  "STUB_CLAUDE_SLEEP": "1"})
        data = json.dumps(self.payload()).encode("utf-8")
        procs = [subprocess.Popen([_LAUNCH_CLAUDE, _LAUNCH_SH], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=e)
                 for _ in range(2)]
        for p in procs:
            p.stdin.write(data)
            p.stdin.close()
        time.sleep(0.5)
        with open(barrier, "w"):
            pass
        for p in procs:
            self.assertEqual(p.wait(timeout=60), 0)
            self.assertEqual(p.stdout.read(), b"")
            p.stdout.close()
            p.stderr.close()
        self.assertEqual(len(self.stub_calls()), 1)
        self.assertEqual(sorted(self.decisions()), ["named", "skip-marker"])
        m = self.marker()
        self.assertEqual((m["state"], m["tries"], m["name"]), ("done", 1, STUB_NAME))

    def test_stale_inflight_is_taken_over(self):                        # AC8.2
        self.write_marker(SID, {"state": "inflight", "ts": int(time.time()) - 121, "tries": 1, "by": "hook"})
        self.run_hook(self.payload())
        self.assertEqual(len(self.stub_calls()), 1)
        self.assertNamed(tries=2)

    def test_fresh_inflight_is_left_alone(self):                        # AC8.2
        path = self.write_marker(SID, {"state": "inflight", "ts": int(time.time()) - 60, "tries": 1, "by": "hook"})
        before = read_bytes(path)
        self.run_hook(self.payload())
        self.assertEqual(self.stub_calls(), [])
        self.assertEqual(read_bytes(path), before)
        self.assertEqual(self.decisions()[-1], "skip-marker")

    def test_three_failed_tries_then_no_fourth_call(self):              # AC8.3
        for _ in range(4):
            self.run_hook(self.payload(), env={"STUB_CLAUDE_EXIT": "1"})
        self.assertEqual(len(self.stub_calls()), 3)
        m = self.marker()
        self.assertEqual((m["state"], m["tries"]), ("failed", 3))
        self.assertEqual(self.decisions(), ["failed", "failed", "failed", "skip-marker"])

    def test_failed_marker_is_retried_and_can_succeed(self):
        self.write_marker(SID, {"state": "failed", "ts": int(time.time()), "tries": 2, "by": "hook"})
        self.run_hook(self.payload())
        self.assertNamed(tries=3)

    def test_done_is_final(self):
        self.write_marker(SID, {"state": "done", "ts": int(time.time()) - 9999, "tries": 1, "by": "hook",
                                "name": "🦉 cmux setup"})
        self.run_hook(self.payload())
        self.assertEqual(self.stub_calls(), [])
        self.assertEqual(self.decisions()[-1], "skip-marker")

    def test_stale_inflight_after_three_tries_is_not_taken_over(self):
        self.write_marker(SID, {"state": "inflight", "ts": int(time.time()) - 500, "tries": 3, "by": "hook"})
        self.run_hook(self.payload())
        self.assertEqual(self.stub_calls(), [])

    def test_unreadable_marker_counts_as_inflight_since_its_mtime(self):
        os.makedirs(self.state)
        path = namer.marker_path(self.state, SID)
        open(path, "w").close()
        self.run_hook(self.payload())
        self.assertEqual(self.stub_calls(), [], "a fresh empty marker is another run's")
        t = time.time() - 200
        os.utime(path, (t, t))
        self.run_hook(self.payload())
        self.assertNamed(tries=2)

    def test_old_markers_are_pruned_once_a_day(self):                   # AC8.3
        old_m = self.write_marker("old-31", {"state": "done", "ts": 1, "tries": 1, "by": "hook"}, age_s=31 * 86400)
        old_n = self.write_name("old-31", "🦉 cmux setup", age_s=31 * 86400)
        new_m = self.write_marker("new-29", {"state": "done", "ts": 1, "tries": 1, "by": "hook"}, age_s=29 * 86400)
        stamp = os.path.join(self.state, ".last-prune")
        with open(stamp, "w"):
            pass
        t = time.time() - 3600                                          # pruned an hour ago
        os.utime(stamp, (t, t))
        self.run_hook(self.payload(sid=SID_B))
        self.assertTrue(os.path.exists(old_m), "no prune within a day of the last one")
        t = time.time() - 2 * 86400
        os.utime(stamp, (t, t))
        self.run_hook(self.payload(sid=SID))
        self.assertFalse(os.path.exists(old_m))
        self.assertFalse(os.path.exists(old_n))
        self.assertTrue(os.path.exists(new_m))
        self.assertGreater(os.stat(stamp).st_mtime, time.time() - 60)
        self.assertNamed(sid=SID)

    def test_prune_runs_when_there_is_no_stamp(self):
        old_m = self.write_marker("old-31", {"state": "done", "ts": 1, "tries": 1, "by": "hook"}, age_s=31 * 86400)
        self.run_hook(self.payload())
        self.assertFalse(os.path.exists(old_m))
        self.assertTrue(os.path.exists(os.path.join(self.state, ".last-prune")))

    def test_acquire_marker_takes_over_only_once(self):
        os.makedirs(self.state)
        self.write_marker(SID, {"state": "inflight", "ts": int(time.time()) - 300, "tries": 1, "by": "hook"})
        self.assertEqual(namer.acquire_marker(self.state, SID), 2)
        self.assertIsNone(namer.acquire_marker(self.state, SID))
        self.assertEqual([f for f in os.listdir(self.state) if f.startswith(".")], [],
                         "no claim or temp file is left")


# ============================================================ AC7.3 failures
class FailureTests(Case):
    def test_stub_exit_1_marks_failed_silently(self):
        tr = self.copy_fx("plain")
        before = read_bytes(tr)
        res = self.run_hook(self.payload(path=tr), env={"STUB_CLAUDE_EXIT": "1"})
        self.assertEqual(res.stderr, b"")
        m = self.marker()
        self.assertEqual((m["state"], m["tries"]), ("failed", 1))
        self.assertIsNone(namer.read_name(self.state, SID))
        self.assertEqual(read_bytes(tr), before)

    def test_invalid_stub_reply_marks_failed(self):
        self.run_hook(self.payload(), env={"STUB_CLAUDE_REPLY": "Discovery-2026-11 design plan for the thing"})
        self.assertEqual(self.marker()["state"], "failed")

    def _hook_copy_with_namer(self, namer_source):
        d = os.path.join(self.tmp, "hookcopy")
        os.mkdir(d)
        shutil.copyfile(HOOK, os.path.join(d, "hook.py"))
        with open(os.path.join(d, "namer.py"), "w", encoding="utf-8") as fh:
            fh.write(namer_source)
        return os.path.join(d, "hook.py")

    def test_namer_that_raises_marks_failed_silently(self):
        hook = self._hook_copy_with_namer(
            "import importlib.util\n"
            "_s = importlib.util.spec_from_file_location('_real_namer', %r)\n"
            "_m = importlib.util.module_from_spec(_s)\n"
            "_s.loader.exec_module(_m)\n"
            "globals().update({k: v for k, v in vars(_m).items() if not k.startswith('__')})\n"
            "def name_for(*a, **k):\n"
            "    raise RuntimeError('namer exploded')\n" % NAMER_PY)
        res = self.run_hook(self.payload(), hook=hook)
        self.assertEqual(res.stderr, b"")
        m = self.marker()
        self.assertEqual((m["state"], m["tries"]), ("failed", 1))

    def test_namer_that_cannot_import_is_silent(self):
        hook = self._hook_copy_with_namer("this is not python (\n")
        res = self.run_hook(self.payload(), hook=hook)
        self.assertEqual(res.stderr, b"")
        self.assertIsNone(self.marker())
        self.assertEqual(self.decisions(), ["error"])

    def test_garbage_and_odd_stdin(self):
        for raw in (b"", b"not json", b"[1, 2]", b'{"session_id": 5}', b'{"session_id": "../../evil"}',
                    b"\xff\xfe"):
            with self.subTest(raw=raw):
                res = self.run_hook(None, raw=raw)
                self.assertEqual(res.stderr, b"")
        self.assertFalse(os.path.exists(os.path.join(self.tmp, "evil.json")))
        self.assertEqual(self.stub_calls(), [])

    def test_unwritable_transcript_still_names_through_the_name_file(self):
        tr = self.copy_fx("plain")
        os.chmod(tr, 0o444)
        before = read_bytes(tr)
        self.run_hook(self.payload(path=tr))
        self.assertNamed()
        self.assertEqual(read_bytes(tr), before)


# ======================================================== AC7.2 headless speed
class HeadlessSpeedTests(Case):
    def test_autonomous_exits_silently_under_300ms(self):
        # Wall-clock time counts the time other programs hold the CPU, so against a fixed 300 ms a busy
        # Mac measured its load, not the hook (a full run at load 33 to 55 on 8 cores failed it). The
        # limit stays 300 ms, but each batch also runs, interleaved with the hook, a reference: a bare
        # start of the same python (-I -c pass). The hook is a python script that exits at once, so its
        # cost is mostly interpreter start, and the reference slows down with the load as the hook does.
        # Measured on this Mac in 16 batches of 5 (8 quiet, 8 with 12 busy loops on 8 cores): the hook's
        # median wall over the reference's was 0.81 to 0.92 quiet and 0.71 to 1.44 busy (hook 30 ms quiet,
        # 108 to 150 ms busy). The multiplier is 4, almost 3 times the worst ratio seen.
        # A batch passes when the hook's median wall is under max(0.3, 4 times the reference's median
        # wall). On a quiet Mac the reference is about 35 ms, so the bound is 300 ms and a hook that
        # really takes 300 ms still fails. A batch that misses is run again, up to 3 batches in all,
        # because a burst of other work slows the hook unevenly. Every batch's hook and reference
        # times are printed on failure.
        payload = json.dumps({"session_id": SID, "transcript_path": "/nonexistent/x.jsonl", "cwd": "/tmp",
                              "prompt": "plan the herb garden for the balcony", "session_title": ""}).encode()
        e = dict(self.env)
        e["AUTONOMOUS"] = "1"
        batches = []
        for _ in range(3):
            times, refs = [], []
            for _ in range(5):
                t = time.monotonic()
                res = subprocess.run([PY, HOOK], input=payload, capture_output=True, env=e, timeout=30)
                times.append(time.monotonic() - t)
                self.assertEqual((res.returncode, res.stdout, res.stderr), (0, b"", b""))
                t = time.monotonic()
                subprocess.run([PY, "-I", "-c", "pass"], input=b"", capture_output=True, env=e, timeout=30)
                refs.append(time.monotonic() - t)
            batches.append((times, refs))
            if statistics.median(times) < max(0.3, 4 * statistics.median(refs)):
                break
        else:
            self.fail("; ".join("hook %r reference %r" % b for b in batches))
        self.assertFalse(os.path.exists(self.state))


# ============================================================ AC9.1 / AC9.2
class AppendTitleTests(Case):
    def test_appends_exactly_one_line_and_keeps_earlier_bytes(self):
        tr = self.copy_fx("plain")
        pre = read_bytes(tr)
        written = namer.append_title(tr, SID, "🦉 cmux setup")
        after = read_bytes(tr)
        self.assertEqual(written, title_line(SID, "🦉 cmux setup"))
        self.assertEqual(sha(after[:len(pre)]), sha(pre))
        self.assertEqual(after[len(pre):], written)
        self.assertEqual(after.count(b"\n") - pre.count(b"\n"), 1)
        self.assertIn("🦉".encode("utf-8"), written, "UTF-8, never \\u-escaped")

    def test_line_shape_is_compact_with_fixed_key_order(self):
        line = namer.title_line(SID, "🌱 två åkrar").decode("utf-8")
        self.assertEqual(line, '{"type":"custom-title","customTitle":"🌱 två åkrar","sessionId":"%s"}\n' % SID)

    def test_missing_trailing_newline_gets_one_first(self):
        tr = os.path.join(self.tmp, "no-nl.jsonl")
        with open(tr, "wb") as fh:
            fh.write(b'{"type":"mode","mode":"default","sessionId":"x"}')
        pre = read_bytes(tr)
        written = namer.append_title(tr, SID, "🦉 cmux setup")
        self.assertEqual(written, b"\n" + title_line(SID, "🦉 cmux setup"))
        self.assertEqual(read_bytes(tr), pre + written)

    def test_empty_file_gets_just_the_line(self):
        tr = os.path.join(self.tmp, "empty.jsonl")
        open(tr, "w").close()
        self.assertEqual(namer.append_title(tr, SID, "🦉 cmux setup"), title_line(SID, "🦉 cmux setup"))

    def test_missing_transcript_is_not_created(self):
        tr = os.path.join(self.tmp, "absent.jsonl")
        self.assertIsNone(namer.append_title(tr, SID, "🦉 cmux setup"))
        self.assertFalse(os.path.exists(tr))

    def test_bad_arguments_return_none(self):
        tr = self.copy_fx("plain")
        before = read_bytes(tr)
        for args in ((None, SID, "🦉 cmux setup"), (tr, "", "🦉 cmux setup"), (tr, SID, ""), (tr, SID, None)):
            self.assertIsNone(namer.append_title(*args))
        self.assertEqual(read_bytes(tr), before)


# =================================================================== AC9.3
class ApplierTests(Case):
    def expected(self, name, event="UserPromptSubmit"):
        return {"hookSpecificOutput": {"hookEventName": event, "sessionTitle": name}}

    def test_prints_the_name_when_title_is_absent_or_empty(self):
        self.write_name(SID, "🦉 cmux setup")
        for title in (ABSENT, ""):
            with self.subTest(title=title):
                out = self.run_applier(self.payload(title=title)).stdout
                self.assertEqual(out.count(b"\n"), 1)
                self.assertEqual(json.loads(out), self.expected("🦉 cmux setup"))
                self.assertIn("🦉".encode("utf-8"), out)

    def test_session_start_uses_its_own_event_name(self):
        self.write_name(SID, "🦉 cmux setup")
        p = self.payload(event="SessionStart", prompt=None)
        p["source"] = "resume"
        self.assertEqual(json.loads(self.run_applier(p).stdout), self.expected("🦉 cmux setup", "SessionStart"))

    def test_silent_without_a_name_file(self):
        self.assertEqual(self.run_applier(self.payload()).stdout, b"")

    def test_silent_when_the_title_is_already_ours(self):
        self.write_name(SID, "🦉 cmux setup")
        self.assertEqual(self.run_applier(self.payload(title="🦉 cmux setup")).stdout, b"")

    def test_silent_over_a_title_with_no_marker_anywhere(self):          # L-005
        self.write_name(SID, "🦉 cmux setup")
        self.write_name(SID_OTHER, "🌱 garden plan")
        for title in ("chain-x", "blossom", "🌱 garden plan extra"):
            with self.subTest(title=title):
                self.assertEqual(self.run_applier(self.payload(title=title)).stdout, b"")

    def test_carried_title_from_another_name_file_is_replaced(self):
        self.write_name(SID, "🦉 cmux setup")
        self.write_name(SID_OTHER, "🌱 garden plan")
        out = self.run_applier(self.payload(title="🌱 garden plan")).stdout
        self.assertEqual(json.loads(out), self.expected("🦉 cmux setup"))

    def test_carried_title_from_another_marker_is_replaced(self):
        self.write_name(SID, "🦉 cmux setup")
        self.write_marker(SID_OTHER, {"state": "done", "ts": 1, "tries": 1, "by": "hook", "name": "📬 inbox triage"})
        out = self.run_applier(self.payload(title="📬 inbox triage")).stdout
        self.assertEqual(json.loads(out), self.expected("🦉 cmux setup"))

    def test_silent_when_a_skip_variable_is_set(self):
        self.write_name(SID, "🦉 cmux setup")
        for k in SKIP_ENV:
            with self.subTest(var=k):
                self.assertEqual(self.run_applier(self.payload(), env={k: "1"}).stdout, b"")

    def test_silent_on_odd_input(self):
        self.write_name(SID, "🦉 cmux setup")
        for raw in (b"", b"not json", b'{"session_id":"../state/x"}', b'{"session_id":"' + SID.encode() + b'"'):
            with self.subTest(raw=raw):
                res = subprocess.run(["/bin/bash", APPLIER], input=raw, capture_output=True, env=self.env, timeout=30)
                self.assertEqual((res.returncode, res.stdout), (0, b""))

    def test_title_with_a_newline_is_never_matched(self):
        self.write_name(SID, "🦉 cmux setup")
        self.write_name(SID_OTHER, "🌱 garden plan")
        self.assertEqual(self.run_applier(self.payload(title="x\n🌱 garden plan")).stdout, b"")

    def test_log_line_fields(self):
        self.write_name(SID, "🦉 cmux setup")
        self.run_applier(self.payload())
        self.run_applier(self.payload(title="🦉 cmux setup"))
        recs = self.logged("applier")
        self.assertEqual([r["decision"] for r in recs], ["apply", "adopted"])
        self.assertEqual([r["session_title"] for r in recs], [None, "🦉 cmux setup"])
        for r in recs:
            self.assertTrue({"ts", "sid", "event", "decision", "session_title", "elapsed_ms"} <= set(r))

    @staticmethod
    def wall_ratio(batch):
        # the batch's median wall time over its bound: 300 ms, or 5 times the reference's median wall
        # time when that is more (below 1 passes)
        return statistics.median(batch[5]) / max(0.3, 5 * statistics.median(batch[6]))

    def test_under_50ms_median_of_5(self):
        # The applier's own cost: the CPU time (user + system) of the applier and everything it waited
        # for, per run. Wall-clock time also counts the time other programs hold the CPU, so on a busy
        # Mac it measured the load, not the applier. The limit: the median of 5 runs under 50 ms.
        # When every core is busy even CPU time grows (context switches, work landing on the efficiency
        # cores): measured on this Mac the applier's median went from about 41 ms (quiet) to 60 ms with
        # 8 busy loops on 8 CPUs. So each batch also runs, interleaved with the applier, a reference
        # that starts the same programs on tiny input and does nothing else (plutil, tr, sed, awk, cat,
        # date under one bash): quiet 18 to 26 ms, 27 to 30 ms with 8 busy loops. The applier's median
        # was 1.8 to 2.3 times the reference's in every one of 18 measured batches, quiet or busy.
        # A batch passes when its median CPU is under 50 ms (as before), or when it is under 50 ms after
        # taking out the slowdown the reference shows: median / max(1, reference / 18 ms) < 50 ms, that
        # is, no more than 2.78 times the reference once the reference is above 18 ms. On a quiet Mac the
        # reference is about 18 to 20 ms, so the allowance is a few percent at most and an applier that
        # really costs 50 ms or more still fails; one that costs 120 ms (measured with 80 ms of burn
        # added) is 4 to 6 times the reference and fails under any load. A batch that misses is run
        # again, up to 3 batches in all, because a burst of other work slows the applier unevenly. CPU
        # time hides waiting (a sleep, a blocking read, a lock), so the median wall time of some batch
        # must also stay under 300 ms, the bound of the headless check above. With every core busy wall
        # time is the load again (the applier's median wall was 275 to 546 ms with 8 busy loops, its
        # CPU about 55 ms, and a single batch can hit a long stall), so that bound is relative too: the
        # wall median may instead be up to 5 times the reference's wall median (measured 1.8 to 4.0
        # times in 18 batches). An applier that sleeps for 300 ms fails either way on a quiet Mac,
        # where the reference's wall is about 20 ms. Every batch's applier CPU, reference CPU and wall
        # times are printed when either check fails.
        self.write_name(SID, "\U0001F989 cmux setup")
        e = dict(self.env)
        e.pop("SESSION_NAMER_LOG")                       # as installed: no log
        data = json.dumps(self.payload()).encode("utf-8")
        ref = ("printf x | /usr/bin/plutil -extract a raw -o - - 2> /dev/null; "
               "printf x | /usr/bin/tr -d a | /usr/bin/sed -e s/a/b/ | /usr/bin/awk '{print}' > /dev/null; "
               "/bin/cat /dev/null; /bin/date +%s > /dev/null")

        def cpu_of(cmd, stdin):
            before = resource.getrusage(resource.RUSAGE_CHILDREN)
            t = time.monotonic()
            res = subprocess.run(cmd, input=stdin, capture_output=True, env=e, timeout=30)
            wall = time.monotonic() - t
            after = resource.getrusage(resource.RUSAGE_CHILDREN)
            return (after.ru_utime - before.ru_utime) + (after.ru_stime - before.ru_stime), wall, res

        batches = []
        for _ in range(3):
            times, refs, walls, ref_walls = [], [], [], []
            for _ in range(5):
                c, w, res = cpu_of(["/bin/bash", APPLIER], data)
                times.append(c)
                walls.append(w)
                self.assertNotEqual(res.stdout, b"")
                rc, rw, _ = cpu_of(["/bin/bash", "-c", ref], b"")
                refs.append(rc)
                ref_walls.append(rw)
            med, ref_med = statistics.median(times), statistics.median(refs)
            norm = med / max(1.0, ref_med / 0.018)       # the median with the machine's slowdown taken out
            batches.append((min(med, norm), med, times, ref_med, refs, walls, ref_walls))
            if batches[-1][0] < 0.05 and self.wall_ratio(batches[-1]) < 1:
                break
        why = "; ".join("cpu %r (median %.4f, reference median %.4f, adjusted %.4f) reference %r wall %r "
                        "reference wall %r" % (b[2], b[1], b[3], b[0], b[4], b[5], b[6]) for b in batches)
        best = min(batches, key=lambda b: b[0])
        self.assertLess(best[0], 0.05, why)
        self.assertLess(min(self.wall_ratio(b) for b in batches), 1, why)

    def test_carried_check_stays_fast_with_many_sessions(self):
        self.write_name(SID, "🦉 cmux setup")
        for i in range(300):
            self.write_name("00000000-0000-4000-8000-%012d" % i, "🌱 garden plan %d" % i)
        e = dict(self.env)
        e.pop("SESSION_NAMER_LOG")
        data = json.dumps(self.payload(title="🌱 garden plan 299")).encode("utf-8")
        times = []
        for _ in range(5):
            t = time.monotonic()
            res = subprocess.run(["/bin/bash", APPLIER], input=data, capture_output=True, env=e, timeout=30)
            times.append(time.monotonic() - t)
            self.assertEqual(json.loads(res.stdout), self.expected("🦉 cmux setup"))
        self.assertLess(statistics.median(times), 0.2, times)


# ============================================================ T11 template
class HookTemplateTests(unittest.TestCase):
    def test_template_wires_the_hook_as_install_will(self):
        with open(SETTINGS_FRAGMENT, encoding="utf-8") as fh:
            tpl = json.load(fh)
        ups = [h for g in tpl["hooks"]["UserPromptSubmit"] for h in g["hooks"]]
        ss = [h for g in tpl["hooks"]["SessionStart"] for h in g["hooks"]]
        hook = [h for h in ups if "hook.sh" in h["command"]]
        appl_ups = [h for h in ups if "applier.sh" in h["command"]]
        appl_ss = [h for h in ss if "applier.sh" in h["command"]]
        self.assertEqual(len(hook), 1)
        self.assertIs(hook[0].get("async"), True)
        self.assertEqual((len(appl_ups), len(appl_ss)), (1, 1))
        for h in appl_ups + appl_ss:
            self.assertFalse(h.get("async", False), "the applier is sync")
        for h in hook + appl_ups + appl_ss:
            self.assertTrue(h["command"].startswith('/bin/bash "$HOME/.claude/palmface/hooks/session-namer/'),
                            h["command"])
            self.assertNotIn("SESSION_NAMER_CLAUDE_BIN", h["command"], "nothing is baked at install")


if __name__ == "__main__":
    unittest.main()
