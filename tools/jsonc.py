"""cmux.json text splice (the kit's cmux.json text-splice rules).

cmux.json is JSONC (comments and trailing commas allowed). It is never parsed and dumped back:
a small scanner (strings with escapes, // and /* */ comments, bracket depth) finds the positions
of the containers we touch, and the edits are plain text insertions. Everything outside our
insertions stays byte for byte, CRLF and a trailing newline included.

What splice may add, and nothing else:
  actions.agent-row-sleep, actions.agent-row-sleep-many     (ids are the only identity)
  "agent-row-sleep" appended to ui.surfaceTabBar.buttons
Missing containers are created (`actions`, `ui`, `ui.surfaceTabBar`, `ui.surfaceTabBar.buttons`);
a created `buttons` list starts with cmux's four default ids, because setting the list replaces
cmux's default one. Existing buttons are never reordered or removed.

Where an entry goes: just before the container's closing bracket, after the last element.
  - line style (the closing bracket sits alone on its line): the entry is a new line at the start
    of the closing bracket's line, with the last element's indent; a comma is added right after
    the previous element only when it has none (and then the entry gets none either); with a
    trailing comma there, the entry gets one too, so the file's style is kept;
  - inline style (the closing bracket shares a line with the last element, or `{}`): the entry
    goes on that line, after the previous element (", <entry>") or after its trailing comma
    (" <entry>,").
unsplice removes exactly that text again (from the last of our entries to the first), so
unsplice(splice(x)) == x byte for byte when the containers existed; containers listed in
`created` are removed again when they hold nothing but what splice put there.

A result that does not validate (comments and trailing commas stripped by strip_jsonc, then
json.loads) raises SpliceError: the caller writes nothing. Error messages name line numbers and
our own key names only, never cmux.json text.

On top of that (the kit's generic layer, below the row-specific code): allowed_keys() checks a
fragment against the kit's closed vocabulary, splice_fragment() / unsplice_fragment() merge or
remove a whole fragment as text (same rules as the json merge in install.sh and the unmerge in
uninstall.sh), and the command line (splice, unsplice, validate) wraps them. Run it as
`/usr/bin/python3 -I -B tools/jsonc.py <command> ...`; exit 0 ok, 2 usage or IO error, 3 something
does not validate, 4 a fragment key outside the vocabulary.
"""
import collections
import json
import re
import sys

ACTION_SLEEP = "agent-row-sleep"
ACTION_SLEEP_MANY = "agent-row-sleep-many"
ACTION_IDS = (ACTION_SLEEP, ACTION_SLEEP_MANY)
BUTTON_ID = ACTION_SLEEP
DEFAULT_BUTTONS = ("cmux.newTerminal", "cmux.newBrowser", "cmux.splitRight", "cmux.splitDown")

# names used in the manifest's "created_containers"
C_ACTIONS = "actions"
C_UI = "ui"
C_BAR = "ui.surfaceTabBar"
C_BUTTONS = "ui.surfaceTabBar.buttons"

Result = collections.namedtuple("Result", "text changes kept created")
Result.__doc__ = """text: the new text; changes: ids added (splice) or removed (unsplice);
kept: ids already present (splice); created: containers created (splice) or removed (unsplice)."""

_LIT = re.compile(r"-?[0-9][0-9eE.+\-]*|true|false|null")


class SpliceError(Exception):
    """The text is not usable or the result would not validate; nothing should be written."""


# ------------------------------------------------------------------ our entries

def shell_quote(text):
    return "'" + str(text).replace("'", "'\\''") + "'"


def entries_for(install_dir):
    """The two actions, with the absolute installed path filled in (no `~`)."""
    install_dir = str(install_dir).rstrip("/")
    if not install_dir.startswith("/") or "~" in install_dir:
        raise ValueError("the install dir must be an absolute path without ~")
    exe = shell_quote(install_dir + "/bin/agent-row")
    return collections.OrderedDict([
        (ACTION_SLEEP, collections.OrderedDict([
            ("type", "command"), ("title", "Sleep this session"),
            ("tooltip", "Sleep this session (gray, frees memory)"), ("icon", "moon.zzz"),
            ("target", "newTabInCurrentPane"), ("palette", True),
            ("command", exe + " sleep; exit")])),
        (ACTION_SLEEP_MANY, collections.OrderedDict([
            ("type", "command"), ("title", "Sleep sessions…"),
            ("tooltip", "Pick sessions to sleep"),
            ("target", "newTabInCurrentPane"), ("palette", True),
            ("command", exe + " sleep-pick; exit")])),
    ])


