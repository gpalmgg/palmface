#!/bin/bash
# shellcheck disable=SC2015,SC2016  # the bash -c bodies are single-quoted on purpose; pass and fail only print
# owner-strings.sh: the plan-owned check that no owner-project string reached the publishable tree.
#
# Usage: tests/owner-strings.sh [<ref>]
#   (no ref)  scan the working tree: tracked and untracked-not-ignored files, minus docs/plans/ and
#             REVIEW.md (the cut the public build makes)
#   <ref>     scan the tree of <ref> (for example refs/candidates/v0.3.0) with the same cut
#
# First it runs its own checks (strings planted in temp trees are found, allowed names are not) and
# prints "owner-strings: N passed, M failed". Then it scans and prints "owner-strings: N hits" as its
# last line. A hit in a file is named by path:line only, never by the matched text; a hit in a file
# name is named by that path (path:-), as it is. Exit 1 on any hit or any
# failed check, 2 on a usage error.
#
# What it looks for, in file contents and in file paths: the source project's name (three spellings),
# the chain queue's old name, the owner's reverse-DNS prefix, a quality-check item label, the user's
# local-state folder, and any home path other than the invented example one. Allowed: claude-pick (a shipped
# component), AGENT_ROW_* (cmux's own variables), and README.md's credit line: the README lines the
# local allow file names by exact text (file:README.md:<text>), or the README's last line when that
# file is absent. The patterns are built from pieces so this file never matches itself, and this file
# is left out of every scan.
#
# Takes no lock of its own; the caller wraps it in the machine-wide heavy lock once.
set -u
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
export LC_ALL=C
HERE=$(cd "$(dirname "$0")" && pwd -P)
KIT=$(cd "$HERE/.." && pwd -P)
SELF=tests/owner-strings.sh

# The patterns, from pieces (see the header).
P_SRC="agen""t[-_]termi""nal"
P_QUEUE="chai""nq"
P_DNS="com\\.gu""staf""pa""lm"
P_QC="Q""C item"
P_STATE="\\.lo""cal/state"
RE_I="$P_SRC|$P_QUEUE|$P_DNS|$P_QC|$P_STATE"   # matched case-insensitively
RE_HOME="/Use""rs/[a-z]"                          # matched case-insensitively, like the plan's own git grep
INVENTED="/Use""rs/example"

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; }

