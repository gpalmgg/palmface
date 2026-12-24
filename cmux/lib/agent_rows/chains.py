"""palmface-rows chains [--once]: one row per live chain.

For every tmux session named `chain-<name>` (tmux [-L $AGENT_ROW_TMUX_SOCKET] list-sessions) it keeps
one cmux row titled "⛓️ <name>" whose UUID is stored in <rows state dir>/chains/<session>.json, so a
rename by you never makes a second row. The row runs a read-only view (the engine's `chain.sh status`
for the chain plus the tail of chain.log, redrawn every 20 s). Its status pill says `build N`,
`prove N · rR`, `fix N · rR` or `review`; a progress fraction is sent only when the run's range ends in
a number other than 999.
When the chain's tmux session is gone the row turns `✅ <name>` (the run ended done) or `⚠️ <name>`
(it needs you, or it stopped), glows once (notify --desktop false) and stays until you close it. The
end is read from chain.log: the last run's `run ends: <reason> (exit N)` line says `done`, `gate`
(needs you) or anything else (stopped); chain.sh appends `chain exited N` after it (0 done, 10 needs
you, else stopped), which decides when there is no reason line.

The launcher row: `chain.sh run` writes `<logdir>/launcher` (`<UUID> <iso time>`) when it was launched
from a cmux row. That row gets the same bar, labelled `<name> · <status>`, and nothing else (no pill,
rename or notify; its title belongs to its session). When several live chains came from one row, the
newest launch with a known total owns the bar; when none has a known total, the newest launch clears
the row once. At the end, if no live chain uses the row: 1.0 `<name> · done` or 0.99 `<name> · stopped:
needs you`, which stays until the next launch from that row. See the engine's references/chain-rows.md.

A chain's log dir is <chain state root>/<name>, where the chain state root is $CHAIN_STATE_ROOT, else
~/.claude/palmface/state/palmface-chain (the rule chain.sh uses). The prompt directory is the one line
in <logdir>/prompt-dir that chain.sh writes; the tmux session path is only the row's working directory.
The view runs `/bin/zsh <chain.sh> status <prompt-dir> --name <name>`, where <chain.sh> is
$AGENT_ROW_CHAIN_SH, else ~/.claude/skills/palmface-chain/scripts/chain.sh.

Read-only towards chains: it lists tmux sessions and reads the five files of a chain's log dir
(state, running, rounds.tsv, chain.log, launcher) plus prompt-dir; it never signals, attaches to or
writes to a chain. It writes only under the rows state dir (records, and in loop mode chains.log, which
is rotated to chains.log.1 over 512 KB). `chain-stubtest-*` sessions (the chain engine's own stub
suite) are ignored. AGENT_ROW_ROW_PREFIX (test-only) replaces "⛓️ " in titles, so a test row starts
"🧪 scratch". It never sleeps a session.
"""
import os
import re
import shlex
import shutil
import subprocess
import sys
import time

from . import state
from .cmuxcli import STATUS_KEY, Cmux, CmuxError, is_uuid

PERIOD_S = 20.0
CHAIN_MARK = "⛓️ "
DONE_MARK = "✅"
GATE_MARK = "⚠️"
LOG_MAX_BYTES = 512 * 1024
SESSION_PREFIX = "chain-"
STUBTEST_PREFIX = "chain-stubtest-"
LOG_FILES = ("state", "running", "rounds.tsv", "chain.log", "launcher")
TAIL_BYTES = 65536
PHASES = ("build", "prove", "fix", "review")
# the launcher keys of a chain's record; a new run of the same chain starts them again
LAUNCHER_RESET = {"launcher": None, "launcher_at": None, "launcher_sent": None, "launcher_owned": False,
                  "launcher_cleared_at": None}


# ---------------------------------------------------------------- reading a chain's log dir
def _read_text(path, tail=None):
    """Read one of the chain log files in LOG_FILES ("" when missing or unreadable). Any other
    basename is refused, so this module can never read more of a chain's log dir than LOG_FILES."""
    if os.path.basename(path) not in LOG_FILES:
        return ""
    try:
        with open(path, "rb") as f:
            if tail:
                f.seek(0, os.SEEK_END)
                size = f.tell()
                f.seek(max(0, size - tail))
            data = f.read()
    except (OSError, ValueError):
        return ""
    return data.decode("utf-8", "replace")


def _int(value):
    try:
        return int(str(value).strip())
    except (TypeError, ValueError):
        return None


