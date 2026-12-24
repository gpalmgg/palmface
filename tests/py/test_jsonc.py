"""Unit tests for tools/jsonc.py (cmux.json text splice): ported whole from the source project.

Pure text functions: these tests write no files. The fixtures under tests/fixtures/cmux/ are
synthetic (every value invented).
"""
import difflib
import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
TOOLS = os.path.join(REPO, "tools")
if TOOLS not in sys.path:
    sys.path.insert(0, TOOLS)

import jsonc  # noqa: E402

FIXTURES = os.path.join(HERE, "fixtures", "cmux")
INSTALL = "/tmp/agent-row-test-home/.config/palmface/cmux"
MARKER = "\U0001F9EA synthetic"
SECRET = "synthetic-secret-42"

# fixture -> containers splice has to create
VALID = {
    "full.json": [],
    "no-trailing-commas.json": [],
    "no-actions.json": [jsonc.C_ACTIONS],
    "empty-actions.json": [],
    "no-ui.json": [jsonc.C_UI, jsonc.C_BAR, jsonc.C_BUTTONS],
    "ui-no-bar.json": [jsonc.C_BAR, jsonc.C_BUTTONS],
    "bar-no-buttons.json": [jsonc.C_BUTTONS],
    "empty.json": [jsonc.C_ACTIONS, jsonc.C_UI, jsonc.C_BAR, jsonc.C_BUTTONS],
    "crlf.json": [jsonc.C_UI, jsonc.C_BAR, jsonc.C_BUTTONS],
    "slashes-in-string.json": [],
    "tabs.json": [jsonc.C_ACTIONS],
    "inline.json": [],
}


def read(name):
    with open(os.path.join(FIXTURES, name), newline="", encoding="utf-8") as f:
        text = f.read()
    if name == "crlf.json":
        # stored LF-only (a CR scan and .gitattributes eol=lf would otherwise rewrite it)
        text = text.replace("\n", "\r\n")
    return text


def parse(text):
    return json.loads(jsonc.strip_jsonc(text))


def lines(text):
    return text.splitlines(True)


def plain(v):
    """OrderedDicts to plain JSON data, for comparisons."""
    return json.loads(json.dumps(v))


def opcodes(old, new):
    sm = difflib.SequenceMatcher(None, lines(old), lines(new), autojunk=False)
    return sm.get_opcodes()


def bar_buttons(obj):
    return obj["ui"]["surfaceTabBar"]["buttons"]


class SpliceTestBase(unittest.TestCase):
    def setUp(self):
        self.entries = jsonc.entries_for(INSTALL)


class TestEntries(SpliceTestBase):
    def test_entries_have_our_ids_and_absolute_path(self):
        self.assertEqual(tuple(self.entries), jsonc.ACTION_IDS)
        for action in self.entries.values():
            self.assertNotIn("~", action["command"])
            self.assertIn(INSTALL + "/bin/agent-row", action["command"])

    def test_relative_install_dir_is_refused(self):
        with self.assertRaises(ValueError):
            jsonc.entries_for("relative/dir")
        with self.assertRaises(ValueError):
            jsonc.entries_for("~/x")


class TestAC161Full(SpliceTestBase):
    COMMENTS = ["// synthetic cmux settings, every value invented",
                "/* block comment at the top\n   of the file */",
                "// line comment inside the root",
                "// comment after a value",
                "/* block comment between members */",
                "// comment before the unrelated action",
                "// comment after the closing brace",
                "/* final block comment */"]

    def setUp(self):
        SpliceTestBase.setUp(self)
        self.old = read("full.json")
        self.res = jsonc.splice(self.old, self.entries)

    def test_diff_has_only_added_lines(self):
        ops = opcodes(self.old, self.res.text)
        bad = [op for op in ops if op[0] not in ("equal", "insert")]
        self.assertEqual(bad, [])
        self.assertTrue(any(op[0] == "insert" for op in ops))
        # the same through ndiff: no removed line
        removed = [d for d in difflib.ndiff(lines(self.old), lines(self.res.text)) if d.startswith("- ")]
        self.assertEqual(removed, [])

    def test_all_three_entries_present_with_exact_dicts(self):
        obj = parse(self.res.text)
        expected = {"synthetic-hello": {"type": "command", "title": "Hello", "command": "echo hi"}}
        expected.update(plain(self.entries))
        self.assertEqual(obj["actions"], expected)
        self.assertEqual(bar_buttons(obj), ["cmux.newTerminal", "cmux.splitRight", jsonc.BUTTON_ID])

    def test_every_comment_survives(self):
        for c in self.COMMENTS:
            n = self.old.count(c)
            self.assertGreaterEqual(n, 1, c)
            self.assertEqual(self.res.text.count(c), n, c)

    def test_valid_and_nothing_created(self):
        self.assertTrue(jsonc.validate(self.res.text))
        self.assertIsNone(jsonc.check(self.res.text))
        self.assertEqual(self.res.created, [])
        self.assertEqual(len(self.res.changes), 3)
        self.assertEqual(self.res.kept, [])

    def test_other_keys_unchanged(self):
        old, new = parse(self.old), parse(self.res.text)
        for k in ("appearance", "sidebar", "terminal"):
            self.assertEqual(new[k], old[k])


