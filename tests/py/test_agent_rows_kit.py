"""The kit's own checks of the agent_rows package (not ported; counted in tests/py/KIT.tsv).

They cover what the kit added to the ported code: the "not built yet" guard of the command, how
cmuxcli finds the cmux CLI and asks its version, the rows state default, and the doctor lines the
ported doctor test checks by name only. Everything runs in-process on a temp HOME and a temp PATH;
no cmux is run (the Cmux object's run() is replaced), and the only programs started are tiny
sw_vers stand-ins written into the temp dir.
"""
import io
import os
import shutil
import tempfile
import unittest
from unittest import mock

import rows_testlib as rt  # noqa: F401  (puts cmux/lib on sys.path)
from agent_rows import cli, cmuxcli, doctor, state


class TempHome(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="rows-kit-")
        self.home = os.path.join(self.tmp, "home")
        self.bin = os.path.join(self.tmp, "bin")
        os.makedirs(self.home)
        os.makedirs(self.bin)
        env = {"HOME": self.home, "PATH": self.bin, "TMPDIR": self.tmp, "PYTHONDONTWRITEBYTECODE": "1"}
        self.env = mock.patch.dict(os.environ, env, clear=True)
        self.env.start()

    def tearDown(self):
        self.env.stop()
        shutil.rmtree(self.tmp, ignore_errors=True)

    def tool(self, name, body):
        path = os.path.join(self.bin, name)
        with open(path, "w") as f:
            f.write("#!/bin/sh\n" + body + "\n")
        os.chmod(path, 0o755)
        return path


class CliGuard(unittest.TestCase):
    def test_subcommand_whose_module_is_absent_says_not_built_and_exits_2(self):
        with mock.patch.dict(cli._MODULE, {"chains": "no_such_module_for_this_test"}), \
                mock.patch("sys.stderr", new_callable=io.StringIO) as err:
            rc = cli.main(["chains", "--once"])
        self.assertEqual(rc, 2)
        self.assertEqual(err.getvalue(), "palmface-rows chains: not built yet\n")

    def test_every_subcommand_has_a_module_and_doctor_is_built(self):
        self.assertEqual(sorted(cli._MODULE), sorted(cli.SUBCOMMANDS))
        self.assertTrue(cli._built("doctor"))


class CmuxCli(TempHome):
    def test_agent_row_cmux_wins_over_everything(self):
        os.environ["AGENT_ROW_CMUX"] = "/nonexistent/stub-cmux"
        self.tool("cmux", "exit 0")
        self.assertEqual(cmuxcli.Cmux().path, "/nonexistent/stub-cmux")

    def test_lookup_order_path_then_app_bundles(self):
        on_path = self.tool("cmux", "exit 0")
        self.assertEqual(cmuxcli.resolve_cli(), on_path)
        self.assertEqual(cmuxcli.Cmux().path, on_path)
        os.unlink(on_path)
        user_app = os.path.join(self.home, "Applications", "cmux.app", "Contents", "Resources", "bin", "cmux")
        real_access = os.access

        def access(path, mode):
            if path == cmuxcli.DEFAULT_CLI:
                return False
            return real_access(path, mode)
        with mock.patch.object(cmuxcli.os, "access", side_effect=access):
            self.assertEqual(cmuxcli.resolve_cli(), cmuxcli.DEFAULT_CLI)   # nothing found: the system path
            os.makedirs(os.path.dirname(user_app))
            with open(user_app, "w") as f:
                f.write("#!/bin/sh\n")
            os.chmod(user_app, 0o755)
            self.assertEqual(cmuxcli.resolve_cli(), user_app)
        with mock.patch.object(cmuxcli.os, "access", return_value=True):
            self.assertEqual(cmuxcli.resolve_cli(), cmuxcli.DEFAULT_CLI)   # the system app beats ~/Applications

    def test_version_asks_dash_dash_version(self):
        c = cmuxcli.Cmux(path="/nonexistent/cmux")
        c.run = mock.Mock(return_value="cmux 0.65.2 (113)\n")
        self.assertEqual(c.version(), "cmux 0.65.2 (113)")
        c.run.assert_called_once_with("--version")


