"""palmface-rows doctor: twenty-one `key: value` lines about the install, then one
`problem: ...` line per failed check (none when all is well).

Read-only and never raising; always exits 0. It never prints cmux.json, settings.json or
folders.tsv text: the file named by `cmux settings path` is searched as text, with its `//` and
`/* */` comments skipped (cmux.json is JSON with comments), for five things only (is
`socketControlMode` set to "automation", how many Palmface actions (`palmface-*` ids under
`actions`) it defines, is `"autoResumeAgentSessions": false` present, are Palmface's two actions
there, which action the "+" button runs: Palmface's, cmux's default or another one, never its
name). The LaunchAgent is asked through $PALMFACE_LAUNCHCTL (or $AGENT_ROW_LAUNCHCTL)
(`print`, read-only); tests stub it. Nothing here creates a directory or a file, and the cmux
binary is only run through cmuxcli, in three read-only calls: `workspace list --json` (is cmux
reachable), `settings path` (to find cmux.json) and `--version`.

The first nine lines are the sleep and chain-row checks. Ten more describe the machine:
  python           interpreter version and path
  cmux path        the cmux CLI path and whether it is executable
  cmux version     `cmux --version`, with a warning when it is not 0.65.x
  macos            macOS version from sw_vers (cmux needs 14 or later)
  tmux, fzf, jq    found on PATH or missing (presence only; never run)
  namer hooks      whether ~/.claude/settings.json wires the session-namer hooks (a count only)
  palmface-pick    found on PATH or not
  chain state dir  the chain state folder ($CHAIN_STATE_ROOT, as the chain engine reads it) and
                   whether it exists
and two for the picker:
  folders file     ~/.config/palmface/cmux/folders.tsv: how many folders and groups, counted by the
                   picker's own rules, how many lines it skips (a full path, a .. part or an
                   empty folder) and how many lines a later line for the same folder overrides
                   with another group (counts only)
  palmface actions palmface-new-session and palmface-doctor in cmux.json, and what "+" runs

The problem lines (see problems()) are read off those values: cmux not reachable, a cmux outside
0.65.x, palmface-rows not installed where the kit puts it (a file check at its install path),
palmface-pick not on the shell's PATH, Palmface's actions missing from cmux.json, folders.tsv lines
the picker skips, folders.tsv lines a later line overrides, fzf or jq missing, the chains LaunchAgent
loaded with its plist gone (the exact `launchctl bootout` line is printed), and a socket mode set to
something other than automation while the LaunchAgent is on (loaded or its plist present). Otherwise the socket mode, the
"+" button set to your own action, no folders file, macOS below 14, the namer switched off and no
chain state yet are information only.
"""
import json
import os
import platform
import re
import shutil
import subprocess
import sys

from . import procs
from . import state
from .cmuxcli import Cmux, CmuxError

LABEL = "com.palmface.agent-rows"
INSTALLED_BIN = "~/.config/palmface/cmux/bin/palmface-rows"
PLIST = "~/Library/LaunchAgents/%s.plist" % LABEL
NEW_SESSION_ACTION = "palmface-new-session"
DOCTOR_ACTION = "palmface-doctor"
FOLDERS = "~/.config/palmface/cmux/folders.tsv"
KEYS = ("cmux socket mode", "cmux cli", "state dir", "rows asleep", "poller", "chains launchagent",
        "installed bin", "cmux.json actions", "autoResume",
        "python", "cmux path", "cmux version", "macos", "tmux", "fzf", "jq", "namer hooks",
        "palmface-pick", "chain state dir", "folders file", "palmface actions")


def _read_cmux_json(cm):
    """The cmux.json text, or None (CLI unreachable, no path, unreadable)."""
    try:
        path = cm.settings_path()
    except CmuxError:
        return None
    if not path:
        return None
    try:
        with open(path, "rb") as f:
            return f.read(4 * 1024 * 1024).decode("utf-8", "replace")
    except OSError:
        return None


def strip_comments(text):
    """`text` without JSONC comments: `//` to end of line and `/* */` blocks, only outside string
    literals (backslash escapes respected). An unterminated block comment drops the rest; a comment
    becomes nothing but keeps its newline. Never raises on odd input."""
    out = []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == '"':
            j = i + 1
            while j < n and text[j] != '"':
                j += 2 if text[j] == "\\" else 1
            out.append(text[i:j + 1])
            i = j + 1
        elif c == "/" and text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
        elif c == "/" and text.startswith("/*", i):
            j = text.find("*/", i + 2)
            i = n if j < 0 else j + 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def socket_mode(text):
    if text is None:
        return "unknown (cmux.json not read)"
    text = strip_comments(text)
    m = re.search(r'"socketControlMode"\s*:\s*"([^"]*)"', text)
    if not m:
        return "not set in cmux.json (cmux default)"
    return "automation" if m.group(1) == "automation" else "set, not automation"


