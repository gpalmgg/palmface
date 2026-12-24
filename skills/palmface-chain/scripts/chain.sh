#!/bin/zsh
# chain.sh: run numbered session prompts back to back, each in a fresh headless `claude -p` inside a detached
# tmux session, with an optional build -> prove -> fix -> prove ... loop and one review at the end of a run that reaches it.
# zsh by design (macOS ships it): run it as `zsh chain.sh ...` or straight from its path. `--help` lists the options.
#
#   chain.sh run    <prompt-dir> --permission-mode MODE [options]
#   chain.sh status <prompt-dir> [--name NAME] [--project DIR]
#   chain.sh stop   <prompt-dir> [--name NAME] [--project DIR]
#
# Prompt files:  <prompt-dir>/<prefix><N>-session-prompt.md   (build sessions, written by the planner or a build)
# Handoff files: <prompt-dir>/<prefix><N>-handoff.md          (each build session writes its own)
# State and logs, outside the repo: ~/.claude/palmface/state/palmface-chain/<name>/
#   {chain.log, state, rounds.tsv, running, waiting, launcher, prompt-dir, <tag>.out, <tag>.err,
#    the generated prove, fix and review prompts and handoffs, <tag>-resume-K.md, shots/}
# Templates of the generated prompts: references/{prove,fix,review}-session.md in this skill.
#
# The loop: build N; then (--prove every, the default) prove N -> CLEAN: next build | FIXABLE: fix, prove again ...
#   up to --rounds; rounds stop when A+B does not shrink | BROKEN or a `GATE:` line in any handoff: review, exit 10.
#   The run ends in one review session (--review on, the default) that writes <prompt-dir>/REVIEW.md,
#   except a dirty tree before a build (exit 3), nothing to run at the start (0) or a bad state file (67): those only notify.
# Exit codes of the loop (chain.log ends "run ends: <why> (exit N)" and "chain exited N"):
#   0 done, 3 dirty tree, 5 gave up after retries, 10 gate, 11 stalled out, 12 environmental wait expired.
# Pre-flight warning (one line, never a stop): --prove every or end under a mode other than bypassPermissions or auto,
#   where prove and fix sessions that run the product may be denied tools.
# Exit codes at launch: 2 usage, 3 tmux or claude missing, 66 no such dir, 67 nothing to run, 68 already running,
#   69 dirty tree, 70 no first prompt, 71 the first prompt is a HUMAN GATE, 72 too many chains live.
#
# Hard stops, checked before every build session:
#   - the prompt file is missing (the previous session did not write it): the run is done
#   - the prompt file (or a generated prompt) has a line that begins with "HUMAN GATE", leading emoji or punctuation
#     allowed ("⚠️ HUMAN GATE." counts): a session that needs a human's go -> review, exit 10
#   - the working tree is not clean (ignoring the .autopilot and .handoff folders, OUTBOX.md and REVIEW.md, or CHAIN_IGNORE)
# Recovery leg, after every session: if claude exited non-zero, HEAD did not advance, the handoff was not written (or,
#   for prove, the report lacks its two machine lines), the loop writes a resume prompt and runs it in a fresh context,
#   up to --retries times PER SESSION (default 2), then stops. Failures that come from the environment (usage limit,
#   auth, network, an unknown fast failure) back off and wait instead, and do not use up retries.
# Stall watchdog: every 5 min a session counts as active if its transcript, its subagents' transcripts, the project
#   tree, the state dir or the CPU time of its process tree changed. No activity for --stall minutes (default 45):
#   killed, counts as a retry. --timeout (default 28800 s) is the wall-clock backstop.
# State: <statedir>/state records the position (N, phase, round). A relaunch without --from resumes from it;
#   --from clears it.
# Power: waits (up to 12 h, one notification) while on battery or with the lid closed. Skipped when CHAIN_SKIP_POWER=1.
#   Holds the Mac awake with `caffeinate -ims -w <loop pid>` for the loop's lifetime (it dies with the loop); a closed
#   lid still sleeps the Mac unless closed-display mode applies (an external display).
# Claude: --claude-bin, else CHAIN_CLAUDE, else the first `claude` on PATH outside a cmux wrapper folder.
# The tmux session ends when the loop ends (no lingering pane): tmux alive means the chain is alive. The loop starts
#   with every CMUX_* variable cleared, so a stale workspace id in tmux's global environment reaches no session.
# Env passed into tmux explicitly (tmux does not inherit the caller's env): HOME CHAIN_STATE_ROOT CHAIN_CLAUDE
#   CHAIN_IGNORE CHAIN_NOTIFY_CMD CHAIN_SKIP_POWER CHAIN_TEST_SCALE CHAIN_PROJECTS_DIR CHAIN_MAX_LIVE CHAIN_BG_WAIT_MS
#   CHAIN_PMSET CHAIN_IOREG CHAIN_HEAVY CHAIN_REFERENCES CHAIN_USAGE_PROBE_SECS HEAVY_WAIT_MIN HEAVY_LOCKS.
# Inside every session: PALMFACE_AUTOPILOT=on, CHAIN_NAME, CHAIN_TAG, CHAIN_PHASE, CHAIN_SHOTS,
#   CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0, and claude's --permission-mode MODE (always) and --model (when given).
set -u
umask 077   # the logs hold whole headless sessions: yours alone
zmodload zsh/datetime 2>/dev/null

SELF=${0:A}
SKILLDIR=${SELF:h:h}
REFS=${CHAIN_REFERENCES:-$SKILLDIR/references}
IGNORE=${CHAIN_IGNORE:-'(^|/| )[.]autopilot/|(^|/| )[.]handoff/|(^|/| )OUTBOX\.md"?$|(^|/| )REVIEW\.md"?$'}   # grep -E: paths the clean-tree check ignores
HEAVY=${CHAIN_HEAVY:-${SELF:h}/heavy.sh}
STATE_ROOT=${CHAIN_STATE_ROOT:-$HOME/.claude/palmface/state/palmface-chain}
PROJECTS_DIR=${CHAIN_PROJECTS_DIR:-$HOME/.claude/projects}
PMSET=${CHAIN_PMSET:-pmset}
IOREG=${CHAIN_IOREG:-ioreg}
export CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=${CHAIN_BG_WAIT_MS:-0}
export PALMFACE_AUTOPILOT=on
typeset -F SC=${CHAIN_TEST_SCALE:-1}   # test only: divides every wait, poll and stall interval

usage() {
  print -r -- "usage:"
  print -r -- "  chain.sh run    <prompt-dir> --permission-mode MODE [options]"
  print -r -- "  chain.sh status <prompt-dir> [--name NAME] [--project DIR]"
  print -r -- "  chain.sh stop   <prompt-dir> [--name NAME] [--project DIR]"
  print -r -- "options:"
  print -r -- "  --permission-mode MODE  REQUIRED for run. Passed to claude -p --permission-mode"
  print -r -- "                          ('claude --help' lists your version's modes). No default: you choose"
  print -r -- "                          how much the headless sessions may do. In print mode a tool that is"
  print -r -- "                          not allowed is denied, not asked, and every session must edit, run"
  print -r -- "                          your tests and git commit. 'acceptEdits' covers edits only, so it"
  print -r -- "                          also needs allow rules for your test and git commands in your own"
  print -r -- "                          settings ('dontAsk' likewise runs only what your rules allow)."
  print -r -- "                          Put the rules in .claude/settings.local.json (kept out of git), not"
  print -r -- "                          the committed .claude/settings.json. A project's rules count only once"
  print -r -- "                          that folder is trusted: open Claude Code there once and accept its"
  print -r -- "                          prompt. Not a sandbox: npm test and git commit run whatever the repo's"
  print -r -- "                          test script and git hooks say. Chain only repositories you trust;"
  print -r -- "                          otherwise run it in a container or a VM."
  print -r -- "                          'bypassPermissions' runs any command unattended: use it only in a"
  print -r -- "                          throwaway or sandboxed checkout."
  print -r -- "  --project DIR           repo root (default: git root of the prompt dir)"
  print -r -- "  --from N  --until N     session range (default: first session without a handoff .. last; --until below --from: exit 2)"
  print -r -- "  --prefix P              file prefix (default v: vN-session-prompt.md, vN-handoff.md)"
  print -r -- "  --name NAME             tmux session chain-NAME (default: prompt dir basename)"
  print -r -- "  --model M               pass --model M to claude (default: claude's own)"
  print -r -- "  --fallback M            pass --fallback-model M to claude (default: none)"
  print -r -- "  --prove every|end|off   prove after every build, after the last, or never (default every)"
  print -r -- "                          (a one-line warning when MODE is not bypassPermissions or auto: see SKILL.md)"
  print -r -- "  --rounds N              prove and fix rounds per build at most (default 3)"
  print -r -- "  --review on|off         one review session at the end that writes REVIEW.md (default on)"
  print -r -- "  --retries N             fresh-context resumes of a failed session (default 2)"
  print -r -- "  --resume                with --from N: that session's earlier run stopped; resume it"
  print -r -- "  --timeout S             wall clock per session in seconds (default 28800)"
  print -r -- "  --stall MIN             kill a session after MIN minutes with no activity (default 45, 0 off)"
  print -r -- "  --max N                 highest session number looked for (default 999)"
  print -r -- "  --claude-bin PATH       the claude to run (default: the first claude on your PATH that is not cmux's own wrapper)"
  print -r -- "  --dry-run               print what would run; start no tmux and no claude, write nothing"
  print -r -- "Stops: a prompt line starting with HUMAN GATE, a GATE: line in a handoff, a failed session after"
  print -r -- "its retries, or a dirty working tree. Sets PALMFACE_AUTOPILOT=on in every session."
  print -r -- "Logs and state: ~/.claude/palmface/state/palmface-chain/<name>/"
}