usage() { sed -n '4,8p' "$0" | sed 's/^# \{0,1\}//'; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/owner-strings.XXXXXX") || { echo "owner-strings: mktemp failed" >&2; exit 2; }
trap 'rm -rf "$TMP"' EXIT

# exempt_lines <root> <allowfile|"">: print the README.md line numbers that are the credit line.
exempt_lines() {
  local root=$1 allow=$2 readme="$1/README.md" texts n
  [ -f "$readme" ] || return 0
  texts=""
  if [ -n "$allow" ] && [ -f "$allow" ]; then
    texts=$(sed -n 's/^file:README\.md://p' "$allow")
  fi
  if [ -n "$texts" ]; then
    printf '%s\n' "$texts" > "$TMP/exempt.txt"
    grep -n -x -F -f "$TMP/exempt.txt" "$readme" | cut -d: -f1
  else
    n=$(wc -l < "$readme" | tr -d ' ')
    [ "$n" -gt 0 ] && echo "$n"
  fi
  return 0
}

# scan <root> <listfile> <allowfile|"">: print one path:line per hit (path:- for a hit in a path name).
scan() {
  local root=$1 list=$2 allow=$3 ex path lno text rest
  ex=" $(exempt_lines "$root" "$allow" | tr '\n' ' ') "
  # file paths
  grep -i -E "$RE_I" "$list" | sed 's/$/:-/'
  # contents: regular files only (a symlink's target is the leak scan's job)
  (
    cd "$root" || exit 0
    tr '\n' '\0' < "$list" | xargs -0 -n 200 /bin/bash -c '
      for f in "$@"; do [ -f "$f" ] && [ ! -L "$f" ] && printf "%s\0" "$f"; done' _ |
      xargs -0 grep -H -n -I -i -E "$RE_I" -- 2>/dev/null
    tr '\n' '\0' < "$list" | xargs -0 -n 200 /bin/bash -c '
      for f in "$@"; do [ -f "$f" ] && [ ! -L "$f" ] && printf "%s\0" "$f"; done' _ |
      xargs -0 grep -H -n -I -i -E "$RE_HOME" -- 2>/dev/null |
      while IFS= read -r line; do
        rest=${line#*:}; text=${rest#*:}
        printf '%s\n' "$text" | sed -E "s#$INVENTED([^A-Za-z0-9_]|\$)#\\1#g" | grep -q -i -E "$RE_HOME" && printf '%s\n' "$line"
      done
  ) | while IFS= read -r line; do
    path=${line%%:*}; rest=${line#*:}; lno=${rest%%:*}
    if [ "$path" = README.md ]; then
      case "$ex" in *" $lno "*) continue ;; esac
    fi
    printf '%s:%s\n' "$path" "$lno"
  done | sort -u
}

# publishable list of the working tree (or a ref's tree extracted into $2), minus this file
list_tree() { # <root> <out>
  (cd "$1" && git ls-files -co --exclude-standard) | grep -v -E '^(docs/plans/|REVIEW\.md$)' |
    grep -v -x -F "$SELF" > "$2" || true
}
list_dir() { # <root> <out>: every file under a plain directory
  (cd "$1" && find . -type f -o -type l) | sed 's#^\./##' | grep -v -E '^(docs/plans/|REVIEW\.md$|\.git/)' |
    grep -v -x -F "$SELF" | sort > "$2" || true
}

# ---------------------------------------------------------------- its own checks
self_checks() {
  local d="$TMP/plant" out n
  mkdir -p "$d/sub" "$d/docs/plans"
  {
    printf 'one %s two\n' "agen""t-terminal"
    printf 'x %s\n' "AGEN""T_TERMINAL"
    printf 'y %s\n' "agen""t_terminal"
    printf 'the %s list\n' "chai""nq"
    printf 'label com.%s.rows\n' "gu""staf""pa""lm"
    printf 'a %s here\n' "Q""C item"
    printf 'path ~/.%s/x\n' "lo""cal/state"
    printf 'home /%s/somebody/x\n' "Use""rs"
    printf 'upper /%s/Somebody/x\n' "Use""rs"
    printf 'near /%s/examplefoo/x\n' "Use""rs"
  } > "$d/sub/planted.txt"
  {
    echo "claude-pick is fine"
    echo "AGENT_ROW_NAME is fine"
    printf 'fixture /%s/example/Projects\n' "Use""rs"
  } > "$d/allowed.txt"
  printf 'home /%s/somebody\n' "Use""rs" > "$d/docs/plans/hidden.md"
  mkdir -p "$d/$(printf 'agen''t-terminal')"
  echo ok > "$d/$(printf 'agen''t-terminal')/f.txt"
  {
    printf 'first /%s/somebody\n' "Use""rs"
    echo middle
    printf 'credit /%s/somebody\n' "Use""rs"
  } > "$d/README.md"
  list_dir "$d" "$TMP/l1"
  out=$(scan "$d" "$TMP/l1" "")
  n=$(printf '%s\n' "$out" | grep -c ':')
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if printf '%s\n' "$out" | grep -q -x "sub/planted.txt:$i"; then pass "planted string $i is found (sub/planted.txt:$i)"
    else fail "planted string $i is found (sub/planted.txt:$i)"; fi
  done
  if printf '%s\n' "$out" | grep -q "^allowed.txt:"; then fail "claude-pick, AGENT_ROW_* and the invented home are allowed"
  else pass "claude-pick, AGENT_ROW_* and the invented home are allowed"; fi
  if printf '%s\n' "$out" | grep -q "^docs/plans/"; then fail "docs/plans/ is not scanned"
  else pass "docs/plans/ is not scanned"; fi
  if printf '%s\n' "$out" | grep -q -x "$(printf 'agen''t-terminal')/f.txt:-"; then pass "a file path holding a string is found"
  else fail "a file path holding a string is found"; fi
  if printf '%s\n' "$out" | grep -q -x "README.md:1" && ! printf '%s\n' "$out" | grep -q -x "README.md:3"; then
    pass "README.md's last line is exempt when there is no local allow file, its other lines are not"
  else fail "README.md's last line is exempt when there is no local allow file, its other lines are not"; fi
  printf 'file:README.md:first /%s/somebody\n' "Use""rs" > "$TMP/allow.txt"
  out2=$(scan "$d" "$TMP/l1" "$TMP/allow.txt")
  if ! printf '%s\n' "$out2" | grep -q -x "README.md:1" && printf '%s\n' "$out2" | grep -q -x "README.md:3"; then
    pass "with a local allow file only its exact README line is exempt"
  else fail "with a local allow file only its exact README line is exempt"; fi
  # a path hit names the path itself (path:-); every content hit must be path:line with no text after it
  if printf '%s\n' "$out" | grep -v -E '^[^:]+:(-|[0-9]+)$' | grep -q .; then fail "hits name path:line only, never the matched text"
  else pass "hits name path:line only, never the matched text"; fi
  [ "$n" -eq 12 ] && pass "the planted tree gives exactly 12 hits" || fail "the planted tree gives exactly 12 hits (got $n)"
  # the ref form: a temp repo with one planted commit
  local r="$TMP/repo"
  mkdir -p "$r" && git -C "$r" init -q &&
    printf 'x %s\n' "chai""nq" > "$r/a.txt" && echo clean > "$r/b.txt" &&
    git -C "$r" add a.txt b.txt && git -C "$r" -c user.name=t -c user.email=t@example.com commit -q -m t
  rm -rf "$TMP/rx" && mkdir -p "$TMP/rx" && git -C "$r" archive HEAD | tar -x -C "$TMP/rx"
  list_dir "$TMP/rx" "$TMP/l2"
  out=$(scan "$TMP/rx" "$TMP/l2" "")
  [ "$out" = "a.txt:1" ] && pass "a ref's tree is scanned (git archive)" || fail "a ref's tree is scanned (git archive)"
  # the whole script, run on the planted repo's ref, exits 1
  if (cd "$r" && OWNER_STRINGS_NO_SELF=1 OWNER_STRINGS_ROOT="$r" /bin/bash "$KIT/$SELF" HEAD > "$TMP/run.out" 2>&1); then
    fail "the script exits 1 on a hit"
  else
    tail -n 1 "$TMP/run.out" | grep -q -x 'owner-strings: 1 hits' && pass "the script exits 1 on a hit and says 1 hits" ||
      fail "the script exits 1 on a hit and says 1 hits"
  fi
}

REF=""
for arg in "$@"; do
  case "$arg" in
    -h | --help) usage; exit 0 ;;
    -*) printf 'owner-strings: unknown option: %s\n' "$arg" >&2; exit 2 ;;
    *) [ -z "$REF" ] || { echo "owner-strings: one ref at most" >&2; exit 2; }; REF=$arg ;;
  esac