class TestNoTrailingCommas(SpliceTestBase):
    def test_changed_original_lines_change_only_by_one_comma(self):
        old = read("no-trailing-commas.json")
        res = jsonc.splice(old, self.entries)
        old_lines, new_lines = lines(old), lines(res.text)
        sm = difflib.SequenceMatcher(None, old_lines, new_lines, autojunk=False)
        changed = []
        for tag, i1, i2, j1, j2 in sm.get_opcodes():
            if tag == "equal" or tag == "insert":
                continue
            self.assertEqual(tag, "replace")
            for i in range(i1, i2):
                changed.append(old_lines[i])
                o = old_lines[i]
                hit = False
                for n in new_lines[j1:j2]:
                    if len(n) != len(o) + 1:
                        continue
                    for p in range(len(n)):
                        if n[p] == "," and n[:p] + n[p + 1:] == o:
                            hit = True
                            if "//" in o:
                                self.assertLess(p, o.index("//"))
                    if hit:
                        break
                self.assertTrue(hit, repr(o))
        # one line for the end of `actions`, one for the end of the buttons list
        self.assertEqual(len(changed), 2, changed)
        self.assertTrue(any("// end of the unrelated action" in l for l in changed))
        self.assertTrue(any("// last button comment" in l for l in changed))
        self.assertTrue(jsonc.validate(res.text))
        self.assertIn("// last button comment", res.text)


