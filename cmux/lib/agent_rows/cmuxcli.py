"""The ONLY module that runs the cmux CLI.

The CLI path is $AGENT_ROW_CMUX, else `cmux` on PATH, else the app bundle in /Applications,
else the one in ~/Applications, else the /Applications path (so errors still name one).
Every call is an argv list (never a shell string) to the absolute CLI path, with a 10 s timeout.
Workspaces are addressed by UUID only; refs ("workspace:3") are never passed or stored. The
caller's own CMUX_WORKSPACE_ID / CMUX_SURFACE_ID / CMUX_TAB_ID are dropped from the child's env,
so a call that forgot --workspace can never land on the workspace the caller runs in.

Spellings verified on cmux 0.65.2:
  version      --version
  rename       workspace-action --action rename --workspace W --title T
               (fallback: rename-workspace --workspace W -- T)
  set-color    workspace-action --action set-color --workspace W --color Charcoal  (lists as #3E4B5E)
  clear-color  workspace-action --action clear-color --workspace W
  clear-name   workspace-action --action clear-name --workspace W
  identify     identify --json --id-format both --no-caller  (focused.workspace_id)
  new-workspace prints "OK workspace:<n>" (a ref): the UUID is read from list() by ref + title.
"""
import json
import os
import re
import shutil
import subprocess
import time

DEFAULT_CLI = "/Applications/cmux.app/Contents/Resources/bin/cmux"
UUID_RE = re.compile(r"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$")
REF_RE = re.compile(r"workspace:\d+")
STATUS_KEY = "agent_row"
CHARCOAL = "Charcoal"
SLEEP_MARK = "💤 "      # the gray title prefix of a sleeping row (card.py puts it on, sleep.py knows it)
_DROP_ENV = ("CMUX_WORKSPACE_ID", "CMUX_SURFACE_ID", "CMUX_TAB_ID")


class CmuxError(Exception):
    """The CLI was missing, timed out or exited nonzero."""


def resolve_cli():
    """The cmux CLI path: `cmux` on PATH, else the app bundle (system, then ~/Applications), else
    DEFAULT_CLI so an error message still names a path."""
    found = shutil.which("cmux")
    if found:
        return found
    if os.access(DEFAULT_CLI, os.X_OK):
        return DEFAULT_CLI
    home = os.path.expanduser("~/Applications/cmux.app/Contents/Resources/bin/cmux")
    if os.access(home, os.X_OK):
        return home
    return DEFAULT_CLI


def is_uuid(value):
    return bool(value) and bool(UUID_RE.match(str(value)))


def _ws(value):
    if not is_uuid(value):
        raise ValueError("cmux: a workspace must be a UUID")
    return str(value)