class StateDefault(TempHome):
    def test_rows_state_lives_under_the_kit_state_root(self):
        self.assertEqual(state.state_dir(), os.path.join(self.home, ".claude", "palmface", "state", "rows"))
        self.assertFalse(os.path.exists(state.state_dir()))          # reading the default creates nothing
        os.environ["AGENT_ROW_STATE_DIR"] = os.path.join(self.tmp, "elsewhere")
        self.assertEqual(state.state_dir(), os.path.join(self.tmp, "elsewhere"))

    def test_self_path_is_the_command_beside_the_package(self):
        self.assertEqual(state.self_path(), os.path.realpath(rt.BIN))
        self.assertTrue(os.path.isfile(state.self_path()))


class DoctorLines(TempHome):
    def cm(self, version=None, error=False):
        c = cmuxcli.Cmux(path="/nonexistent/cmux")
        if error:
            c.run = mock.Mock(side_effect=cmuxcli.CmuxError("cmux --version: exit 1"))
        else:
            c.run = mock.Mock(return_value=version)
        return c

    def test_cmux_version_line_warns_outside_0_65(self):
        self.assertEqual(doctor.cmux_version(self.cm("cmux 0.65.2 (113)\n")), "0.65.2")
        self.assertEqual(doctor.cmux_version(self.cm("cmux 0.66.0\n")),
                         "0.66.0 (warning: Palmface was tested with cmux 0.65.x)")
        self.assertEqual(doctor.cmux_version(self.cm(error=True)), "unknown (cmux --version failed)")
        self.assertEqual(doctor.cmux_version(self.cm("no digits here\n")), "unknown (no digits here)")

    def test_namer_hooks_counts_the_wired_entries_and_prints_no_settings_text(self):
        self.assertEqual(doctor.namer_hooks(), "not wired (no ~/.claude/settings.json)")
        settings = os.path.join(self.home, ".claude", "settings.json")
        os.makedirs(os.path.dirname(settings))
        with open(settings, "w") as f:
            f.write('{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "echo secret-value"}]}]}}\n')
        self.assertEqual(doctor.namer_hooks(), "not wired")
        with open(os.path.join(rt.REPO, "cmux", "settings.namer.json")) as f:
            fragment = f.read()
        with open(settings, "w") as f:
            f.write(fragment)
        line = doctor.namer_hooks()
        self.assertEqual(line, "wired (3 entries)")
        self.assertNotIn("secret-value", line)

    def test_chain_state_dir_follows_chain_state_root(self):
        default = os.path.join(self.home, ".claude", "palmface", "state", "palmface-chain")
        self.assertEqual(doctor.chain_state_dir(), "%s (missing)" % default)
        os.makedirs(default)
        self.assertEqual(doctor.chain_state_dir(), "%s (present)" % default)
        other = os.path.join(self.tmp, "chains-elsewhere")
        os.environ["CHAIN_STATE_ROOT"] = other
        self.assertEqual(doctor.chain_state_dir(), "%s (missing)" % other)

    def test_macos_line_reads_sw_vers_and_notes_below_14(self):
        os.environ["PALMFACE_SW_VERS"] = self.tool("sw-vers-13", "echo 13.6.1")
        self.assertEqual(doctor.macos(), "13.6.1 (cmux needs macOS 14 or later; Ghostty is used)")
        os.environ["PALMFACE_SW_VERS"] = self.tool("sw-vers-15", "echo 15.1")
        self.assertEqual(doctor.macos(), "15.1")

    def test_tools_and_picker_are_found_on_path_only(self):
        self.assertEqual(doctor.pick_on_path(), "not on PATH")
        self.assertEqual(doctor.on_path("fzf"), "missing")
        pick = self.tool("palmface-pick", "exit 0")
        fzf = self.tool("fzf", "exit 0")
        self.assertEqual(doctor.pick_on_path(), pick)
        self.assertEqual(doctor.on_path("fzf"), fzf)