# ------------------------------------------------------------------ the scanner

class _Node(object):
    __slots__ = ("kind", "start", "end", "members")

    def __init__(self, kind, start, end=None):
        self.kind, self.start, self.end, self.members = kind, start, end, []


class _Member(object):
    """start: the key's first char (objects) or the value's (arrays); vend: end of the value;
    comma: index of the comma after it, or None."""
    __slots__ = ("key", "start", "vend", "node", "comma")

    def __init__(self, key, start, node):
        self.key, self.start, self.node, self.vend, self.comma = key, start, node, node.end, None


def _line_no(text, i):
    return text.count("\n", 0, max(0, i)) + 1


class _Scanner(object):
    def __init__(self, text):
        self.t = text
        self.n = len(text)

    def skip(self, i):
        """Index of the next char that is not whitespace or a comment."""
        t, n = self.t, self.n
        while i < n:
            c = t[i]
            if c in " \t\r\n":
                i += 1
            elif c == "/" and t.startswith("//", i):
                j = t.find("\n", i + 2)
                i = n if j < 0 else j
            elif c == "/" and t.startswith("/*", i):
                j = t.find("*/", i + 2)
                if j < 0:
                    raise SpliceError("a /* comment is not closed (line %d)" % _line_no(t, i))
                i = j + 2
            else:
                break
        return i

    def string_end(self, i):
        t, n = self.t, self.n
        j = i + 1
        while j < n:
            c = t[j]
            if c == "\\":
                j += 2
                continue
            if c == '"':
                return j + 1
            if c == "\n":
                break
            j += 1
        raise SpliceError("a string is not closed (line %d)" % _line_no(t, i))

    def value(self, i):
        t = self.t
        if i >= self.n:
            raise SpliceError("the text ends too early")
        c = t[i]
        if c == "{":
            return self.container(i, "obj", "}")
        if c == "[":
            return self.container(i, "arr", "]")
        if c == '"':
            return _Node("str", i, self.string_end(i))
        m = _LIT.match(t, i)
        if not m:
            raise SpliceError("unexpected character (line %d)" % _line_no(t, i))
        return _Node("lit", i, m.end())

    def container(self, i, kind, close):
        t, n = self.t, self.n
        node = _Node(kind, i)
        j = self.skip(i + 1)
        while True:
            if j >= n:
                raise SpliceError("a bracket is not closed (line %d)" % _line_no(t, i))
            if t[j] == close:
                node.end = j + 1
                return node
            start, key = j, None
            if kind == "obj":
                if t[j] != '"':
                    raise SpliceError("a key was expected (line %d)" % _line_no(t, j))
                kend = self.string_end(j)
                try:
                    key = json.loads(t[j:kend])
                except ValueError:
                    raise SpliceError("a key is not a valid string (line %d)" % _line_no(t, j))
                j = self.skip(kend)
                if j >= n or t[j] != ":":
                    raise SpliceError("':' was expected (line %d)" % _line_no(t, j))
                j = self.skip(j + 1)
            v = self.value(j)
            m = _Member(key, start, v)
            node.members.append(m)
            j = self.skip(v.end)
            if j < n and t[j] == ",":
                m.comma = j
                j = self.skip(j + 1)
            elif not (j < n and t[j] == close):
                raise SpliceError("',' or '%s' was expected (line %d)" % (close, _line_no(t, j)))


def _parse(text):
    s = _Scanner(text)
    i = s.skip(1 if text.startswith("﻿") else 0)
    root = s.value(i)
    if root.kind != "obj":
        raise SpliceError("the top level is not an object")
    if s.skip(root.end) != len(text):
        raise SpliceError("there is text after the top-level object (line %d)"
                          % _line_no(text, s.skip(root.end)))
    return root


def _get(node, key):
    hits = [m for m in node.members if m.key == key]
    if len(hits) > 1:
        raise SpliceError("the key %s appears %d times in one object" % (json.dumps(key), len(hits)))
    return hits[0] if hits else None


