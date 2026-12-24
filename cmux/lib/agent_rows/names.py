"""The stable display name of a sleeping row.

The claude session file's `name` is NOT used: for an unnamed session claude invents a new
`<cwd folder>-<hex>` name in every process, so it changes on every resume. The row's own title,
a deliberate --name, or the project folder are stable.
"""
import os


def _drop_symbol_token(title):
    """Drop a leading emoji/symbol token (no alphanumeric character) from a title."""
    first, sep, rest = title.partition(" ")
    if sep and rest.strip() and not any(ch.isalnum() for ch in first):
        return rest.strip()
    return title


def _name_flag(flags):
    flags = [str(f) for f in (flags or [])]
    for i, f in enumerate(flags):
        if f.startswith("--name="):
            return f[len("--name="):]
        if f in ("--name", "-n") and i + 1 < len(flags):
            return flags[i + 1]
    return ""


def display_name(rec):
    title = (rec.get("title_before") or "").strip()
    if rec.get("title_custom") and title:
        return _drop_symbol_token(title)
    return (_name_flag(rec.get("flags")).strip()
            or os.path.basename((rec.get("cwd") or "").rstrip("/"))
            or "session")