class TestAC162(SpliceTestBase):
    def test_created_containers_match(self):
        for name, want in sorted(VALID.items()):
            with self.subTest(fixture=name):
                self.assertEqual(jsonc.splice(read(name), self.entries).created, want)

    def test_result_validates_and_holds_our_entries(self):
        for name in sorted(VALID):
            with self.subTest(fixture=name):
                text = read(name)
                res = jsonc.splice(text, self.entries)
                self.assertTrue(jsonc.validate(res.text))
                self.assertEqual(len(res.changes), 3)
                obj = parse(res.text)
                for k, v in plain(self.entries).items():
                    self.assertEqual(obj["actions"][k], v)
                self.assertEqual(bar_buttons(obj).count(jsonc.BUTTON_ID), 1)
                self.assertEqual(bar_buttons(obj)[-1], jsonc.BUTTON_ID)

    def test_idempotent(self):
        for name in sorted(VALID):
            with self.subTest(fixture=name):
                first = jsonc.splice(read(name), self.entries)
                second = jsonc.splice(first.text, self.entries)
                self.assertEqual(second.text, first.text)
                self.assertEqual(second.changes, [])
                self.assertEqual(len(second.kept), 3)
                self.assertEqual(second.created, [])

    def test_created_buttons_start_with_defaults(self):
        for name, want in sorted(VALID.items()):
            if jsonc.C_BUTTONS not in want:
                continue
            with self.subTest(fixture=name):
                obj = parse(jsonc.splice(read(name), self.entries).text)
                self.assertEqual(bar_buttons(obj), list(jsonc.DEFAULT_BUTTONS) + [jsonc.BUTTON_ID])

    def test_existing_buttons_are_not_reordered(self):
        obj = parse(jsonc.splice(read("full.json"), self.entries).text)
        self.assertEqual(bar_buttons(obj)[:2], ["cmux.newTerminal", "cmux.splitRight"])
        obj = parse(jsonc.splice(read("no-actions.json"), self.entries).text)
        self.assertEqual(bar_buttons(obj), ["cmux.newTerminal", "cmux.splitDown", jsonc.BUTTON_ID])

    def test_created_actions_hold_exactly_our_two(self):
        for name, want in sorted(VALID.items()):
            if jsonc.C_ACTIONS not in want:
                continue
            with self.subTest(fixture=name):
                obj = parse(jsonc.splice(read(name), self.entries).text)
                self.assertEqual(obj["actions"], plain(self.entries))

    def test_existing_actions_are_kept(self):
        obj = parse(jsonc.splice(read("no-ui.json"), self.entries).text)
        self.assertEqual(obj["actions"]["synthetic-hello"], {"type": "command", "command": "echo hi"})
        self.assertEqual(sorted(obj["actions"]), sorted(["synthetic-hello"] + list(jsonc.ACTION_IDS)))
        obj = parse(jsonc.splice(read("empty-actions.json"), self.entries).text)
        self.assertEqual(obj["actions"], plain(self.entries))

    def test_unrelated_keys_are_unchanged(self):
        for name in sorted(VALID):
            with self.subTest(fixture=name):
                text = read(name)
                old, new = parse(text), parse(jsonc.splice(text, self.entries).text)
                for k in old:
                    if k in ("actions", "ui"):
                        continue
                    self.assertEqual(new[k], old[k])
                for k, v in old.get("actions", {}).items():
                    self.assertEqual(new["actions"][k], v)

    def test_crlf_has_no_bare_lf(self):
        text = read("crlf.json")
        self.assertIn("\r\n", text)
        res = jsonc.splice(text, self.entries)
        self.assertNotIn("\n", res.text.replace("\r\n", ""))
        self.assertNotIn("\r", res.text.replace("\r\n", ""))
        # every new line is CRLF too: as many CRLF as lines
        self.assertEqual(res.text.count("\r\n"), res.text.count("\n"))
        self.assertTrue(res.text.endswith("\r\n"))
        self.assertTrue(jsonc.validate(res.text))

    def test_no_cr_added_to_lf_files(self):
        for name in sorted(VALID):
            text = read(name)
            if "\r" in text:
                continue
            with self.subTest(fixture=name):
                self.assertNotIn("\r", jsonc.splice(text, self.entries).text)

    def test_trailing_newline_kept_or_not_added(self):
        for name in sorted(VALID):
            with self.subTest(fixture=name):
                text = read(name)
                res = jsonc.splice(text, self.entries).text
                self.assertEqual(res.endswith("\n"), text.endswith("\n"))
        self.assertFalse(read("inline.json").endswith("\n"))
        self.assertTrue(read("empty.json").endswith("\n"))

    def test_slashes_in_strings_unchanged(self):
        text = read("slashes-in-string.json")
        res = jsonc.splice(text, self.entries).text
        old, new = parse(text), parse(res)
        self.assertEqual(old["links"]["home"], "https://example.invalid/a//b")
        self.assertEqual(new["links"], old["links"])
        self.assertEqual(new["actions"]["synthetic-echo"], old["actions"]["synthetic-echo"])
        self.assertEqual(new["actions"]["synthetic-echo"]["command"], 'echo "/* not a comment */"')
        for lit in ('"home": "https://example.invalid/a//b",',
                    '"note": "/* not a comment */",',
                    '"command": "echo \\"/* not a comment */\\""'):
            self.assertIn(lit, res)

    def test_tabs_indent_is_used(self):
        res = jsonc.splice(read("tabs.json"), self.entries).text
        for l in lines(res):
            self.assertFalse(l.startswith(" "), repr(l))
        self.assertIn('\t"actions": {\n\t\t"agent-row-sleep":', res)

    def test_inline_stays_on_one_line(self):
        text = read("inline.json")
        res = jsonc.splice(text, self.entries).text
        self.assertNotIn("\n", res)
        self.assertTrue(jsonc.validate(res))
        self.assertEqual(parse(res)["actions"]["synthetic-x"], {"type": "command", "command": "true"})

    def test_empty_object(self):
        res = jsonc.splice("{}\n", self.entries)
        self.assertEqual(res.created, [jsonc.C_ACTIONS, jsonc.C_UI, jsonc.C_BAR, jsonc.C_BUTTONS])
        self.assertTrue(res.text.endswith("\n"))
        self.assertEqual(sorted(parse(res.text)), ["actions", "ui"])

    def test_button_given_as_object_counts_as_present(self):
        text = ('{"actions": {}, "ui": {"surfaceTabBar": {"buttons": '
                '[{"action": "agent-row-sleep"}]}}}')
        res = jsonc.splice(text, self.entries)
        self.assertEqual(len(res.kept), 1)
        self.assertEqual(len(parse(res.text)["ui"]["surfaceTabBar"]["buttons"]), 1)