def _want(member, kind, name):
    if member is not None and member.node.kind != kind:
        raise SpliceError("%s is not %s" % (name, "an object" if kind == "obj" else "a list"))
    return member


# ------------------------------------------------------------------ validation

def _skip_ws_comments(t, i):
    n = len(t)
    while i < n:
        if t[i] in " \t\r\n":
            i += 1
        elif t.startswith("//", i):
            j = t.find("\n", i)
            i = n if j < 0 else j
        elif t.startswith("/*", i):
            j = t.find("*/", i + 2)
            i = n if j < 0 else j + 2
        else:
            break
    return i


def strip_jsonc(text):
    """The tolerant pass: comments and trailing commas removed, strings copied as they are."""
    t, n = text, len(text)
    out = []
    i = 1 if t.startswith("﻿") else 0
    while i < n:
        c = t[i]
        if c == '"':
            j = i + 1
            while j < n:
                if t[j] == "\\":
                    j += 2
                    continue
                j += 1
                if t[j - 1] == '"':
                    break
            out.append(t[i:j])
            i = j
        elif t.startswith("//", i):
            j = t.find("\n", i)
            i = n if j < 0 else j
        elif t.startswith("/*", i):
            j = t.find("*/", i + 2)
            if j < 0:
                out.append(t[i:])      # left in: json.loads fails on it
                break
            out.append(" ")
            i = j + 2
        elif c == ",":
            k = _skip_ws_comments(t, i + 1)
            if not (k < n and t[k] in "}]"):
                out.append(c)
            i += 1
        else:
            out.append(c)
            i += 1
    return "".join(out)


def check(text):
    """None when the text is valid JSONC holding an object, else the reason (no file content)."""
    if text.strip() and not strip_jsonc(text).strip():
        return "holds only comments"
    try:
        obj = json.loads(strip_jsonc(text))
    except ValueError as e:
        return "not valid JSON once comments and trailing commas are removed (line %s)" % getattr(e, "lineno", "?")
    if not isinstance(obj, dict):
        return "the top level is not an object"
    return None


def validate(text):
    return check(text) is None


# ------------------------------------------------------------------ layout helpers

def _line_start(t, i):
    return t.rfind("\n", 0, i) + 1


def _indent_at(t, i):
    ls = j = _line_start(t, i)
    while j < len(t) and t[j] in " \t":
        j += 1
    return t[ls:j]


def _alone_before(t, i):
    return t[_line_start(t, i):i].strip(" \t") == ""


def _unit(t, root):
    """The file's indent step: the root's first member's indent when it starts a line."""
    for m in root.members[:1]:
        if _alone_before(t, m.start):
            ind = _indent_at(t, m.start)[len(_indent_at(t, root.end - 1)):]
            if ind:
                return "\t" if ind.startswith("\t") else ind
    return "  "


def _dump(v):
    return json.dumps(v, ensure_ascii=False)


def _render(v, ind, unit, nl, inline):
    """("obj", [(key, value)...]) and ("arr", [...]) are containers we create; anything else
    (an action object, a string) is written as one line of JSON."""
    if isinstance(v, tuple) and v and v[0] in ("obj", "arr"):
        kind, items = v
        o, c = ("{", "}") if kind == "obj" else ("[", "]")
        if kind == "obj":
            parts = [(_dump(k) + ": ", x) for k, x in items]
        else:
            parts = [("", x) for x in items]
        if inline:
            return o + ", ".join(p + _render(x, ind, unit, nl, True) for p, x in parts) + c
        inner = ind + unit
        body = ("," + nl).join(inner + p + _render(x, inner, unit, nl, False) for p, x in parts)
        return o + nl + body + nl + ind + c
    return _dump(v)


