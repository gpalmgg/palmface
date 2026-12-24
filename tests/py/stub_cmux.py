#!/usr/bin/env python3
"""Fake cmux CLI for the agent_rows unit tests (AGENT_ROW_CMUX points here).

State is a JSON file (STUB_CMUX_STATE); every call is logged as one JSON line to STUB_CMUX_LOG
({"argv": [...], "rc": n, "ts": t}). STUB_CMUX_FAIL is a comma list of names that fail with
exit 1: a subcommand ("identify", "send", "new-workspace", "list"), "workspace-action:<action>",
"new-workspace:<name>" (only the new-workspace with that --name), or "*" for every call.
`settings path` prints a "primary:" line naming STUB_CMUX_SETTINGS (when set); any other
`settings` call (e.g. `settings open`) is a hygiene exit 9. Output shapes follow the installed cmux 0.65.2 (checked 2026-12-07):
`workspace list --json` is {"window_ref", "workspaces": [...]}; `new-workspace` prints
"OK workspace:<n>"; `identify --json` carries *_id keys only with --id-format uuids|both.

Hygiene the stub enforces, so a code bug fails the test:
  exit 9  notify without --desktop false, or new-workspace without --focus false
  exit 8  a ref ("workspace:3") passed to --workspace
  exit 7  a workspace command with no --workspace (the code must always name the UUID)
  exit 1  unknown workspace id, or a forced failure
Python 3.9, stdlib only.
"""
import fcntl
import json
import os
import sys
import time
import uuid

NAMED = {"charcoal": "#3E4B5E"}  # what cmux 0.65.2 reports for Charcoal


def load(path):
    try:
        with open(path) as f:
            d = json.load(f)
        if isinstance(d, dict):
            d.setdefault("workspaces", [])
            return d
    except (OSError, ValueError):
        pass
    return {"workspaces": []}


def save(path, d):
    tmp = path + ".tmp%d" % os.getpid()
    with open(tmp, "w") as f:
        json.dump(d, f)
    os.replace(tmp, path)


def opt(args, name, default=None):
    if name in args:
        i = args.index(name)
        if i + 1 < len(args):
            return args[i + 1]
    return default


def opts_all(args, name):
    out = []
    for i, a in enumerate(args):
        if a == name and i + 1 < len(args):
            out.append(args[i + 1])
    return out


VALUE_FLAGS = {"--workspace", "--surface", "--window", "--title", "--color", "--description",
               "--action", "--label", "--icon", "--priority", "--name", "--cwd", "--command",
               "--env", "--env-file", "--layout", "--focus", "--group", "--group-placement",
               "--group-reference", "--body", "--subtitle", "--desktop", "--id-format", "--lines",
               "--id"}


def positionals(args):
    out, i, raw = [], 0, False
    while i < len(args):
        a = args[i]
        if raw:
            out.append(a)
        elif a == "--":
            raw = True
        elif a in VALUE_FLAGS:
            i += 1
        elif a.startswith("--"):
            pass
        else:
            out.append(a)
        i += 1
    return out


class Fail(Exception):
    def __init__(self, rc, msg):
        Exception.__init__(self, msg)
        self.rc, self.msg = rc, msg


def find(d, ws):
    for w in d["workspaces"]:
        if w["id"].upper() == ws.upper():
            return w
    raise Fail(1, "Error: workspace not found")


def need_ws(d, args, required=True):
    ws = opt(args, "--workspace")
    if ws is None:
        if required:
            raise Fail(7, "stub: --workspace is required (name the UUID)")
        return None
    if ws.startswith("workspace:") or ws.isdigit():
        raise Fail(8, "stub: refs/indexes are not allowed: " + ws)
    return find(d, ws)