def action_count(text):
    """How many Palmface actions cmux.json defines: `palmface-*` ids that are keys of the top-level
    `actions` object. A file that does not decode falls back to counting distinct
    `"palmface-...": {` ids."""
    if text is None:
        return "unknown (cmux.json not read)"
    t = strip_comments(text)
    obj = plain_object(t)
    if obj is not None:
        acts = obj.get("actions")
        return str(sum(1 for k in acts if k.startswith("palmface-")) if isinstance(acts, dict) else 0)
    return str(len(set(re.findall(r'"(palmface-[^"]*)"\s*:\s*\{', t))))


def auto_resume(text):
    if text is None:
        return "on (default; cmux.json not read)"
    return "off" if re.search(r'"autoResumeAgentSessions"\s*:\s*false', strip_comments(text)) else "on"


def rows_asleep():
    d = os.path.join(state.state_dir(), "rows", "asleep")
    try:
        names = [n for n in os.listdir(d) if not n.startswith(".")]
    except OSError:
        return 0
    n = 0
    for name in names:
        pid = state.read_pid_file(os.path.join(d, name))
        if pid and procs.alive(pid):
            n += 1
    return n


def poller():
    pid = state.read_pid_file(os.path.join(state.state_dir(), "poller.pid"))
    if not pid:
        return "none"
    return "%d alive" % pid if procs.alive(pid) else "none (stale pid file %d)" % pid