class DoctorPickerAndProblems(TempHome):
    """The picker's folders file, Palmface's cmux.json actions, and one problem line per failed check."""

    def fragment(self):
        with open(os.path.join(rt.REPO, "cmux", "cmux.fragment.jsonc")) as f:
            return f.read()

    def test_folders_file_line_counts_folders_and_groups_and_prints_no_names(self):
        path = os.path.join(self.home, ".config", "palmface", "cmux", "folders.tsv")
        self.assertEqual(doctor.folders_file(),
                         "%s (none; optional: copy folders.example.tsv beside it to file rows into groups)" % path)
        os.makedirs(os.path.dirname(path))
        with open(path, "w") as f:
            f.write("# a comment\n\nsecret-repo\tSecret Group\nsecret-repo/inner\n")
        line = doctor.folders_file()
        self.assertEqual(line, "%s (2 folders, 1 with a group)" % path)
        self.assertNotIn("secret", line.replace(path, ""))
        self.assertNotIn("Secret", line)
        self.assertNotIn("skips", line)
        self.assertEqual(doctor.problems({"folders file": line}), [])
        # the picker's own rules: a full path, a .. part and an empty folder are skipped (and counted);
        # a v1..v2 name, a trailing / and a CRLF line are filed; blank and # lines are ignored
        with open(path, "w", newline="") as f:
            f.write("# c\n\n/abs/secret\tG\nbeta/../x\tG\n\tLead G\nv1..v2\tG\nalpha/\tG\r\n"
                    "gamma\t  \r\nbeta/..\tG\n/\tG\n")
        line = doctor.folders_file()
        self.assertEqual(line, "%s (3 folders, 2 with a group, 5 lines the picker skips)" % path)
        self.assertNotIn("secret", line.replace(path, ""))
        probs = doctor.problems({"folders file": line})
        self.assertEqual(len(probs), 1)
        self.assertTrue(probs[0].startswith("folders.tsv has 5 lines the picker skips"))
        with open(path, "w") as f:
            f.write("/abs/secret\tG\n")
        line = doctor.folders_file()
        self.assertEqual(line, "%s (0 folders, 0 with a group, 1 line the picker skips)" % path)
        self.assertTrue(doctor.problems({"folders file": line})[0].startswith("folders.tsv has 1 line the picker skips"))
        # one line is "1 folder", not "1 folders"
        with open(path, "w") as f:
            f.write("solo\tG\n")
        self.assertEqual(doctor.folders_file(), "%s (1 folder, 1 with a group)" % path)
        # the prove's edge file: 6 folders, 6 with a group by the picker's rules
        with open(path, "w", newline="") as f:
            f.write("# my folders\n\n../escape\tD\n/abs/path\tD\nbeta/../alpha\tD\nbeta/inner/\tD\n"
                    "\tL\nbeta/missing\tD\ngamma with space\t  O  \nbeta/inner\tO\na..b\tD\nalpha\tD\r\n")
        self.assertEqual(doctor.folders_file(), "%s (5 folders, 5 with a group, 4 lines the picker skips, 1 line a later line overrides)" % path)
        # the same folder on several lines: one folder; "with a group" counts folders; a line whose group a
        # later line for the same folder replaces is counted (the picker keeps the last non-empty group)
        def lines_of(text):
            with open(path, "w", newline="") as f:
                f.write(text)
            return doctor.folders_file()
        line = lines_of("beta\tDemo Group\nbeta\tOther Group\n")
        self.assertEqual(line, "%s (1 folder, 1 with a group, 1 line a later line overrides)" % path)
        self.assertNotIn("Group", line.replace(path, ""))
        probs = doctor.problems({"folders file": line})
        self.assertEqual(len(probs), 1)
        self.assertTrue(probs[0].startswith("folders.tsv has 1 line a later line overrides"))
        self.assertNotIn("beta", probs[0])
        self.assertEqual(lines_of("beta\tDemo\nbeta/\n"), "%s (1 folder, 1 with a group)" % path)
        self.assertEqual(lines_of("beta\tDemo\nbeta\tDemo\n"), "%s (1 folder, 1 with a group)" % path)
        self.assertEqual(lines_of("beta\tDemo\nbeta\t Demo \n"), "%s (1 folder, 1 with a group)" % path)
        line = lines_of("beta\tA\nbeta\tB\nbeta\tC\n")
        self.assertEqual(line, "%s (1 folder, 1 with a group, 2 lines a later line overrides)" % path)
        self.assertTrue(doctor.problems({"folders file": line})[0].startswith("folders.tsv has 2 lines a later line"))
        line = lines_of("beta\tA\nbeta\tB\n/abs\tG\n")
        self.assertEqual(line, "%s (1 folder, 1 with a group, 1 line the picker skips, 1 line a later line overrides)" % path)
        self.assertEqual(len(doctor.problems({"folders file": line})), 2)

    def test_palmface_actions_line_reads_the_fragment_and_skips_comments(self):
        self.assertEqual(doctor.palmface_actions(None), "unknown (cmux.json not read)")
        self.assertEqual(doctor.palmface_actions(self.fragment()),
                         "new-session present, doctor present, + button runs palmface-new-session")
        self.assertEqual(doctor.palmface_actions('{ "schemaVersion": 1 }'),
                         "new-session missing, doctor missing, + button runs the cmux default")
        commented = ('{\n  // "palmface-new-session": { "type": "workspace" },\n'
                     '  /* "palmface-doctor": { "type": "command" } */\n'
                     '  "ui": { "newWorkspace": { "action": "my-own-secret-action" } }\n}\n')
        line = doctor.palmface_actions(commented)
        self.assertEqual(line, "new-session missing, doctor missing, + button runs another action (yours)")
        self.assertNotIn("secret", line)
        # "cmux.json actions" counts Palmface actions defined under top-level `actions` (fix 11-1, P-11-1-2)
        self.assertEqual(doctor.action_count(None), "unknown (cmux.json not read)")
        self.assertEqual(doctor.action_count(self.fragment()), "4")   # new-session, doctor and the two sleep actions (c12)
        mixed = ('{\n  "actions": { "mine": {}, "palmface-a": {}, "palmface-b": {} },\n'
                 '  "keybindings": { "palmface-x": {} },\n  "tabBar": { "buttons": ["palmface-sleep"] }\n}\n')
        self.assertEqual(doctor.action_count(mixed), "2")
        self.assertEqual(doctor.action_count('{ "fontSize": 13 }'), "0")
        broken = '{ "actions": { "palmface-a": {}, "palmface-a": {}, "palmface-b": {} ,, "mine": {} '
        self.assertEqual(doctor.action_count(broken), "2")

    def test_palmface_actions_line_looks_keys_up_by_path_not_anywhere_in_the_text(self):
        # the ids only under another object, and a + setting with a nested object before "action"
        text = ('{\n  "keybindings": { "palmface-new-session": { "key": "x" }, "palmface-doctor": {} },\n'
                '  "actions": { "mine": { "type": "command", "command": "echo palmface-doctor" }, },\n'
                '  "ui": { "newWorkspace": { "options": { "focus": true }, "action": "palmface-new-session" } },\n}\n')
        self.assertEqual(doctor.palmface_actions(text),
                         "new-session missing, doctor missing, + button runs palmface-new-session")

    def test_problem_lines_one_per_failed_check_and_none_when_healthy(self):
        healthy = {"cmux cli": "reachable", "cmux path": "/x/cmux (present)", "cmux version": "0.65.2",
                   "installed bin": "/h/bin/palmface-rows (present)", "palmface-pick": "/h/bin/palmface-pick",
                   "fzf": "/b/fzf", "jq": "/usr/bin/jq",
                   "palmface actions": "new-session present, doctor present, + button runs palmface-new-session"}
        self.assertEqual(doctor.problems(healthy), [])
        broken = {"cmux cli": "not reachable", "cmux version": "0.66.0 (warning: Palmface was tested with cmux 0.65.x)",
                  "installed bin": "/h/bin/palmface-rows (missing)", "palmface-pick": "not on PATH",
                  "fzf": "missing", "jq": "missing",
                  "palmface actions": "new-session missing, doctor present, + button runs the cmux default"}
        for key, value in broken.items():
            d = dict(healthy)
            d[key] = value
            got = doctor.problems(d)
            self.assertEqual(len(got), 1, "%s: %r" % (key, got))
        self.assertEqual(len(doctor.problems(dict(healthy, **broken))), len(broken))
        # info only, never a problem: automation mode, the + button set to the user's own action,
        # no folders file, macOS below 14 (Ghostty is used), the namer off, no chain state yet
        info = dict(healthy, **{"cmux socket mode": "not set in cmux.json (cmux default)",
                                "palmface actions": "new-session present, doctor present, + button runs another action (yours)",
                                "folders file": "/h/f.tsv (none; optional)", "macos": "13.6.1 (cmux needs macOS 14 or later; Ghostty is used)",
                                "namer hooks": "not wired", "chain state dir": "/h/c (missing)"})
        self.assertEqual(doctor.problems(info), [])
        self.assertEqual(doctor.problems(dict(healthy, **{"palmface actions": "unknown (cmux.json not read)"})), [])

    def test_doctor_prints_the_key_lines_then_the_problem_lines(self):
        keys = [("k%d" % i, "v") for i in range(len(doctor.KEYS))]
        with mock.patch.object(doctor, "lines", return_value=keys), \
                mock.patch.object(doctor, "problems", return_value=["first thing", "second thing"]), \
                mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            self.assertEqual(doctor.cmd_doctor(), 0)
        got = out.getvalue().splitlines()
        self.assertEqual(got[:len(keys)], ["%s: v" % k for k, _ in keys])
        self.assertEqual(got[len(keys):], ["problem: first thing", "problem: second thing"])

    def test_doctor_that_breaks_still_exits_0_with_every_key_and_one_problem(self):
        with mock.patch.object(doctor, "lines", side_effect=RuntimeError("boom")), \
                mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            self.assertEqual(doctor.cmd_doctor(), 0)
        got = out.getvalue().splitlines()
        self.assertEqual([l.split(": ", 1)[0] for l in got], list(doctor.KEYS) + ["problem"])
        self.assertEqual(got[-1], "problem: the doctor could not finish (RuntimeError)")