def _insert(t, c, key, value, unit, nl):
    """Add one element (key None for a list) before the closing bracket of container node c."""
    close = c.end - 1
    L = _line_start(t, close)
    last = c.members[-1] if c.members else None
    if last is not None:
        anchor = (last.comma + 1) if last.comma is not None else last.vend
        ind = _indent_at(t, last.start) if _alone_before(t, last.start) else _indent_at(t, close) + unit
    else:
        anchor = c.start + 1
        ind = _indent_at(t, close) + unit
    line_style = L >= anchor and L > c.start and t[L:close].strip(" \t") == ""
    body = (_dump(key) + ": " if key is not None else "") + _render(value, ind, unit, nl, not line_style)
    if last is None:
        if line_style:
            return t[:L] + ind + body + nl + t[L:]
        return t[:close] + body + t[close:]
    if line_style:
        if last.comma is not None:
            return t[:L] + ind + body + "," + nl + t[L:]
        t = t[:L] + ind + body + nl + t[L:]
        return t[:last.vend] + "," + t[last.vend:]
    if last.comma is not None:
        return t[:last.comma + 1] + " " + body + "," + t[last.comma + 1:]
    return t[:last.vend] + ", " + body + t[last.vend:]


def _remove(t, c, k):
    """Remove element k of container node c: the exact inverse of _insert for our own entries."""
    m = c.members[k]
    prev = c.members[k - 1] if k > 0 else None
    after = (m.comma + 1) if m.comma is not None else m.vend
    nlpos = t.find("\n", after)
    if _alone_before(t, m.start) and nlpos >= 0 and t[after:nlpos].strip(" \t\r") == "":
        ls = _line_start(t, m.start)
        t = t[:ls] + t[nlpos + 1:]
        if m.comma is None and prev is not None and prev.comma is not None:
            t = t[:prev.comma] + t[prev.comma + 1:]
        return t
    if m.comma is None:
        if prev is not None:
            return t[:prev.comma] + t[m.vend:]
        return t[:m.start] + t[m.vend:]
    s = (prev.comma + 1) if prev is not None else m.start
    return t[:s] + t[m.comma + 1:]


def _element_value(t, m):
    try:
        return json.loads(strip_jsonc(t[m.node.start:m.vend]))
    except ValueError:
        return None


def _button_id(t, m):
    v = _element_value(t, m)
    if isinstance(v, str):
        return v
    if isinstance(v, dict) and isinstance(v.get("action"), str):
        return v["action"]
    return None


def _nl(text):
    return "\r\n" if "\r\n" in text else "\n"


# ------------------------------------------------------------------ splice / unsplice

def _bar_chain(t):
    """(root, ui member, surfaceTabBar member, buttons member); missing ones are None."""
    root = _parse(t)
    ui = _want(_get(root, "ui"), "obj", "ui")
    bar = _want(_get(ui.node, "surfaceTabBar"), "obj", "ui.surfaceTabBar") if ui else None
    btn = _want(_get(bar.node, "buttons"), "arr", "ui.surfaceTabBar.buttons") if bar else None
    return root, ui, bar, btn


def splice(text, entries, button=BUTTON_ID):
    """Add our actions and our button to cmux.json text. Returns Result; raises SpliceError
    (write nothing) when the text or the result is not valid."""
    why = check(text)
    if why:
        raise SpliceError("cmux.json is not valid (%s); nothing was changed" % why)
    nl = _nl(text)
    root = _parse(text)
    unit = _unit(text, root)
    legacy = _get(root, "surfaceTabBarButtons") is not None
    added, kept, created = [], [], []

    act = _want(_get(root, "actions"), "obj", "actions")
    if act is None:
        text = _insert(text, root, "actions", ("obj", list(entries.items())), unit, nl)
        created.append(C_ACTIONS)
        added.extend("actions." + k for k in entries)
    else:
        for k, v in entries.items():
            act = _get(_parse(text), "actions")
            if any(m.key == k for m in act.node.members):
                kept.append("actions." + k)
                continue
            text = _insert(text, act.node, k, v, unit, nl)
            added.append("actions." + k)

    tag = "ui.surfaceTabBar.buttons:" + button
    root, ui, bar, btn = _bar_chain(text)
    new_list = ("arr", list(DEFAULT_BUTTONS) + [button])
    if btn is None and legacy:
        raise SpliceError("a top-level surfaceTabBarButtons key exists (the older spelling); adding "
                          "ui.surfaceTabBar.buttons could hide those buttons, so nothing was changed")
    if ui is None:
        text = _insert(text, root, "ui", ("obj", [("surfaceTabBar", ("obj", [("buttons", new_list)]))]), unit, nl)
        created.extend([C_UI, C_BAR, C_BUTTONS])
        added.append(tag)
    elif bar is None:
        text = _insert(text, ui.node, "surfaceTabBar", ("obj", [("buttons", new_list)]), unit, nl)
        created.extend([C_BAR, C_BUTTONS])
        added.append(tag)
    elif btn is None:
        text = _insert(text, bar.node, "buttons", new_list, unit, nl)
        created.append(C_BUTTONS)
        added.append(tag)
    elif any(_button_id(text, m) == button for m in btn.node.members):
        kept.append(tag)
    else:
        text = _insert(text, btn.node, None, button, unit, nl)
        added.append(tag)

    why = check(text)
    if why:
        raise SpliceError("the result would not be valid (%s); nothing was written" % why)
    obj = json.loads(strip_jsonc(text))
    acts = obj.get("actions")
    ids = [b if isinstance(b, str) else (b or {}).get("action")
           for b in ((obj.get("ui") or {}).get("surfaceTabBar") or {}).get("buttons") or []]
    if not isinstance(acts, dict) or any(k not in acts for k in entries) or ids.count(button) != 1:
        raise SpliceError("the result does not hold our entries exactly once; nothing was written")
    return Result(text, added, kept, created)


