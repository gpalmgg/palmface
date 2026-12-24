#!/usr/bin/env python3
"""Session namer hook: async UserPromptSubmit.

Names a new interactive Claude Code session from its first substantive prompt.
It appends one custom-title line to the transcript (namer.append_title), writes
<state>/<sid>.name for the sync applier (applier.sh, which hands the name to
Claude Code on the next prompt) and marks <state>/<sid>.json done.
It prints nothing, ever, and always exits 0.

Skip rules, in this order (the first match ends the run: no marker, no namer call):
  1. skip_env(os.environ): AUTONOMOUS, FORGE_SESSION or SESSION_NAMER_CHILD is
     set (any value, even empty); or PALMFACE_AUTOPILOT is set to anything but
     "off" (the kit's chain sets it to "on" in every headless session; empty
     also skips); or CLAUDE_CODE_SESSION_ATTENDED is "0" (nobody is watching).
     Checked before stdin is read.
  2. session_title is set. Absent and "" both mean unset. A title /clear carried
     over counts as unset: one equal to the name in ANOTHER session's .name
     file or done marker, until this session has its own name (its own .name or
     a done marker): a failed or inflight try keeps it "carried" (namer.title_is_carried).
  3. The transcript's first user line has an entrypoint other than "cli".
  4. The transcript holds no user line yet (or does not exist) and the nearest
     ancestor process named claude has -p or --print in its argv.
Then the source (namer.first_substantive_prompt: the transcript head, else the
cleaned stdin prompt) needs 3+ words, else the run ends with no marker so the
next prompt tries again. A Telegram opener gets namer.TELEGRAM_NAME with no
namer call. Markers: namer.acquire_marker / finish_marker.

Env: SESSION_NAMER_STATE_DIR (default ~/.claude/palmface/state/session-names);
SESSION_NAMER_LOG (optional JSON lines: ts, sid, event, decision,
session_title, elapsed_ms, who; never prompt text); SESSION_NAMER_CLAUDE_BIN
and SESSION_NAMER_TIMEOUT are read by namer.py.
"""
import json
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SKIP_ENV = ("AUTONOMOUS", "FORGE_SESSION", "SESSION_NAMER_CHILD")


def skip_env(environ):
    """True when the environment says this run must not name the session."""
    if any(k in environ for k in SKIP_ENV):
        return True
    ap = environ.get("PALMFACE_AUTOPILOT")
    if ap is not None and ap != "off":
        return True
    return environ.get("CLAUDE_CODE_SESSION_ATTENDED") == "0"


def _log(ctx, decision, t0):
    path = os.environ.get("SESSION_NAMER_LOG")
    if not path:
        return
    try:
        rec = {"ts": round(time.time(), 3), "sid": ctx.get("sid"), "event": ctx.get("event"),
               "decision": decision, "session_title": ctx.get("session_title"),
               "elapsed_ms": int((time.time() - t0) * 1000), "who": "hook"}
        with open(path, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(rec, ensure_ascii=False) + "\n")
    except Exception:
        pass


def _print_mode_parent():
    """True when the nearest ancestor process named claude (argv[0] basename,
    or `node …/claude`) carries -p or --print. Ancestors above it never count:
    a hook belongs to the nearest claude, even inside a headless chain session."""
    pid = os.getppid()
    for _ in range(12):
        if pid <= 1:
            return False
        try:
            res = subprocess.run(["ps", "-ww", "-o", "ppid=", "-o", "args=", "-p", str(pid)],
                                 capture_output=True, text=True, timeout=5)
            line = res.stdout.strip()
            if not line:
                return False
            ppid_s, _, args = line.partition(" ")
            toks = args.split()
        except Exception:
            return False
        names = [os.path.basename(t) for t in toks[:2]]
        if names and (names[0] == "claude" or (names[0] == "node" and names[1:] == ["claude"])):
            return any(t in ("-p", "--print") for t in toks[1:])
        try:
            pid = int(ppid_s.strip())
        except Exception:
            return False
    return False


def run(ctx):
    if skip_env(os.environ):
        return "skip-env"
    data = json.loads(sys.stdin.buffer.read().decode("utf-8", "replace") or "null")
    if not isinstance(data, dict):
        return "bad-input"
    sid = data.get("session_id")
    ctx["sid"] = sid if isinstance(sid, str) else None
    ev = data.get("hook_event_name")
    if isinstance(ev, str) and ev:
        ctx["event"] = ev
    raw_title = data.get("session_title")
    title = raw_title.strip() if isinstance(raw_title, str) else ""
    ctx["session_title"] = raw_title if isinstance(raw_title, str) else None

    sys.dont_write_bytecode = True
    sys.path.insert(0, HERE)
    import namer
    if not namer.safe_sid(sid):
        return "bad-input"
    state = namer.state_dir()
    path = data.get("transcript_path")
    path = path if isinstance(path, str) and path else None
    prompt = data.get("prompt")
    prompt = prompt if isinstance(prompt, str) else None

    if title and not namer.title_is_carried(state, sid, title):
        return "skip-titled"
    entry = namer.first_entrypoint(path) if path and os.path.isfile(path) else None
    if entry is not None and entry != "cli":
        return "skip-entrypoint"
    if entry is None and _print_mode_parent():
        return "skip-print"
    source = namer.first_substantive_prompt(path, prompt)
    if not source:
        return "skip-short"

    namer.prune_state(state)
    tries = namer.acquire_marker(state, sid, by="hook")
    if not tries:
        return "skip-marker"
    telegram = namer.is_telegram(source)
    try:
        name = namer.TELEGRAM_NAME if telegram else namer.name_for(source)
    except Exception:
        name = None
    if not name:
        namer.finish_marker(state, sid, False, tries)
        return "failed"
    namer.write_name(state, sid, name)
    if path:
        namer.append_title(path, sid, name)   # None when the transcript is missing: .name only
    namer.finish_marker(state, sid, True, tries, name=name)
    return "named-telegram" if telegram else "named"


def main():
    t0 = time.time()
    ctx = {"sid": None, "event": "UserPromptSubmit", "session_title": None}
    decision = "error"
    try:
        devnull = open(os.devnull, "w")
        sys.stdout = devnull              # nothing ever reaches stdout
        sys.stderr = devnull
    except Exception:
        pass
    try:
        decision = run(ctx)
    except BaseException:
        decision = "error"
    _log(ctx, decision, t0)


if __name__ == "__main__":
    try:
        main()
    except BaseException:
        pass
    os._exit(0)
