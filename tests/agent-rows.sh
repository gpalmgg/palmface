#!/bin/bash
# shellcheck disable=SC1091,SC2016,SC2034  # lib.sh is sourced by path; KIT/check() are used by the helpers
# agent-rows.sh: run the python unit tests under tests/py (the cmux agent-row code and its
# helpers) with the macOS system python, and report them in the kit's line format:
#   "  ok    <test id>", "  FAIL  <test id>" (failures and errors), "  skip  <test id> (<reason>)".
# The only lines that count as passed are the tests that passed; the bookkeeping checks below
# add a FAIL line only when they fail, and print nothing when they hold:
#   - python exits 0 in both passes;
#   - the number of tests run (both passes) equals the sum of ported_tests in tests/py/PORTED.tsv
#     plus the sum of tests in tests/py/KIT.tsv (the kit's own modules, not ported);
#   - the tests that skipped are exactly the rows named skip:<test id> in PORTED.tsv;
#   - `git status` of tests/, tools/ and cmux/ (untracked and ignored files included) is the same after
#     the run as before it: no __pycache__, .pyc or marker file lands in the repo;
#   - every test the run reports is one ok, FAIL or skip line (nothing was lost in parsing).
# Python runs isolated (-I -B) in two passes, one unittest run each:
#   - pass 1 through sealed_cmux (tests/lib.sh): a clean environment with the stub dir first on
#     PATH, HOME a fresh fake home and TMPDIR a fresh temp dir, both removed on exit, and the real
#     cmux, launchctl, osascript and claude denied by sandbox-exec;
#   - pass 2 through with_stubs, outside the sandbox, for the modules in UNSEALED (test_hook,
#     test_namer, test_namer_kit, test_procs, test_sleep, test_card and test_sleep_kit): hook.py and procs.py read `ps` (the
#     sleep and card tests start a stub claude and the code under test reads `ps` through procs), and the setuid
#     /bin/ps cannot run under sandbox-exec ("Operation not permitted"); their fake `claude`
#     parent also needs `ps`.
#     test_namer.ResolveBinTests builds executables named claude in a temp dir, and the sandbox
#     denies exec (so also os.access X_OK) of any claude outside the stub dir. They still get the
#     clean env allow-list, the stub dir first on PATH and the fake home; the same exception
#     tests/chain-stubs.sh makes for ps.
# If the system python is not usable (the Command Line Tools are missing, so /usr/bin/python3 is
# only an installer stub), the suite prints a skip line and exits 0; the stub is never run.
#
# Usage: tests/agent-rows.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=tests/lib.sh
. "$HERE/lib.sh"
skip() { printf '  skip  %s\n' "$1"; }

if ! xcode-select -p > /dev/null 2>&1 || [ ! -x /usr/bin/python3 ]; then
  skip "agent-rows: the system python is not available (no Command Line Tools)"
  exit 0
fi

H=$(new_home)
T=$(mktemp -d "$TMP_ROOT/palmface-rows.XXXXXX") || die "mktemp failed"
OUT="$T/unittest.out"
TMPFOR="$T/tmp"
mkdir -p "$TMPFOR"
trap 'rm_home "$H"; rm -rf "$T"' EXIT

state() { # the work-tree state where python could write: tracked changes, untracked and ignored files
  git -C "$KIT" status --short --untracked-files=all --ignored -- tests tools cmux 2> /dev/null || true
}
is_git() { [ "$(git -C "$KIT" rev-parse --is-inside-work-tree 2> /dev/null)" = true ]; }

BEFORE=""
if is_git; then BEFORE=$(state); fi

cd "$KIT" || die "cannot enter $KIT"
make_stubs "$T/stubs"
STUB_LOG="$T/stub.log"
sealed_ready || true
# Sealed run: the stub dir first on PATH, the real cmux, launchctl, osascript and claude denied by
# process-exec; the cwd is the fake home, so the test tree is given by absolute path.
UNSEALED="test_hook test_namer test_namer_kit test_procs test_sleep test_card test_sleep_kit"
SEALED_MODS=""
OPEN_MODS=""
for f in "$HERE"/py/test_*.py; do
  m=$(basename "$f" .py)
  case " $UNSEALED " in
    *" $m "*) OPEN_MODS="$OPEN_MODS $m" ;;
    *) SEALED_MODS="$SEALED_MODS $m" ;;
  esac