def unsplice(text, created=()):
    """Remove our actions and our button (from the CURRENT text, so later edits survive), then
    the containers in `created` that hold nothing but what splice put there."""
    why = check(text)
    if why:
        raise SpliceError("cmux.json is not valid (%s); nothing was changed" % why)
    created = set(created or ())
    removed, gone = [], []
    while True:
        act = _want(_get(_parse(text), "actions"), "obj", "actions")
        idx = [k for k, m in enumerate(act.node.members) if m.key in ACTION_IDS] if act else []
        if not idx:
            break
        removed.append("actions." + act.node.members[idx[-1]].key)
        text = _remove(text, act.node, idx[-1])
    while True:
        btn = _bar_chain(text)[3]
        idx = [k for k, m in enumerate(btn.node.members)
               if m.node.kind == "str" and _element_value(text, m) == BUTTON_ID] if btn else []
        if not idx:
            break
        removed.append("ui.surfaceTabBar.buttons:" + BUTTON_ID)
        text = _remove(text, btn.node, idx[-1])

    def drop(parent, member, name):
        k = parent.members.index(member)
        gone.append(name)
        return _remove(text, parent, k)

    root, ui, bar, btn = _bar_chain(text)
    if C_BUTTONS in created and btn is not None:
        vals = [_element_value(text, m) for m in btn.node.members]
        if vals == list(DEFAULT_BUTTONS):
            text = drop(bar.node, btn, C_BUTTONS)
    root, ui, bar, btn = _bar_chain(text)
    if C_BAR in created and bar is not None and not bar.node.members:
        text = drop(ui.node, bar, C_BAR)
    root, ui, bar, btn = _bar_chain(text)
    if C_UI in created and ui is not None and not ui.node.members:
        text = drop(root, ui, C_UI)
    root = _parse(text)
    act = _get(root, "actions")
    if C_ACTIONS in created and act is not None and act.node.kind == "obj" and not act.node.members:
        text = drop(root, act, C_ACTIONS)

    why = check(text)
    if why:
        raise SpliceError("the result would not be valid (%s); nothing was written" % why)
    return Result(text, removed, [], gone)


def count_ours(text):
    """{"actions": n, "button": n}: how many of our ids the text holds (counts only)."""
    try:
        root = _parse(text)
        act = _get(root, "actions")
        n_act = sum(1 for m in act.node.members if m.key in ACTION_IDS) if act and act.node.kind == "obj" else 0
        btn = _bar_chain(text)[3]
        n_btn = sum(1 for m in btn.node.members if _button_id(text, m) == BUTTON_ID) if btn else 0
    except SpliceError:
        return {"actions": 0, "button": 0}
    return {"actions": n_act, "button": n_btn}


# ------------------------------------------------------------------ generic fragment layer

_MISSING = object()

# the kit's closed vocabulary for a cmux.json fragment: None = anything below is allowed, a dict =
# the allowed child keys, True = a leaf that may hold any value
_VOCAB_ANY = None
_VOCAB = {
    "$schema": True,
    "schemaVersion": True,
    "actions": ("ids", _VOCAB_ANY),
    "ui": {
        "newWorkspace": {"action": True},
        "surfaceTabBar": {"buttons": True},
    },
    "sidebar": _VOCAB_ANY,
    "automation": {"socketControlMode": True},
}