def list_json(d, args):
    rows = []
    for i, w in enumerate(d["workspaces"]):
        rows.append({
            "id": w["id"], "ref": w["ref"], "index": i, "title": w.get("title", ""),
            "custom_title": w.get("custom_title"), "has_custom_title": bool(w.get("custom_title")),
            "custom_color": w.get("custom_color"), "selected": bool(w.get("selected")),
            "description": w.get("description"), "current_directory": w.get("cwd", ""),
            "pinned": False, "listening_ports": [], "remote": {},
            "latest_conversation_message": None, "latest_submitted_at": None,
            "latest_submitted_message": None,
        })
    return {"window_ref": "window:1", "workspaces": rows}


def run(d, argv):
    """Returns (stdout_text, changed)."""
    if not argv:
        raise Fail(2, "usage")
    cmd, args = argv[0], argv[1:]
    if cmd in ("--version", "version"):
        return "cmux 0.65.2 (stub)\n", False
    if "--help" in args:
        return "stub help for %s\n" % cmd, False
    if cmd == "settings":
        if args[:1] != ["path"]:
            raise Fail(9, "stub: only `settings path` is allowed (never settings open)")
        out = "Config files:\n"
        if os.environ.get("STUB_CMUX_SETTINGS"):
            out += "  primary:  %s\n" % os.environ["STUB_CMUX_SETTINGS"]
        return out + "Docs:\n  https://example.invalid/docs\n", False
    if cmd == "workspace" and args[:1] == ["list"]:
        return json.dumps(list_json(d, args)) + "\n", False
    if cmd == "workspace" and args[:1] == ["create"]:
        cmd, args = "new-workspace", args[1:]
    if cmd == "identify":
        sel = [w for w in d["workspaces"] if w.get("selected")]
        focused = {}
        if sel:
            focused = {"workspace_ref": sel[0]["ref"], "window_ref": "window:1",
                       "surface_ref": "surface:1", "surface_type": "terminal"}
            if opt(args, "--id-format") in ("uuids", "both"):
                focused["workspace_id"] = sel[0]["id"]
        out = {"app": "cmux", "version": "0.65.2", "focused": focused}
        if "--no-caller" not in args:
            out["caller"] = {"workspace_ref": None}
        return json.dumps(out) + "\n", False
    if cmd == "new-workspace":
        if opt(args, "--focus") != "false":
            raise Fail(9, "stub: new-workspace without --focus false")
        n = int(d.get("next_ref", 1000030000))
        d["next_ref"] = n + 1
        name = opt(args, "--name", "")
        w = {"id": str(uuid.uuid4()).upper(), "ref": "workspace:%d" % n, "title": name or "zsh",
             "custom_title": name or None, "custom_color": None, "selected": False,
             "description": opt(args, "--description"), "cwd": opt(args, "--cwd", ""),
             "command": opt(args, "--command"), "env": opts_all(args, "--env")}
        d["workspaces"].append(w)
        return "OK %s\n" % w["ref"], True
    if cmd == "workspace-action":
        pos = positionals(args)
        action = opt(args, "--action") or (pos[0] if pos else None)
        if action is None:
            raise Fail(2, "stub: --action required")
        w = need_ws(d, args)
        if action == "rename":
            title = opt(args, "--title")
            if title is None:
                raise Fail(2, "stub: rename needs --title")
            w["title"] = title
            w["custom_title"] = title
        elif action == "clear-name":
            w["custom_title"] = None
            w["title"] = "zsh"
        elif action == "set-color":
            color = opt(args, "--color") or (pos[1] if len(pos) > 1 else None)
            if not color:
                raise Fail(2, "stub: set-color needs --color")
            w["custom_color"] = NAMED.get(color.lower(), color)
        elif action == "clear-color":
            w["custom_color"] = None
        elif action == "set-description":
            w["description"] = opt(args, "--description")
        else:
            raise Fail(2, "stub: unknown action " + action)
        return "OK\n", True
    if cmd == "rename-workspace":
        w = need_ws(d, args)
        pos = positionals(args)
        if not pos:
            raise Fail(2, "stub: rename-workspace needs a title")
        w["title"] = w["custom_title"] = pos[-1]
        return "OK\n", True
    if cmd in ("set-status", "clear-status"):
        w = need_ws(d, args)
        pos = positionals(args)
        st = d.setdefault("status", {}).setdefault(w["id"], {})
        if cmd == "set-status":
            if len(pos) < 2:
                raise Fail(2, "stub: set-status <key> <value>")
            st[pos[0]] = pos[1]
        else:
            if not pos:
                raise Fail(2, "stub: clear-status <key>")
            st.pop(pos[0], None)
        return "OK\n", True
    if cmd in ("set-progress", "clear-progress"):
        w = need_ws(d, args)
        pr = d.setdefault("progress", {})
        if cmd == "set-progress":
            pos = positionals(args)
            value = float(pos[0])
            if not 0.0 <= value <= 1.0:
                raise Fail(2, "stub: progress out of range")
            pr[w["id"]] = {"value": value, "label": opt(args, "--label")}
        else:
            pr.pop(w["id"], None)
        return "OK\n", True
    if cmd == "notify":
        if opt(args, "--desktop") != "false":
            raise Fail(9, "stub: notify without --desktop false")
        w = need_ws(d, args)
        d.setdefault("notifications", []).append(
            {"workspace": w["id"], "title": opt(args, "--title"), "body": opt(args, "--body")})
        return "OK notification:1\n", True
    if cmd in ("send", "send-key"):
        w = need_ws(d, args)
        pos = positionals(args)
        if not pos:
            raise Fail(2, "stub: nothing to send")
        d.setdefault("sent", {}).setdefault(w["id"], []).append(
            {"kind": cmd, "text": pos[-1]})
        return "OK\n", True
    if cmd == "read-screen":
        w = need_ws(d, args)
        return d.get("screens", {}).get(w["id"], ""), False
    if cmd == "select-workspace":
        w = need_ws(d, args)
        for x in d["workspaces"]:
            x["selected"] = x is w
        return "OK\n", True
    if cmd == "close-workspace":
        w = need_ws(d, args)
        d["workspaces"] = [x for x in d["workspaces"] if x is not w]
        return "OK\n", True
    raise Fail(2, "stub: unsupported command " + " ".join(argv[:2]))


