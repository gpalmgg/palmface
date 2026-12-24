#!/usr/bin/python3
"""A stand-in for the cmux CLI, used by the tests (copied to <stubdir>/cmux by make_stubs).

It accepts only the spellings listed in cmux-surface.tsv next to it (a spelling matches when
its words are the leading words of argv). Anything else prints "stub: unknown cmux spelling:
<argv>" to stderr and exits 64. Every call appends "cmux<TAB>argv<TAB>cwd" to $STUB_LOG.
`settings path` prints a "primary:" line naming $STUB_CMUX_SETTINGS when that is set (the shape
cmuxcli.py reads; else nothing, like the other known spellings). It never runs, or falls through to, a real cmux.
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.realpath(__file__))


def spellings():
    rows = []
    try:
        with open(os.path.join(HERE, "cmux-surface.tsv")) as f:
            for line in f:
                line = line.rstrip("\n")
                if line and not line.startswith("#"):
                    rows.append(line.split("\t")[0].split())
    except OSError:
        pass
    return rows


def main(argv):
    log = os.environ.get("STUB_LOG")
    if log:
        with open(log, "a") as f:
            f.write("cmux\t%s\t%s\n" % (" ".join(argv), os.getcwd()))
    rows = spellings()
    if not rows:
        sys.stderr.write("stub: cmux surface file missing or empty\n")
        return 64
    if not any(argv[: len(r)] == r for r in rows):
        sys.stderr.write("stub: unknown cmux spelling: %s\n" % " ".join(argv))
        return 64
    if argv[:1] == ["--version"]:
        print("cmux 0.65.2")
    elif argv[:2] == ["list", "--json"] or argv[:3] == ["workspace", "list", "--json"]:
        print(json.dumps({"workspaces": [{"ref": "workspace:1", "title": "stub", "index": 0}]}))
    elif argv[:2] == ["settings", "path"] and os.environ.get("STUB_CMUX_SETTINGS"):
        print("Config files:\n  primary:  %s" % os.environ["STUB_CMUX_SETTINGS"])
    elif argv[:3] == ["workspace-group", "list", "--json"]:
        print(json.dumps({"groups": [{"name": "Demo Group", "ref": "group:1"},
                                     {"name": "Other Group", "ref": "group:2"}]}))
    elif argv[:1] == ["identify"]:
        print(json.dumps({"caller": {"workspace_ref": "workspace:1", "surface_ref": "surface:1"}}))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
