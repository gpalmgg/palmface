"""palmface-rows: command line.

Exit codes: 0 ok, 1 refused or failed (one-line reason on stderr), 2 usage.
Sleep happens only when `palmface-rows sleep` is called (by the 💤 button, the palette, or by hand)
or when you pick rows in `palmface-rows sleep-pick` (the palette's "Sleep sessions…"). Nothing else
calls the sleep logic.
"""
import argparse
import importlib.util
import os
import sys

from . import VERSION

SUBCOMMANDS = ("sleep", "card", "poll", "chains", "doctor", "sleep-pick")


_MODULE = {"sleep": "sleep", "sleep-pick": "sleep", "card": "card", "poll": "poller",
           "chains": "chains", "doctor": "doctor"}


def _built(cmd):
    """Is the module behind this subcommand present in the package?"""
    return importlib.util.find_spec("agent_rows." + _MODULE[cmd]) is not None


def _parser():
    p = argparse.ArgumentParser(
        prog="palmface-rows",
        description="Claude sessions as cmux rows: sleep (gray, memory freed) and wake. "
                    "Subcommands: " + ", ".join(SUBCOMMANDS) + ".")
    p.add_argument("--version", action="version", version="palmface-rows " + VERSION)
    sub = p.add_subparsers(dest="cmd", metavar="{" + ",".join(SUBCOMMANDS) + "}")
    s = sub.add_parser("sleep", help="put the claude of a row to sleep (default: this row)")
    s.add_argument("--workspace", metavar="UUID", help="the row's workspace UUID (default: $CMUX_WORKSPACE_ID)")
    c = sub.add_parser("card", help="the sleeping card, run in the row's shell (Enter or a click wakes it)")
    c.add_argument("workspace", metavar="UUID")
    sub.add_parser("poll", help="the one shared focus poller (started by the first card)")
    ch = sub.add_parser("chains", help="one row per live chain-* tmux session (status, progress, end)")
    ch.add_argument("--once", action="store_true")
    sub.add_parser("doctor", help="socket mode, paths, picker, actions, poller, LaunchAgent (key: value lines, then one problem line per failed check)")
    sub.add_parser("sleep-pick", help="pick awake rows with fzf and sleep each one (palette: Sleep sessions…)")
    return p


def _hold(rc):
    """A refusal stays readable: the 💤 button and the palette run us in a helper tab that closes
    right after (`...; exit`), so when something was refused in a cmux tab with a terminal, wait
    for Enter before returning."""
    if rc != 0 and os.environ.get("CMUX_WORKSPACE_ID") and sys.stdin.isatty():
        sys.stderr.write("(press Enter to close)\n")
        try:
            sys.stdin.readline()
        except (OSError, KeyboardInterrupt):
            pass
    return rc


def cmd_sleep_pick():
    """List the awake rows (a row with a claude whose record is not asleep under a live card),
    let you pick with `fzf --multi`, and call the sleep logic once per picked row. A refusal is
    printed and the rest are still handled; exit 1 if any was refused."""
    import subprocess
    from . import procs, state
    from .cmuxcli import Cmux, CmuxError, is_uuid
    from .sleep import cmd_sleep
    try:
        rows = Cmux().list()
    except CmuxError:
        sys.stderr.write("cmux: not reachable (socket mode?)\n")
        return 1
    offered = []
    for w in rows:
        ws = str(w.get("id") or "")
        if not is_uuid(ws):
            continue
        rec = state.read_row(ws)
        if rec and rec.get("state") == "asleep" and rec.get("card_pid") and procs.alive(rec["card_pid"]):
            continue
        if not procs.find_claude(ws):
            continue
        offered.append((ws, " ".join(str(w.get("title") or "").split()) or ws))
    if not offered:
        sys.stdout.write("no awake rows with a claude\n")
        return 0
    feed = "".join("%s\t%s\n" % (ws, title) for ws, title in offered)
    try:
        p = subprocess.run(["fzf", "--multi", "--with-nth=2", "--delimiter=\t"], input=feed,
                           stdout=subprocess.PIPE, universal_newlines=True)
    except OSError:
        sys.stderr.write("fzf is not installed; sleep rows one by one with the 💤 button\n")
        return 1
    if p.returncode != 0:
        sys.stdout.write("nothing picked\n")
        return 0
    titles = dict((ws.upper(), (ws, title)) for ws, title in offered)
    rc = 0
    for line in p.stdout.splitlines():
        key = line.split("\t", 1)[0].strip().upper()
        if key not in titles:
            continue
        ws, title = titles.pop(key)
        sys.stdout.write("sleep: %s\n" % title)
        sys.stdout.flush()
        if cmd_sleep(ws) != 0:
            rc = 1
    return rc


def main(argv=None):
    args = _parser().parse_args(argv)
    if args.cmd is None:
        _parser().print_help()
        return 2
    if not _built(args.cmd):
        sys.stderr.write("palmface-rows %s: not built yet\n" % args.cmd)
        return 2
    try:
        if args.cmd == "sleep":
            from .sleep import cmd_sleep
            rc = cmd_sleep(args.workspace)
            return _hold(rc) if not args.workspace else rc
        if args.cmd == "sleep-pick":
            return _hold(cmd_sleep_pick())
        if args.cmd == "card":
            from .card import cmd_card
            return cmd_card(args.workspace)
        if args.cmd == "poll":
            from .poller import cmd_poll
            return cmd_poll()
        if args.cmd == "chains":
            from .chains import cmd_chains
            return cmd_chains(args.once)
        if args.cmd == "doctor":
            from .doctor import cmd_doctor
            return cmd_doctor()
    except KeyboardInterrupt:
        return 1
    sys.stderr.write("palmface-rows %s: not built yet\n" % args.cmd)
    return 2