def fail_names(argv):
    names = {"*"}
    if argv:
        names.add(argv[0])
        if argv[0] == "workspace" and len(argv) > 1:
            names.add(argv[1])
            names.add("workspace:" + argv[1])
            if argv[1] == "create":
                names.add("new-workspace")
        if argv[0] in ("new-workspace", "workspace"):
            names.add("new-workspace:" + (opt(argv, "--name") or ""))
        if argv[0] == "workspace-action":
            names.add("workspace-action:" + (opt(argv, "--action") or ""))
    return names


def main():
    argv = sys.argv[1:]
    state_path = os.environ.get("STUB_CMUX_STATE")
    log_path = os.environ.get("STUB_CMUX_LOG")
    fail = set(x.strip() for x in os.environ.get("STUB_CMUX_FAIL", "").split(",") if x.strip())
    rc, out, err = 0, "", ""
    lock = None
    try:
        if state_path:
            lock = open(state_path + ".lock", "a")
            fcntl.flock(lock, fcntl.LOCK_EX)
        if fail & fail_names(argv):
            raise Fail(1, "Error: stub forced failure")
        d = load(state_path) if state_path else {"workspaces": []}
        out, changed = run(d, argv)
        if changed and state_path:
            save(state_path, d)
    except Fail as e:
        rc, err = e.rc, e.msg + "\n"
    finally:
        if log_path:
            with open(log_path, "a") as f:
                f.write(json.dumps({"argv": argv, "rc": rc, "ts": time.time()}) + "\n")
        if lock is not None:
            fcntl.flock(lock, fcntl.LOCK_UN)
            lock.close()
    sys.stdout.write(out)
    sys.stderr.write(err)
    sys.exit(rc)


if __name__ == "__main__":
    main()