class TestAC163(SpliceTestBase):
    def test_unsplice_restores_every_fixture_byte_for_byte(self):
        for name in sorted(VALID):
            with self.subTest(fixture=name):
                text = read(name)
                res = jsonc.splice(text, self.entries)
                back = jsonc.unsplice(res.text, res.created)
                self.assertEqual(back.text, text)
                self.assertEqual(sorted(back.created), sorted(res.created))
                self.assertEqual(len(back.changes), 3)

    def test_unsplice_without_created_keeps_the_containers(self):
        for name, want in sorted(VALID.items()):
            if not want:
                continue
            with self.subTest(fixture=name):
                res = jsonc.splice(read(name), self.entries)
                back = jsonc.unsplice(res.text, ())
                self.assertTrue(jsonc.validate(back.text))
                self.assertEqual(jsonc.count_ours(back.text), {"actions": 0, "button": 0})
                self.assertEqual(back.created, [])
                obj = parse(back.text)
                if jsonc.C_ACTIONS in want:
                    self.assertEqual(obj["actions"], {})
                if jsonc.C_BUTTONS in want:
                    self.assertEqual(bar_buttons(obj), list(jsonc.DEFAULT_BUTTONS))

    def test_unsplice_of_original_is_a_no_op(self):
        for name in sorted(VALID):
            with self.subTest(fixture=name):
                text = read(name)
                back = jsonc.unsplice(text, ())
                self.assertEqual(back.text, text)
                self.assertEqual(back.changes, [])

    def test_created_container_with_other_content_is_kept(self):
        res = jsonc.splice(read("no-actions.json"), self.entries)
        edited = res.text.replace('"agent-row-sleep-many"', '"synthetic-other": {"type": "command", "command": "true"},\n    "agent-row-sleep-many"', 1)
        self.assertNotEqual(edited, res.text)
        back = jsonc.unsplice(edited, res.created)
        self.assertEqual(back.created, [])
        self.assertEqual(list(parse(back.text)["actions"]), ["synthetic-other"])

    def test_later_hand_edits_survive(self):
        res = jsonc.splice(read("full.json"), self.entries)
        ls = lines(res.text)
        a = [i for i, l in enumerate(ls) if l.lstrip().startswith('"agent-row-sleep":')]
        b = [i for i, l in enumerate(ls) if l.strip() == '"agent-row-sleep",']
        self.assertEqual((len(a), len(b)), (1, 1))
        ls.insert(b[0], '        "synthetic.extraButton",\n')
        ls.insert(a[0], '    "synthetic-extra": {"type": "command", "command": "true"},\n')
        edited = "".join(ls)
        edited = edited.replace('  "terminal"', '  "synthetic-new": 1,\n  "terminal"', 1)
        self.assertIn('"synthetic-new": 1,', edited)
        back = jsonc.unsplice(edited, res.created)
        self.assertEqual(jsonc.count_ours(back.text), {"actions": 0, "button": 0})
        self.assertTrue(jsonc.validate(back.text))
        for needle in ('"synthetic-extra": {"type": "command", "command": "true"},',
                       '"synthetic.extraButton",', '"synthetic-new": 1,',
                       "// comment after the closing brace", "/* final block comment */"):
            self.assertIn(needle, back.text)
        obj = parse(back.text)
        self.assertEqual(sorted(obj["actions"]), ["synthetic-extra", "synthetic-hello"])
        self.assertEqual(bar_buttons(obj), ["cmux.newTerminal", "cmux.splitRight", "synthetic.extraButton"])
        self.assertEqual(obj["synthetic-new"], 1)

    def test_unsplice_removes_a_duplicate_of_ours(self):
        res = jsonc.splice(read("no-trailing-commas.json"), self.entries)
        twice = res.text.replace('"cmux.splitRight",', '"cmux.splitRight",\n        "agent-row-sleep",', 1)
        back = jsonc.unsplice(twice, ())
        self.assertEqual(jsonc.count_ours(back.text), {"actions": 0, "button": 0})
        self.assertTrue(jsonc.validate(back.text))