done

if [ -z "${OWNER_STRINGS_NO_SELF:-}" ]; then
  self_checks
  printf 'owner-strings: %s passed, %s failed\n' "$PASS" "$FAIL"
fi

ROOT=${OWNER_STRINGS_ROOT:-$(git -C "$KIT" rev-parse --show-toplevel 2>/dev/null)} || { echo "owner-strings: not in a git repo" >&2; exit 2; }
[ -n "$ROOT" ] || { echo "owner-strings: not in a git repo" >&2; exit 2; }
ALLOW="$ROOT/scripts/leak-allow.local.txt"
if [ -n "$REF" ]; then
  git -C "$ROOT" rev-parse -q --verify "$REF^{tree}" > /dev/null || { echo "owner-strings: no such ref: $REF" >&2; exit 2; }
  mkdir -p "$TMP/ref" && git -C "$ROOT" archive "$REF" | tar -x -C "$TMP/ref"
  list_dir "$TMP/ref" "$TMP/list"
  HITS=$(scan "$TMP/ref" "$TMP/list" "$ALLOW")
else
  list_tree "$ROOT" "$TMP/list"
  HITS=$(scan "$ROOT" "$TMP/list" "$ALLOW")
fi
N=0
if [ -n "$HITS" ]; then
  printf '%s\n' "$HITS" | sed 's/^/  hit   /'
  N=$(printf '%s\n' "$HITS" | wc -l | tr -d ' ')
fi
printf 'owner-strings: %s hits\n' "$N"
[ "$N" -eq 0 ] && [ "$FAIL" -eq 0 ]
