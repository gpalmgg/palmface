"""The flag-replay rule.

replay_flags(argv) -> (flags, None) or ([], reason). argv comes from `ps -ww -o args=` split on
single spaces; checked on cmux 0.65.2: ps shows the executable path first and the flags after it.
"""

REMOVED_BOOL = ("-c", "--continue", "--fork-session")
RESUME = ("--resume", "-r")
VALUE_FLAGS = (
    "--model", "--fallback-model", "--settings", "--setting-sources", "--mcp-config",
    "--permission-mode", "--add-dir", "--allowedTools", "--allowed-tools", "--disallowedTools",
    "--disallowed-tools", "--append-system-prompt-file", "--system-prompt-file", "--agent",
    "--effort", "--plugin-dir", "--name", "-n", "--output-format", "--input-format", "--max-turns",
)
REFUSED = ("-p", "--print", "--system-prompt", "--append-system-prompt", "--agents")
# A name value followed by another plain word may be a name with spaces that ps flattened;
# replaying only its first word would rename the session on wake, so it is refused instead.
NAME_FLAGS = ("--name", "-n")
# cmux's claude wrapper adds its own --settings (a file under ~/.cmuxterm/) and --mcp-config
# (JSON naming cmux-cua) to every session it starts. The wrapper adds them again when the card
# execs `claude` on wake (the row's PATH starts with the wrapper's shim), so they are dropped,
# never replayed and never a refusal. Found live 2026-12-08: every cmux row was refused.
WRAPPER_FLAGS = ("--settings", "--mcp-config")
WRAPPER_MARKS = ("/.cmuxterm/", "cmux-cua")


def _tokens(argv):
    if isinstance(argv, str):
        argv = argv.split(" ")
    return [t for t in argv if t != ""]


def _is_flag(tok):
    return tok.startswith("-") and tok != "-"


def replay_flags(argv):
    toks = _tokens(argv)
    start = None
    for i, t in enumerate(toks):
        if _is_flag(t):
            start = i
            break
    if start is None:
        return [], None
    toks = toks[start:]
    out = []
    i, n = 0, len(toks)
    while i < n:
        t = toks[i]
        if not _is_flag(t):                 # positional (prompt text): never replayed
            i += 1
            continue
        name, eq, val = t.partition("=") if t.startswith("--") else (t, "", "")
        if name in REFUSED:
            return [], "flags: cannot replay %s" % name
        if name in RESUME:
            if eq:
                i += 1
            elif i + 1 < n and not _is_flag(toks[i + 1]):
                i += 2
            else:
                i += 1
            continue
        if name in REMOVED_BOOL:
            i += 1
            continue
        if name == "--session-id":
            i += 1 if eq else 2
            continue
        if name in WRAPPER_FLAGS:
            wval = val if eq else (toks[i + 1] if i + 1 < n else "")
            if any(m in wval for m in WRAPPER_MARKS):
                i += 1 if eq else 2
                continue
        if name in VALUE_FLAGS:
            if eq:
                value, used = val, 1
            elif i + 1 < n:
                value, used = toks[i + 1], 2
            else:
                out.append(t)
                i += 1
                continue
            if value.startswith("{"):
                return [], "flags: cannot replay %s" % name
            if name in NAME_FLAGS and i + used < n and not _is_flag(toks[i + used]):
                return [], "flags: ambiguous %s %s" % (name, toks[i + used])
            out.extend([t] if eq else [t, value])
            i += used
            continue
        # unknown flag: boolean, unless a plain word follows (value or prompt: can't tell)
        if i + 1 < n and not _is_flag(toks[i + 1]):
            return [], "flags: ambiguous %s %s" % (t, toks[i + 1])
        out.append(t)
        i += 1
    return out, None
