#!/bin/zsh
# heavy.sh <cmd> [args...]: run a heavy command (an install, a build, a test runner) while holding the machine-wide
# heavy lock, so two chains take turns with their heavy jobs instead of running them at once on a small machine.
#
# Lock: mkdir ~/.claude/palmface/state/heavy-lock (atomic). The holder file inside it is
#   pid<TAB>lstart<TAB>chain tag<TAB>command
# A lock is stale (and is cleared) when its pid is dead or the pid's start time no longer matches (pid reuse).
# Waits up to HEAVY_WAIT_MIN minutes (default 60). Exit = the command's exit; 75 = lock not obtained in time;
# 64 = no command given; 73 = the lock's folder cannot be made.
# The lock is not reentrant: never call heavy.sh inside another heavy.sh, or inside a script that takes it, or the
# inner call waits for the outer one's lock until it times out. Wrap installs, builds and test runners, never a
# long-running server.
# Env: HEAVY_LOCKS (the folder holding the lock, default ~/.claude/palmface/state), HEAVY_WAIT_MIN,
# CHAIN_TAG (written to the holder file), CHAIN_TEST_SCALE (divides every wait; tests only).
set -u
zmodload zsh/datetime 2>/dev/null
[[ $# -lt 1 ]] && { echo "usage: heavy.sh <cmd> [args...]" >&2; exit 64; }

LOCKS=${HEAVY_LOCKS:-$HOME/.claude/palmface/state}
LOCK="$LOCKS/heavy-lock"
HOLDER="$LOCK/holder"
typeset -F SC=${CHAIN_TEST_SCALE:-1}
typeset -F WAIT_S=$(( ${HEAVY_WAIT_MIN:-60} * 60 / SC ))
typeset -F POLL=$(( 5 / SC )); (( POLL < 0.1 )) && POLL=0.1
TAG=${CHAIN_TAG:--}
mkdir -p "$LOCKS" || exit 73

lstart_of() { ps -o lstart= -p "$1" 2>/dev/null | sed 's/^ *//; s/ *$//'; }
holder_line() { cat "$HOLDER" 2>/dev/null; }

stale() {  # 0 when the current lock may be cleared
  local line pid ls now
  line=$(holder_line)
  if [[ -z "$line" ]]; then
    # mkdir done but holder not written yet, or the owner crashed in between: stale only once the dir is 30 s old
    now=$(date +%s); (( now - $(stat -f %m "$LOCK" 2>/dev/null || echo $now) > 30 )); return
  fi
  pid=${line%%$'\t'*}; ls=${${line#*$'\t'}%%$'\t'*}
  kill -0 "$pid" 2>/dev/null || return 0                 # dead pid
  [[ "$(lstart_of "$pid")" == "$ls" ]] || return 0       # pid reused by another process
  return 1
}

release() {
  # only remove a lock that is ours
  [[ "$(holder_line | cut -f1)" == "$$" ]] && rm -rf "$LOCK"
}

START=$EPOCHREALTIME
announced=0; warned=0
while ! mkdir "$LOCK" 2>/dev/null; do
  if stale; then
    # re-read just before clearing, so a lock another waiter just took is not removed. A lock that cannot be
    # removed falls through to the normal wait, so the time limit still holds and the loop never spins.
    before=$(holder_line)
    if [[ "$(holder_line)" == "$before" ]] && rm -rf "$LOCK" 2>/dev/null && [[ ! -e "$LOCK" ]]; then
      echo "heavy.sh: cleared a stale lock (${before:-no holder})" >&2
      continue
    fi
    (( warned )) || { echo "heavy.sh: a stale lock could not be cleared: $LOCK" >&2; warned=1; }
  fi
  if (( ! announced )); then echo "heavy.sh: waiting for the heavy lock (holder: $(holder_line | tr '\t' ' '))" >&2; announced=1; fi
  if (( EPOCHREALTIME - START > WAIT_S )); then
    echo "heavy.sh: could not get the heavy lock within ${HEAVY_WAIT_MIN:-60} min (holder: $(holder_line | tr '\t' ' '))" >&2
    exit 75
  fi
  sleep $POLL
done
printf '%s\t%s\t%s\t%s\n' "$$" "$(lstart_of $$)" "$TAG" "$*" > "$HOLDER"
trap 'release' EXIT
CHILD=""
on_signal() { [[ -n "$CHILD" ]] && kill -TERM "$CHILD" 2>/dev/null; wait 2>/dev/null; release; exit 143; }
trap on_signal INT TERM HUP

"$@" <&0 &
CHILD=$!
wait $CHILD
rc=$?
CHILD=""
exit $rc
