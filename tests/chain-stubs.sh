#!/bin/bash
# shellcheck disable=SC2016,SC2034  # check() conditions are single-quoted on purpose: eval'd later
# chain-stubs.sh: the chain engine's stub suite (skills/palmface-chain/tests/run-stub-tests.sh) as a kit suite.
#
# Runs the zsh runner in a fake home, in a clean env (env -i) whose PATH holds the kit's stubs, tmux
# alone and the system folders, so no claude but the kit's stub is on it (checked below). Not under
# sandbox-exec: the sandbox blocks the setuid /bin/ps, and the engine's liveness, CPU and stop checks
# read ps, so the stall and stop cases would pass or fail for the wrong reason there.
# The runner starts its own private tmux server and drives chain.sh against stub-claude only. Each of
# its PASS/FAIL/SKIP rows becomes an ok/FAIL/skip line here. The suite also fails when fewer rows
# than a full run prints appear, when anything reached the kit's own claude, cmux or launchctl stub
# (the chain must call only stub-claude), or when a chain-stubtest process is left running.
#
# Usage: tests/chain-stubs.sh [case ...]   (default: every case; a partial run skips the row-count check)
# Takes no lock of its own: wrap it once in the heavy lock. Needs zsh and tmux; without tmux every
# case is one counted skip.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

FULL_ROWS=175   # PASS and FAIL rows a full run prints (the runner's chk calls); the pass floor is in floors.tsv
RUNNER="$KIT/skills/palmface-chain/tests/run-stub-tests.sh"

echo "chain-stubs: the chain engine against stub-claude, in a fake home with a private tmux server"
TMUX_BIN=$(PATH="/opt/homebrew/bin:/usr/local/bin:$PATH" command -v tmux 2> /dev/null || true)
if [ ! -x /bin/zsh ] || [ -z "$TMUX_BIN" ]; then
  lib_skip "chain stub cases: needs /bin/zsh and tmux (tmux: ${TMUX_BIN:-not found})"
  summary chain-stubs
  exit $?
fi

H=$(new_home) || exit 2
WORK=$(mktemp -d "$TMP_ROOT/palmface-chainstubs.XXXXXX") || die "mktemp failed"
trap 'rm -rf "$WORK"; rm_home "$H"' EXIT
mkdir -p "$WORK/bin"
ln -s "$TMUX_BIN" "$WORK/bin/tmux" # tmux alone: no other tool of that folder (a real claude among them) is on PATH
make_stubs "$WORK/stubs"
: > "$STUB_LOG"
ROOT="$H/stubroot"

RPATH="$STUB_DIR:$WORK/bin:/usr/bin:/bin:/usr/sbin:/sbin"
seen=$(with_stubs "$H" PATH="$RPATH" /bin/zsh -c 'whence -ap claude' 2>&1)
check "the only claude on the runner's PATH is the kit's stub" '[ "$seen" = "$STUB_DIR/claude" ]' "found: $(printf '%s' "$seen" | tr '\n' ' ')"

# stale cmux ids reach the runner on purpose: no session may see them (a stale row id lights a wrong row)
out=$(with_stubs "$H" PATH="$RPATH" STUB_ROOT="$ROOT" CMUX_WORKSPACE_ID=stale CMUX_SOCKET_PATH="$WORK/fake-cmux.sock" \
  /bin/zsh "$RUNNER" "$@" 2>&1)
rc=$?

TAB=$(printf '\t')
rows=0 fails=0
while IFS= read -r line; do
  case "$line" in
    "PASS$TAB"* | "FAIL$TAB"* | "SKIP$TAB"*)
      kind=${line%%"$TAB"*}
      rest=${line#*"$TAB"}
      cs=${rest%%"$TAB"*}
      rest=${rest#*"$TAB"}
      desc=${rest%%"$TAB"*}
      ev=""
      case "$rest" in *"$TAB"*) ev=${rest#*"$TAB"} ;; esac
      case "$kind" in
        PASS) rows=$((rows + 1)); ok "$cs: $desc" ;;
        FAIL) rows=$((rows + 1)); fails=$((fails + 1)); bad "$cs: $desc" "$ev" ;;
        SKIP) lib_skip "$cs: $desc" ;;
      esac
      ;;
  esac
done << EOF
$out
EOF

check "the runner exits 0 exactly when none of its rows failed" \
  '{ [ $fails -eq 0 ] && [ $rc -eq 0 ]; } || { [ $fails -gt 0 ] && [ $rc -ne 0 ]; }' \
  "rc=$rc fails=$fails; last lines: $(printf '%s\n' "$out" | tail -3)"
