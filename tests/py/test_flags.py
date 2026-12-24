"""The flag-replay table and the entry point."""
import os
import subprocess
import sys
import tempfile
import unittest

import rows_testlib as rt  # noqa: F401  (puts src on sys.path)
from agent_rows.flags import replay_flags


class CmuxWrapperFlags(unittest.TestCase):
    """cmux's claude wrapper flags are dropped (live bug 2026-12-08: every cmux row was refused)."""

    def test_wrapper_flags_dropped(self):
        argv = ('/home/example/.local/bin/claude --settings /home/example/.cmuxterm/claude-settings/8d4b.json '
                '--mcp-config={"mcpServers":{"cmux-cua":{"command":"/home/example/Library/Application '
                'Support/cmux/cua","args":[]}}} --resume 7888c8c3-199a-482e-a91d-1576758bf9b6')
        self.assertEqual(replay_flags(argv), ([], None))

    def test_wrapper_flags_dropped_keeps_others(self):
        argv = ('claude --settings /home/example/.cmuxterm/claude-settings/a.json --model opus '
                '--mcp-config {"mcpServers":{"cmux-cua":{}}} --permission-mode auto')
        self.assertEqual(replay_flags(argv), (["--model", "opus", "--permission-mode", "auto"], None))

    def test_own_settings_still_replayed_and_own_json_still_refused(self):
        self.assertEqual(replay_flags("claude --settings /home/example/my.json"),
                         (["--settings", "/home/example/my.json"], None))
        self.assertEqual(replay_flags('claude --mcp-config {"mcpServers":{"mine":{}}}'),
                         ([], "flags: cannot replay --mcp-config"))


class FlagTable(unittest.TestCase):
    def check(self, argv, flags=None, reason=None):
        got = replay_flags(argv)
        if reason is None:
            self.assertEqual(got, (flags, None), argv)
        else:
            self.assertEqual(got, ([], reason), argv)

    def test_build_spec_table(self):
        self.check("claude --model opus --resume abc some prompt", ["--model", "opus"])
        self.check("claude -c --model x", ["--model", "x"])
        self.check("claude --continue", [])
        self.check("claude --fork-session --model x", ["--model", "x"])
        self.check("claude --session-id 1111-2222 --model y", ["--model", "y"])
        self.check("claude -r abc --add-dir /tmp/x", ["--add-dir", "/tmp/x"])
        self.check("claude --resume", [])

    def test_refusals_have_exact_reasons(self):
        self.check("claude --append-system-prompt be nice", reason="flags: cannot replay --append-system-prompt")
        self.check("claude --system-prompt x", reason="flags: cannot replay --system-prompt")
        self.check("claude --agents x", reason="flags: cannot replay --agents")
        self.check("claude -p hello", reason="flags: cannot replay -p")
        self.check("claude --print hello", reason="flags: cannot replay --print")
        self.check('claude --settings {"hooks":{}}', reason="flags: cannot replay --settings")
        self.check('claude --mcp-config {"a":1}', reason="flags: cannot replay --mcp-config")

    def test_unknown_flags(self):
        self.check("claude --weird word", reason="flags: ambiguous --weird word")
        self.check("claude --weird --model z", ["--weird", "--model", "z"])
        self.check("claude --dangerously-skip-permissions", ["--dangerously-skip-permissions"])

    def test_executable_prefix_dropped(self):
        self.check("/home/example/.local/bin/claude --setting-sources project,local --strict-mcp-config "
                   "--settings /p/s.json --model haiku --session-id 0a1b",
                   ["--setting-sources", "project,local", "--strict-mcp-config", "--settings",
                    "/p/s.json", "--model", "haiku"])
        self.check("node /x/cli.js --model opus", ["--model", "opus"])
        self.check("claude", [])
        self.check("", [])

    def test_order_and_eq_forms(self):
        self.check("claude --add-dir /a --model=opus -n solo --effort high --resume=abc",
                   ["--add-dir", "/a", "--model=opus", "-n", "solo", "--effort", "high"])
        self.check(["claude", "--model", "sonnet", "", "--add-dir", "/tmp/x"],
                   ["--model", "sonnet", "--add-dir", "/tmp/x"])

    def test_name_with_spaces_refused(self):
        # ps flattens argv: a multi-word name can't be replayed (it would rename the session)
        self.check("claude --name 🧪 stub name", reason="flags: ambiguous --name stub")
        self.check("claude --name solo --model x", ["--name", "solo", "--model", "x"])


class EntryPoint(unittest.TestCase):
    def test_help_names_six_subcommands(self):
        p = subprocess.run([sys.executable, rt.BIN, "--help"], stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, timeout=30)
        self.assertEqual(p.returncode, 0)
        out = p.stdout.decode()
        for sub in ("sleep", "card", "poll", "chains", "doctor", "sleep-pick"):
            self.assertIn(sub, out)

    def test_symlink_in_another_dir_imports(self):
        d = tempfile.mkdtemp(prefix="rows-link-")
        try:
            link = os.path.join(d, "palmface-rows")
            os.symlink(rt.BIN, link)
            p = subprocess.run([link, "--help"], cwd=d, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, timeout=30)
            self.assertEqual(p.returncode, 0, p.stderr.decode())
        finally:
            import shutil
            shutil.rmtree(d, ignore_errors=True)

    def test_built_subcommands_run(self):
        """Doctor runs, here on an isolated env: stub cmux, temp state and
        sessions dirs, a tmux socket with no server, launchctl stubbed by /usr/bin/false."""
        import shutil
        d = tempfile.mkdtemp(prefix="rows-built-")
        try:
            env = dict((k, v) for k, v in os.environ.items()
                       if not k.startswith(("CMUX_", "CLAUDE", "AGENT_ROW_", "STUB_", "TMUX", "PALMFACE_", "CHAIN_")))
            env.update({"HOME": d, "AGENT_ROW_CMUX": rt.STUB_CMUX, "AGENT_ROW_STATE_DIR": os.path.join(d, "state"),
                        "AGENT_ROW_SESSIONS_DIR": os.path.join(d, "sessions"),
                        "AGENT_ROW_TMUX_SOCKET": "palmface-rows-test-none",
                        "AGENT_ROW_LAUNCHCTL": "/usr/bin/false",
                        "STUB_CMUX_STATE": os.path.join(d, "cmux.json"),
                        "STUB_CMUX_LOG": os.path.join(d, "cmux.log")})
            os.makedirs(env["AGENT_ROW_SESSIONS_DIR"])
            # chains --once is back; `move` is not shipped.
            for sub, want in ((["chains", "--once"], ""), (["doctor"], "rows asleep: 0")):
                p = subprocess.run([sys.executable, rt.BIN] + sub, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, timeout=30, env=env)
                self.assertEqual(p.returncode, 0, (sub, p.stderr.decode()))
                self.assertNotIn("not built yet", p.stderr.decode())
                self.assertIn(want, p.stdout.decode())
        finally:
            shutil.rmtree(d, ignore_errors=True)

if __name__ == "__main__":
    unittest.main()