CMD=${1:-}
(( $# )) && shift
case $CMD in
  run|status|stop|_loop) ;;
  -h|--help|help) usage; exit 0;;
  *) usage >&2; exit 2;;
esac

ORIGPWD=$PWD
PROMPTDIR=""; PROJECT=""; FROM=""; UNTIL=""; PREFIX="v"; NAME=""; MODEL=""; FALLBACK=""; MAX=999
RETRIES=2; RESUME=0; TIMEOUT=28800; STALL=45; PROVE=every; ROUNDS=3; REVIEWMODE=on; PERM=""; DRY=0; CLAUDE_BIN=""
while (( $# )); do
  case $1 in
    -h|--help) usage; exit 0;;
    --permission-mode|--project|--from|--until|--prefix|--name|--model|--fallback|--max|--retries|--timeout|--stall|--prove|--rounds|--review|--claude-bin)
      (( $# >= 2 )) || { print -u2 -r -- "chain.sh: $1 needs a value"; exit 2; }
      case $1 in
        --permission-mode) PERM=$2;; --project) PROJECT=$2;; --from) FROM=$2;; --until) UNTIL=$2;;
        --prefix) PREFIX=$2;; --name) NAME=$2;; --model) MODEL=$2;; --fallback) FALLBACK=$2;; --max) MAX=$2;;
        --retries) RETRIES=$2;; --timeout) TIMEOUT=$2;; --stall) STALL=$2;; --prove) PROVE=$2;;
        --rounds) ROUNDS=$2;; --review) REVIEWMODE=$2;; --claude-bin) CLAUDE_BIN=$2;;
      esac
      shift 2;;
    --resume) RESUME=1; shift;;
    --dry-run) DRY=1; shift;;
    -*) print -u2 -r -- "chain.sh: unknown option: $1"; usage >&2; exit 2;;
    *) if [[ -z $PROMPTDIR ]]; then PROMPTDIR=$1; shift; else print -u2 -r -- "chain.sh: extra argument: $1"; exit 2; fi;;
  esac
done
for v in FROM UNTIL MAX RETRIES TIMEOUT STALL ROUNDS; do
  [[ -z ${(P)v} || ${(P)v} == <-> ]] || { print -u2 -r -- "chain.sh: --${(L)v} needs a whole number"; exit 2; }
done
if [[ $CMD == (run|_loop) && -n $FROM && -n $UNTIL ]] && (( UNTIL < FROM )); then print -u2 -r -- "chain.sh: --until $UNTIL is before --from $FROM: nothing would run"; exit 2; fi
[[ $PROVE == (every|end|off) ]] || { print -u2 "chain.sh: --prove must be every, end or off"; exit 2; }
[[ $REVIEWMODE == (on|off) ]] || { print -u2 "chain.sh: --review must be on or off"; exit 2; }
[[ $PREFIX != *[!A-Za-z0-9._-]* ]] || { print -u2 "chain.sh: --prefix may hold only letters, digits, '.', '_' and '-'"; exit 2; }
if [[ $CMD == (run|_loop) ]]; then
  [[ -n $PERM ]] || { print -u2 "chain.sh: --permission-mode is required (see --help for the risk of each mode)"; exit 2; }
  case $PERM in
    acceptEdits|auto|bypassPermissions|default|dontAsk|manual|plan) ;;
    *[!A-Za-z]*) print -u2 -r -- "chain.sh: '$PERM' is not a permission mode"; exit 2;;
    *) [[ $CMD == run ]] && print -u2 -r -- "note: '$PERM' is not a mode this script knows; passing it to claude as it is";;
  esac
fi