def allowed_keys(fragment_obj):
    """Dotted key paths of the fragment that the vocabulary refuses (empty list = fine)."""
    bad = []

    def walk(obj, vocab, path):
        if vocab is True:
            return
        if isinstance(vocab, tuple):          # actions: any id, the value under an id is free-form
            if not isinstance(obj, dict):
                bad.append(".".join(path))
            return
        if vocab is _VOCAB_ANY:
            return
        if not isinstance(obj, dict):
            bad.append(".".join(path))
            return
        for k in obj:
            if k not in vocab:
                bad.append(".".join(path + [k]))
            else:
                walk(obj[k], vocab[k], path + [k])

    if not isinstance(fragment_obj, dict):
        return ["(top level)"]
    walk(fragment_obj, _VOCAB, [])
    return bad


def _jeq(a, b):
    """JSON equality as jq has it: true is not 1, 1 equals 1.0, objects ignore key order."""
    if isinstance(a, bool) or isinstance(b, bool):
        return isinstance(a, bool) and isinstance(b, bool) and a == b
    if isinstance(a, dict):
        return (isinstance(b, dict) and len(a) == len(b)
                and all(k in b and _jeq(v, b[k]) for k, v in a.items()))
    if isinstance(a, list):
        return (isinstance(b, list) and len(a) == len(b)
                and all(_jeq(x, y) for x, y in zip(a, b)))
    if isinstance(b, (dict, list)):
        return False
    return a == b


def _in_arr(arr, x):
    return isinstance(arr, list) and any(_jeq(y, x) for y in arr)


def _plain(t, node):
    """The JSON value of a scanned node, or _MISSING when it does not decode."""
    try:
        return json.loads(strip_jsonc(t[node.start:node.end]))
    except ValueError:
        return _MISSING


def _node_at(text, path):
    """The scanned container node at a key path (a list of keys; [] is the root)."""
    node = _parse(text)
    for key in path:
        m = _get(node, key)
        if m is None:
            return None
        node = m.node
    return node


def _to_render(v, path):
    """A fragment value as _render input: objects and arrays we create are laid out over lines,
    anything under actions.<id> and any array element is one line of JSON."""
    if isinstance(v, dict) and v and not (len(path) == 2 and path[0] == "actions"):
        return ("obj", [(k, _to_render(x, path + [k])) for k, x in v.items()])
    if isinstance(v, list) and v:
        return ("arr", list(v))
    return v


def _check_result(text, what):
    why = check(text)
    if why:
        raise SpliceError("the result of %s would not be valid (%s); nothing was written" % (what, why))


def _without_buttons(frag):
    """The fragment with ui.surfaceTabBar.buttons taken out (and ui / surfaceTabBar when that
    leaves them empty)."""
    ui = frag.get("ui")
    bar = ui.get("surfaceTabBar") if isinstance(ui, dict) else None
    if not isinstance(bar, dict) or "buttons" not in bar:
        return frag
    bar = dict((k, v) for k, v in bar.items() if k != "buttons")
    ui = dict((k, v) for k, v in ui.items() if k != "surfaceTabBar")
    if bar:
        ui["surfaceTabBar"] = bar
    out = collections.OrderedDict((k, v) for k, v in frag.items() if k != "ui")
    if ui:
        out["ui"] = ui
    return out