class DoctorLaunchAgent(TempHome):
    """The rows layer's two problem lines (read off the key lines; the plist is looked up in the temp HOME)."""

    def put_plist(self):
        d = os.path.join(self.home, "Library", "LaunchAgents")
        os.makedirs(d)
        with open(os.path.join(d, "com.palmface.agent-rows.plist"), "w") as f:
            f.write("<plist/>\n")

    def test_loaded_without_its_plist_names_the_bootout_line(self):
        got = doctor.problems({"chains launchagent": "loaded"})
        self.assertEqual(got, ["the com.palmface.agent-rows LaunchAgent is loaded but its plist is gone "
                               "(~/Library/LaunchAgents): launchctl bootout gui/%d/com.palmface.agent-rows" % os.getuid()])
        self.put_plist()
        self.assertEqual(doctor.problems({"chains launchagent": "loaded"}), [])
        self.assertEqual(doctor.problems({"chains launchagent": "not loaded"}), [])

    def test_a_socket_mode_that_is_not_automation_is_a_problem_only_while_the_agent_is_on(self):
        mode = {"cmux socket mode": "set, not automation"}
        self.assertEqual(doctor.problems(dict(mode, **{"chains launchagent": "not loaded"})), [])  # rows not opted in
        self.assertEqual(doctor.problems(mode), [])
        self.put_plist()
        got = doctor.problems(dict(mode, **{"chains launchagent": "not loaded"}))
        self.assertEqual(len(got), 1)
        self.assertIn('"socketControlMode": "automation"', got[0])
        self.assertEqual(doctor.problems({"cmux socket mode": "automation", "chains launchagent": "loaded"}), [])