def parse_kv(text):
    """`N=2 PHASE=build ROUND=1 ...` -> {"N": "2", ...} (space separated K=V; junk ignored)."""
    out = {}
    for tok in (text or "").split():
        k, eq, v = tok.partition("=")
        if eq and k and re.match(r"^[A-Z_]+$", k):
            out[k] = v
    return out


# chain.sh accepts a --prefix of letters, digits, `.`, `_` and `-` and names its files
# `<prefix><N>-session-prompt.md`. The prefix is everything up to the LAST non-digit (the step number
# is the maximal run of trailing digits), so it never ends in a digit: `p2-7` is prefix `p2-`, 7, and an
# all-digit tail such as `p27` reads as prefix `p`, 27 (chain.sh itself cannot tell prefix `p2`, N 7
# from prefix `p`, N 27; the reader picks the second). A prefix holds no `..` (that is the range
# separator), and both sides of `a..b` must carry the same prefix.
_PREFIX = r"(?:(?!\.\.)[A-Za-z0-9._-])*(?<!\d)"

RANGE_RE = re.compile(
    r"^(?P<prefix>" + _PREFIX + r")(?P<a>\d+)(?:\.\.(?P<prefix2>" + _PREFIX + r")(?P<b>\d+))?$")


SAVED_RE = re.compile(r"^saved\.\.(?P<prefix>" + _PREFIX + r")(?P<b>\d+)$")


def parse_range(text):
    """`s3` -> from None, until 3; `s1..s5` -> from 1, until 5; `saved..c5` (a run resumed from its
    saved position, chain.sh writes it) -> from None, until 5, counted from 1 like `s3`. Junk -> {}
    (`saved..` with no end included: the total is unknown)."""
    text = (text or "").strip()
    sm = SAVED_RE.match(text)
    if sm:
        return {"prefix": sm.group("prefix"), "from": None, "until": int(sm.group("b"))}
    m = RANGE_RE.match(text)
    if not m:
        return {}
    if m.group("b") is not None:
        if m.group("prefix") != m.group("prefix2"):
            return {}
        return {"prefix": m.group("prefix"), "from": int(m.group("a")), "until": int(m.group("b"))}
    return {"prefix": m.group("prefix"), "from": None, "until": int(m.group("a"))}


def parse_running(text):
    """`<pid> since <date> <time> <range>` -> {"pid", "since", "range", "prefix", "from", "until"}."""
    line = ""
    for raw in (text or "").splitlines():
        if raw.strip():
            line = raw.strip()
            break
    toks = line.split()
    if len(toks) < 2 or toks[1] != "since" or _int(toks[0]) is None:
        return {}
    out = {"pid": _int(toks[0]), "since": " ".join(toks[2:4]), "range": toks[-1] if len(toks) >= 5 else ""}
    out.update(parse_range(out["range"]))
    return out


def last_line(text):
    for raw in reversed((text or "").splitlines()):
        if raw.strip():
            return raw.strip()
    return ""


def parse_chain_dir(logdir):
    """{"state": {...}, "running": {...}, "last": "<last chain.log line>"}; empty parts when the files
    are missing or garbage, never an exception. state["N"] and state["ROUND"] are ints or None."""
    st = parse_kv(_read_text(os.path.join(logdir, "state")))
    parsed = {}
    for k, v in st.items():
        parsed[k] = _int(v) if k in ("N", "ROUND") else v
    if parsed.get("PHASE") not in PHASES:
        parsed.pop("PHASE", None)
    return {
        "state": parsed,
        "running": parse_running(_read_text(os.path.join(logdir, "running"))),
        "last": last_line(_read_text(os.path.join(logdir, "chain.log"), tail=TAIL_BYTES)),
    }


def chain_status_text(st):
    """`build N`, `prove N · rR`, `fix N · rR`, `review`; `...` when the state is missing or junk."""
    st = st or {}
    phase, n, r = st.get("PHASE"), st.get("N"), st.get("ROUND")
    if phase == "review":
        return "review"
    if phase == "build" and isinstance(n, int):
        return "build %d" % n
    if phase in ("prove", "fix") and isinstance(n, int) and isinstance(r, int):
        return "%s %d · r%d" % (phase, n, r)
    return "..."