def splice_fragment(text, fragment_obj):
    """Merge a fragment into JSONC text, the way install.sh's JQ_MERGE merges json: a key the text
    lacks is inserted (whole value), two objects recurse, two arrays get the fragment's missing
    items appended (the existing order stays), anything else keeps the user's value. Text edits
    only: comments, whitespace and newline style outside the insertions stay byte for byte.
    One exception, for ui.surfaceTabBar.buttons: the fragment's list starts with cmux's four
    default ids (a list there replaces cmux's own), but a list the user already has gets only the
    fragment's other ids appended, so a default button the user left out stays out; an id the
    list already holds as {"action": id} counts as there; and when the file uses cmux's older
    top-level surfaceTabBarButtons key, no new list is created beside it (it could hide those)."""
    why = check(text)
    if why:
        raise SpliceError("the file is not valid (%s); nothing was changed" % why)
    if not isinstance(fragment_obj, dict):
        raise SpliceError("the fragment is not an object")
    nl = _nl(text)
    root = _parse(text)
    unit = _unit(text, root)
    if _get(root, "surfaceTabBarButtons") is not None and _bar_chain(text)[3] is None:
        fragment_obj = _without_buttons(fragment_obj)

    def merge(t, path, frag):
        for key, fv in frag.items():
            node = _node_at(t, path)
            m = _get(node, key)
            if m is None:
                t = _insert(t, node, key, _to_render(fv, path + [key]), unit, nl)
            elif m.node.kind == "obj" and isinstance(fv, dict):
                t = merge(t, path + [key], fv)
            elif m.node.kind == "arr" and isinstance(fv, list):
                have = [_plain(t, e.node) for e in m.node.members]
                buttons = path + [key] == C_BUTTONS.split(".")
                for item in fv:
                    if any(h is not _MISSING and _jeq(h, item) for h in have):
                        continue
                    if buttons and (item in DEFAULT_BUTTONS or
                                    any(isinstance(h, dict) and h.get("action") == item for h in have)):
                        continue
                    t = _insert(t, _node_at(t, path + [key]), None, item, unit, nl)
        return t

    text = merge(text, [], fragment_obj)
    _check_result(text, "the splice")
    return text


def unsplice_fragment(text, fragment_obj, original_obj=None):
    """Take a fragment out of JSONC text again, the way uninstall.sh's JQ_UNMERGE does: a key the
    fragment added (its value still equals the fragment's) goes, unless the original file had the
    key; containers recurse; array items the fragment added go; a container the original lacked
    and that ends up empty goes. Text edits only, comments elsewhere stay. cmux's four default ids
    are never taken out of a ui.surfaceTabBar.buttons list that stays (one the user edited after
    install): without them that list would hide those buttons."""
    why = check(text)
    if why:
        raise SpliceError("the file is not valid (%s); nothing was changed" % why)
    if not isinstance(fragment_obj, dict):
        raise SpliceError("the fragment is not an object")

    def um_arr(t, path, frag_arr, orig):
        node = _node_at(t, path)
        buttons = path == C_BUTTONS.split(".")
        for k in range(len(node.members) - 1, -1, -1):
            x = _plain(t, node.members[k].node)
            if buttons and x in DEFAULT_BUTTONS:
                continue                      # cmux's own defaults stay in a list the user kept
            if x is not _MISSING and _in_arr(frag_arr, x) and not _in_arr(orig, x):
                t = _remove(t, node, k)
                node = _node_at(t, path)
        return t

    def um(t, path, frag, orig):
        """orig: the original's value at this path, or _MISSING."""
        for key, fv in frag.items():
            node = _node_at(t, path)
            m = _get(node, key)
            if m is None:
                continue
            cur = _plain(t, m.node)
            if cur is _MISSING:
                continue
            has_orig = isinstance(orig, dict) and key in orig
            ov = orig[key] if has_orig else _MISSING
            if isinstance(cur, dict) and isinstance(fv, dict) and has_orig:
                t = um(t, path + [key], fv, ov)
            elif isinstance(cur, list) and isinstance(fv, list) and has_orig:
                t = um_arr(t, path + [key], fv, ov)
            elif has_orig:
                continue
            elif _jeq(cur, fv):
                t = _remove(t, node, node.members.index(m))
            elif isinstance(cur, dict) and isinstance(fv, dict):
                t = um(t, path + [key], fv, _MISSING)
                node = _node_at(t, path)
                m = _get(node, key)
                if m is not None and not m.node.members:
                    t = _remove(t, node, node.members.index(m))
            elif isinstance(cur, list) and isinstance(fv, list):
                t = um_arr(t, path + [key], fv, _MISSING)
                node = _node_at(t, path)
                m = _get(node, key)
                if m is not None and not m.node.members:
                    t = _remove(t, node, node.members.index(m))
        return t

    text = um(text, [], fragment_obj, original_obj if original_obj is not None else _MISSING)
    _check_result(text, "the removal")
    return text


# ------------------------------------------------------------------ command line

EXIT_OK, EXIT_USAGE, EXIT_INVALID, EXIT_VOCAB = 0, 2, 3, 4

_USAGE = ("usage: jsonc.py splice <dest> <fragment> | unsplice <dest> <fragment> [<original>]"
          " | validate <file> | strip <file>\n")


