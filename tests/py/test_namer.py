"""Unit tests for cmux/namer/namer.py.

No real model calls, ever: SESSION_NAMER_CLAUDE_BIN points at tests/py/stub_claude.py,
and a fail-loud fake `claude` (writes REAL-CALLED, exits 99) sits first on PATH.
Fixtures in tests/py/fixtures/transcripts/ are synthetic; the over-2 MB transcript
is generated in a temp dir at runtime.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
SRC = os.path.join(REPO, "cmux", "namer")
NAMER = os.path.join(SRC, "namer.py")
STUB = os.path.join(HERE, "stub_claude.py")
FIX = os.path.join(HERE, "fixtures", "transcripts")

sys.path.insert(0, SRC)
import namer  # noqa: E402

_SAVED_ENV = {}
_FAKE_DIR = ""
STUB_VARS = ("STUB_CLAUDE_REPLY", "STUB_CLAUDE_SLEEP", "STUB_CLAUDE_EXIT",
             "STUB_CLAUDE_LOG", "SESSION_NAMER_TIMEOUT", "STUB_CLAUDE_REPLIES",
             "STUB_CLAUDE_COUNTER", "SESSION_NAMER_STATE_DIR", "SESSION_NAMER_LOG",
             "PALMFACE_AUTOPILOT", "PALMFACE_HOOKS", "PALMFACE_NAMER",
             "CLAUDE_CODE_SESSION_ATTENDED", "SESSION_NAMER_PYTHON")


def setUpModule():
    global _SAVED_ENV, _FAKE_DIR
    _SAVED_ENV = dict(os.environ)
    _FAKE_DIR = tempfile.mkdtemp(prefix="namer-fake-claude-")
    fake = os.path.join(_FAKE_DIR, "claude")
    with open(fake, "w") as fh:
        fh.write('#!/bin/sh\ntouch "%s/REAL-CALLED"\nexit 99\n' % _FAKE_DIR)
    os.chmod(fake, 0o755)
    os.environ["PATH"] = _FAKE_DIR + os.pathsep + os.environ.get("PATH", "")
    os.environ["SESSION_NAMER_CLAUDE_BIN"] = STUB
    for k in STUB_VARS:
        os.environ.pop(k, None)


def tearDownModule():
    called = os.path.exists(os.path.join(_FAKE_DIR, "REAL-CALLED"))
    os.environ.clear()
    os.environ.update(_SAVED_ENV)
    shutil.rmtree(_FAKE_DIR, ignore_errors=True)
    if called:
        raise AssertionError("REAL-CALLED: a test reached the fail-loud fake claude")


def fx(name):
    return os.path.join(FIX, name + ".jsonl")


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="namer-test-")
        self.log = os.path.join(self.tmp, "stub.log")
        self._env = dict(os.environ)
        os.environ["STUB_CLAUDE_LOG"] = self.log

    def tearDown(self):
        os.environ.clear()
        os.environ.update(self._env)
        shutil.rmtree(self.tmp, ignore_errors=True)
        self.assertFalse(os.path.exists(os.path.join(_FAKE_DIR, "REAL-CALLED")),
                         "the real claude was called")

    def calls(self):
        if not os.path.exists(self.log):
            return []
        with open(self.log, encoding="utf-8") as fh:
            return [json.loads(line) for line in fh if line.strip()]

    def setenv(self, **kw):
        for k, v in kw.items():
            os.environ[k] = str(v)

    def cli(self, *args, **env):
        e = dict(os.environ)
        e.update({k: str(v) for k, v in env.items()})
        return subprocess.run([sys.executable, NAMER] + list(args), capture_output=True,
                              text=True, env=e, timeout=60)

    def write(self, name, lines):
        path = os.path.join(self.tmp, name)
        with open(path, "w", encoding="utf-8") as fh:
            for obj in lines:
                fh.write(json.dumps(obj, ensure_ascii=False) + "\n")
        return path


def user_line(text, **extra):
    d = {"type": "user", "entrypoint": "cli", "sessionId": "00000000-0000-4000-8000-000000000999",
         "message": {"role": "user", "content": text}}
    d.update(extra)
    return d


# --------------------------------------------------------------- extraction

class ExtractionTests(Case):
    """AC6.2 on the synthetic openers."""

    def test_plain(self):
        self.assertEqual(namer.first_substantive_prompt(fx("plain")),
                         "Plan the herb garden for the balcony this spring")

    def test_real_prompt_after_clear(self):
        self.assertEqual(namer.first_substantive_prompt(fx("clear-then-prompt")),
                         "Sketch a reading list for the winter evenings")

    def test_paste_unwrapped(self):
        src = namer.first_substantive_prompt(fx("pasted"))
        self.assertTrue(src.startswith("Draft a packing list for a weekend hike"), src)
        self.assertNotIn("pasted_content", src)
        self.assertNotIn("<", src)

    def test_cd_dot_and_cd_and(self):
        self.assertEqual(namer.first_substantive_prompt(fx("cd-dot")), "plan the garden")
        self.assertEqual(namer.first_substantive_prompt(fx("cd-and")), "plan the garden")

    def test_command_args_kept(self):
        self.assertEqual(namer.first_substantive_prompt(fx("command-args")), "make the card warmer")

    def test_bare_path_gives_none(self):
        self.assertIsNone(namer.first_substantive_prompt(fx("bare-path")))

    def test_second_prompt_after_short_opener(self):
        self.assertEqual(namer.first_substantive_prompt(fx("short-then-real")),
                         "Plan the herb garden for the balcony this spring")

    def test_telegram_detected(self):
        src = namer.first_substantive_prompt(fx("telegram"))
        self.assertTrue(namer.is_telegram(src))
        self.assertFalse(namer.is_telegram(namer.first_substantive_prompt(fx("plain"))))

    def test_entrypoints(self):
        self.assertEqual(namer.first_entrypoint(fx("plain")), "cli")
        self.assertEqual(namer.first_entrypoint(fx("sdk-cli")), "sdk-cli")
        self.assertEqual(namer.first_substantive_prompt(fx("sdk-cli")),
                         "Summarise the meeting notes for the garden group")
        self.assertIsNone(namer.first_entrypoint(os.path.join(self.tmp, "missing.jsonl")))

    def _big(self, filler_bytes):
        head = [{"type": "mode", "mode": "default", "sessionId": "x"},
                {"type": "file-history-snapshot", "pad": "z" * filler_bytes}]
        return self.write("big.jsonl", head + [user_line("Plan the herb garden for the balcony")])

    def test_nothing_past_the_2mb_head(self):
        path = self._big(2 * 1024 * 1024 + 10)
        self.assertGreater(os.path.getsize(path), namer.MAX_HEAD_BYTES)
        self.assertIsNone(namer.first_substantive_prompt(path))

    def test_prompt_inside_the_head_is_found(self):
        path = self._big(1024 * 1024)
        self.assertEqual(namer.first_substantive_prompt(path), "Plan the herb garden for the balcony")

    def test_missing_transcript_uses_stdin_prompt(self):
        missing = os.path.join(self.tmp, "not-yet.jsonl")
        self.assertEqual(namer.first_substantive_prompt(missing, "cd /tmp/x && plan the garden beds"),
                         "plan the garden beds")
        self.assertIsNone(namer.first_substantive_prompt(missing, "hi there"))
        self.assertIsNone(namer.first_substantive_prompt(missing, None))

    def test_transcript_without_the_prompt_uses_stdin(self):
        # at hook time the transcript holds only the /clear lines
        path = self.write("cleared.jsonl", [
            user_line("<local-command-caveat>synthetic caveat</local-command-caveat>", isMeta=True),
            user_line("<command-name>/clear</command-name>\n<command-message>clear</command-message>\n"
                      "<command-args></command-args>")])
        self.assertEqual(namer.first_substantive_prompt(path, "Sketch the winter reading list"),
                         "Sketch the winter reading list")
        self.assertIsNone(namer.first_substantive_prompt(path))

    def test_source_capped_at_1500(self):
        path = self.write("long.jsonl", [user_line("word " * 1000)])
        src = namer.first_substantive_prompt(path)
        self.assertEqual(len(src), namer.MAX_SOURCE_CHARS)

    def test_sidechain_and_meta_lines_skipped(self):
        path = self.write("side.jsonl", [
            user_line("Sidechain text that is long enough", isSidechain=True),
            user_line("Meta text that is long enough", isMeta=True),
            user_line("Plan the herb garden today")])
        self.assertEqual(namer.first_substantive_prompt(path), "Plan the herb garden today")

    def test_never_raises(self):
        garbage = os.path.join(self.tmp, "garbage.jsonl")
        with open(garbage, "wb") as fh:
            fh.write(b"\xff\xfe not json\n{\"type\": \"user\", \"message\": 5}\n")
        for bad in (None, 12345, self.tmp, garbage, os.path.join(self.tmp, "nope")):
            self.assertIsNone(namer.first_substantive_prompt(bad))
        self.assertIsNone(namer.first_entrypoint(None))


class CleanPromptTests(unittest.TestCase):
    def test_rules(self):
        c = namer.clean_prompt
        self.assertEqual(c("/clear"), "")
        self.assertEqual(c("/probe make the card warmer"), "make the card warmer")
        self.assertEqual(c("/home/example/notes/plan.md"), "/home/example/notes/plan.md")
        self.assertEqual(c("<local-command-caveat>x y z</local-command-caveat>plan the garden"),
                         "plan the garden")
        self.assertEqual(c("<system-reminder>a b c</system-reminder> plan the garden"), "plan the garden")
        self.assertEqual(c('cd "/tmp/my dir". plan the garden'), "plan the garden")
        self.assertEqual(c("cd ~/a.b/c. plan the garden"), "plan the garden")
        self.assertEqual(c("cd /tmp/x &&plan the garden"), "plan the garden")
        self.assertEqual(c("  plan\n the\tgarden  "), "plan the garden")
        self.assertEqual(c(None), "")
        self.assertEqual(c(42), "")


# ------------------------------------------------------------------- names

class NameRuleTests(unittest.TestCase):
    """AC5.4 and ledger L-001."""

    def test_accepts(self):
        for name in ("🦉 cmux setup", "🪄 growth plan", "📬 inbox triage", "🌱 två åkrar",
                     "🛠️ fix the build", "📱 phone sync 2", "🎮 doom 64", "☕ cafe decade"):
            self.assertEqual(namer.validate(name), name, name)

    def test_rejects(self):
        for name in ("cmux setup", "🦉 cmux", "🦉 one two three four",
                     "🧭 discovery-2026-11 design plan", "🧭 discovery 2026 11",
                     "🧭 ticket 4f3a9c2e", "🦉 Cmux setup", "🦉  cmux setup",
                     "🦉🦉 cmux setup", "🦉 cmux setup.", "", None, 5,
                     "🦉 " + "a" * 20 + " " + "b" * 20):
            self.assertIsNone(namer.validate(name), repr(name))

    def test_length_limit(self):
        ok = "🦉 " + "a" * 18 + " " + "b" * 19        # 40 characters
        self.assertEqual(len(ok), 40)
        self.assertEqual(namer.validate(ok), ok)
        self.assertIsNone(namer.validate(ok + "b"))

    def test_cleanup(self):
        self.assertEqual(namer.cleanup('"🦉 Cmux Setup."'), "🦉 cmux setup")
        self.assertEqual(namer.cleanup("🦉 Cmux Setup."), "🦉 cmux setup")
        self.assertEqual(namer.cleanup("`🦉 cmux_setup`\nbecause it is about cmux"), "🦉 cmux setup")
        self.assertEqual(namer.cleanup("🦉cmux-setup"), "🦉 cmux setup")
        self.assertEqual(namer.cleanup(None), "")

    def test_ledger_l001(self):
        for name in ("🧭 discovery-2026-11 design plan", "🧭 discovery 2026 11",
                     "🧭 ticket 4f3a9c2e"):
            self.assertIsNone(namer.validate(name), name)
        self.assertEqual(namer.validate("🦉 cmux setup"), "🦉 cmux setup")

    def test_date_id_boundaries(self):
        for name in ("🎮 doom 123", "🧭 ticket abc12"):
            self.assertEqual(namer.validate(name), name, name)
        for name in ("🎮 doom 1234", "🧭 ticket 4f3a9c"):
            self.assertIsNone(namer.validate(name), name)

    def test_telegram_constant(self):
        self.assertEqual(namer.TELEGRAM_NAME, "📱 telegram")

    def test_system_prompt_holds_the_examples(self):
        for ex in ("🪄 growth plan", "📬 inbox triage", "🦉 cmux setup"):
            self.assertIn(ex, namer.SYSTEM_PROMPT)

    def test_prompts_state_the_word_limit(self):
        for prompt in (namer.SYSTEM_PROMPT,):
            self.assertIn("exactly 2 or 3", prompt)
            self.assertIn("Never 4 or more words", prompt)


# ------------------------------------------------------------- binary/env

class ResolveBinTests(Case):
    def _exe(self, *parts):
        path = os.path.join(self.tmp, *parts)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as fh:
            fh.write("#!/bin/sh\nexit 0\n")
        os.chmod(path, 0o755)
        return path

    def test_env_wins(self):
        self.setenv(SESSION_NAMER_CLAUDE_BIN="/some/where/claude")
        self.assertEqual(namer.resolve_bin(), "/some/where/claude")

    def test_path_skips_cmux(self):
        shim = self._exe("cmux-shim", "claude")
        target = self._exe("Applications", "cmux.app", "bin", "claude")
        link_dir = os.path.join(self.tmp, "links")
        os.makedirs(link_dir)
        os.symlink(target, os.path.join(link_dir, "claude"))
        real = self._exe("real", "claude")
        os.environ.pop("SESSION_NAMER_CLAUDE_BIN", None)
        os.environ["PATH"] = os.pathsep.join([os.path.dirname(shim), link_dir, os.path.dirname(real)])
        self.assertEqual(namer.resolve_bin(), real)

    def test_none_found(self):
        os.environ.pop("SESSION_NAMER_CLAUDE_BIN", None)
        os.environ["PATH"] = os.path.join(self.tmp, "empty")
        self.assertIsNone(namer.resolve_bin())
        self.assertIsNone(namer.build_argv(namer.SYSTEM_PROMPT, "x"))
        self.assertIsNone(namer.name_for("Plan the herb garden for the balcony"))


class IsolationTests(Case):
    """AC5.1 (argv, empty temp cwd) and AC5.2 (child env)."""

    def setUp(self):
        super().setUp()
        self.setenv(CMUX_SOCKET_PATH="/tmp/fake.sock", CMUX_SURFACE_ID="s1", CLAUDECODE="1",
                    CLAUDE_CODE_ENTRYPOINT="cli", CLAUDE_CODE_SSE_PORT="1234")

    def test_argv_holds_every_isolation_flag(self):
        self.assertEqual(namer.name_for("Plan the herb garden for the balcony"), "🧪 stub name")
        (call,) = self.calls()
        argv = call["argv"]

        def after(flag):
            self.assertIn(flag, argv)
            return argv[argv.index(flag) + 1]

        for flag in ("-p", "--disable-slash-commands", "--strict-mcp-config", "--no-session-persistence"):
            self.assertIn(flag, argv)
        self.assertEqual(after("--model"), "haiku")
        self.assertEqual(after("--tools"), "")
        self.assertEqual(after("--setting-sources"), "project")
        self.assertEqual(json.loads(after("--settings")), {"disableAllHooks": True})
        self.assertEqual(after("--system-prompt"), namer.SYSTEM_PROMPT)
        # the session text goes on stdin, never into argv
        self.assertNotIn("herb", " ".join(argv))
        self.assertIn("Plan the herb garden for the balcony", call["stdin"])

    def test_child_cwd_is_empty_and_removed(self):
        namer.name_for("Plan the herb garden for the balcony")
        (call,) = self.calls()
        self.assertEqual(call["cwd_listing"], [])
        self.assertIn("session-namer-", os.path.basename(call["cwd"]))
        self.assertFalse(os.path.exists(call["cwd"]))

    def test_child_env(self):
        namer.name_for("Plan the herb garden for the balcony")
        env = self.calls()[0]["env"]
        self.assertEqual(env.get("SESSION_NAMER_CHILD"), "1")
        self.assertEqual(env.get("CLAUDE_CODE_DISABLE_CLAUDE_MDS"), "1")
        self.assertEqual(env.get("CLAUDE_CODE_DISABLE_AUTO_MEMORY"), "1")
        self.assertEqual({k for k in env if k.startswith("CLAUDE_CODE_")},
                         {"CLAUDE_CODE_DISABLE_CLAUDE_MDS", "CLAUDE_CODE_DISABLE_AUTO_MEMORY"})
        self.assertNotIn("CLAUDECODE", env)
        self.assertEqual([k for k in env if k.startswith("CMUX")], [])

    def test_child_env_function(self):
        env = namer.child_env({"PATH": "/bin", "CMUX_X": "1", "CLAUDECODE": "1",
                               "CLAUDE_CODE_FOO": "1", "HOME": "/h"})
        self.assertEqual(env, {"PATH": "/bin", "HOME": "/h", "SESSION_NAMER_CHILD": "1",
                               "CLAUDE_CODE_DISABLE_CLAUDE_MDS": "1",
                               "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"})

    def test_tmpdir_holds_the_child_cwd(self):
        tmpdir = os.path.join(self.tmp, "tmpdir")
        os.makedirs(tmpdir)
        res = self.cli("--text", "Plan the herb garden for the balcony", TMPDIR=tmpdir)
        self.assertEqual(res.returncode, 0, res.stderr)
        cwd = self.calls()[0]["cwd"]
        self.assertTrue(os.path.realpath(cwd).startswith(os.path.realpath(tmpdir)), cwd)
        self.assertEqual(os.listdir(tmpdir), [])


class TimeoutTests(Case):
    """AC5.3."""

    def test_timeout_returns_none_and_kills_the_child(self):
        self.setenv(STUB_CLAUDE_SLEEP="20", SESSION_NAMER_TIMEOUT="1")
        t0 = time.monotonic()
        self.assertIsNone(namer.name_for("Plan the herb garden for the balcony"))
        self.assertLess(time.monotonic() - t0, 3.0)
        (call,) = self.calls()
        time.sleep(0.2)
        with self.assertRaises(ProcessLookupError):
            os.kill(call["pid"], 0)
        self.assertFalse(os.path.exists(call["cwd"]))

    def test_default_timeout_is_25(self):
        os.environ.pop("SESSION_NAMER_TIMEOUT", None)
        self.assertEqual(namer._timeout(), 25.0)


class NameForTests(Case):
    def test_reply_cleaned_once(self):
        self.setenv(STUB_CLAUDE_REPLY='"🦉 Cmux Setup."')
        self.assertEqual(namer.name_for("Set up cmux as the daily home"), "🦉 cmux setup")

    def test_first_line_only(self):
        self.setenv(STUB_CLAUDE_REPLY="🦉 cmux setup\nIt is about cmux.")
        self.assertEqual(namer.name_for("Set up cmux as the daily home"), "🦉 cmux setup")

    def test_invalid_reply_gives_none(self):
        for reply in ("Here is a name: cmux setup", "🧭 discovery-2026-11 design plan", ""):
            self.setenv(STUB_CLAUDE_REPLY=reply)
            self.assertIsNone(namer.name_for("Set up cmux as the daily home"), reply)

    def _seq(self, replies):
        self.setenv(STUB_CLAUDE_REPLIES=json.dumps(replies, ensure_ascii=False),
                    STUB_CLAUDE_COUNTER=os.path.join(self.tmp, "count"))

    def test_invalid_first_reply_is_retried_once_in_the_same_run(self):      # P-2-1-2
        self._seq(["🌿 balcony herb garden plan", "🌿 balcony herb garden"])
        self.assertEqual(namer.name_for("Plan the herb garden for the balcony"),
                         "🌿 balcony herb garden")
        calls = self.calls()
        self.assertEqual(len(calls), 2)
        self.assertIn("previous reply broke the rules", calls[1]["stdin"])
        self.assertNotIn("previous reply broke the rules", calls[0]["stdin"])

    def test_two_invalid_replies_give_no_name_after_exactly_two_calls(self):
        self._seq(["🌿 balcony herb garden plan", "🌿 balcony herb garden plan again"])
        self.assertIsNone(namer.name_for("Plan the herb garden for the balcony"))
        self.assertEqual(len(self.calls()), 2)

    def test_valid_first_reply_makes_one_call(self):
        self._seq(["🌿 balcony herb garden"])
        self.assertEqual(namer.name_for("Plan the herb garden for the balcony"),
                         "🌿 balcony herb garden")
        self.assertEqual(len(self.calls()), 1)

    def test_no_retry_when_the_child_fails_or_times_out(self):
        self.setenv(STUB_CLAUDE_EXIT="1")
        self.assertIsNone(namer.name_for("Plan the herb garden for the balcony"))
        self.assertEqual(len(self.calls()), 1)

    def test_retry_gets_only_the_remaining_budget(self):
        self._seq(["🌿 balcony herb garden plan", "🌿 balcony herb garden"])
        self.setenv(STUB_CLAUDE_SLEEP="1.2", SESSION_NAMER_TIMEOUT="2.5")
        t0 = time.monotonic()
        # first call ~1.2s, leaving ~1.3s (< RETRY_MIN_S): no retry, run stays inside 2.5s
        self.assertIsNone(namer.name_for("Plan the herb garden for the balcony"))
        self.assertLess(time.monotonic() - t0, 2.5)
        self.assertEqual(len(self.calls()), 1)

    def test_stub_failure_gives_none(self):
        self.setenv(STUB_CLAUDE_EXIT="1")
        self.assertIsNone(namer.name_for("Set up cmux as the daily home"))

    def test_missing_binary_gives_none(self):
        self.setenv(SESSION_NAMER_CLAUDE_BIN=os.path.join(self.tmp, "no-such-claude"))
        self.assertIsNone(namer.name_for("Set up cmux as the daily home"))

    def test_empty_or_odd_input_makes_no_call(self):
        for text in ("", "   ", None, 7):
            self.assertIsNone(namer.name_for(text))
        self.assertEqual(self.calls(), [])

    def test_telegram_needs_no_call(self):
        self.assertEqual(namer.name_for('<channel source="telegram">hello there friend</channel>'),
                         "📱 telegram")
        self.assertEqual(self.calls(), [])

    def test_ai_title_is_extra_input(self):
        namer.name_for("Set up cmux as the daily home", ai_title="Cmux setup session")
        self.assertIn("Cmux setup session", self.calls()[0]["stdin"])

    def test_input_capped(self):
        namer.name_for("word " * 1000)
        self.assertLess(len(self.calls()[0]["stdin"]), namer.MAX_SOURCE_CHARS + 100)


# --------------------------------------------------------------------- CLI

class CliTests(Case):
    def test_text_prints_name(self):
        res = self.cli("--text", "Plan the herb garden for the balcony")
        self.assertEqual((res.returncode, res.stdout), (0, "🧪 stub name\n"))

    def test_text_failure_prints_nothing(self):
        res = self.cli("--text", "Plan the herb garden for the balcony", STUB_CLAUDE_EXIT="1")
        self.assertEqual((res.returncode, res.stdout), (1, ""))
        res = self.cli("--text", "Plan the herb garden", STUB_CLAUDE_REPLY="not a name")
        self.assertEqual((res.returncode, res.stdout), (1, ""))

    def test_source(self):
        res = self.cli("--source", fx("cd-dot"))
        self.assertEqual((res.returncode, res.stdout), (0, "plan the garden\n"))
        res = self.cli("--source", fx("bare-path"))
        self.assertEqual((res.returncode, res.stdout), (1, ""))
        self.assertEqual(self.calls(), [])

    def test_bad_arguments_exit_nonzero(self):
        res = self.cli()
        self.assertNotEqual(res.returncode, 0)
        self.assertEqual(res.stdout, "")


if __name__ == "__main__":
    unittest.main()
