"""State files under $AGENT_ROW_STATE_DIR.

rows/<UUID>.json      row record
rows/asleep/<UUID>    one line: the card pid (removed by the card on exit)
focus.json            {"v":1,"focused","since","ts","pid"} written by the poller
poller.pid            the poller pid; poller.lock is flock'ed by the running poller (its pid inside)
chains/              chain rows

Writes are atomic (temp file mode 0600 in the same dir, then os.replace); dirs are 0700. A corrupt
or missing record reads as None and never raises out of a command.
"""
import json
import os
import tempfile
import time


def state_dir():
    return os.environ.get("AGENT_ROW_STATE_DIR") or os.path.expanduser("~/.claude/palmface/state/rows")


def is_default_state_dir():
    return not os.environ.get("AGENT_ROW_STATE_DIR")


def _mkdir(path):
    os.makedirs(path, mode=0o700, exist_ok=True)
    return path


def rows_dir():
    return _mkdir(os.path.join(state_dir(), "rows"))


def asleep_dir():
    return _mkdir(os.path.join(rows_dir(), "asleep"))


def chains_dir():
    return _mkdir(os.path.join(state_dir(), "chains"))


def now_iso():
    return time.strftime("%Y-%m-%dT%H:%M:%S")


def atomic_write_json(path, obj):
    d = _mkdir(os.path.dirname(path))
    fd, tmp = tempfile.mkstemp(prefix=".tmp-", dir=d)   # mkstemp creates the file 0600
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(obj, f, indent=1, sort_keys=True)
            f.write("\n")
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def read_json(path):
    try:
        with open(path) as f:
            d = json.load(f)
    except (OSError, ValueError):
        return None
    return d if isinstance(d, dict) else None


# ---------------------------------------------------------------- row records
def row_path(ws):
    return os.path.join(rows_dir(), "%s.json" % str(ws).upper())


def read_row(ws):
    rec = read_json(row_path(ws))
    if rec is None or not rec.get("workspace") or not rec.get("sid"):
        return None
    return rec


def write_row(rec):
    rec = dict(rec)
    rec["v"] = 1
    rec["updated"] = now_iso()
    atomic_write_json(row_path(rec["workspace"]), rec)
    return rec


# ---------------------------------------------------------------- asleep registry
def asleep_path(ws):
    return os.path.join(asleep_dir(), str(ws).upper())


def mark_asleep(ws, pid):
    path = asleep_path(ws)
    fd, tmp = tempfile.mkstemp(prefix=".tmp-", dir=os.path.dirname(path))
    with os.fdopen(fd, "w") as f:
        f.write("%d\n" % int(pid))
    os.replace(tmp, path)


def clear_asleep(ws, only_pid=None):
    path = asleep_path(ws)
    if only_pid is not None and asleep_pid(ws) not in (None, int(only_pid)):
        return
    try:
        os.unlink(path)
    except OSError:
        pass


def asleep_pid(ws):
    try:
        with open(asleep_path(ws)) as f:
            return int(f.read().strip() or "0") or None
    except (OSError, ValueError):
        return None


def asleep_entries():
    """[(UUID, card pid or None)]."""
    out = []
    try:
        names = os.listdir(asleep_dir())
    except OSError:
        return out
    for n in names:
        if n.startswith("."):
            continue
        out.append((n, asleep_pid(n)))
    return out


# ---------------------------------------------------------------- focus + poller
def focus_path():
    return os.path.join(_mkdir(state_dir()), "focus.json")


def read_focus():
    d = read_json(focus_path())
    if d is None or "ts" not in d:
        return None
    return d


def write_focus(focused, since, pid):
    atomic_write_json(focus_path(), {"v": 1, "focused": focused or "", "since": float(since),
                                     "ts": time.time(), "pid": int(pid)})


def poller_pid_path():
    return os.path.join(_mkdir(state_dir()), "poller.pid")


def poller_lock_path():
    return os.path.join(_mkdir(state_dir()), "poller.lock")


def poller_log_path():
    return os.path.join(_mkdir(state_dir()), "poller.log")


def read_pid_file(path):
    try:
        with open(path) as f:
            return int(f.read().strip().split()[0])
    except (OSError, ValueError, IndexError):
        return None


# ---------------------------------------------------------------- settings from the env
def env_float(name, default):
    try:
        v = float(os.environ.get(name, ""))
        return v if v >= 0 else default
    except ValueError:
        return default


def self_path():
    """Absolute path typed into a row for `card` (AGENT_ROW_SELF or this tree's bin/palmface-rows)."""
    p = os.environ.get("AGENT_ROW_SELF")
    if p:
        return os.path.abspath(p)
    here = os.path.dirname(os.path.realpath(__file__))
    return os.path.realpath(os.path.join(here, "..", "..", "bin", "palmface-rows"))