def progress(st, running):
    """The fraction done, or None when the total is unknown (range ending in 999, junk, missing).

    total = until - from + 1 (from = 1 when the range has no `..`); done = N - from while building
    prompt N, N - from + 1 once it is in prove, fix or review; never above 0.99 (the end shows 1.0)."""
    st, running = st or {}, running or {}
    until = running.get("until")
    if not isinstance(until, int) or until == 999:
        return None
    start = running.get("from") if isinstance(running.get("from"), int) else 1
    total = until - start + 1
    n, phase = st.get("N"), st.get("PHASE")
    if total <= 0 or not isinstance(n, int) or phase not in PHASES:
        return None
    done = n - start if phase == "build" else n - start + 1
    return min(0.99, max(0.0, float(done) / total))


def known_total(until):
    """A range end that gives a bar: a number other than 999 ("no limit")."""
    return isinstance(until, int) and until != 999


RUN_ENDS = "run ends:"
EXITED_RE = re.compile(r"^chain exited (\d+)$")


def end_kind(text):
    """How the chain's last run ended: "done", "needs you" or "stopped". `text` is chain.log's tail.

    chain.sh logs `<ts> run ends: <reason> (exit N)` and its tmux command then appends `chain exited N`,
    so the last line never carries the reason. Only the last run counts: its lines are the ones after the
    previous run's `chain exited` line. Its `run ends:` line decides (reason starting `done` is "done",
    starting `gate` is "needs you", anything else "stopped"); with none, its closing `chain exited N`
    does (0 "done", 10 "needs you", else "stopped"); with neither, "stopped"."""
    lines = [raw.strip() for raw in (text or "").splitlines() if raw.strip()]
    exited = None
    if lines:
        m = EXITED_RE.match(lines[-1])
        if m:
            exited = int(m.group(1))
            lines = lines[:-1]
    for line in reversed(lines):
        if EXITED_RE.match(line):
            break                        # an earlier run's end: this run logged no reason
        i = line.find(RUN_ENDS)
        if i >= 0:
            reason = line[i + len(RUN_ENDS):]
            if reason.startswith(" done"):
                return "done"
            return "needs you" if reason.startswith(" gate") else "stopped"
    if exited == 0:
        return "done"
    return "needs you" if exited == 10 else "stopped"


def ended_ok(text):
    """True when the chain's last run ended done (see end_kind)."""
    return end_kind(text) == "done"


ISO_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$")


def read_launcher(logdir):
    """(UUID upper-cased, iso time) from `<logdir>/launcher`, or None when it is missing or garbage."""
    toks = _read_text(os.path.join(logdir, "launcher"), tail=4096).split()
    if len(toks) != 2 or not is_uuid(toks[0]) or not ISO_RE.match(toks[1]):
        return None
    return toks[0].upper(), toks[1]


# ---------------------------------------------------------------- tmux (read-only)
def _tmux_argv(*args):
    argv = ["tmux"]
    sock = os.environ.get("AGENT_ROW_TMUX_SOCKET")
    if sock:
        argv += ["-L", sock]
    return argv + ["-f", "/dev/null"] + list(args)


def chain_sessions():
    """[(session name, project path)] of live chain-* sessions, chain-stubtest-* left out (the stub
    suite runs on a private tmux server; this is the second guard); [] when no tmux server runs;
    None when tmux could not be asked (a pass then changes nothing)."""
    env = dict(os.environ)
    env.pop("TMUX", None)        # never let $TMUX pick the server; -L or the default only
    env.pop("TMUX_PANE", None)
    try:
        p = subprocess.run(_tmux_argv("list-sessions", "-F", "#{session_name}\t#{session_path}"),
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           timeout=10, env=env)
    except (OSError, subprocess.SubprocessError):
        return None
    if p.returncode != 0:
        err = (p.stderr or b"").decode("utf-8", "replace")
        if "no server running" in err or "error connecting to" in err or "No such file" in err:
            return []
        return None
    out = []
    for line in (p.stdout or b"").decode("utf-8", "replace").splitlines():
        name, _, path = line.partition("\t")
        if name.startswith(STUBTEST_PREFIX):
            continue
        if name.startswith(SESSION_PREFIX) and len(name) > len(SESSION_PREFIX):
            out.append((name, path))
    return out


# ---------------------------------------------------------------- rows
def chain_sh():
    return os.path.abspath(os.path.expanduser(
        os.environ.get("AGENT_ROW_CHAIN_SH") or "~/.claude/skills/palmface-chain/scripts/chain.sh"))


