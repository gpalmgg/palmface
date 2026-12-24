#!/bin/bash
# floors.sh: run the suites and check each one's pass count against its floor in tests/floors.tsv.
#
# Usage: tests/floors.sh [--list] [suite...]
#   (no suite)   run every suite in floors.tsv, one at a time
#   suite...     run only these (names as in floors.tsv, e.g. framework fresh-home)
#   --list       print the table and run nothing
#
# Each suite runs directly, one after the other, and prints "name: N passed, M failed" last.
# A suite passes its floor when it exits 0, reports 0 failed and N is at least the floor. A
# multi-pass suite (fresh-home) runs once per pass with that pass's flags, each pass held to the
# floor. Prints "floors: N suites at or above their floor" (exit 0), or one "FLOOR ..." line per
# miss (exit 1). Each ok line ends with the suite's seconds; the line before the last gives the whole run's.
#
# This script takes NO lock of its own, and no suite under tests/ takes one. The machine-wide
# heavy lock is not reentrant: a nested call waits for the caller's own lock until it times out.
# The caller wraps this script in the heavy lock exactly once.
#
# Floors only go up: the session that creates or grows a suite raises its row at its end. They are
# the counts of a Mac that runs every check: where a suite skips (no Command Line Tools, no
# sandbox-exec), its count drops below the floor and this script says so.
set -u
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
HERE=$(cd "$(dirname "$0")" && pwd -P)
TSV="$HERE/floors.tsv"
TAB=$(printf '\t')

usage() { sed -n '4,21p' "$0" | sed 's/^# \{0,1\}//'; }
die() { printf 'floors: %s\n' "$*" >&2; exit 2; }

[ -f "$TSV" ] || die "no $TSV"
rows() { grep -v -e '^#' -e '^[[:space:]]*$' "$TSV"; }

LIST=0
WANT=""
for arg in "$@"; do
  case "$arg" in
    --list) LIST=1 ;;
    -h | --help) usage; exit 0 ;;
    -*) printf 'floors: unknown option: %s\n\n' "$arg" >&2; usage >&2; exit 2 ;;
    *) WANT="$WANT $arg" ;;
  esac
done

if [ "$LIST" -eq 1 ]; then
  printf '%-20s %5s  %s\n' suite min per-pass
  rows | while IFS="$TAB" read -r name min passes; do
    printf '%-20s %5s  %s\n' "$name" "$min" "${passes:--}"
  done
  exit 0
fi

for w in $WANT; do
  rows | cut -f1 | grep -qxF -- "$w" || die "no suite '$w' in floors.tsv (see --list)"
done

OUT=$(mktemp "${TMPDIR:-/tmp}/floors.XXXXXX") || die "mktemp failed"
trap 'rm -f "$OUT"' EXIT
NSUITES=0
MISSES=0

run_pass() { # name, min, flags ("" for none): run the suite once and hold it to the floor
  local name=$1 min=$2 flags=$3 label line n m rc=0 t0=$SECONDS secs
  label=$name
  if [ -n "$flags" ]; then label="$name ($flags)"; fi
  # shellcheck disable=SC2086  # the flags are words on purpose
  /bin/bash "$HERE/$name.sh" $flags > "$OUT" 2>&1 || rc=$?
  secs=$((SECONDS - t0))
  line=$(grep -E '^[^:]+: [0-9]+ passed, [0-9]+ failed$' "$OUT" | tail -n 1)
  if [ -z "$line" ]; then
    printf 'FLOOR %s: no summary line (exit %s)\n' "$label" "$rc"
    tail -n 5 "$OUT" | sed 's/^/        /'
    MISSES=$((MISSES + 1)); return
  fi
  n=$(printf '%s\n' "$line" | sed -E 's/.*: ([0-9]+) passed, ([0-9]+) failed$/\1/')
  m=$(printf '%s\n' "$line" | sed -E 's/.*: ([0-9]+) passed, ([0-9]+) failed$/\2/')
  if [ "$m" -ne 0 ] || [ "$rc" -ne 0 ]; then
    printf 'FLOOR %s %s passed, %s failed (exit %s)\n' "$label" "$n" "$m" "$rc"
    grep -E '^  FAIL  ' "$OUT" | head -n 10
    MISSES=$((MISSES + 1))
  elif [ "$n" -lt "$min" ]; then
    printf 'FLOOR %s %s < %s\n' "$label" "$n" "$min"
    MISSES=$((MISSES + 1))
  else
    printf '  ok    %s: %s passed (floor %s) %ss\n' "$label" "$n" "$min" "$secs"
  fi
}

while IFS="$TAB" read -r name min passes <&3; do
  if [ -n "$WANT" ]; then
    case " $WANT " in *" $name "*) ;; *) continue ;; esac
  fi
  [ -f "$HERE/$name.sh" ] || { printf 'FLOOR %s: no tests/%s.sh\n' "$name" "$name"; MISSES=$((MISSES + 1)); continue; }
  NSUITES=$((NSUITES + 1))
  if [ -z "${passes:-}" ] || [ "$passes" = - ]; then
    run_pass "$name" "$min" ""
  else
    rest=$passes
    while [ -n "$rest" ]; do
      p=${rest%%;*}
      case "$rest" in *\;*) rest=${rest#*;} ;; *) rest="" ;; esac
      run_pass "$name" "$min" "$p"
    done
  fi
done 3< <(rows)

if [ "$MISSES" -gt 0 ]; then
  printf 'floors: %ss in all\n' "$SECONDS"
  printf 'floors: %s below their floor or failing\n' "$MISSES"
  exit 1
fi
printf 'floors: %ss in all\n' "$SECONDS"
printf 'floors: %s suites at or above their floor\n' "$NSUITES"