[[ -n $PROMPTDIR ]] || { print -u2 "chain.sh: a prompt dir is required"; usage >&2; exit 2; }
[[ $PROMPTDIR == /* ]] || PROMPTDIR="$ORIGPWD/$PROMPTDIR"
[[ -d $PROMPTDIR ]] || { print -u2 -r -- "chain.sh: no such dir: $PROMPTDIR"; exit 66; }
PROMPTDIR=${PROMPTDIR:A}
if [[ -z $PROJECT ]]; then
  PROJECT=$(git -C "$PROMPTDIR" rev-parse --show-toplevel 2>/dev/null)
  [[ -n $PROJECT ]] || { print -u2 "chain.sh: not inside a git repo; pass --project"; exit 66; }
fi
[[ $PROJECT == /* ]] || PROJECT="$ORIGPWD/$PROJECT"
[[ -d $PROJECT ]] || { print -u2 -r -- "chain.sh: no such dir: $PROJECT"; exit 66; }
PROJECT=${PROJECT:A}

# status/stop without --name: the chain whose state dir records this prompt dir (run may have been given --name).
if [[ -z $NAME && $CMD == (status|stop) ]]; then
  CANDS=(); for f in $STATE_ROOT/*/prompt-dir(N); do [[ "$(<$f)" == "$PROMPTDIR" ]] && CANDS+=(${f:h:t}); done
  if (( ${#CANDS} > 1 )); then
    LIVEC=(); for c in $CANDS; do [[ -f $STATE_ROOT/$c/running ]] && LIVEC+=($c); done
    (( ${#LIVEC} == 1 )) || { print -u2 -r -- "chain.sh: more than one chain ran from $PROMPTDIR (${CANDS}); pass --name NAME to say which one"; exit 2; }
    CANDS=($LIVEC)
  fi
  (( ${#CANDS} == 1 )) && NAME=$CANDS[1]
fi
[[ -n $NAME ]] || NAME=${PROMPTDIR:t}
case $NAME in
  ''|.*|*[!A-Za-z0-9._-]*)
    print -u2 "chain.sh: the chain name may hold only letters, digits, '.', '_' and '-' (and not start with '.'): pass --name"
    exit 2;;
esac
LOGDIR="$STATE_ROOT/$NAME"
TMUX_NAME="chain-$NAME"
STATEFILE="$LOGDIR/state"
find_claude() {  # the first claude on PATH that is not cmux's wrapper (its shim folder, or any folder named for cmux)
  local c shim=${CMUX_CLAUDE_WRAPPER_SHIM_ROOT:-}
  for c in ${(f)"$(whence -ap claude 2>/dev/null)"}; do
    [[ -n $shim && $c == ${shim%/}/* ]] && continue
    [[ ${c:h:l} == *cmux* ]] && continue
    [[ -f $c && -x $c ]] || continue
    print -r -- $c; return 0
  done
  return 1
}
CLAUDE=${CLAUDE_BIN:-${CHAIN_CLAUDE:-}}
[[ -z $CLAUDE ]] && CLAUDE=$(find_claude)
if [[ -n $CLAUDE && $CLAUDE != */* ]]; then CLAUDE=$(whence -p -- "$CLAUDE" 2>/dev/null); fi
[[ -n $CLAUDE && $CLAUDE != /* ]] && CLAUDE=${CLAUDE:A}   # still in the caller's dir: a relative path means theirs

# The state dir belongs to the prompt dir that first used the name: another project (or worktree) whose plan folder
# has the same basename must not pick up its position, rounds or log.
OWNER_DIR=""; [[ -f "$LOGDIR/prompt-dir" ]] && OWNER_DIR=$(<"$LOGDIR/prompt-dir")
if [[ -n $OWNER_DIR && $OWNER_DIR != "$PROMPTDIR" ]]; then
  if [[ $CMD == (run|_loop) ]]; then
    print -u2 -r -- "chain.sh: the chain name $NAME belongs to $OWNER_DIR; pass --name with another name (or remove $LOGDIR if that chain is gone)"
    exit 68
  fi
  print -r -- "note: the chain $NAME was launched from $OWNER_DIR, not $PROMPTDIR"
fi
cd "$PROJECT" || { print -u2 -r -- "chain.sh: cannot enter $PROJECT"; exit 66; }


log() { print -r -- "$(date '+%Y-%m-%d %H:%M:%S') $*" | tee -a "$LOGDIR/chain.log"; }
dirty() { git status --porcelain | grep -Ev -- "$IGNORE" ; }
is_gate() { grep -qE '^[^[:alnum:]]*HUMAN GATE' "$1"; }   # "HUMAN GATE", "⚠️ HUMAN GATE.", "**HUMAN GATE**", "# HUMAN GATE"
# tmux sessions of every chain on the tmux server (names start with chain-); asked only when needed, never in a dry run
live_tmux() { LIVE_TMUX=(${(f)"$(tmux list-sessions -F '#{session_name}' 2>/dev/null | grep '^chain-')"}); }
# is the tmux session with our name alive, and is it this project's (names come from the prompt dir, so two projects can share one)?
tmux_owner() { tmux list-sessions -F '#{session_name} #{session_path}' 2>/dev/null | sed -n "s|^$1 ||p" | head -1; }
tmux_ours() { [[ "$(tmux_owner "$1")" == "$PROJECT" ]]; }
on_battery() { $PMSET -g batt 2>/dev/null | grep -q "Battery Power"; }
lid_closed() { $IOREG -r -k AppleClamshellState 2>/dev/null | grep -q '"AppleClamshellState" = Yes'; }
awake_line() {  # $1 loop pid
  if pgrep -qf "caffeinate -ims -w $1" 2>/dev/null; then print -n "caffeinate: holding the Mac awake"; else print -n "caffeinate: NOT running"; fi
  if on_battery; then print " · power: BATTERY (a closed lid will sleep the Mac and break the session)"; else print " · power: AC (keep the lid open: caffeinate does not stop lid-close sleep)"; fi
}
descendants() { local p; for p in $(pgrep -P "$1" 2>/dev/null); do print -r -- $p; descendants $p; done; }
# claude sessions of THIS chain, by session-name prefix (the stub and the real binary both carry --name chain-<name>-<tag>)
count_claude() { pgrep -f -- "--name chain-$NAME-" 2>/dev/null | wc -l | tr -d ' '; }
model_args() { CL_MODEL=(); [[ -n $MODEL ]] && CL_MODEL+=(--model "$MODEL"); [[ -n $FALLBACK ]] && CL_MODEL+=(--fallback-model "$FALLBACK"); return 0; }
claude_cmd() {  # $1 prompt file, $2 tag: the per-session command, as text, for the dry run
  local cb=${CLAUDE:-claude} c
  c="PALMFACE_AUTOPILOT=on ${(q)cb} -p \"\$(cat ${(q)1})\" --permission-mode ${(q)PERM}"
  [[ -n $MODEL ]] && c+=" --model ${(q)MODEL}"
  [[ -n $FALLBACK ]] && c+=" --fallback-model ${(q)FALLBACK}"
  print -r -- "$c --output-format text --name chain-$NAME-$2 --add-dir ${(q)LOGDIR}"
}

export GIT_OPTIONAL_LOCKS=0   # status, stop and the pre-flight only read; never write the index
case $CMD in
  status)
    if tmux_ours "$TMUX_NAME"; then echo "tmux $TMUX_NAME: running"
    elif [[ -n "$(tmux_owner "$TMUX_NAME")" ]]; then echo "tmux $TMUX_NAME: not running here (a session of that name belongs to $(tmux_owner "$TMUX_NAME"))"
    else echo "tmux $TMUX_NAME: not running"; fi
    OTHER=$(tmux ls -F '#{session_name}' 2>/dev/null | grep -i chain | grep -vx "$TMUX_NAME" | tr '\n' ' ')
    [[ -n "$OTHER" ]] && echo "other chain-like tmux sessions: $OTHER"
    echo "state dir: $LOGDIR"
    if [[ -f "$LOGDIR/running" ]]; then
      echo "loop marker: $(cat "$LOGDIR/running")"
      awake_line "$(cut -d' ' -f1 "$LOGDIR/running")"
      kill -0 "$(cut -d' ' -f1 "$LOGDIR/running")" 2>/dev/null || echo "  (stale marker: that loop process is gone; '${0:t} stop' removes it)"
    fi
    if [[ -f "$LOGDIR/state" ]]; then
      echo "position: $(cat "$LOGDIR/state")"
    fi
    [[ -f "$LOGDIR/waiting" ]] && echo "waiting: $(cat "$LOGDIR/waiting")"
    STALLED=($LOGDIR/*.stalled(N)); (( ${#STALLED} )) && echo "stalled sessions: ${STALLED:t}"
    if [[ -f "$LOGDIR/rounds.tsv" ]]; then echo "--- rounds.tsv (N, round, verdict, A B C D, time), last 5"; tail -n 5 "$LOGDIR/rounds.tsv"; fi
    # macOS pgrep has no -c; count lines instead. Counted by this chain's session-name prefix, not every claude on the machine.
    echo "claude -p processes (this chain): $(count_claude)"
    echo "--- git log -3"; git log --oneline -3 2>/dev/null | cut -c1-120
    echo "--- git status --short (first 10)"; git status --short 2>/dev/null | head -10
    echo "--- worktrees"; git worktree list 2>/dev/null | tail -n +2
    echo "--- $LOGDIR/chain.log"; [[ -f "$LOGDIR/chain.log" ]] && tail -n 12 "$LOGDIR/chain.log" || echo "(no log yet)"
    exit 0;;
  stop)
    # Kill the loop, the tmux session, then the session's whole process tree: claude runs under the loop, so the
    # loop's descendants are claude -p and its tools. Only the chain called NAME; other chains keep running.
    LD="$LOGDIR"; TN="$TMUX_NAME"; PIDS=()
    if [[ -f "$LD/running" ]]; then
      LP=$(cut -d' ' -f1 "$LD/running")
      if ps -o command= -p "$LP" 2>/dev/null | grep -q "chain.sh"; then PIDS=($LP $(descendants $LP)); fi
    fi
    WAS=0; tmux_ours "$TN" && WAS=1
    (( ${#PIDS} )) && kill -TERM $PIDS[1] 2>/dev/null
    (( WAS )) && tmux kill-session -t "=$TN" 2>/dev/null
    if (( WAS || ${#PIDS} )); then echo "stopped $TN"; else echo "$TN not running"; fi
    if (( ${#PIDS} )); then
      kill -TERM $PIDS 2>/dev/null; sleep 2; kill -KILL $PIDS 2>/dev/null; sleep 1
      ALIVE=(); for p in $PIDS; do kill -0 $p 2>/dev/null && ALIVE+=($p); done
      if (( ${#ALIVE} )); then echo "WARNING: still alive after kill: $ALIVE"; else echo "killed ${#PIDS} processes of the running session (loop, claude -p, its tools)"; fi
    fi
    rm -f "$LD/running" "$LD/waiting"
    [[ -f "$LD/state" ]] && echo "position kept in $LD/state: a relaunch without --from resumes there"
    echo "committed work stays; uncommitted work stays in the tree:"
    git status --short 2>/dev/null | head -20
    exit 0;;
esac

# ---------------------------------------------------------------- run: pre-flight and launch
if [[ "$CMD" == "run" ]]; then
  STATE_RESUME=0
  if [[ -n "$FROM" ]]; then
    :                                      # --from overrides the saved position (cleared at launch, below)
  elif [[ -f "$STATEFILE" ]]; then
    STATE_RESUME=1
  else
    # first N whose prompt exists and whose handoff does not (numeric N only: generated prove/fix/review files never match)
    for ((n=1; n<=MAX; n++)); do
      if [[ -f "$PROMPTDIR/${PREFIX}${n}-session-prompt.md" && ! -f "$PROMPTDIR/${PREFIX}${n}-handoff.md" ]]; then FROM=$n; break; fi
    done
    [[ -z "$FROM" ]] && { echo "nothing to run: every existing prompt already has a handoff"; exit 67; }
    if [[ -n $UNTIL ]] && (( FROM > UNTIL )); then echo "nothing to run through ${PREFIX}${UNTIL}: the first prompt without a handoff is ${PREFIX}${FROM}"; exit 67; fi
  fi
  BOUND=${UNTIL:-$MAX}                     # the scan bound only; UNTIL stays empty unless the user gave --until
  LASTRUN=""
  if (( STATE_RESUME )); then
    SAVEDN=$(sed -n 's/^N=\([0-9][0-9]*\) .*/\1/p' "$STATEFILE")
    if [[ -n $UNTIL && -n $SAVEDN ]] && (( SAVEDN > UNTIL )); then echo "nothing to run: the saved position ${PREFIX}${SAVEDN} is past --until ${UNTIL} (--from N starts elsewhere)"; exit 67; fi
    echo "resuming from $STATEFILE: $(cat "$STATEFILE")"
  else
    FIRST="$PROMPTDIR/${PREFIX}${FROM}-session-prompt.md"
    [[ -f "$FIRST" ]] || { print -u2 -r -- "chain.sh: no $FIRST"; exit 70; }
    is_gate "$FIRST" && { print -u2 -r -- "chain.sh: ${PREFIX}${FROM} is a HUMAN GATE; not chaining it"; exit 71; }
    LASTRUN=$FROM; GAP=0
    for ((n=FROM+1; n<=BOUND; n++)); do
      P="$PROMPTDIR/${PREFIX}${n}-session-prompt.md"
      [[ -f "$P" ]] || { GAP=1; continue; }
      if is_gate "$P"; then echo "note: ${PREFIX}${n} is a HUMAN GATE; the chain will stop before it"; break; fi
      (( GAP )) || LASTRUN=$n
    done
  fi
  # a state resume or --resume starts on the recovery leg: the stopped session's leftovers in the tree are its input, not a blocker.
  if [[ $RESUME -eq 0 && $STATE_RESUME -eq 0 && -n "$(dirty)" ]]; then print -u2 "chain.sh: working tree not clean:"; dirty >&2; exit 69; fi
  # A headless session cannot ask: under a mode that checks tools, a prove or fix session that must run the product is
  # denied what no allow rule covers, and a prove round that cannot run reports BROKEN. One line, never a stop.
  if [[ $PROVE != off && $PERM != (bypassPermissions|auto) ]]; then
    print -u2 -r -- "warning: --prove $PROVE under --permission-mode $PERM: prove and fix sessions that run the product may be denied tools; add allow rules for what they run (see ~/.claude/skills/palmface-chain/SKILL.md), or pass --prove off"
  fi
  LOOPARGS="_loop ${(q)PROMPTDIR} --project ${(q)PROJECT} --name ${(q)NAME} --permission-mode ${(q)PERM}"
  [[ -n $FROM ]] && LOOPARGS+=" --from $FROM"
  [[ -n $UNTIL ]] && LOOPARGS+=" --until $UNTIL"
  LOOPARGS+=" --prefix ${(q)PREFIX} --max $MAX --retries $RETRIES --timeout $TIMEOUT --stall $STALL --prove $PROVE --rounds $ROUNDS --review $REVIEWMODE"
  [[ -n $MODEL ]] && LOOPARGS+=" --model ${(q)MODEL}"
  [[ -n $FALLBACK ]] && LOOPARGS+=" --fallback ${(q)FALLBACK}"
  (( RESUME )) && LOOPARGS+=" --resume"
  if (( DRY )); then
    if (( STATE_RESUME )); then echo "dry run: would resume ${SAVEDN:+${PREFIX}${SAVEDN} }from the saved position, permission mode $PERM, prove $PROVE, review $REVIEWMODE"
    else echo "dry run: sessions ${PREFIX}${FROM}..${PREFIX}${LASTRUN} of $PROMPTDIR, permission mode $PERM, prove $PROVE (up to $ROUNDS rounds), review $REVIEWMODE"; fi
    echo "would run: tmux new-session -d -s $TMUX_NAME -c $PROJECT '/bin/zsh ${SELF} $LOOPARGS'"
    if (( ! STATE_RESUME )); then
      for ((n=FROM; n<=LASTRUN; n++)); do
        echo "would run (session $n, in $PROJECT, up to ${TIMEOUT}s): $(claude_cmd "$PROMPTDIR/${PREFIX}${n}-session-prompt.md" "${PREFIX}${n}")"
      done
    fi
    echo "logs would go to $LOGDIR"
    exit 0
  fi
  command -v tmux >/dev/null 2>&1 || { print -u2 "chain.sh: tmux is required"; exit 3; }
  [[ -n $CLAUDE && -f $CLAUDE && -x $CLAUDE ]] || { print -u2 "chain.sh: claude not found (pass --claude-bin PATH)"; exit 3; }
  live_tmux
  if tmux_ours "$TMUX_NAME"; then print -u2 "chain.sh: $TMUX_NAME already running; use status or stop"; exit 68; fi
  if [[ -n "$(tmux_owner "$TMUX_NAME")" ]]; then print -u2 -r -- "chain.sh: a tmux session named $TMUX_NAME is running for another project ($(tmux_owner "$TMUX_NAME")); pass --name to use a different name"; exit 68; fi
  if (( ${#LIVE_TMUX} >= ${CHAIN_MAX_LIVE:-2} )); then print -u2 -r -- "chain.sh: ${#LIVE_TMUX} chains are already live (${LIVE_TMUX}); the limit is ${CHAIN_MAX_LIVE:-2}"; exit 72; fi
  mkdir -p "$LOGDIR" || { print -u2 -r -- "chain.sh: cannot create $LOGDIR"; exit 66; }
  [[ -n "$FROM" ]] && rm -f "$STATEFILE"   # --from clears the saved position, now that the launch goes ahead
  print -r -- "$PROMPTDIR" > "$LOGDIR/prompt-dir"
  if [[ ${CHAIN_SKIP_POWER:-0} != 1 ]]; then
    if on_battery; then echo "WARNING: on battery. caffeinate keeps the Mac awake with the lid open, but a closed lid still sleeps it and breaks the session. The chain will wait (up to 12 h) until AC power and an open lid."; else echo "note: keep the lid open; caffeinate does not stop lid-close sleep (only closed-display mode with an external display does)"; fi
  fi
  if (( STATE_RESUME )); then RANGE="the saved position${UNTIL:+ through ${PREFIX}${UNTIL}}"; else RANGE="${PREFIX}${FROM}..${PREFIX}${LASTRUN}"; fi
  RESUMEWORD=no; (( RESUME )) && RESUMEWORD=yes
  echo "launching $TMUX_NAME: $RANGE from $PROMPTDIR, permission mode $PERM, model ${MODEL:-claude's own}, retries $RETRIES, prove $PROVE rounds $ROUNDS, review $REVIEWMODE, stall ${STALL}m, resume: $RESUMEWORD, logs $LOGDIR"
  ENVPASS="HOME=${(q)HOME} CHAIN_STATE_ROOT=${(q)STATE_ROOT} "
  for v in CHAIN_IGNORE CHAIN_NOTIFY_CMD CHAIN_SKIP_POWER CHAIN_TEST_SCALE CHAIN_PROJECTS_DIR CHAIN_MAX_LIVE CHAIN_BG_WAIT_MS CHAIN_PMSET CHAIN_IOREG CHAIN_HEAVY CHAIN_REFERENCES CHAIN_USAGE_PROBE_SECS HEAVY_WAIT_MIN HEAVY_LOCKS; do
    [[ -n "${(P)v+x}" ]] && ENVPASS+="$v=${(q)${(P)v}} "
  done
  ENVPASS+="CHAIN_CLAUDE=${(q)CLAUDE} "
  # launcher row: chain rows put the chain's bar on it too. Inside tmux CMUX_WORKSPACE_ID is the tmux server's
  # stale one, so it only counts outside tmux; a queue launcher passes CHAIN_LAUNCHER_WS instead.
  if [[ -n ${CHAIN_LAUNCHER_WS:-} ]]; then lws=$CHAIN_LAUNCHER_WS
  elif [[ -z ${TMUX:-} ]]; then lws=${CMUX_WORKSPACE_ID:-}
  else lws=; fi
  if [[ $lws =~ '^[0-9A-Fa-f]{8}-([0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}$' ]]; then
    print -r -- "${(U)lws} $(date '+%Y-%m-%dT%H:%M:%S')" > "$LOGDIR/launcher"
  else
    rm -f "$LOGDIR/launcher"   # not launched from a cmux row: no bar, and none for an old row either
  fi
  # The loop's tmux session starts with every CMUX_* variable cleared: the caller's, and the tmux server's global
  # ones (a server started inside cmux keeps that workspace's id), so no session lights a wrong row.
  CLEARENV=(CMUX_WORKSPACE_ID ${(M)${(k)parameters}:#CMUX_*} ${(f)"$(tmux show-environment -g 2>/dev/null | sed -n 's/^-\{0,1\}\(CMUX_[A-Za-z0-9_]*\).*/\1/p')"})
  TMUXENV=(); for v in ${(u)CLEARENV:#}; do TMUXENV+=(-e "$v="); done
  LOOPCMD="${ENVPASS}/bin/zsh ${(q)SELF} $LOOPARGS; echo \"chain exited \$?\" >> ${(q)LOGDIR}/chain.log"
  # a tmux older than 3.2 has no new-session -e: then launch without it (the loop clears CMUX_* itself, first thing)
  tmux new-session -d -s "$TMUX_NAME" -c "$PROJECT" $TMUXENV "$LOOPCMD" 2>/dev/null \
    || tmux new-session -d -s "$TMUX_NAME" -c "$PROJECT" "$LOOPCMD" \
    || { print -u2 "chain.sh: tmux could not start $TMUX_NAME"; exit 3; }
  sleep $(printf '%.2f' $(( 15 / SC )))
  if (( $(count_claude) > 0 )); then echo "running: claude -p is up"; else echo "WARNING: no claude -p process after 15 s; check $LOGDIR/chain.log"; fi
  exit 0
fi

# ---------------------------------------------------------------- _loop (runs inside tmux)
unset -m 'CMUX_*'   # belt and braces: no session of the loop sees a cmux workspace, socket or shim
[[ -n $CLAUDE ]] || { print -u2 "chain.sh: claude not found"; exit 3; }
mkdir -p "$LOGDIR"
print -r -- "$PROMPTDIR" > "$LOGDIR/prompt-dir"
UNTIL_GIVEN=$UNTIL                         # empty: no --until, so the total is not known
[[ -z "$UNTIL" ]] && UNTIL=$MAX
echo "$$ since $(date '+%Y-%m-%d %H:%M:%S') ${${FROM:+${PREFIX}${FROM}}:-saved}..${UNTIL_GIVEN:+${PREFIX}${UNTIL_GIVEN}}" > "$LOGDIR/running"
trap 'rm -f "$LOGDIR/running" "$LOGDIR/waiting" "$LOGDIR/.stamp"' EXIT
RUN_STARTED=$EPOCHSECONDS
RUN_START_HEAD=$(git rev-parse HEAD 2>/dev/null)
model_args
# Keep the Mac awake while the loop lives; -w ties caffeinate to this pid, so it ends with the loop however it ends.
if command -v caffeinate >/dev/null 2>&1; then
  caffeinate -ims -w $$ >/dev/null 2>&1 &!
  log "caffeinate: holding the Mac awake for loop $$$(on_battery && print ' (ON BATTERY: a closed lid will still sleep it)')"
else
  log "caffeinate: not available; the Mac may sleep mid-session"
fi

vsleep() { sleep $(printf '%.3f' $(( $1 / SC ))); }   # sleep $1 "virtual" seconds (real seconds / test scale)

notify() {  # $1 message. CHAIN_NOTIFY_CMD (test hook) gets (title, message) as arguments, else a macOS notification.
  local msg=${1//$'\n'/ }
  if [[ -n "${CHAIN_NOTIFY_CMD:-}" ]]; then
    zsh -c "$CHAIN_NOTIFY_CMD \"\$@\"" chain-notify "chain $NAME" "$msg" >/dev/null 2>&1
  else
    osascript -e "display notification \"${msg//[\"\\]/ }\" with title \"chain ${NAME//[\"\\]/ }\"" >/dev/null 2>&1
  fi
}

# ---- power: wait while on battery or lid closed
power_bad() {
  [[ ${CHAIN_SKIP_POWER:-0} == 1 ]] && return 1
  if on_battery; then PW_WHY="on battery"; return 0; fi
  if lid_closed; then PW_WHY="the lid is closed"; return 0; fi
  return 1
}
power_wait() {  # returns 1 when 12 h passed without power
  power_bad || return 0
  local waited=0 why=$PW_WHY
  log "power: $why; waiting for AC power and an open lid (polling every 5 min, up to 12 h)"
  notify "paused: $why. Plug in and open the lid; the chain waits up to 12 h."
  echo "power: $why" > "$LOGDIR/waiting"
  while power_bad; do
    (( waited >= 43200 )) && { log "power: still $PW_WHY after 12 h"; rm -f "$LOGDIR/waiting"; return 1; }
    vsleep 300; waited=$((waited+300))
  done
  rm -f "$LOGDIR/waiting"
  log "power: ok again after ~$((waited/60)) min"
  return 0
}

# ---- state
state_write() {  # a temp file, then mv: never a half-written state file
  print -r -- "N=$N PHASE=$PHASE ROUND=$ROUND BEFORE=$1 UPDATED=$(date '+%Y-%m-%dT%H:%M:%S')" > "$STATEFILE.tmp.$$" && mv -f "$STATEFILE.tmp.$$" "$STATEFILE"
}

# ---- rendering of generated prompts
typeset -A PH
set_ph() {  # $1 handoff path, $2 reason (review only)
  PH=(
    PROJECT "$PROJECT" PLAN_DIR "$PROMPTDIR" PREFIX "$PREFIX" N "$N" ROUND "$ROUND" PREV_ROUND "$((ROUND-1))"
    LOGDIR "$LOGDIR" HEAVY "$HEAVY" PROVE_MD "$PROMPTDIR/prove.md"
    REPORT "$PROMPTDIR/prove/$N-$ROUND/report.md" SHOTS "$LOGDIR/shots/$N-$ROUND"
    BUILD_HANDOFF "$PROMPTDIR/${PREFIX}${N}-handoff.md" HANDOFF "$1"
    FOR_YOU "$PROMPTDIR/for-you.md" ROUNDS_TSV "$LOGDIR/rounds.tsv" REASON "${2:-}"
  )
  local led=""
  if [[ -f "$PROMPTDIR/prove.md" ]]; then led=$(sed -n 's/^ledger:[[:space:]]*//p' "$PROMPTDIR/prove.md" | head -1); fi
  led=${led/#\~/$HOME}; led=${led//\{\{PROJECT\}\}/$PROJECT}
  [[ -z "$led" ]] && led="$PROJECT/FEEDBACK-LEDGER.md"
  [[ "$led" != /* ]] && led="$PROJECT/$led"
  PH[LEDGER]=$led
}
render() {  # $1 template, $2 output file. Literal substitution of {{KEY}}; zsh expansion, so slashes in paths are safe.
  [[ -f "$1" ]] || { log "template missing: $1"; return 1; }
  local t k; t=$(<"$1")
  for k in ${(k)PH}; do t=${t//\{\{$k\}\}/${PH[$k]}}; done
  print -r -- "$t" > "$2"
  local left; left=$(grep -o '{{[A-Z_]*}}' "$2" | sort -u | tr '\n' ' ')
  [[ -n "$left" ]] && log "warning: unreplaced placeholders in $2: $left"
  return 0
}

# ---- the prove report's machine lines. Sets R_VERDICT R_A R_B R_C R_D; returns 1 when missing or malformed.
read_report() {
  [[ -f "$1" ]] || return 1
  local lines; lines=("${(@f)$(grep -v '^[[:space:]]*$' "$1" | tail -n 2)}")
  (( ${#lines} == 2 )) || return 1
  local re1='^VERDICT: (CLEAN|FIXABLE|BROKEN)[[:space:]]*$' re2='^COUNTS: A=([0-9]+) B=([0-9]+) C=([0-9]+) D=([0-9]+)[[:space:]]*$'
  [[ ${lines[1]} =~ $re1 ]] || return 1
  R_VERDICT=$match[1]
  [[ ${lines[2]} =~ $re2 ]] || return 1
  R_A=$match[1]; R_B=$match[2]; R_C=$match[3]; R_D=$match[4]
  return 0
}

# ---- one claude session, with the stall watchdog. Sets CL_RC CL_STALLED CL_TIMEDOUT CL_DUR CL_UUID.
cpu_secs() {  # total CPU seconds of the pids given
  ps -o cputime= -p ${(j:,:)@} 2>/dev/null | awk '{n=split($1,a,":"); s=0; for(i=1;i<=n;i++) s=s*60+a[i]; t+=s} END{printf "%.2f", t+0}'
}
files_fp() {  # $1 uuid: transcript + subagent transcripts (path, mtime, size)
  local f out=""
  for f in $PROJECTS_DIR/*/$1.jsonl(N) $PROJECTS_DIR/*/$1/subagents/*.jsonl(N); do out+="$f:$(stat -f '%m:%z' "$f") "; done
  print -r -- "$out"
}
tree_changed() {  # anything in the project or the state dir (not .git, node_modules, our own bookkeeping) newer than the stamp?
  local hit
  hit=$(find "$PROJECT" "$LOGDIR" \( -name .git -o -name node_modules \) -prune -o -type f ! -name chain.log ! -name running ! -name state ! -name waiting ! -name .stamp -newer "$LOGDIR/.stamp" -print 2>/dev/null | head -1)
  touch "$LOGDIR/.stamp"
  [[ -n "$hit" ]]
}
# alive and not a zombie (kill -0 succeeds on an unreaped zombie, and zsh reaps its background jobs late)
is_alive() { local st; st=$(ps -o stat= -p "$1" 2>/dev/null); [[ -n "$st" && "$st" != Z* ]]; }
kill_tree() {  # same method as `stop`
  local pids=($1 $(descendants $1))
  kill -TERM $pids 2>/dev/null; sleep 2; kill -KILL $pids 2>/dev/null
}
run_claude() {  # $1 prompt text, $2 tag, $3 phase
  local text=$1 tag=$2 phase=$3
  local out="$LOGDIR/$tag.out" err="$LOGDIR/$tag.err"
  CL_UUID=$(uuidgen | tr 'A-Z' 'a-z'); CL_STALLED=0; CL_TIMEDOUT=0
  [[ -n "${U_SHOTS:-}" ]] && mkdir -p "$U_SHOTS"
  rm -f "$LOGDIR/$tag.stalled"; touch "$LOGDIR/.stamp"
  CL_T0=$EPOCHREALTIME
  # --add-dir lets the session write its generated handoff and evidence in the state dir under any permission mode.
  # It takes several values in the claude CLI, so it stays the last argument (the prompt is the value of -p).
  PALMFACE_AUTOPILOT=on CHAIN_NAME="$NAME" CHAIN_TAG="$tag" CHAIN_PHASE="$phase" CHAIN_SHOTS="${U_SHOTS:-}" "$CLAUDE" -p "$text" \
    --permission-mode "$PERM" $CL_MODEL --output-format text --name "chain-$NAME-$tag" \
    --session-id "$CL_UUID" --add-dir "$LOGDIR" < /dev/null > "$out" 2> "$err" &
  local cpid=$!
  typeset -F poll=$(( 300 / SC )) tick now last next stallsec=$(( STALL * 60 / SC )) tmo=$(( TIMEOUT / SC )) cpu cpu0 thr
  tick=$poll; (( tick > 1 )) && tick=1
  thr=$(( 3 / SC )); (( thr < 0.05 )) && thr=0.05
  local fp0 fp1 pids
  fp0=$(files_fp $CL_UUID); cpu0=$(cpu_secs $cpid $(descendants $cpid))
  last=$EPOCHREALTIME; next=$(( last + poll ))
  while is_alive $cpid; do
    sleep $tick
    now=$EPOCHREALTIME
    if (( now >= next )); then
      next=$(( now + poll )); local act=0
      fp1=$(files_fp $CL_UUID); [[ "$fp1" != "$fp0" ]] && act=1; fp0=$fp1
      tree_changed && act=1
      cpu=$(cpu_secs $cpid $(descendants $cpid))
      (( cpu - cpu0 > thr )) && act=1; cpu0=$cpu
      (( act )) && last=$now
    fi
    if (( TIMEOUT > 0 && now - CL_T0 > tmo )); then CL_TIMEDOUT=1; kill_tree $cpid; break; fi
    if (( STALL > 0 && now - last > stallsec )); then
      CL_STALLED=1
      print -r -- "stalled: no transcript, project-tree or CPU activity for $STALL min (virtual); killed $(date '+%F %T')" > "$LOGDIR/$tag.stalled"
      kill_tree $cpid; break
    fi
  done
  wait $cpid 2>/dev/null; CL_RC=$?
  (( CL_TIMEDOUT )) && CL_RC=124
  (( CL_STALLED )) && CL_RC=137
  CL_DUR=$(( EPOCHREALTIME - CL_T0 ))
}

# ---- environmental failures: classify from the .out/.err tail, wait, do not use retries
transcript_turns() {  # assistant turns in this session's transcript
  local f n=0 c
  for f in $PROJECTS_DIR/*/$1.jsonl(N); do c=$(grep -c '"type": *"assistant"' "$f" 2>/dev/null); n=$((n+c)); done
  print -r -- $n
}
classify_env() {  # $1 tag $2 rc -> prints usage|auth|network|unknown, or nothing for a work failure
  local txt; txt="$(tail -n 15 "$LOGDIR/$1.out" 2>/dev/null; tail -n 15 "$LOGDIR/$1.err" 2>/dev/null)"
  if print -r -- "$txt" | grep -qiE 'usage limit|limit reached|hit your .{0,40}limit|rate_limit|rate limit|\b429\b|overloaded|resets? ([A-Z][a-z]{2} [0-9]{1,2},? )?(at )?[0-9]'; then print usage; return; fi
  if print -r -- "$txt" | grep -qiE 'Failed to authenticate|authentication_error|Invalid API key|Please run /login|OAuth token has expired'; then print auth; return; fi
  if print -r -- "$txt" | grep -qiE 'ENOTFOUND|Can.t reach the API|Request timed out|ECONNRESET|ETIMEDOUT|EAI_AGAIN|ECONNREFUSED|fetch failed'; then print network; return; fi
  if (( CL_DUR < 90 )) && [[ "$(transcript_turns $CL_UUID)" == 0 ]]; then print unknown; return; fi
}
usage_wait_secs() {  # $1 tag. Seconds (virtual) to wait for a printed reset time, or empty when none can be read.
  local txt now ep h m ap tgt
  txt="$(tail -n 15 "$LOGDIR/$1.out" 2>/dev/null; tail -n 15 "$LOGDIR/$1.err" 2>/dev/null)"
  now=$EPOCHSECONDS
  ep=$(print -r -- "$txt" | grep -oE '(limit reached|usage limit)[^0-9]{0,6}\|?[0-9]{10}' | grep -oE '[0-9]{10}' | head -1)
  if [[ -n "$ep" ]]; then (( ep > now )) && print $(( ep - now + 60 )); return; fi
  local red='[Rr]esets? ([A-Z][a-z]{2}) ([0-9]{1,2}),? (at )?([0-9]{1,2})(:([0-9]{2}))? ?([aApP][mM])' y  # "resets Dec 7 at 5am"
  if [[ "$txt" =~ $red ]]; then
    y=$(date +%Y); h=$match[4]; m=${match[6]:-00}; ap=$match[7]
    tgt=$(LC_ALL=C date -j -f '%Y %b %d %I:%M %p' "$y $match[1] $match[2] $h:$m ${ap:u}" +%s 2>/dev/null) || return
    (( tgt < now - 86400 )) && { tgt=$(LC_ALL=C date -j -f '%Y %b %d %I:%M %p' "$((y+1)) $match[1] $match[2] $h:$m ${ap:u}" +%s 2>/dev/null) || return; }
    (( tgt > now )) && print $(( tgt - now + 60 ))
    return
  fi
  local re='[Rr]esets? (at )?([0-9]{1,2})(:([0-9]{2}))? ?([aApP][mM])'
  if [[ "$txt" =~ $re ]]; then
    h=$match[2]; m=${match[4]:-00}; ap=$match[5]
    tgt=$(date -j -f '%Y-%m-%d %I:%M %p' "$(date +%Y-%m-%d) $h:$m ${ap:u}" +%s 2>/dev/null) || return
    (( tgt <= now )) && tgt=$(( tgt + 86400 ))
    print $(( tgt - now + 60 ))
  fi
}
typeset -A ENV_TOTAL ENV_N ENV_NOTIFIED
usage_probe() {  # 0 when a 1-turn call with the chain's model answers "ok" (usage is back). The reply is never logged.
  local out d=$LOGDIR/probe; mkdir -p $d
  out=$(cd $d && PALMFACE_AUTOPILOT=on CHAIN_NAME=$NAME CHAIN_TAG=probe CHAIN_PHASE=probe \
    perl -e 'alarm shift; exec @ARGV' 120 $CLAUDE -p "Reply with the single word ok." --permission-mode "$PERM" $CL_MODEL --output-format text 2>&1)
  [[ ${out:l} == *ok* ]] && ! print -r -- "$out" | grep -qiE 'limit|rate|overloaded|429|error|credit'
}
PROBE_EVERY=${CHAIN_USAGE_PROBE_SECS:-1800}   # virtual seconds between usage probes during a long usage wait
env_wait() {  # $1 kind $2 unit tag (for the log) $3 file tag of the session that failed. Returns 1 when the cap for that kind is exhausted.
  local kind=$1 tag=$2 ftag=$3 cap secs
  local -a sched
  case $kind in
    usage)   cap=$((36*3600));;
    auth)    cap=$((12*3600)); sched=(15);;
    network) cap=$((8*3600));  sched=(2 10 30 60 60);;
    unknown) cap=$((24*3600)); sched=(5 15 30 60 60);;
  esac
  local n=${ENV_N[$kind]:-0}; ENV_N[$kind]=$((n+1))
  if [[ $kind == usage ]]; then
    secs=$(usage_wait_secs $ftag); [[ -z "$secs" ]] && secs=1800
  else
    local i=$(( n+1 )); (( i > ${#sched} )) && i=${#sched}
    secs=$(( sched[i] * 60 ))
  fi
  (( ${ENV_TOTAL[$kind]:-0} >= cap )) && return 1
  if [[ -z "${ENV_NOTIFIED[$kind]:-}" ]]; then
    ENV_NOTIFIED[$kind]=1
    notify "paused: $kind ($tag). Waiting and retrying automatically; this does not use up retries."
  fi
  log "$tag: environmental failure ($kind); waiting ~$((secs/60)) min (wait #$((n+1)), $((${ENV_TOTAL[$kind]:-0}/60)) min waited so far, cap $((cap/3600)) h); retries not consumed"
  echo "$kind until about $(date -v+${secs}S '+%F %T') ($tag)" > "$LOGDIR/waiting"
  if [[ $kind == usage ]] && (( secs > PROBE_EVERY )); then
    # A long usage wait (a weekly reset days away) checks every PROBE_EVERY whether usage is back early
    # (credits added, limit lifted), instead of sleeping through a reset that has already lifted.
    local left=$secs step
    while (( left > 0 )); do
      step=$(( left < PROBE_EVERY ? left : PROBE_EVERY ))
      vsleep $step; left=$(( left - step )); ENV_TOTAL[$kind]=$(( ${ENV_TOTAL[$kind]:-0} + step ))
      if (( left > 0 )) && usage_probe; then
        log "$tag: usage is back early (probe ok after ~$(( (secs - left) / 60 )) of ~$((secs/60)) min); resuming"
        break
      fi
    done
    rm -f "$LOGDIR/waiting"
    return 0
  fi
  vsleep $secs
  rm -f "$LOGDIR/waiting"
  ENV_TOTAL[$kind]=$(( ${ENV_TOTAL[$kind]:-0} + secs ))
  return 0
}
env_reset() { ENV_TOTAL=(); ENV_N=(); ENV_NOTIFIED=(); }

# ---- resume prompt, neutral across session types. $1 tag $2 prompt $3 handoff $4 label $5 reason $6 BEFORE $7 extra done-condition
write_resume() {
  local TAG=$1 PROMPT=$2 HANDOFF=$3 LABEL=$4 REASON=$5 BEFORE=$6 EXTRA=${7:-}
  local FILE="$LOGDIR/${TAG}-resume-${LABEL}.md"
  local HEAD_NOW=$(git rev-parse --short HEAD)
  {
    echo "cd $PROJECT. This is RESUME $LABEL of session ${TAG} (prompt $PROMPT). The previous run of this session stopped before it finished: $REASON. Do not start over and do not re-plan. Everything in the original prompt still applies except its \"Before this prompt\" git expectation, which is stale: the tree now stands at $HEAD_NOW."
    echo
    echo "## Read first, in this order"
    echo "1. $PROMPT (the original prompt: its read-first list, rules and closing section apply in full)."
    echo "2. $LOGDIR/chain.log, then $LOGDIR/${TAG}.err and the earlier resume logs if any (why it stopped), then $LOGDIR/${TAG}.out (the previous run's narration: what it finished, what it was waiting on)."
    echo "3. The commits since the session started, and the tree:"
    echo '```'
    git log --oneline "$BEFORE..HEAD" | cut -c1-160
    echo "--- git status --short"
    git status --short | head -40
    echo "--- git worktree list"
    git worktree list | tail -n +2
    echo '```'
    echo "4. Reports in the project's .handoff folder written by the previous run's subagents, and the uncommitted diffs in any worktree above: they may hold finished work. Review them against the spec before merging; never discard them unread. Remove a worktree with \`git worktree remove\` once its work is merged or rejected."
    echo
    echo "## Then"
    echo "Work out which tasks of the original prompt are done (committed, reviewed, ticked off) and which remain. Finish the remaining ones under the original prompt's rules, with the same per-task review and gate. Then do everything in the original prompt's closing section and write $HANDOFF. ${EXTRA}The chain checks for a new commit and for $HANDOFF; without them it will try once more or stop."
    echo
    echo "## Rules for a resumed session"
    echo "- Background subagents must write their reports to a file or send them with SendMessage; never wait on a subagent's final answer alone."
    echo "- If something is genuinely blocked, still write $HANDOFF, state the blocker in it, and stop. A handoff that says what is missing beats no handoff."
    echo "- Never remove a HUMAN GATE line; never touch live data; never ask anyone anything."
  } > "$FILE"
  echo "$FILE"
}

# ---- done test per session type. Prints the failure reason, or nothing when the session is done.
unit_reason() {  # $1 phase $2 HEAD at start $3 handoff $4 report $5 rc $6 epoch the session started
  local ph=$1 start=$2 hand=$3 rep=$4 rc=$5 t0=$6
  if (( CL_STALLED )); then print "stalled: no activity for $STALL min and killed by the watchdog"; return; fi
  if (( CL_TIMEDOUT )); then print "killed by the ${TIMEOUT}s wall clock"; return; fi
  [[ $rc -ne 0 ]] && { print "claude exited $rc"; return; }
  if [[ $ph == review ]]; then
    if [[ ! -f "$PROMPTDIR/REVIEW.md" ]] || (( $(stat -f %m "$PROMPTDIR/REVIEW.md") < t0 )); then print "$PROMPTDIR/REVIEW.md was not written"; fi
    return
  fi
  [[ "$(git rev-parse HEAD)" == "$start" ]] && { print "no commit was made"; return; }
  [[ ! -f "$hand" ]] && { print "$hand was not written"; return; }
  if [[ $ph == prove ]]; then read_report "$rep" || print "the prove report $rep is missing or does not end with the two machine lines (VERDICT: ... and COUNTS: ...)"; fi
}

# ---- the unit runner: one session type, with the recovery leg, env backoff and stall handling.
# in: U_TAG U_PHASE U_PROMPT U_HANDOFF U_REPORT, RECOVER/RBEFORE (first unit after a relaunch). out: return 0 | 5 | 11 | 12, U_WHY
run_unit() {
  local TAG=$U_TAG PH=$U_PHASE PROMPT=$U_PROMPT HAND=$U_HANDOFF REP=${U_REPORT:-}
  local ATTEMPT=0 REASON="" START AFTER T0 TEXT RTAG CUR_FILE="" ENVRES=0 EXTRA="" KIND LASTSTALL=0 UBEFORE
  U_WHY=""
  [[ $PH == prove ]] && EXTRA="The report $REP must end with the two machine lines exactly as the contract says. "
  if (( RECOVER )); then
    UBEFORE=$RBEFORE; RECOVER=0
    # the unit may have finished right before the chain was killed
    CL_STALLED=0; CL_TIMEDOUT=0
    if [[ $PH != review && -z "$(unit_reason $PH $UBEFORE "$HAND" "$REP" 0 0)" ]]; then log "$TAG: already complete when the chain was relaunched"; return 0; fi
    ATTEMPT=1; REASON="the chain was relaunched; the previous run of this session did not finish (see chain.log)"
    log "$TAG: relaunch, baseline $UBEFORE"
  else
    UBEFORE=$(git rev-parse HEAD)
    [[ $PH != build ]] && rm -f "$HAND"      # a stale generated handoff must not pass the done test
  fi
  [[ $PH != review ]] && state_write $UBEFORE
  while true; do
    if [[ $PH != review ]]; then power_wait || { U_WHY="power: still on battery or lid closed after 12 h"; return 12; }; fi
    if [[ -z "$CUR_FILE" && $ATTEMPT -eq 0 ]]; then
      CUR_FILE=$PROMPT; RTAG=$TAG
      log "$TAG: start at $(git rev-parse --short HEAD) ($PH, prompt $PROMPT, model ${MODEL:-claude's own})"
    elif [[ -z "$CUR_FILE" || -n "${NEWRESUME:-}" ]]; then
      NEWRESUME=""
      RTAG="${TAG}-resume-${ATTEMPT}"
      CUR_FILE=$(write_resume "$TAG" "$PROMPT" "$HAND" "$ATTEMPT" "$REASON" "$UBEFORE" "$EXTRA")
      RTAG="${TAG}-resume-${ATTEMPT}"
      log "$TAG: resume $ATTEMPT/$RETRIES at $(git rev-parse --short HEAD) (prompt $CUR_FILE)"
    fi
    TEXT=$(<"$CUR_FILE")
    START=$(git rev-parse HEAD); T0=$EPOCHSECONDS
    run_claude "$TEXT" "$RTAG" "$PH"
    AFTER=$(git rev-parse HEAD)
    log "$TAG: claude exit $CL_RC after $(printf '%.0f' $CL_DUR)s, HEAD $START -> $AFTER, handoff $([[ -f "$HAND" ]] && echo written || echo missing)$( ((CL_STALLED)) && echo ', STALLED')"
    # environmental failure: wait and rerun, no retry used
    if [[ $CL_RC -ne 0 && $CL_STALLED -eq 0 && $CL_TIMEDOUT -eq 0 ]]; then
      KIND=$(classify_env "$RTAG" $CL_RC)
      if [[ -n "$KIND" ]]; then
        if [[ -n "${NOENVWAIT:-}" ]] || ! env_wait $KIND $TAG $RTAG; then U_WHY="$KIND: environmental wait expired"; return 12; fi
        # same prompt again when nothing changed; otherwise a resume (labelled e<k>, not an attempt)
        if [[ "$(git rev-parse HEAD)" != "$START" || -n "$(dirty)" ]]; then
          ENVRES=$((ENVRES+1)); RTAG="${TAG}-resume-e${ENVRES}"
          CUR_FILE=$(write_resume "$TAG" "$PROMPT" "$HAND" "e${ENVRES}" "the API was unavailable ($KIND) and the session was cut off" "$UBEFORE" "$EXTRA")
          log "$TAG: resume e${ENVRES} after $KIND wait (prompt $CUR_FILE)"
        fi
        continue
      fi
    fi
    env_reset
    REASON=$(unit_reason $PH $START "$HAND" "$REP" $CL_RC $T0)
    LASTSTALL=$CL_STALLED
    if [[ -z "$REASON" ]]; then log "$TAG: done"; return 0; fi
    ATTEMPT=$((ATTEMPT+1))
    if [[ $ATTEMPT -gt $RETRIES ]]; then
      log "$TAG: $REASON; retries exhausted, stopping"; U_WHY="$TAG: $REASON"
      (( LASTSTALL )) && return 11
      return 5
    fi
    log "$TAG: $REASON; entering recovery leg"
    NEWRESUME=1; CUR_FILE=""
  done
}

# ---- finishing: review, notification, exit
bye() {  # $1 exit code $2 reason
  log "run ends: $2 (exit $1)"
  case $1 in 0|10) rm -f "$STATEFILE";; esac
  notify "$2 (exit $1)"
  exit $1
}
commit_file() {  # commit one file the chain itself wrote, when it lives inside the repo
  local f=$1 msg=$2
  [[ "$f" == "$PROJECT"/* ]] || return 0
  git add -- "$f" 2>/dev/null && git -c user.name="${GIT_AUTHOR_NAME:-chain}" -c user.email="${GIT_AUTHOR_EMAIL:-chain@localhost}" commit -q -m "$msg" -- "$f" 2>/dev/null
}
min_review() {  # $1 reason: a REVIEW.md written by the script itself, from the log, the handoffs and rounds.tsv
  local f="$PROMPTDIR/REVIEW.md" h
  {
    echo "# Review (minimal: the review session did not complete, so this was written by chain.sh)"
    echo
    echo "## Why it stopped"
    echo "$1"
    echo
    echo "## Handoffs"
    for h in $PROMPTDIR/${PREFIX}*-handoff.md(N) $LOGDIR/*-handoff.md(N); do echo "- $h"; done
    echo
    echo "## Proof rounds (N, round, verdict, A, B, C, D, time)"
    if [[ -f "$LOGDIR/rounds.tsv" ]]; then echo '```'; cat "$LOGDIR/rounds.tsv"; echo '```'; else echo "(no prove rounds ran)"; fi
    echo
    echo "## For you"
    if [[ -f "$PROMPTDIR/for-you.md" ]]; then echo "See $PROMPTDIR/for-you.md."; else echo "(none written)"; fi
    echo
    echo "## Commits since the run started"
    echo '```'; git log --oneline "$RUN_START_HEAD..HEAD" 2>/dev/null | head -40; echo '```'
    echo
    echo "## Log (last 40 lines of $LOGDIR/chain.log)"
    echo '```'; tail -n 40 "$LOGDIR/chain.log"; echo '```'
  } > "$f"
  commit_file "$f" "chain: review (minimal, written by chain.sh: $1)"
}
run_review() {  # $1 reason
  local reason=$1
  U_SHOTS=""; U_TAG="review"; U_PHASE=review; U_PROMPT="$LOGDIR/review-session-prompt.md"; U_HANDOFF="$LOGDIR/review-handoff.md"; U_REPORT=""
  PHASE=review; set_ph "$U_HANDOFF" "$reason"
  if ! render "$REFS/review-session.md" "$U_PROMPT"; then min_review "$reason"; return; fi
  rm -f "$U_HANDOFF"
  RECOVER=0
  local noenv=""; [[ "$reason" == environmental* ]] && noenv=1
  NOENVWAIT=$noenv run_unit; local rc=$?
  if (( rc != 0 )); then log "review session failed ($U_WHY); chain.sh writes a minimal REVIEW.md"; min_review "$reason; the review session failed: $U_WHY"; fi
}
finish() {  # $1 reason $2 exit code
  if [[ $REVIEWMODE == on ]]; then run_review "$1"; fi
  bye $2 "$1"
}
unit_failed() {  # $1 rc from run_unit
  case $1 in
    5)  finish "gave up: $U_WHY" 5;;
    11) finish "gave up: stalled out ($U_WHY)" 11;;
    12) finish "environmental wait expired: $U_WHY" 12;;
  esac
}
handoff_gate() {  # $1 handoff: finish with exit 10 when it has a GATE: line
  local g; g=$(grep -m1 -E '^GATE:' "$1" 2>/dev/null)
  [[ -n "$g" ]] && finish "gate: ${g#GATE:}" 10
  return 0
}
append_rounds_note() {  # $1 title, $2 body
  local f="$PROMPTDIR/for-you.md"
  { echo; echo "## $1"; echo "$2"; } >> "$f"
  commit_file "$f" "chain: $1"
}

# ---------------------------------------------------------------- position
N=""; PHASE=build; ROUND=1; RECOVER=0; RBEFORE=""; NEWRESUME=""
if [[ -n "$FROM" ]]; then
  N=$FROM
  rm -f "$STATEFILE"
  if [[ $RESUME -eq 1 ]]; then
    RECOVER=1
    RBEFORE=$(git log --format=%H -1 -- "$PROMPTDIR/${PREFIX}${N}-session-prompt.md")   # the commit that wrote this prompt
    log "${PREFIX}${N}: --resume, baseline $RBEFORE (commit that wrote the prompt)"
  fi
elif [[ -f "$STATEFILE" ]]; then
  for kv in ${=$(<"$STATEFILE")}; do
    case $kv in N=*) N=${kv#N=};; PHASE=*) PHASE=${kv#PHASE=};; ROUND=*) ROUND=${kv#ROUND=};; BEFORE=*) RBEFORE=${kv#BEFORE=};; esac
  done
  RECOVER=1
  log "resuming from state: N=$N PHASE=$PHASE ROUND=$ROUND baseline $RBEFORE"
else
  log "no position: nothing to run"; bye 0 "done (nothing to run)"
fi
[[ -z "$N" ]] && bye 67 "no position in the state file"   # like every other stop: one run-ends line, one notification, the state file kept

while true; do
  case $PHASE in
  build)
    PROMPT="$PROMPTDIR/${PREFIX}${N}-session-prompt.md"; HANDOFF="$PROMPTDIR/${PREFIX}${N}-handoff.md"
    if (( N > UNTIL )); then log "chain complete through ${PREFIX}${UNTIL}"; finish "done: every session through ${PREFIX}${UNTIL} ran" 0; fi
    if [[ ! -f "$PROMPT" ]]; then log "${PREFIX}${N}: no $PROMPT, chain ends"; finish "done: no prompt for ${PREFIX}${N}, the plan has run out" 0; fi
    if is_gate "$PROMPT"; then log "${PREFIX}${N}: HUMAN GATE in $PROMPT, stopping before it"; finish "gate: HUMAN GATE in ${PREFIX}${N}-session-prompt.md" 10; fi
    if (( ! RECOVER )) && [[ -n "$(dirty)" ]]; then
      log "${PREFIX}${N}: working tree not clean, stopping"; dirty | tee -a "$LOGDIR/chain.log"; bye 3 "dirty working tree before ${PREFIX}${N}"
    fi
    U_SHOTS=""; U_TAG="${PREFIX}${N}"; U_PHASE=build; U_PROMPT=$PROMPT; U_HANDOFF=$HANDOFF; U_REPORT=""
    run_unit; rc=$?; (( rc )) && unit_failed $rc
    handoff_gate "$HANDOFF"
    ROUND=1
    LAST=0
    if (( N >= UNTIL )) || [[ ! -f "$PROMPTDIR/${PREFIX}$((N+1))-session-prompt.md" ]] || is_gate "$PROMPTDIR/${PREFIX}$((N+1))-session-prompt.md"; then LAST=1; fi
    if [[ $PROVE == every ]] || [[ $PROVE == end && $LAST -eq 1 ]]; then PHASE=prove; else N=$((N+1)); fi
    ;;
  prove)
    TAG="${PREFIX}${N}-prove-${ROUND}"
    U_SHOTS="$LOGDIR/shots/$N-$ROUND"; U_TAG=$TAG; U_PHASE=prove; U_PROMPT="$LOGDIR/${TAG}-session-prompt.md"; U_HANDOFF="$LOGDIR/${TAG}-handoff.md"
    set_ph "$U_HANDOFF"; U_REPORT=${PH[REPORT]}
    if (( RECOVER )) && [[ -f "$U_PROMPT" ]]; then :; else
      mkdir -p "$LOGDIR/shots/$N-$ROUND"
      render "$REFS/prove-session.md" "$U_PROMPT" || finish "gave up: template references/prove-session.md missing" 5
    fi
    if is_gate "$U_PROMPT"; then finish "gate: HUMAN GATE in generated prompt $U_PROMPT" 10; fi
    run_unit; rc=$?; (( rc )) && unit_failed $rc
    handoff_gate "$U_HANDOFF"
    read_report "$U_REPORT"   # done test guarantees it parses
    V=$R_VERDICT; A=$R_A; B=$R_B; C=$R_C; D=$R_D
    if [[ $V == CLEAN && $((A+B)) -gt 0 ]]; then log "$TAG: report says CLEAN but A+B=$((A+B)); treating as FIXABLE"; V=FIXABLE; fi
    if [[ $V == FIXABLE && $((A+B)) -eq 0 ]]; then log "$TAG: report says FIXABLE but A+B=0; treating as CLEAN"; V=CLEAN; fi
    PREVAB=""
    if (( ROUND > 1 )); then PREVAB=$(awk -F'\t' -v n=$N -v r=$((ROUND-1)) '$1==n && $2==r {ab=$4+$5} END{if (ab!="") print ab}' "$LOGDIR/rounds.tsv" 2>/dev/null); fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' $N $ROUND $V $A $B $C $D "$(date '+%Y-%m-%dT%H:%M:%S')" >> "$LOGDIR/rounds.tsv"
    log "$TAG: verdict $V A=$A B=$B C=$C D=$D"
    case $V in
      BROKEN) finish "gate: prove $N-$ROUND says BROKEN (the thing does not run, or the failure is architectural); see $U_REPORT" 10;;
      CLEAN) N=$((N+1)); PHASE=build; ROUND=1;;
      FIXABLE)
        if [[ -n "$PREVAB" ]] && (( A+B >= PREVAB )); then
          log "$TAG: A+B did not shrink ($PREVAB -> $((A+B))); rounds stop, next build"
          append_rounds_note "Round stopped at $N-$ROUND" "A+B did not shrink: $PREVAB before, $((A+B)) after (A=$A B=$B C=$C D=$D). The loop stopped fixing here and moved on to the next build. Findings still open are in $U_REPORT."
          N=$((N+1)); PHASE=build; ROUND=1
        elif (( ROUND >= ROUNDS )); then
          log "$TAG: still FIXABLE at round $ROUND of $ROUNDS; rounds stop, next build"
          append_rounds_note "Round stopped at $N-$ROUND" "Still FIXABLE at the last allowed round ($ROUND of $ROUNDS): A=$A B=$B C=$C D=$D, A+B before: ${PREVAB:-none}. The loop stopped fixing here and moved on to the next build. Findings still open are in $U_REPORT."
          N=$((N+1)); PHASE=build; ROUND=1
        else
          PHASE=fix
        fi;;
    esac
    ;;
  fix)
    TAG="${PREFIX}${N}-fix-${ROUND}"
    U_SHOTS=""; U_TAG=$TAG; U_PHASE=fix; U_PROMPT="$LOGDIR/${TAG}-session-prompt.md"; U_HANDOFF="$LOGDIR/${TAG}-handoff.md"; U_REPORT=""
    set_ph "$U_HANDOFF"
    if (( RECOVER )) && [[ -f "$U_PROMPT" ]]; then :; else
      mkdir -p "$LOGDIR/fix-$N-$ROUND"
      render "$REFS/fix-session.md" "$U_PROMPT" || finish "gave up: template references/fix-session.md missing" 5
    fi
    if is_gate "$U_PROMPT"; then finish "gate: HUMAN GATE in generated prompt $U_PROMPT" 10; fi
    run_unit; rc=$?; (( rc )) && unit_failed $rc
    handoff_gate "$U_HANDOFF"
    ROUND=$((ROUND+1)); PHASE=prove
    ;;
  *) log "unknown phase $PHASE in state"; bye 67 "unknown phase $PHASE";;
  esac
  RECOVER=0
done
