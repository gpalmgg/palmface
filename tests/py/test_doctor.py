"""Unit tests for `palmface-rows doctor`.

The cmux.json is a synthetic fixture named by the stub's `settings path` (STUB_CMUX_SETTINGS);
launchctl is a stub script (PALMFACE_LAUNCHCTL) that logs its argv; HOME is a temp dir. The real
cmux, launchctl, cmux.json and HOME are never reached.
"""
import json
import os
import subprocess

import rows_testlib as rt

KEYS = ("cmux socket mode", "cmux cli", "state dir", "rows asleep", "poller", "chains launchagent",
        "installed bin", "cmux.json actions", "autoResume",
        "python", "cmux path", "cmux version", "macos", "tmux", "fzf", "jq", "namer hooks",
        "palmface-pick", "chain state dir", "folders file", "palmface actions")

FIXTURE = """{
  // synthetic cmux.json for the doctor test (invented values only)
  "automation": { "socketControlMode": "automation" },
  "fontFamily": "Zebra Canary Mono",  /* a value doctor must never print */
  "actions": {
    "palmface-sleep": { "type": "command", "title": "Sleep this session" },
    "palmface-sleep-many": { "type": "command", "title": "Sleep sessions…" },
  },
  "ui": { "surfaceTabBar": { "buttons": ["cmux.newTerminal", "palmface-sleep"] } },
  "terminal": { "autoResumeAgentSessions": false },
}
"""