class DoctorJsoncComments(unittest.TestCase):
    """The three cmux.json lines skip `//` and `/* */` comments (P-10-1-1)."""

    def three(self, text):
        return (doctor.socket_mode(text), doctor.action_count(text), doctor.auto_resume(text))

    def test_commented_defaults_above_real_settings_do_not_win(self):
        text = """{
  // "socketControlMode": "cmuxOnly",
  "automation": { "socketControlMode": "automation" },
  /* "autoResumeAgentSessions": false, */
  "terminal": { "autoResumeAgentSessions": true },
  // "actions": { "palmface-sleep": {} }
}
"""
        self.assertEqual(self.three(text), ("automation", "0", "on"))

    def test_keys_only_in_comments_count_as_not_set(self):
        text = """{
  // "socketControlMode": "automation"
  /* "autoResumeAgentSessions": false */
}
"""
        self.assertEqual(self.three(text), ("not set in cmux.json (cmux default)", "0", "on"))

    def test_slashes_in_strings_are_not_comments_and_real_actions_count(self):
        text = """{
  "url": "https://example.com/a//b", "esc": "q\\" // still a string",
  "automation": { "socketControlMode": "automation" },
  "actions": { "palmface-sleep": { "type": "command" } },
  "terminal": { "autoResumeAgentSessions": false }
}
"""
        self.assertEqual(self.three(text), ("automation", "1", "off"))

    def test_unterminated_block_comment_does_not_raise(self):
        for text in ('{ "a": 1 /* never closed "palmface-sleep"', '{ "a": "open string', "/", "/*", '"\\', ""):
            self.three(text)
        self.assertEqual(self.three('{ /* never closed "palmface-sleep"')[1], "0")


