#!/usr/bin/env python3
"""Stand-in for the claude binary in unit tests (set as SESSION_NAMER_CLAUDE_BIN).

Appends one JSON line to $STUB_CLAUDE_LOG (if set) with its pid, argv, cwd, the
cwd listing, the env keys starting CLAUDE / CMUX / SESSION_NAMER (with values)
and its stdin; then sleeps $STUB_CLAUDE_SLEEP seconds, prints $STUB_CLAUDE_REPLY
(default "🧪 stub name") and exits $STUB_CLAUDE_EXIT (default 0).
If $STUB_CLAUDE_REPLIES (JSON list) and $STUB_CLAUDE_COUNTER (a file path) are set,
call n prints list item n instead (the last item repeats).
It never calls anything and never spends usage.
"""
import json
import os
import sys
import time


def main():
    stdin = ""
    try:
        if not sys.stdin.isatty():
            stdin = sys.stdin.read()
    except Exception:
        pass
    log = os.environ.get("STUB_CLAUDE_LOG")
    if log:
        try:
            listing = sorted(os.listdir(os.getcwd()))
        except Exception:
            listing = None
        rec = {
            "pid": os.getpid(),
            "argv": sys.argv[1:],
            "cwd": os.getcwd(),
            "cwd_listing": listing,
            "env": {k: v for k, v in os.environ.items()
                    if k.startswith(("CLAUDE", "CMUX", "SESSION_NAMER"))},
            "stdin": stdin,
        }
        with open(log, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(rec, ensure_ascii=False) + "\n")
    sleep = float(os.environ.get("STUB_CLAUDE_SLEEP") or 0)
    if sleep > 0:
        time.sleep(sleep)
    reply = os.environ.get("STUB_CLAUDE_REPLY", "🧪 stub name")
    seq = os.environ.get("STUB_CLAUDE_REPLIES")      # JSON list: call n gets item n (last repeats)
    counter = os.environ.get("STUB_CLAUDE_COUNTER")  # file holding the call count
    if seq and counter:
        try:
            replies = json.loads(seq)
            try:
                with open(counter, encoding="utf-8") as fh:
                    n = int(fh.read().strip() or 0)
            except Exception:
                n = 0
            with open(counter, "w", encoding="utf-8") as fh:
                fh.write(str(n + 1))
            reply = replies[min(n, len(replies) - 1)]
        except Exception:
            pass
    sys.stdout.write(reply + ("" if reply.endswith("\n") else "\n"))
    sys.stdout.flush()
    return int(os.environ.get("STUB_CLAUDE_EXIT") or 0)


if __name__ == "__main__":
    sys.exit(main())