class Doctor(rt.RowsTestCase):
    def setUp(self):
        super().setUp()
        self.home = os.path.join(self.tmp, "home")
        os.makedirs(self.home)
        self.cmux_json = os.path.join(self.tmp, "cfg", "cmux.json")
        os.makedirs(os.path.dirname(self.cmux_json))
        with open(self.cmux_json, "w") as f:
            f.write(FIXTURE)
        self.lc_log = os.path.join(self.tmp, "launchctl.log")
        self.lc = os.path.join(self.fakebin, "launchctl-stub")
        with open(self.lc, "w") as f:
            f.write("#!/bin/sh\necho \"$*\" >> '%s'\nexit ${STUB_LAUNCHCTL_RC:-1}\n" % self.lc_log)
        os.chmod(self.lc, 0o755)
        self.env.update({"HOME": self.home, "STUB_CMUX_SETTINGS": self.cmux_json,
                         "PALMFACE_LAUNCHCTL": self.lc})
        self.set_cmux([])

    def doctor(self, env=None):
        rc, out, err = self.agent_row("doctor", env=env)
        self.assertEqual(rc, 0, err)
        lines = out.splitlines()
        keys = [l.split(": ", 1)[0] for l in lines]
        # the key lines in a fixed order, then only "problem: ..." lines (one per failed check)
        self.assertEqual(keys[:len(KEYS)], list(KEYS))
        self.assertEqual(set(keys[len(KEYS):]) - {"problem"}, set(), out)
        return dict(l.split(": ", 1) for l in lines[:len(KEYS)]), out

    def tree(self):
        out = []
        for d, dirs, files in os.walk(self.state_dir):
            out += [os.path.relpath(os.path.join(d, n), self.state_dir) for n in dirs + files]
        return sorted(out)

    def test_empty_state_dir(self):
        """The nineteen keys, `rows asleep: 0`, `poller: none`; doctor writes nothing."""
        before = self.tree()
        d, out = self.doctor()
        self.assertEqual(d["rows asleep"], "0")
        self.assertEqual(d["poller"], "none")
        self.assertEqual(d["cmux cli"], "reachable")
        self.assertEqual(d["cmux socket mode"], "automation")
        # counts the fixture's two palmface-* actions (since fix 11-1, P-11-1-2)
        self.assertEqual(d["cmux.json actions"], "2")
        self.assertEqual(d["autoResume"], "off")
        self.assertEqual(d["chains launchagent"], "not loaded")
        self.assertTrue(d["installed bin"].endswith("(missing)"))
        self.assertEqual(d["state dir"], "%s (present)" % self.state_dir)
        self.assertEqual(self.tree(), before)
        # no cmux.json text in the output: only the counted facts
        for word in ("Zebra", "fontFamily", "socketControlMode", "surfaceTabBar", "Sleep this session", "//"):
            self.assertNotIn(word, out)
        self.assertEqual(rt.slurp(self.lc_log).split(), ["print", "gui/%d/com.palmface.agent-rows" % os.getuid()])
        self.assertEqual([a[:2] for a in self.argvs("settings")], [["settings", "path"]])

    def test_one_asleep_row_and_a_live_poller(self):
        """One asleep record with a live card pid gives `rows asleep: 1`."""
        card = subprocess.Popen(["sleep", "30"])
        self.procs.append(card)
        ws = rt.new_uuid()
        self.write_record(ws, card_pid=card.pid)
        os.makedirs(os.path.join(self.state_dir, "rows", "asleep"), exist_ok=True)
        with open(os.path.join(self.state_dir, "rows", "asleep", ws), "w") as f:
            f.write("%d\n" % card.pid)
        dead = os.path.join(self.state_dir, "rows", "asleep", rt.new_uuid())
        with open(dead, "w") as f:
            f.write("999999\n")                       # a card that is gone does not count
        poll = subprocess.Popen(["sleep", "30"])
        self.procs.append(poll)
        with open(os.path.join(self.state_dir, "poller.pid"), "w") as f:
            f.write("%d\n" % poll.pid)
        d, _ = self.doctor(env={"STUB_LAUNCHCTL_RC": "0"})
        self.assertEqual(d["rows asleep"], "1")
        self.assertEqual(d["poller"], "%d alive" % poll.pid)
        self.assertEqual(d["chains launchagent"], "loaded")

    def test_cmux_not_reachable_still_exits_0(self):
        """With the cmux stub failing, `cmux cli: not reachable` and exit 0."""
        d, out = self.doctor(env={"STUB_CMUX_FAIL": "*"})
        self.assertEqual(d["cmux cli"], "not reachable")
        self.assertTrue(d["cmux socket mode"].startswith("unknown"))
        self.assertTrue(d["cmux.json actions"].startswith("unknown"))
        self.assertTrue(d["autoResume"].startswith("on"))

    def test_defaults_when_cmux_json_lacks_the_keys(self):
        with open(self.cmux_json, "w") as f:
            f.write('{ "fontSize": 13 }\n')
        installed = os.path.join(self.home, ".config", "palmface", "cmux", "bin", "palmface-rows")
        os.makedirs(os.path.dirname(installed))
        with open(installed, "w") as f:
            f.write("#!/bin/sh\n")
        d, _ = self.doctor()
        self.assertEqual(d["cmux socket mode"], "not set in cmux.json (cmux default)")
        self.assertEqual(d["cmux.json actions"], "0")
        self.assertEqual(d["autoResume"], "on")
        self.assertEqual(d["installed bin"], "%s (present)" % installed)

    def _loaded_agent_problems(self, cmux_json_text=None, env=None):
        if cmux_json_text is not None:
            with open(self.cmux_json, "w") as f:
                f.write(cmux_json_text)
        plist = os.path.join(self.home, "Library", "LaunchAgents", "com.palmface.agent-rows.plist")
        os.makedirs(os.path.dirname(plist))
        with open(plist, "w") as f:
            f.write("<plist/>\n")
        e = {"STUB_LAUNCHCTL_RC": "0"}
        e.update(env or {})
        d, out = self.doctor(env=e)
        self.assertEqual(d["chains launchagent"], "loaded")
        return d, [l for l in out.splitlines() if l.startswith("problem: ")]

    def test_loaded_agent_with_the_socket_mode_unset_or_unknown_is_a_problem(self):
        """P-13-2-1: an agent that is on but whose cmux.json lacks automation cannot reach cmux."""
        d, probs = self._loaded_agent_problems('{ "fontSize": 13 }\n')
        self.assertEqual(d["cmux socket mode"], "not set in cmux.json (cmux default)")
        mine = [p for p in probs if "does not set socketControlMode to automation" in p]
        self.assertEqual(len(mine), 1, probs)
        self.assertIn("not set in cmux.json", mine[0])
        self.assertIn("install.sh --cmux --rows again", mine[0])

    def test_loaded_agent_with_cmux_json_not_read_makes_no_claim_about_the_file(self):
        """P-13-3-2: cmux not reachable means cmux.json was not read; no line may say the file lacks the key."""
        d, probs = self._loaded_agent_problems(env={"STUB_CMUX_FAIL": "*"})
        self.assertTrue(d["cmux socket mode"].startswith("unknown"))
        self.assertEqual([p for p in probs if "does not set socketControlMode" in p], [], probs)

    def test_loaded_agent_with_automation_set_gives_no_socket_problem(self):
        d, probs = self._loaded_agent_problems()
        self.assertEqual(d["cmux socket mode"], "automation")
        self.assertEqual([p for p in probs if "socketControlMode" in p], [], probs)

    def test_agent_not_loaded_with_the_socket_mode_unset_is_no_problem(self):
        with open(self.cmux_json, "w") as f:
            f.write('{ "fontSize": 13 }\n')
        d, out = self.doctor()
        self.assertEqual(d["chains launchagent"], "not loaded")
        self.assertNotIn("socketControlMode", out.split("problem:", 1)[-1] if "problem:" in out else "")

    def test_missing_state_dir_is_not_created(self):
        missing = os.path.join(self.tmp, "nostate")
        d, _ = self.doctor(env={"AGENT_ROW_STATE_DIR": missing})
        self.assertEqual(d["state dir"], "%s (missing)" % missing)
        self.assertFalse(os.path.exists(missing))


if __name__ == "__main__":
    import unittest
    unittest.main()