def chain_state_root():
    return os.path.abspath(os.path.expanduser(
        os.environ.get("CHAIN_STATE_ROOT") or "~/.claude/palmface/state/palmface-chain"))


def logdir_of(name):
    return os.path.join(chain_state_root(), name)


def prompt_dir_of(name):
    """The prompt directory chain.sh wrote to `<logdir>/prompt-dir` (first line), or None when the
    file is missing, empty or unreadable."""
    try:
        with open(os.path.join(logdir_of(name), "prompt-dir"), "rb") as f:
            data = f.read(4096)
    except (OSError, ValueError):
        return None
    lines = data.decode("utf-8", "replace").splitlines()
    first = lines[0].strip() if lines else ""
    return first or None


def view_command(name, prompt_dir=None):
    """The read-only view the row runs: the engine's status plus the chain.log tail, redrawn every
    20 s. With no prompt dir known, only the tail."""
    q = shlex.quote
    tail = "tail -n 15 %s" % q(os.path.join(logdir_of(name), "chain.log"))
    if prompt_dir:
        inner = "/bin/zsh %s status %s --name %s; %s" % (q(chain_sh()), q(prompt_dir), q(name), tail)
    else:
        inner = tail
    if shutil.which("watch"):
        return "watch -n 20 %s" % q(inner)
    return "clear; %s; while sleep 20; do clear; %s; done" % (inner, inner)


def _prefix():
    return os.environ.get("AGENT_ROW_ROW_PREFIX") or ""


def row_title(name, mark=None):
    pre = _prefix()
    if mark:
        return "%s%s %s" % (pre, mark, name)
    return "%s%s" % (pre or CHAIN_MARK, name)


def record_path(session):
    safe = re.sub(r"[^A-Za-z0-9._@+-]", "_", session)
    return os.path.join(state.chains_dir(), "%s.json" % safe)


def read_record(session):
    return state.read_json(record_path(session))


def write_record(session, rec):
    rec = dict(rec)
    rec["v"] = 1
    state.atomic_write_json(record_path(session), rec)
    return rec


def all_records():
    """{session name: record} for every chains/*.json (no dir is created to look)."""
    d = os.path.join(state.state_dir(), "chains")
    out = {}
    try:
        names = os.listdir(d)
    except OSError:
        return out
    for n in names:
        if n.startswith(".") or not n.endswith(".json"):
            continue
        rec = state.read_json(os.path.join(d, n))
        if rec and rec.get("session"):
            out[rec["session"]] = rec
    return out


_LOG = {"on": False}


def _log_line(line):
    """Append one timestamped line to <rows state dir>/chains.log (loop mode); best-effort."""
    try:
        path = os.path.join(state.state_dir(), "chains.log")
        os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
        try:
            if os.path.getsize(path) > LOG_MAX_BYTES:
                os.replace(path, path + ".1")
        except OSError:
            pass
        with open(path, "a") as f:
            f.write("%s %s\n" % (state.now_iso(), line))
    except (OSError, ValueError):
        pass


def _say(msg):
    line = "chains: %s" % msg
    sys.stderr.write(line + "\n")
    if _LOG["on"]:
        _log_line(line)


def _ensure_row(cm, ids, session, name, project, rec):
    """The row's UUID (created when there is none or it vanished, the latter at most once per run)."""
    ws = (rec or {}).get("workspace")
    if ws and ws.upper() in ids:
        return ws, rec, False
    if rec and ws and rec.get("recreated", 0) >= 1:
        return None, rec, False      # you closed it twice: leave it closed for this run
    new = cm.new_workspace(row_title(name), desc="chain %s (read-only view)" % name, cwd=project,
                           command=view_command(name, prompt_dir_of(name)))
    rec = dict(rec or {})
    rec["recreated"] = rec.get("recreated", 0) + 1 if ws else 0
    rec.update({"session": session, "name": name, "project": project, "workspace": new.upper(),
                "last": None, "fraction": None, "ended": False})
    return new.upper(), write_record(session, rec), True


def chain_view(session):
    """What one pass needs of a live chain's log dir, read once: the status text, the fraction (or
    None), the range end and the launcher row ((UUID, iso) or None)."""
    logdir = logdir_of(session[len(SESSION_PREFIX):])
    info = parse_chain_dir(logdir)
    return {"text": chain_status_text(info["state"]), "frac": progress(info["state"], info["running"]),
            "until": info["running"].get("until"), "launcher": read_launcher(logdir)}