class TestInvalidInput(SpliceTestBase):
    INVALID = ["legacy-buttons.json", "invalid-unclosed-comment.json", "invalid-control-char.json"]

    def test_splice_raises_and_input_is_untouched(self):
        for name in self.INVALID:
            with self.subTest(fixture=name):
                text = read(name)
                before = str(text)
                with self.assertRaises(jsonc.SpliceError):
                    jsonc.splice(text, self.entries)
                self.assertEqual(text, before)

    def test_validate_is_false_for_the_invalid_two(self):
        for name in ("invalid-unclosed-comment.json", "invalid-control-char.json"):
            with self.subTest(fixture=name):
                self.assertFalse(jsonc.validate(read(name)))
                self.assertIsNotNone(jsonc.check(read(name)))
                self.assertEqual(jsonc.count_ours(read(name)), {"actions": 0, "button": 0})

    def test_legacy_fixture_itself_is_valid_json(self):
        self.assertTrue(jsonc.validate(read("legacy-buttons.json")))

    def test_unsplice_raises_on_invalid_text(self):
        for name in ("invalid-unclosed-comment.json", "invalid-control-char.json"):
            with self.subTest(fixture=name):
                with self.assertRaises(jsonc.SpliceError):
                    jsonc.unsplice(read(name), ())

    def test_error_messages_carry_no_fixture_text(self):
        for name in self.INVALID:
            with self.subTest(fixture=name):
                text = read(name)
                self.assertIn(MARKER, text)
                self.assertIn(SECRET, text)
                with self.assertRaises(jsonc.SpliceError) as cm:
                    jsonc.splice(text, self.entries)
                msg = str(cm.exception)
                self.assertNotIn(MARKER, msg)
                self.assertNotIn("synthetic", msg)
                self.assertNotIn(SECRET, msg)
                self.assertNotIn("after-tab", msg)

    def test_other_bad_shapes_raise(self):
        for text in ("[]", "", '{"a": 1} extra', '{"actions": []}', '{"actions": {}, "actions": {}}',
                     '{"ui": {"surfaceTabBar": {"buttons": {}}}}'):
            with self.subTest(text=text):
                with self.assertRaises(jsonc.SpliceError):
                    jsonc.splice(text, self.entries)


class TestStripJsonc(unittest.TestCase):
    def test_slashes_inside_strings_are_kept(self):
        text = '{"a": "x//y /* z */ \\" //", "b": "https://example.invalid/a//b"}'
        self.assertEqual(jsonc.strip_jsonc(text), text)
        self.assertEqual(json.loads(jsonc.strip_jsonc(text))["b"], "https://example.invalid/a//b")

    def test_comments_are_dropped(self):
        text = '{"a": 1, // gone\n "b": /* gone */ 2}'
        self.assertEqual(json.loads(jsonc.strip_jsonc(text)), {"a": 1, "b": 2})
        self.assertNotIn("gone", jsonc.strip_jsonc(text))

    def test_trailing_commas_are_dropped(self):
        text = '{"a": [1, 2,], "b": {"c": 1,},}'
        self.assertEqual(json.loads(jsonc.strip_jsonc(text)), {"a": [1, 2], "b": {"c": 1}})

    def test_trailing_comma_with_a_comment_between(self):
        text = '{"a": [1, /* c */ ],\n "b": 2, // x\n /* y */ }'
        self.assertEqual(json.loads(jsonc.strip_jsonc(text)), {"a": [1], "b": 2})

    def test_comma_inside_a_string_before_a_bracket_stays(self):
        text = '{"a": ",}", "b": ",]",}'
        self.assertEqual(json.loads(jsonc.strip_jsonc(text)), {"a": ",}", "b": ",]"})

    def test_real_commas_stay(self):
        self.assertEqual(json.loads(jsonc.strip_jsonc("[1, 2, 3]")), [1, 2, 3])


class TestCountOurs(SpliceTestBase):
    def test_original_has_none_spliced_has_two_and_one(self):
        for name in sorted(VALID):
            with self.subTest(fixture=name):
                text = read(name)
                self.assertEqual(jsonc.count_ours(text), {"actions": 0, "button": 0})
                res = jsonc.splice(text, self.entries)
                self.assertEqual(jsonc.count_ours(res.text), {"actions": 2, "button": 1})


if __name__ == "__main__":
    unittest.main()