done
RUNNER='import sys,unittest; sys.path.insert(0, sys.argv[1]); s=unittest.defaultTestLoader.loadTestsFromNames(sys.argv[2:]); r=unittest.TextTestRunner(verbosity=2).run(s); sys.exit(0 if r.wasSuccessful() else 1)'
RC=0
# shellcheck disable=SC2086  # the module lists are space-separated names
sealed_cmux "$H" TMPDIR="$TMPFOR" PYTHONDONTWRITEBYTECODE=1 LANG=en_US.UTF-8 \
  /usr/bin/python3 -I -B -c "$RUNNER" "$KIT/tests/py" $SEALED_MODS > "$OUT" 2>&1 || RC=$?
if [ -n "$OPEN_MODS" ]; then
  RC2=0
  # shellcheck disable=SC2086
  with_stubs "$H" TMPDIR="$TMPFOR" PYTHONDONTWRITEBYTECODE=1 LANG=en_US.UTF-8 \
    /usr/bin/python3 -I -B -c "$RUNNER" "$KIT/tests/py" $OPEN_MODS >> "$OUT" 2>&1 || RC2=$?
  [ "$RC" -ne 0 ] || RC=$RC2
fi

# unittest -v prints "test_x (mod.Class) ... ok" on one line, or, for a test with a docstring,
# "test_x (mod.Class)" and then "<first docstring line> ... ok" on the next.
RESULTS=$(awk '
  function emit(st, id) {
    if (st == "ok" || st == "expected failure") print "ok\t" id
    else if (st ~ /^skipped /) { r = st; sub(/^skipped /, "", r); gsub(/^.|.$/, "", r); print "skip\t" id "\t" r }
    else if (st == "FAIL" || st == "ERROR" || st == "unexpected success") print "fail\t" id
  }
  /^[A-Za-z_][A-Za-z0-9_]* \([A-Za-z0-9_.]+\)/ {
    name = $1; cls = $2; gsub(/[()]/, "", cls); id = cls "." name
    k = index($0, " ... ")
    if (k > 0) { emit(substr($0, k + 5), id); pending = "" } else pending = id
    next
  }
  pending != "" && / \.\.\. / {
    k = index($0, " ... "); emit(substr($0, k + 5), pending); pending = ""
  }
' "$OUT")

while IFS=$'\t' read -r kind id reason; do
  case "$kind" in
    ok) ok "$id" ;;
    fail) bad "$id" ;;
    skip) skip "$id ($reason)" ;;
  esac
done <<EOF2
$RESULTS
EOF2

RAN=$(sed -n 's/^Ran \([0-9][0-9]*\) tests\{0,1\} in .*/\1/p' "$OUT" | awk '{ n += $1; c++ } END { if (c > 0) print n }')
WANT_PORTED=$(awk -F'\t' 'NR > 1 && $0 !~ /^#/ && $1 !~ /^skip:/ { n += $3 } END { print n + 0 }' "$HERE/py/PORTED.tsv")
WANT_KIT=$(awk -F'\t' 'NR > 1 && $0 !~ /^#/ { n += $2 } END { print n + 0 }' "$HERE/py/KIT.tsv")
WANT=$((WANT_PORTED + WANT_KIT))
GOT_SKIPS=$(printf '%s\n' "$RESULTS" | awk -F'\t' '$1 == "skip" { print $2 }' | LC_ALL=C sort)
WANT_SKIPS=$(awk -F'\t' '$1 ~ /^skip:/ { sub(/^skip:/, "", $1); print $1 }' "$HERE/py/PORTED.tsv" | LC_ALL=C sort)

if [ "$RC" -ne 0 ]; then
  bad "python exited $RC" "$(tail -n 30 "$OUT")"
fi
if [ "${RAN:-none}" != "$WANT" ]; then
  bad "tests run (${RAN:-none}) differs from PORTED.tsv ported_tests ($WANT_PORTED) plus KIT.tsv tests ($WANT_KIT)"
fi
PARSED=$(printf '%s\n' "$RESULTS" | grep -c .)
if [ "${RAN:-none}" != "$PARSED" ]; then
  bad "tests run (${RAN:-none}) differs from the ok, FAIL and skip lines parsed ($PARSED)" "$(tail -n 30 "$OUT")"
fi
if [ "$GOT_SKIPS" != "$WANT_SKIPS" ]; then
  bad "skipped tests differ from the skip rows in PORTED.tsv" "ran skipped: ${GOT_SKIPS:-none}; listed: ${WANT_SKIPS:-none}"
fi
if is_git; then
  AFTER=$(state)
  if [ "$BEFORE" != "$AFTER" ]; then
    bad "the run changed the repo work tree" "$(snap_diff "$BEFORE" "$AFTER" | head -n 20)"
  fi
fi

summary agent-rows