def launcher_roles(views):
    """{session: "own" | "clear"} for the live chains that act on their launcher row this pass.

    Per row: "own" goes to the newest launch (launcher_at, then the session name) among the chains with a
    known total; it sends its bar. When no chain there has a known total, the newest launch gets "clear":
    it clears the row once, so an older chain's end doesn't sit beside a new run."""
    def newest(s):
        return views[s]["launcher"][1], s

    by_row = {}
    for session, v in views.items():
        if v.get("launcher"):
            by_row.setdefault(v["launcher"][0], []).append(session)
    roles = {}
    for sessions in by_row.values():
        known = [s for s in sessions if known_total(views[s].get("until"))]
        if known:
            roles[max(known, key=newest)] = "own"
        else:
            roles[max(sessions, key=newest)] = "clear"
    return roles


def _launcher_pass(cm, ids, name, rec, view, role):
    """The chain's bar on the row that launched it: progress only, never a pill, rename or notify.
    Updates rec in place; True when rec changed."""
    lws, lat = view.get("launcher") or (None, None)
    changed = False
    if rec.get("launcher") != lws or rec.get("launcher_at") != lat:
        rec["launcher"], rec["launcher_at"], changed = lws, lat, True
    owned = False
    if lws and lws in ids:
        frac = view.get("frac")
        if role == "own" and frac is not None:
            label = "%s · %s" % (name, view.get("text"))
            key = [lws, lat, round(frac, 3), label]
            if not (rec.get("launcher_sent") == key and rec.get("launcher_owned")):
                cm.set_progress(lws, frac, label)
                rec["launcher_sent"], changed = key, True
            owned = True
        elif role == "clear" and rec.get("launcher_cleared_at") != lat:
            cm.clear_progress(lws)
            rec["launcher_cleared_at"], changed = lat, True
    if bool(rec.get("launcher_owned")) != owned:
        rec["launcher_owned"], changed = owned, True     # not the owner now: send once when it is again
    return changed


def _live_pass(cm, ids, session, project, view, role):
    name = session[len(SESSION_PREFIX):]
    rec = read_record(session)
    if rec and rec.get("ended"):
        # the same chain name runs again: a new run, on the old row if you kept it
        rec = dict(rec, ended=False, recreated=0, last=None, fraction=None, until=None, end_todo=None,
                   end_tries=0, **LAUNCHER_RESET)
        if (rec.get("workspace") or "").upper() in ids:
            cm.rename(rec["workspace"], row_title(name))
        else:
            rec["workspace"] = None
        rec = write_record(session, rec)
    # the launcher row first, in its own try: a ⛓️ row you closed, or one cmux fails to make, doesn't silence it
    lrec = dict(rec or {})
    try:
        if _launcher_pass(cm, ids, name, lrec, view, role):
            lrec.update({"session": session, "name": name, "project": project})
            rec = write_record(session, lrec)
    except CmuxError as e:
        _say("%s: launcher row: %s" % (session, e))   # nothing recorded: the next pass tries again
    ws, rec, created = _ensure_row(cm, ids, session, name, project, rec)
    rec = dict(rec)
    changed = False
    until = view["until"]
    if isinstance(until, int) and rec.get("until") != until:
        rec["until"], changed = until, True
    if rec.get("project") != project:
        rec["project"], changed = project, True
    if ws:
        text, frac = view["text"], view["frac"]
        if created or rec.get("last") != text:
            cm.set_status(ws, STATUS_KEY, text)
            rec["last"], changed = text, True
        if frac is not None and (created or rec.get("fraction") != round(frac, 3)):
            cm.set_progress(ws, frac, text)
            rec["fraction"], changed = round(frac, 3), True
    if changed:
        write_record(session, rec)


END_TRIES = int(os.environ.get("AGENT_ROW_END_TRIES", "30"))   # passes (about 20 s each) an unfinished end is retried