def launchagent():
    exe = os.environ.get("PALMFACE_LAUNCHCTL") or os.environ.get("AGENT_ROW_LAUNCHCTL") or "launchctl"
    try:
        p = subprocess.run([exe, "print", "gui/%d/%s" % (os.getuid(), LABEL)], stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return "unknown (launchctl not runnable)"
    return "loaded" if p.returncode == 0 else "not loaded"


def installed_bin():
    path = os.path.expanduser(INSTALLED_BIN)
    return "%s (%s)" % (path, "present" if os.path.isfile(path) else "missing")


def python_line():
    return "%s (%s)" % (platform.python_version(), sys.executable)


def cmux_path(cm):
    return "%s (%s)" % (cm.path, "present" if os.access(cm.path, os.X_OK) else "missing")


def cmux_version(cm):
    try:
        out = cm.version()
    except CmuxError:
        return "unknown (cmux --version failed)"
    m = re.search(r"(\d+)\.(\d+)\.(\d+)", out)
    if not m:
        first = (out.splitlines() or [""])[0]
        return "unknown (%s)" % first[:60]
    ver = "%s.%s.%s" % m.groups()
    if (int(m.group(1)), int(m.group(2))) == (0, 65):
        return ver
    return "%s (warning: Palmface was tested with cmux 0.65.x)" % ver


def macos_version():
    """`sw_vers -productVersion` ($PALMFACE_SW_VERS is the test seam, as in the cmux post note), else
    platform.mac_ver(), which some python builds report as 10.16."""
    exe = os.environ.get("PALMFACE_SW_VERS") or "/usr/bin/sw_vers"
    try:
        p = subprocess.run([exe, "-productVersion"], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, timeout=5)
        v = (p.stdout or b"").decode("utf-8", "replace").strip().splitlines()
        if p.returncode == 0 and v and v[0].strip():
            return v[0].strip()
    except (OSError, subprocess.SubprocessError):
        pass
    return platform.mac_ver()[0] or "unknown"


def macos():
    v = macos_version()
    m = re.match(r"(\d+)", v)
    if m and int(m.group(1)) < 14:
        v += " (cmux needs macOS 14 or later; Ghostty is used)"
    return v


def on_path(name):
    return shutil.which(name) or "missing"


def namer_hooks():
    path = os.path.expanduser("~/.claude/settings.json")
    try:
        with open(path, "rb") as f:
            text = f.read(4 * 1024 * 1024).decode("utf-8", "replace")
    except OSError:
        return "not wired (no ~/.claude/settings.json)"
    n = text.count("palmface/hooks/session-namer/")
    return "wired (%d entries)" % n if n else "not wired"


def pick_on_path():
    return shutil.which("palmface-pick") or "not on PATH"


def chain_state_dir():
    p = os.environ.get("CHAIN_STATE_ROOT") or os.path.expanduser("~/.claude/palmface/state/palmface-chain")
    return "%s (%s)" % (p, "present" if os.path.isdir(p) else "missing")


def folders_file():
    """The picker's folders file: counts only, never a folder or group name."""
    path = os.path.expanduser(FOLDERS)
    try:
        with open(path, "rb") as f:
            text = f.read(1024 * 1024).decode("utf-8", "replace")
    except OSError:
        return "%s (none; optional: copy folders.example.tsv beside it to file rows into groups)" % path
    skipped = 0
    final = {}  # folder -> its last non-empty group (the one the picker files it into)
    seen = set()
    groups = []  # (folder, group) for each accepted line with a non-empty group
    ws = " \t\n\v\f\r"
    for line in text.split("\n"):  # the picker reads lines split on \n only
        if line.endswith("\r"):
            line = line[:-1]
        if not line.strip(ws):
            continue
        rel, tab, grp = line.partition("\t")
        if rel.startswith("#"):
            continue
        if rel:
            rel = rel[:-1] if rel.endswith("/") else rel
            if rel and not rel.startswith("/") and ".." not in rel.split("/"):
                seen.add(rel)
                grp = grp.strip(ws)
                if grp:
                    final[rel] = grp
                    groups.append((rel, grp))
                continue
        skipped += 1
    n, g = len(seen), len(final)
    over = sum(1 for rel, grp in groups if grp != final[rel])
    out = "%d folder%s, %d with a group" % (n, "" if n == 1 else "s", g)
    if skipped:
        out += ", %d line%s the picker skips" % (skipped, "" if skipped == 1 else "s")
    if over:
        out += ", %d line%s a later line overrides" % (over, "" if over == 1 else "s")
    return "%s (%s)" % (path, out)


def plain_object(t):
    """Comment-free cmux.json text as a dict, trailing commas dropped (outside strings); None when it
    does not decode to an object."""
    out = []
    i, n = 0, len(t)
    while i < n:
        c = t[i]
        if c == '"':
            j = i + 1
            while j < n and t[j] != '"':
                j += 2 if t[j] == "\\" else 1
            out.append(t[i:j + 1])
            i = j + 1
            continue
        if c == ",":
            k = i + 1
            while k < n and t[k] in " \t\r\n":
                k += 1
            if k < n and t[k] in "}]":
                i += 1
                continue
        out.append(c)
        i += 1
    try:
        obj = json.loads("".join(out))
    except ValueError:
        return None
    return obj if isinstance(obj, dict) else None


def palmface_actions(text):
    """Are Palmface's two actions in cmux.json, and what does "+" run (never the user's own id).
    Keys are looked up by path (actions.<id>, ui.newWorkspace.action); a file that does not decode
    falls back to a text search."""
    if text is None:
        return "unknown (cmux.json not read)"
    t = strip_comments(text)
    obj = plain_object(t)
    if obj is not None:
        acts = obj.get("actions") if isinstance(obj.get("actions"), dict) else {}
        ui = obj.get("ui") if isinstance(obj.get("ui"), dict) else {}
        nw = ui.get("newWorkspace") if isinstance(ui.get("newWorkspace"), dict) else {}
        act = nw.get("action")

        def has(aid):
            return "present" if aid in acts else "missing"
    else:
        m = re.search(r'"newWorkspace"\s*:\s*\{[^{}]*?"action"\s*:\s*"([^"]*)"', t)
        act = m.group(1) if m else None

        def has(aid):
            return "present" if re.search(r'"%s"\s*:\s*\{' % re.escape(aid), t) else "missing"

    if act is None:
        plus = "the cmux default"
    elif act == NEW_SESSION_ACTION:
        plus = NEW_SESSION_ACTION
    else:
        plus = "another action (yours)"
    return "new-session %s, doctor %s, + button runs %s" % (has(NEW_SESSION_ACTION), has(DOCTOR_ACTION), plus)


def problems(d):
    """One line per failed check, read off the key lines `d` (a dict); [] when all is well."""
    out = []
    if d.get("cmux cli") == "not reachable":
        out.append("cmux is not reachable: is cmux running? (cmux path: %s)" % d.get("cmux path", "unknown"))
    if "warning:" in d.get("cmux version", ""):
        out.append("cmux %s is not the tested 0.65.x: if something misbehaves, that may be why"
                   % d["cmux version"].split()[0])
    if d.get("installed bin", "").endswith("(missing)"):
        out.append("palmface-rows is not installed at %s: run install.sh --cmux again" % os.path.expanduser(INSTALLED_BIN))
    if d.get("palmface-pick") == "not on PATH":
        out.append("palmface-pick is not on PATH in this shell (cmux's + button runs it by that name): open a "
                   "new terminal (the Palmface block in .zshrc adds it), or run install.sh --cmux again")
    acts = d.get("palmface actions", "")
    if "missing" in acts.split(", + button")[0]:
        out.append("cmux.json lacks Palmface's actions (%s): run install.sh --cmux again, then cmux reload-config"
                   % acts.split(", + button")[0])
    m = re.search(r"(\d+) lines? the picker skips", d.get("folders file", ""))
    if m:
        out.append("folders.tsv has %s line%s the picker skips (a full path, a .. part or an empty folder): "
                   "write each folder relative to your projects folder"
                   % (m.group(1), "" if m.group(1) == "1" else "s"))
    m = re.search(r"(\d+) lines? a later line overrides", d.get("folders file", ""))
    if m:
        out.append("folders.tsv has %s line%s a later line overrides (the same folder again with another "
                   "group): the picker files that folder into the last group only; keep one line per folder"
                   % (m.group(1), "" if m.group(1) == "1" else "s"))
    agent = d.get("chains launchagent", "")
    plist_here = os.path.isfile(os.path.expanduser(PLIST))
    if agent == "loaded" and not plist_here:
        out.append("the %s LaunchAgent is loaded but its plist is gone (~/Library/LaunchAgents): "
                   "launchctl bootout gui/%d/%s" % (LABEL, os.getuid(), LABEL))
    if (agent == "loaded" or plist_here) and d.get("cmux socket mode") == "set, not automation":
        out.append("cmux.json sets socketControlMode to something other than automation, so the chain rows "
                   "cannot reach cmux: change that line to \"socketControlMode\": \"automation\" (Palmface never changes your value)")
    mode = d.get("cmux socket mode", "")
    if agent == "loaded" and mode.startswith("not set"):
        # the agent only works with socketControlMode automation, which Palmface sets and cmux's own default does not
        # promise. Only a file that was read and lacks the key says so: "unknown" means cmux.json was not read (cmux
        # not running or not reachable from here), and the doctor then makes no claim about the file (P-13-3-2).
        out.append("the chain rows LaunchAgent is loaded but cmux.json does not set socketControlMode to automation (%s), "
                   "so the chain rows may not reach cmux: set \"socketControlMode\": \"automation\" there "
                   "(then cmux reload-config), or run install.sh --cmux --rows again once Python is there" % mode)
    if d.get("fzf") == "missing":
        out.append("fzf is missing: the picker shows a numbered list instead (brew install fzf)")
    if d.get("jq") == "missing":
        out.append("jq is missing: the picker cannot file new rows into sidebar groups")
    return out


def lines():
    cm = Cmux()
    reachable = cm.reachable()
    text = _read_cmux_json(cm) if reachable else None
    sd = state.state_dir()
    out = [
        ("cmux socket mode", socket_mode(text)),
        ("cmux cli", "reachable" if reachable else "not reachable"),
        ("state dir", "%s (%s)" % (sd, "present" if os.path.isdir(sd) else "missing")),
        ("rows asleep", str(rows_asleep())),
        ("poller", poller()),
        ("chains launchagent", launchagent()),
        ("installed bin", installed_bin()),
        ("cmux.json actions", action_count(text)),
        ("autoResume", auto_resume(text)),
        ("python", python_line()),
        ("cmux path", cmux_path(cm)),
        ("cmux version", cmux_version(cm)),
        ("macos", macos()),
        ("tmux", on_path("tmux")),
        ("fzf", on_path("fzf")),
        ("jq", on_path("jq")),
        ("namer hooks", namer_hooks()),
        ("palmface-pick", pick_on_path()),
        ("chain state dir", chain_state_dir()),
        ("folders file", folders_file()),
        ("palmface actions", palmface_actions(text)),
    ]
    return out


def cmd_doctor():
    try:
        out = lines()
        found = problems(dict(out))
    except Exception as e:               # doctor never fails: say what broke, still exit 0
        out = [(k, "error (%s)" % e.__class__.__name__) for k in KEYS]
        found = ["the doctor could not finish (%s)" % e.__class__.__name__]
    for k, v in out:
        sys.stdout.write("%s: %s\n" % (k, v))
    for p in found:
        sys.stdout.write("problem: %s\n" % p)
    return 0
