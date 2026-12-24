"""palmface-rows sleep [--workspace UUID]: put the claude of one row to sleep.

Runs only when called: by your 💤 button, the palette, or by hand. A waiting session IS slept (your
click is deliberate); only a busy session or a running command is refused. The record is written
before the kill; the kill is SIGTERM only (never anything stronger); the card line is typed into
the row only after the claude and its children have ended.
"""
import os
import shlex
import signal
import sys
import time

from . import flags as flagsmod
from . import procs
from . import state
from .names import display_name
from .cmuxcli import SLEEP_MARK, Cmux, CmuxError, is_uuid


def _refuse(reason):
    sys.stderr.write(reason + "\n")
    return 1


def resume_line(rec):
    parts = ["claude", "--resume", rec.get("sid", "")] + list(rec.get("flags") or [])
    return "cd %s && %s" % (shlex.quote(rec.get("cwd") or "."), " ".join(shlex.quote(p) for p in parts))


def _sq(text):
    """Always single-quoted ('<path of this tool>' card '<UUID>')."""
    return "'" + str(text).replace("'", "'\\''") + "'"


def card_line(ws):
    return "%s card %s" % (_sq(state.self_path()), _sq(ws))


def cmd_sleep(ws=None):
    ws = ws or os.environ.get("CMUX_WORKSPACE_ID")
    if not is_uuid(ws):
        sys.stderr.write("usage: palmface-rows sleep [--workspace UUID] (run it inside a cmux row, or name the row's UUID)\n")
        return 2
    cm = Cmux()
    # 1. the cmux CLI must answer
    try:
        rows = cm.list()
    except CmuxError:
        return _refuse("cmux: not reachable (socket mode?)")
    entry = None
    for w in rows:
        if str(w.get("id", "")).upper() == ws.upper():
            entry = w
    # 2. the claude of this row
    hits = procs.find_claude(ws)
    if not hits:
        return _refuse("no claude in this row")
    if len(hits) > 1:
        return _refuse("ambiguous: %d claudes in this row" % len(hits))
    pid, sess = hits[0]
    # 3. already asleep (a live card)
    rec = state.read_row(ws)
    if rec and rec.get("state") == "asleep" and rec.get("card_pid") and procs.alive(rec["card_pid"]):
        return _refuse("already asleep")
    # 4. busy
    if sess.get("status") == "busy":
        return _refuse("busy: working now")
    # 5. a running command (a Bash tool call child)
    rows_ps = procs.table()
    kids = procs.descendants(pid, rows_ps)
    if procs.running_command(pid, rows_ps):
        return _refuse("running a command (a Bash tool call)")
    # 6. the flag rule
    flags, why = flagsmod.replay_flags(procs.argv_of(pid))
    if why:
        return _refuse(why)
    # 7. the session id
    sid = sess.get("sessionId")
    if not sid:
        return _refuse("no session id for this claude")

    title_before = (entry or {}).get("title") or ""
    title_custom = bool((entry or {}).get("has_custom_title"))
    color_before = (entry or {}).get("custom_color")
    if title_before.startswith(SLEEP_MARK):
        # The row still wears a leftover sleep look (a card ended and the session came back): the
        # gray title and color are the sleep's, never the row's own. Take the own look from the
        # earlier record when it holds one, else strip the mark and drop the color.
        if rec and not str(rec.get("title_before") or "").startswith(SLEEP_MARK):
            title_before = rec.get("title_before") or ""
            title_custom = bool(rec.get("title_custom"))
            color_before = rec.get("color_before")
        else:
            title_before = title_before[len(SLEEP_MARK):]
            color_before = None

    # record BEFORE the kill
    rec = {
        "workspace": ws.upper(), "sid": sid, "cwd": sess.get("cwd") or "",
        "name": sess.get("name") or "", "flags": flags, "state": "awake", "slept_at": None,
        "title_before": title_before, "title_custom": title_custom, "color_before": color_before,
        "surface": procs.env_value(pid, "CMUX_SURFACE_ID"),
        "card_pid": None, "claude_pid": pid,
    }
    rec = state.write_row(rec)

    # SIGTERM, then wait for the claude and every child captured above
    watch = [pid] + kids
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    except OSError as e:
        return _refuse("could not signal the claude: %s; nothing else was changed" % e.__class__.__name__)
    wait_s = state.env_float("AGENT_ROW_KILL_WAIT_S", 15.0)
    end = time.time() + wait_s
    left = [p for p in watch if procs.alive(p)]
    while left and time.time() < end:
        time.sleep(0.25)
        left = [p for p in left if procs.alive(p)]
    if left:
        return _refuse("still alive after %g s: %s; nothing else was changed"
                       % (wait_s, " ".join(str(p) for p in left)))

    # ended: the record turns asleep (card pending), then the card line is typed into the row
    rec["state"] = "asleep"
    rec["slept_at"] = state.now_iso()
    rec = state.write_row(rec)
    surface = rec.get("surface") if is_uuid(rec.get("surface")) else None
    try:
        cm.send(ws, card_line(ws), surface=surface)
        cm.send_key(ws, "enter", surface=surface)
    except CmuxError:
        sys.stderr.write("asleep, but the card could not be typed into the row; wake it by hand: %s\n"
                         % resume_line(rec))
        return 1
    sys.stdout.write("asleep: %s\n" % display_name(rec))
    return 0