def _err(msg):
    sys.stderr.write("jsonc: %s\n" % msg)


def _read(path):
    """File text exactly as stored (no newline translation); None when the file is absent."""
    try:
        with open(path, "rb") as f:
            raw = f.read()
    except FileNotFoundError:
        return None
    return raw.decode("utf-8")


def _load_object(text):
    return json.loads(strip_jsonc(text))


def _emit(text):
    out = getattr(sys.stdout, "buffer", None)
    data = text.encode("utf-8")
    if out is not None:
        out.write(data)
        out.flush()
    else:
        sys.stdout.write(text)


def _read_or_exit(path, role):
    """(text, None) or (None, exit code): IO errors are 2, bytes that are not UTF-8 are 3."""
    try:
        return _read(path), None
    except UnicodeDecodeError:
        _err("%s is not valid UTF-8" % role)
        return None, EXIT_INVALID
    except OSError as e:
        _err("cannot read the %s (%s)" % (role, e.__class__.__name__))
        return None, EXIT_USAGE


def _fragment_or_exit(path):
    """(text, obj, None) or (None, None, exit code)."""
    text, rc = _read_or_exit(path, "fragment")
    if rc is not None:
        return None, None, rc
    if text is None:
        _err("the fragment file does not exist")
        return None, None, EXIT_USAGE
    why = check(text)
    if why:
        _err("the fragment is not valid (%s)" % why)
        return None, None, EXIT_INVALID
    obj = _load_object(text)
    bad = allowed_keys(obj)
    if bad:
        _err("fragment keys outside the allowed vocabulary: %s" % ", ".join(bad))
        return None, None, EXIT_VOCAB
    return text, obj, None


def main(argv):
    if len(argv) < 2:
        sys.stderr.write(_USAGE)
        return EXIT_USAGE
    cmd, args = argv[1], argv[2:]
    if cmd == "validate" and len(args) == 1:
        text, rc = _read_or_exit(args[0], "file")
        if rc is not None:
            return rc
        if text is None:
            _err("the file does not exist")
            return EXIT_USAGE
        why = check(text)
        if why:
            _err("the file is not valid (%s)" % why)
            return EXIT_INVALID
        return EXIT_OK
    if cmd == "strip" and len(args) == 1:
        text, rc = _read_or_exit(args[0], "file")
        if rc is not None:
            return rc
        if text is None:
            _err("the file does not exist")
            return EXIT_USAGE
        why = check(text)
        if why:
            _err("the file is not valid (%s)" % why)
            return EXIT_INVALID
        _emit(json.dumps(_load_object(text), ensure_ascii=False) + "\n")
        return EXIT_OK
    if cmd == "splice" and len(args) == 2:
        ftext, fobj, rc = _fragment_or_exit(args[1])
        if rc is not None:
            return rc
        dest, rc = _read_or_exit(args[0], "destination")
        if rc is not None:
            return rc
        if dest is None or dest.strip() == "":
            _emit(ftext)
            return EXIT_OK
        try:
            result = splice_fragment(dest, fobj)
        except SpliceError as e:
            _err(str(e))
            return EXIT_INVALID
        _emit(result)
        return EXIT_OK
    if cmd == "unsplice" and len(args) in (2, 3):
        ftext, fobj, rc = _fragment_or_exit(args[1])
        if rc is not None:
            return rc
        dest, rc = _read_or_exit(args[0], "destination")
        if rc is not None:
            return rc
        if dest is None:
            _err("the destination file does not exist")
            return EXIT_USAGE
        orig_obj = None
        if len(args) == 3:
            orig, rc = _read_or_exit(args[2], "original")
            if rc is not None:
                return rc
            if orig is not None and orig.strip() != "":
                why = check(orig)
                if why:
                    _err("the original is not valid (%s)" % why)
                    return EXIT_INVALID
                orig_obj = _load_object(orig)
        try:
            result = unsplice_fragment(dest, fobj, orig_obj)
        except SpliceError as e:
            _err(str(e))
            return EXIT_INVALID
        _emit(result)
        return EXIT_OK
    sys.stderr.write(_USAGE)
    return EXIT_USAGE


if __name__ == "__main__":
    sys.exit(main(sys.argv))
