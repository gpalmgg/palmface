#!/usr/bin/env python3
"""Fake "claude" process for unit tests (sleep = SIGTERM, wake = exec claude --resume).

Env:
  STUB_AGENT_SESSIONS_DIR  write <pid>.json session file there (atomic)
  STUB_AGENT_LOG           append JSON lines (start, stdin, child, sigterm, ...)
  STUB_AGENT_NAME          "name" in the session file (default "")
  STUB_AGENT_STATUS        "status" in the session file (default "idle")
  STUB_AGENT_MODE          comma list: ignore-term, snapshot-child, child, exit-fast
  STUB_AGENT_MAX_S         self-exit after N seconds (default 120)
  STUB_AGENT_TERM_READ     a dir: at SIGTERM, log event "term-read" with the text of every file in
                           it (a test checks a file was on disk before the kill)
"""
import json
import os
import select
import signal
import subprocess
import sys
import time
import uuid

SNAPSHOT_MARK = "/tmp/stub/.claude/shell-snapshots/snapshot-zsh-stub.sh"
MCP_MARK = "stub-mcp-child"

CHILD_CODE = (
    "import os, sys, time\n"
    "orig = int(sys.argv[2])\n"
    "end = time.time() + 120\n"
    "while os.getppid() == orig and time.time() < end:\n"
    "    time.sleep(0.2)\n"
)

_stop = {"flag": False}
_state = {"session_file": None, "children": [], "cleaned": False}


def log(event, **fields):
    path = os.environ.get("STUB_AGENT_LOG")
    if not path:
        return
    rec = {"event": event}
    rec.update(fields)
    rec["pid"] = os.getpid()
    rec["ts"] = time.time()
    try:
        with open(path, "a") as f:
            f.write(json.dumps(rec) + "\n")
            f.flush()
    except OSError:
        pass


def session_id_from_argv(argv):
    for i, a in enumerate(argv):
        if a in ("--resume", "-r", "--session-id") and i + 1 < len(argv):
            return argv[i + 1]
        for p in ("--resume=", "--session-id="):
            if a.startswith(p) and len(a) > len(p):
                return a[len(p):]
    return str(uuid.uuid4())


def write_session_file(sid):
    d = os.environ.get("STUB_AGENT_SESSIONS_DIR")
    if not d:
        return
    os.makedirs(d, exist_ok=True)
    now = int(time.time() * 1000)
    data = {
        "pid": os.getpid(),
        "sessionId": sid,
        "cwd": os.getcwd(),
        "startedAt": now,
        "kind": "interactive",
        "entrypoint": "cli",
        "name": os.environ.get("STUB_AGENT_NAME", ""),
        "status": os.environ.get("STUB_AGENT_STATUS") or "idle",
        "updatedAt": now,
    }
    final = os.path.join(d, "%d.json" % os.getpid())
    tmp = final + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f)
        f.flush()
    os.replace(tmp, final)
    _state["session_file"] = final


def spawn_child(kind):
    mark = SNAPSHOT_MARK if kind == "snapshot-child" else MCP_MARK
    p = subprocess.Popen(
        [sys.executable, "-c", CHILD_CODE, mark, str(os.getpid())],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    _state["children"].append(p)
    log("child", child_pid=p.pid, kind=kind)


def cleanup():
    if _state["cleaned"]:
        return
    _state["cleaned"] = True
    for p in _state["children"]:
        try:
            p.terminate()
        except OSError:
            pass
    deadline = time.time() + 2.0
    for p in _state["children"]:
        try:
            p.wait(timeout=max(0.0, deadline - time.time()))
        except subprocess.TimeoutExpired:
            try:
                p.kill()
                p.wait(timeout=1)
            except Exception:
                pass
        except Exception:
            pass
    sf = _state["session_file"]
    if sf:
        try:
            os.remove(sf)
        except OSError:
            pass


def read_stdin_window(seconds):
    chunks = []
    end = time.time() + seconds
    alive = True
    while time.time() < end and not _stop["flag"]:
        left = min(0.05, max(0.0, end - time.time()))
        if not alive:
            time.sleep(left)
            continue
        try:
            r, _, _ = select.select([0], [], [], left)
            if r:
                b = os.read(0, 65536)
                if not b:
                    alive = False
                else:
                    chunks.append(b)
        except Exception:
            alive = False
    return b"".join(chunks).decode("utf-8", errors="replace")


def main():
    argv = sys.argv[1:]
    modes = set(m.strip() for m in os.environ.get("STUB_AGENT_MODE", "").split(",") if m.strip())
    sid = session_id_from_argv(argv)

    def on_term(signum, frame):
        if signum == signal.SIGTERM and os.environ.get("STUB_AGENT_TERM_READ"):
            d = os.environ["STUB_AGENT_TERM_READ"]
            files = {}
            try:
                for n in sorted(os.listdir(d)):
                    try:
                        with open(os.path.join(d, n)) as f:
                            files[n] = f.read()
                    except OSError:
                        pass
            except OSError:
                pass
            log("term-read", files=files)
        if "ignore-term" in modes and signum == signal.SIGTERM:
            log("sigterm-ignored")
            return
        _stop["flag"] = True
        if "event" not in _state:
            _state["event"] = "sigterm"

    signal.signal(signal.SIGTERM, on_term)
    signal.signal(signal.SIGINT, on_term)

    write_session_file(sid)
    log("start", ppid=os.getppid(), argv=argv, cwd=os.getcwd(),
        ws=os.environ.get("CMUX_WORKSPACE_ID"))
    for kind in ("snapshot-child", "child"):
        if kind in modes:
            spawn_child(kind)

    data = read_stdin_window(1.0)
    log("stdin", data=data)

    try:
        max_s = float(os.environ.get("STUB_AGENT_MAX_S") or 120)
    except ValueError:
        max_s = 120.0
    deadline = time.time() + max_s

    final_event = None
    if "exit-fast" in modes and not _stop["flag"]:
        final_event = None
    else:
        while not _stop["flag"]:
            if time.time() >= deadline:
                _state["event"] = "timeout-exit"
                break
            time.sleep(0.1)

    ev = _state.get("event")
    if ev:
        log(ev)
    cleanup()
    log("exit")
    sys.exit(0)


if __name__ == "__main__":
    main()