check "the runner reached its TOTAL line (it did not die part way)" \
  'printf "%s\n" "$out" | grep -q "^TOTAL pass="' "$(printf '%s\n' "$out" | tail -5)"
if [ $# -eq 0 ]; then
  check "a full run printed at least $FULL_ROWS rows" '[ $rows -ge $FULL_ROWS ]' "rows=$rows"
fi
check "no call reached the kit's claude, cmux or launchctl stub (the chain called stub-claude only)" \
  '[ ! -s "$STUB_LOG" ]' "$(head -3 "$STUB_LOG" 2> /dev/null)"
FULL=0
[ $# -eq 0 ] && FULL=1
check "every stub-claude call carried --permission-mode and no bypass flag (and a full run made calls)" \
  '{ [ $FULL -eq 0 ] || [ -s "$ROOT/calls.log" ]; } && ! grep -v "perm=acceptEdits bypass=0" "$ROOT/calls.log" | grep -q .' \
  "$(grep -v 'perm=acceptEdits bypass=0' "$ROOT/calls.log" 2> /dev/null | head -2)"
check "every stub-claude call ran with PALMFACE_AUTOPILOT=on (and a full run made calls)" \
  '{ [ $FULL -eq 0 ] || [ -s "$ROOT/calls.log" ]; } && ! grep -v " autopilot=on " "$ROOT/calls.log" | grep -q .' "$(grep -v ' autopilot=on ' "$ROOT/calls.log" 2> /dev/null | head -2)"
check "no stub-claude call saw CMUX_WORKSPACE_ID or CMUX_SOCKET_PATH, though the runner was started with stale ones" \
  'printf "%s\n" "$out" | grep -qx "runner env: CMUX_WORKSPACE_ID=stale" && { [ $FULL -eq 0 ] || [ -s "$ROOT/calls.log" ]; } && ! grep -v " cmuxws=unset cmuxsock=unset" "$ROOT/calls.log" | grep -q .' "$(grep -v ' cmuxws=unset cmuxsock=unset' "$ROOT/calls.log" 2> /dev/null | head -2)"
left=$(pgrep -fl -- 'chain-stubtest' 2> /dev/null | head -3)
check "nothing of the suite is left running (no chain-stubtest process)" '[ -z "$left" ]' "$left"
SROOT="$ROOT/home/.claude/palmface/state/palmface-chain"
check "the chains' state went to the runner's scratch home (a full run made state dirs there), none to the fake home's ~/.claude" \
  '[ ! -e "$H/.claude" ] && { [ $FULL -eq 0 ] || [ -f "$SROOT/stubtest-env/prompt-dir" ]; }' \
  "fake home: $(find "$H" -mindepth 1 -maxdepth 1 2> /dev/null | wc -l | tr -d ' ') entries; state dirs: $(find "$SROOT" -mindepth 1 -maxdepth 1 -type d 2> /dev/null | wc -l | tr -d ' ')"

# The cross-check: the chain rows' reader (cmux/lib/agent_rows/chains.py) reads how three of the runs
# above ended from their own log dirs, found the way the reader finds them (CHAIN_STATE_ROOT). It fails
# when the engine or the reader changes a `run ends:` or `chain exited` line without the other.
XCHECK='import sys
sys.path.insert(0, sys.argv[1])
from agent_rows import chains
for name in sys.argv[2:]:
    log = chains._read_text(chains.os.path.join(chains.logdir_of(name), "chain.log"), tail=chains.TAIL_BYTES)
    print("%s=%s" % (name, chains.end_kind(log) if log else "no-log"))'
if [ $FULL -eq 1 ]; then
  kinds=$(with_stubs "$H" CHAIN_STATE_ROOT="$SROOT" PYTHONDONTWRITEBYTECODE=1 LANG=en_US.UTF-8 \
    /usr/bin/python3 -I -B -c "$XCHECK" "$KIT/cmux/lib" stubtest-env stubtest-gatep stubtest-work 2>&1)
  for want in "stubtest-env=done" "stubtest-gatep=needs you" "stubtest-work=stopped"; do
    check "cross-check: the chain rows read '${want#*=}' from the stub chain's ${want%%=*} log dir" \
      'printf "%s\n" "$kinds" | grep -qxF "$want"' \
      "read: $(printf '%s' "$kinds" | tr '\n' ' '); its last lines: $(grep -E 'run ends|chain exited' "$SROOT/${want%%=*}/chain.log" 2> /dev/null | tail -2 | tr '\n' '|')"
  done
else
  lib_skip "cross-check with the chain rows reader: needs a full run (the env, gatep and work cases)"
fi

summary chain-stubs