class LauncherPython(unittest.TestCase):
    """P-10-1-3: which Python the palmface-rows launcher starts (sh line 2 of cmux/bin/palmface-rows)."""

    LAUNCHER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "cmux", "bin", "palmface-rows")

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="pf-launcher-")
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.log = os.path.join(self.tmp, "python.log")
        self.stub_python = os.path.join(self.tmp, "python3")
        with open(self.stub_python, "w") as f:
            f.write('#!/bin/sh\necho "$@" >> "%s"\nexit 0\n' % self.log)
        os.chmod(self.stub_python, 0o755)

    def run_launcher(self, xcode_rc, extra_env=None):
        xs = os.path.join(self.tmp, "xcode-select")
        with open(xs, "w") as f:
            f.write("#!/bin/sh\nexit %d\n" % xcode_rc)
        os.chmod(xs, 0o755)
        env = {"PATH": self.tmp + ":/usr/bin:/bin", "HOME": self.tmp}
        env.update(extra_env or {})
        import subprocess
        return subprocess.run(["/bin/sh", self.LAUNCHER, "--help"], env=env, capture_output=True, text=True, timeout=30)

    def test_no_command_line_tools_prints_one_line_and_starts_no_python(self):
        r = self.run_launcher(1)
        self.assertEqual(r.returncode, 1)
        self.assertEqual(r.stderr, "palmface-rows needs the Command Line Tools: run xcode-select --install\n")
        self.assertEqual(r.stdout, "")
        self.assertFalse(os.path.exists(self.log), "the python3 on PATH was started")

    def test_palmface_python_is_honoured_first(self):
        r = self.run_launcher(1, {"PALMFACE_PYTHON": self.stub_python})
        self.assertEqual(r.returncode, 0, r.stderr)
        with open(self.log) as f:
            args = f.read().split()
        self.assertEqual(args[:2], ["-I", "-B"])
        self.assertTrue(args[2].endswith("palmface-rows") and args[3] == "--help", args)


if __name__ == "__main__":
    unittest.main()
