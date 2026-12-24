"""Process lookups through ps and the live-session files.

The claude of a workspace is found through the session files ($AGENT_ROW_SESSIONS_DIR/<pid>.json)
and the env words `ps -E` shows for that pid, never by scanning every process for it. Nothing here
prints session text.
"""
import json
import os
import re
import subprocess

SNAPSHOT_MARK = "shell-snapshots"


def sessions_dir():
    return os.environ.get("AGENT_ROW_SESSIONS_DIR") or os.path.expanduser("~/.claude/sessions")


def _ps(args):
    try:
        p = subprocess.run(["ps"] + args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return ""
    return (p.stdout or b"").decode("utf-8", "replace")


def alive(pid):
    """True while the process runs. A zombie (exited, not yet reaped by its parent) counts as gone:
    it answers kill 0 but holds no memory and will never run again."""
    try:
        os.kill(int(pid), 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    except (OSError, ValueError, TypeError):
        return False
    try:
        out = subprocess.run(["ps", "-o", "stat=", "-p", str(int(pid))], stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, timeout=5).stdout.decode("utf-8", "replace")
    except (OSError, subprocess.SubprocessError):
        return True
    stat = out.strip()
    if not stat:
        return False
    return not stat.startswith("Z")


def session_files():
    """[(pid, session dict)] for every readable <pid>.json (live or not)."""
    d = sessions_dir()
    out = []
    try:
        names = os.listdir(d)
    except OSError:
        return out
    for n in names:
        m = re.match(r"^(\d+)\.json$", n)
        if not m:
            continue
        try:
            with open(os.path.join(d, n)) as f:
                data = json.load(f)
        except (OSError, ValueError):
            continue
        if isinstance(data, dict):
            out.append((int(m.group(1)), data))
    return out


def env_text(pid):
    """The command line plus environment `ps -E` shows for one same-user pid."""
    return _ps(["-E", "-ww", "-o", "command=", "-p", str(int(pid))])


def env_has(pid, key, val):
    return ("%s=%s" % (key, val)) in env_text(pid).split()


def env_value(pid, key):
    pre = key + "="
    for w in env_text(pid).split():
        if w.startswith(pre):
            return w[len(pre):]
    return None


def find_claude(ws):
    """[(pid, session dict)] of live claude sessions whose env has CMUX_WORKSPACE_ID=<ws>."""
    hits = []
    for pid, data in session_files():
        if data.get("entrypoint") == "sdk-cli":   # headless claude -p (chains) can inherit a row id
            continue                              # from the tmux server; never a row's session (live 2026-12-08)
        if alive(pid) and env_has(pid, "CMUX_WORKSPACE_ID", ws):
            hits.append((pid, data))
    return hits


def table():
    """[(pid, ppid, args)] of every process (used for trees and --resume lookups only)."""
    rows = []
    for line in _ps(["-axww", "-o", "pid=,ppid=,args="]).splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) >= 2 and parts[0].isdigit() and parts[1].isdigit():
            rows.append((int(parts[0]), int(parts[1]), parts[2] if len(parts) > 2 else ""))
    return rows


def descendants(pid, rows=None):
    rows = rows if rows is not None else table()
    kids = {}
    for p, pp, _ in rows:
        kids.setdefault(pp, []).append(p)
    out, stack = [], list(kids.get(int(pid), []))
    while stack:
        p = stack.pop()
        if p in out:
            continue
        out.append(p)
        stack.extend(kids.get(p, []))
    return out


def ancestors(pid, rows=None):
    rows = rows if rows is not None else table()
    parent = dict((p, pp) for p, pp, _ in rows)
    out, p = [], parent.get(int(pid))
    while p and p not in out and p != 0:
        out.append(p)
        p = parent.get(p)
    return out


def args_of(pid):
    return _ps(["-ww", "-o", "args=", "-p", str(int(pid))]).strip()


def argv_of(pid):
    """ps args split on single spaces."""
    return [t for t in args_of(pid).split(" ") if t != ""]


def commands_of(pids, rows=None):
    rows = rows if rows is not None else table()
    want = set(int(p) for p in pids)
    return [a for p, _, a in rows if p in want]


def running_command(pid, rows=None):
    """True when a descendant of pid runs a Bash tool call (a shell-snapshots child)."""
    rows = rows if rows is not None else table()
    return any(SNAPSHOT_MARK in a for a in commands_of(descendants(pid, rows), rows))


def rss_kb(pids):
    pids = [str(int(p)) for p in pids]
    if not pids:
        return 0
    total = 0
    for line in _ps(["-o", "rss=", "-p", ",".join(pids)]).splitlines():
        line = line.strip()
        if line.isdigit():
            total += int(line)
    return total


def is_live_sid(sid, exclude=()):
    """True when another live process holds this session id: a session file with that
    sessionId and a live claude pid, or ps args with `--resume <sid>`."""
    if not sid:
        return False
    skip = set(int(p) for p in exclude)
    rows = None
    for pid, data in session_files():
        if pid in skip or data.get("sessionId") != sid or not alive(pid):
            continue
        if "claude" in args_of(pid):   # a stale file whose pid was reused is not a claude
            return True
    rows = table()
    for p, _, a in rows:
        if p in skip:
            continue
        toks = a.split(" ")
        for i, t in enumerate(toks):
            if t in ("--resume", "-r") and i + 1 < len(toks) and toks[i + 1] == sid:
                return True
            if t == "--resume=" + sid:
                return True
    return False