class Cmux(object):
    def __init__(self, path=None, timeout=10.0):
        self.path = path or os.environ.get("AGENT_ROW_CMUX") or resolve_cli()
        self.timeout = timeout

    # ------------------------------------------------------------------ plumbing
    def _env(self):
        env = dict(os.environ)
        for k in _DROP_ENV:
            env.pop(k, None)
        env["CMUX_QUIET"] = "1"
        return env

    def run(self, *args):
        argv = [self.path] + [str(a) for a in args]
        try:
            p = subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, timeout=self.timeout, env=self._env())
        except (OSError, subprocess.SubprocessError) as e:
            raise CmuxError("cmux: %s" % e.__class__.__name__)
        if p.returncode != 0:
            msg = (p.stderr or b"").decode("utf-8", "replace").strip().splitlines()
            raise CmuxError("cmux %s: exit %d%s" % (args[0] if args else "", p.returncode,
                                                     (": " + msg[-1][:120]) if msg else ""))
        return (p.stdout or b"").decode("utf-8", "replace")

    # ------------------------------------------------------------------ reads
    def version(self):
        return self.run("--version").strip()

    def list(self):
        """Workspaces as dicts (at least id, selected, custom_color, title when cmux has them)."""
        out = self.run("workspace", "list", "--json")
        try:
            d = json.loads(out)
        except ValueError:
            raise CmuxError("cmux workspace list: not JSON")
        rows = d.get("workspaces", []) if isinstance(d, dict) else d
        return [w for w in rows if isinstance(w, dict) and w.get("id")]

    def ids(self):
        return set(str(w["id"]).upper() for w in self.list())

    def find(self, ws):
        """The list() entry for one UUID, or None."""
        want = str(ws).upper()
        for w in self.list():
            if str(w.get("id", "")).upper() == want:
                return w
        return None

    def identify(self):
        """The focused workspace UUID ("" when cmux reports none)."""
        out = self.run("identify", "--json", "--id-format", "both", "--no-caller")
        try:
            d = json.loads(out)
        except ValueError:
            raise CmuxError("cmux identify: not JSON")
        focused = d.get("focused") or {}
        ws = focused.get("workspace_id")
        if ws:
            return str(ws)
        ref = focused.get("workspace_ref")
        if ref:
            for w in self.list():
                if w.get("ref") == ref:
                    return str(w["id"])
        return ""

    def read_screen(self, ws, lines=None):
        args = ["read-screen", "--workspace", _ws(ws)]
        if lines:
            args += ["--lines", str(int(lines))]
        return self.run(*args)

    def settings_path(self):
        """The primary cmux.json path from `settings path` ("" when it names none). Never
        `settings open`, which opens your Settings window."""
        out = self.run("settings", "path")
        for line in out.splitlines():
            m = re.match(r"^\s*primary:\s*(\S.*?)\s*$", line)
            if m:
                return os.path.expanduser(m.group(1))
        return ""

    def reachable(self):
        try:
            self.list()
            return True
        except CmuxError:
            return False

    # ------------------------------------------------------------------ changes
    def new_workspace(self, name, desc=None, cwd=None, command=None, env=None, wait_s=30.0):
        """Create a workspace with --focus false; returns its UUID.

        cmux prints a ref and lists the row a moment later (over 5 s under load), so the ref is
        looked up for up to wait_s. On timeout the CmuxError names the ref, so a caller can still
        find and close the row it created."""
        args = ["new-workspace", "--name", name]
        if desc:
            args += ["--description", desc]
        if cwd:
            args += ["--cwd", cwd]
        if command:
            args += ["--command", command]
        for kv in env or ():
            args += ["--env", kv]
        args += ["--focus", "false"]
        out = self.run(*args)
        m = re.search(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}", out)
        if m:
            return m.group(0)
        ref = REF_RE.search(out)
        ref = ref.group(0) if ref else None
        end = time.time() + wait_s
        while True:
            hits = [w for w in self.list() if w.get("title") == name and (ref is None or w.get("ref") == ref)]
            if len(hits) == 1:
                return str(hits[0]["id"])
            if time.time() >= end:
                raise CmuxError("cmux new-workspace: the new row's UUID did not show in list within %gs (ref %s, title %r)"
                                % (wait_s, ref or "unknown", name))
            time.sleep(0.2)

    def rename(self, ws, name):
        try:
            self.run("workspace-action", "--action", "rename", "--workspace", _ws(ws), "--title", name)
        except CmuxError:
            self.run("rename-workspace", "--workspace", _ws(ws), "--", name)

    def clear_name(self, ws):
        self.run("workspace-action", "--action", "clear-name", "--workspace", _ws(ws))

    def set_color(self, ws, color=CHARCOAL):
        self.run("workspace-action", "--action", "set-color", "--workspace", _ws(ws), "--color", color)

    def clear_color(self, ws):
        self.run("workspace-action", "--action", "clear-color", "--workspace", _ws(ws))

    def set_status(self, ws, key, text):
        self.run("set-status", key, text, "--workspace", _ws(ws))

    def clear_status(self, ws, key):
        self.run("clear-status", key, "--workspace", _ws(ws))

    def set_progress(self, ws, fraction, label):
        f = min(1.0, max(0.0, float(fraction)))
        self.run("set-progress", "%.3f" % f, "--label", label, "--workspace", _ws(ws))

    def clear_progress(self, ws):
        self.run("clear-progress", "--workspace", _ws(ws))

    def notify(self, ws, title, body):
        # --desktop false is mandatory: a row glows, no macOS banner.
        self.run("notify", "--title", title, "--body", body, "--workspace", _ws(ws), "--desktop", "false")

    def send(self, ws, text, surface=None):
        args = ["send", "--workspace", _ws(ws)]
        if surface:
            args += ["--surface", _ws(surface)]
        self.run(*(args + ["--", text]))

    def send_key(self, ws, key, surface=None):
        args = ["send-key", "--workspace", _ws(ws)]
        if surface:
            args += ["--surface", _ws(surface)]
        self.run(*(args + ["--", key]))

    def close_workspace(self, ws):
        self.run("close-workspace", "--workspace", _ws(ws))
