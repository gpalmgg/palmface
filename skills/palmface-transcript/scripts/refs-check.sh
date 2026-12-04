#!/bin/bash
# refs-check.sh: check that every item line of the agents' output files cites real transcript
# lines. An item is a line starting with "- "; its refs are the parenthesised groups in the
# text before the item's first double quote, e.g. (L3) or (L4-L6) or (L1, L10). Anything
# after the first quote (the verbatim quote) is never read. Other lines are ignored.
#   refs-check.sh LINES FILE...
# LINES is a lines file made by split-lines.sh; n is the number of its "L<digits> " lines.
# Problems print to stdout as "<file>:<line>: <problem>", then "refs: <k> problem(s)";
# otherwise "refs ok: <items> items, <refs> refs". Reads bytes only (LC_ALL=C, stock awk);
# file names never reach awk as operands. Writes nothing and uses no temp files.
# Exit codes: 0 all refs fine, 1 problems found, 2 usage error or unreadable file.
set -u

usage() {
  echo "usage:"
  echo "  refs-check.sh LINES FILE..."
  echo "  refs-check.sh -h | --help"
  echo "LINES is a lines file made by split-lines.sh; each FILE holds items like:"
  echo "  - Book the hall · owner: Priya · (L4-L6) · \"verbatim quote\""
  echo "Each ref must lie in 1..n (n = lines in LINES); a range must not run backwards."
  echo "Bounds only: the 10-line cap on a range is the agents' rule, not checked here."
  echo "exit: 0 ok, 1 problems found, 2 usage error"
}

die() { # exit code, message
  echo "refs-check: $2" >&2
  exit "$1"
}

# One file on stdin, name in F, line count in N. Prints problem lines, then one last line
# "@@ <items> <refs> <problems>" that the shell strips.
# shellcheck disable=SC2016  # awk program, no shell expansion wanted
AWK_REFS='
function isdigits(s) { return s ~ /^[0-9]+$/ }
function trim(s) { sub(/^ +/, "", s); sub(/ +$/, "", s); return s }
# 1 when s is a ref (L<a>, L<a>-L<b>, L<a>-<b>), else 0
function isref(s,   d, rest) {
  if (substr(s, 1, 1) != "L") return 0
  s = substr(s, 2); d = index(s, "-")
  if (d == 0) return isdigits(s)
  if (!isdigits(substr(s, 1, d - 1))) return 0
  rest = substr(s, d + 1)
  if (substr(rest, 1, 1) == "L") rest = substr(rest, 2)
  return isdigits(rest)
}
function problem(msg) { print ENVIRON["F"] ":" NR ": " msg; probs++ }
function checkref(r,   d, a, b, rest) {
  refs++
  d = index(r, "-")
  if (d == 0) {
    a = substr(r, 2) + 0
    if (a < 1 || a > n) problem(r " is out of range (1-" n ")")
    return
  }
  a = substr(r, 2, d - 2) + 0
  rest = substr(r, d + 1)
  if (substr(rest, 1, 1) == "L") rest = substr(rest, 2)
  b = rest + 0
  if (a < 1 || a > n || b < 1 || b > n) problem(r " is out of range (1-" n ")")
  else if (b < a) problem(r " is a backwards range")
}
BEGIN { n = ENVIRON["N"] + 0 }
{
  line = $0; sub(/\r$/, "", line)
  if (substr(line, 1, 2) != "- ") next
  items++
  q = index(line, "\"")
  if (q > 0) line = substr(line, 1, q - 1)
  groups = 0; pos = 1
  while (pos <= length(line)) {
    i = index(substr(line, pos), "(")
    if (i == 0) break
    i += pos - 1
    j = index(substr(line, i + 1), ")")
    if (j == 0) break
    content = substr(line, i + 1, j - 1)
    np = split(content, parts, ",")
    ok = (content != "")
    for (k = 1; ok && k <= np; k++) { parts[k] = trim(parts[k]); if (!isref(parts[k])) ok = 0 }
    if (ok) {
      groups++
      for (k = 1; k <= np; k++) checkref(parts[k])
      pos = i + j + 1
    } else pos = i + 1
  }
  if (groups == 0) problem("no L-ref")
}
END { print "@@ " items + 0 " " refs + 0 " " probs + 0 }
'

[ $# -eq 0 ] && { usage >&2; die 2 "need a lines file and at least one item file"; }
for a in "$@"; do
  case $a in
    -h | --help) usage; exit 0 ;;
    -*) die 2 "unknown option: $a" ;;
  esac
done
[ $# -ge 2 ] || die 2 "need a lines file and at least one item file"

LINES=$1
shift
for f in "$LINES" "$@"; do
  [ -f "$f" ] && [ -r "$f" ] || die 2 "cannot read: $f"
done

export LC_ALL=C
n=$(awk '/^L[0-9]+ / { c++ } END { print c + 0 }' < "$LINES") || die 2 "cannot read: $LINES"
[ "$n" -gt 0 ] || die 2 "no L-lines in $LINES"

items=0 refs=0 probs=0
for f in "$@"; do
  # shellcheck disable=SC2094  # F is only the display name; the file is read from stdin
  out=$(F="$f" N="$n" awk "$AWK_REFS" < "$f") || die 2 "cannot read: $f"
  last=${out##*$'\n'}
  case $out in
    *$'\n'*) printf '%s\n' "${out%$'\n'*}" ;;
  esac
  rest=${last#@@ } # "<items> <refs> <problems>"
  ci=${rest%% *} rest=${rest#* }
  cr=${rest%% *} cp=${rest#* }
  items=$((items + ci)) refs=$((refs + cr)) probs=$((probs + cp))
done

if [ "$probs" -gt 0 ]; then
  if [ "$probs" -eq 1 ]; then echo "refs: 1 problem"; else echo "refs: $probs problems"; fi
  exit 1
fi
echo "refs ok: $items items, $refs refs"