def _end_pass(cm, ids, session, rec, used_rows=()):
    """The chain's tmux session is gone: ✅ or ⚠️, one notify, the row stays. Its launcher row gets
    1.0 `<name> · done` or 0.99 `<name> · stopped: needs you` when that row is open, no live chain
    uses it and the total was known; that bar stays until the next launch from the row."""
    name = rec.get("name") or session[len(SESSION_PREFIX):]
    ws = (rec.get("workspace") or "").upper()
    lws = (rec.get("launcher") or "").upper()
    kind = end_kind(_read_text(os.path.join(logdir_of(name), "chain.log"), tail=TAIL_BYTES))
    todo = []
    if bool(lws) and lws in ids and lws not in used_rows and known_total(rec.get("until")):
        todo.append("launcher")
    if bool(ws) and ws in ids:           # not when you closed the row: nothing to mark, nothing to glow
        todo += ["mark", "notify"]
    rec = dict(rec, ended=True, ended_at=state.now_iso(), end_ok=(kind == "done"), end_kind=kind,
               end_todo=todo, end_tries=0)
    write_record(session, rec)           # ended first: a crash below never repeats a step that went through
    _end_steps(cm, ids, session, rec, used_rows)


def _end_steps(cm, ids, session, rec, used_rows=()):
    """Do what is left of a chain's end (rec["end_todo"]), each step on its own: a cmux timeout leaves
    just that step for the next pass, retried for END_TRIES passes. The launcher bar goes first."""
    name = rec.get("name") or session[len(SESSION_PREFIX):]
    ws = (rec.get("workspace") or "").upper()
    lws = (rec.get("launcher") or "").upper()
    ok = bool(rec.get("end_ok"))
    title = row_title(name, DONE_MARK if ok else GATE_MARK)
    left = []
    for step in rec.get("end_todo") or []:
        try:
            if step == "launcher":
                if lws not in ids or lws in used_rows:
                    continue                 # closed, or a newer live chain has the row now
                if ok:
                    cm.set_progress(lws, 1.0, "%s · done" % name)
                else:
                    cm.set_progress(lws, 0.99, "%s · stopped: needs you" % name)
            elif ws not in ids:
                continue                     # you closed the ⛓️ row meanwhile
            elif step == "mark":
                cm.rename(ws, title)
                if ok and known_total(rec.get("until")):
                    cm.set_progress(ws, 1.0, "done")
            elif step == "notify":
                cm.notify(ws, title, "chain ended" if ok else "chain stopped: needs you")
        except CmuxError as e:
            _say("%s: end %s: %s" % (session, step, e))
            left.append(step)
    tries = rec.get("end_tries", 0) + 1
    if left and tries >= END_TRIES:
        _say("%s: gave up on %s after %d passes" % (session, ",".join(left), tries))
        left = []
    if rec.get("end_todo") or left:
        write_record(session, dict(rec, end_todo=left, end_tries=tries))


def one_pass(cm=None):
    """One pass over the live chains and the ended ones. Returns 0, or 1 when cmux could not be
    reached while there was something to show."""
    sessions = chain_sessions()
    if sessions is None:
        _say("tmux could not be asked; nothing changed")
        return 0
    live = dict(sessions)
    records = all_records()
    gone = [s for s, r in records.items() if s not in live and not r.get("ended")]
    pending = [s for s, r in records.items() if s not in live and r.get("ended") and r.get("end_todo")]
    if not live and not gone and not pending:
        return 0
    cm = cm or Cmux()
    try:
        ids = cm.ids()
    except CmuxError:
        _say("cmux: not reachable (socket mode?)")
        return 1
    views = dict((s, chain_view(s)) for s in live)
    roles = launcher_roles(views)
    used_rows = set(v["launcher"][0] for v in views.values() if v["launcher"])
    rc = 0
    for session, project in sorted(live.items()):
        try:
            _live_pass(cm, ids, session, project, views[session], roles.get(session))
        except CmuxError as e:
            _say("%s: %s" % (session, e))
            rc = 1
    # ends cmux timed out on earlier, then new ends; oldest launch first, so the newest end stays on a row
    for session in sorted(pending, key=lambda s: (records[s].get("launcher_at") or "", s)):
        _end_steps(cm, ids, session, records[session], used_rows)
    for session in sorted(gone, key=lambda s: (records[s].get("launcher_at") or "", s)):
        try:
            _end_pass(cm, ids, session, records[session], used_rows)
        except CmuxError as e:
            _say("%s: %s" % (session, e))
            rc = 1
    return rc


def cmd_chains(once=False):
    if once:
        return one_pass()
    _LOG["on"] = True                    # the LaunchAgent sends stdout to /dev/null: keep a log of our own
    while True:                          # the loop: never exits on its own
        t = time.time()
        try:
            one_pass()
        except Exception as e:           # a bad pass must not end the agent
            _say("pass failed: %s" % e.__class__.__name__)
        time.sleep(max(1.0, PERIOD_S - (time.time() - t)))
