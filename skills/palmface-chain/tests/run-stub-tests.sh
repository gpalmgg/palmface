#!/bin/zsh
# Stub tests for chain.sh. Never starts a real claude: CHAIN_CLAUDE is a stub (stub-claude.sh), every chain is
# named stubtest-*, tmux runs as its own private server, and HOME, the state dir, the transcript dir and the locks
# are scratch. Usage: run-stub-tests.sh [case ...]  (default: all). Prints one row per assertion:
#   PASS<TAB>case<TAB>assertion<TAB>evidence   FAIL<TAB>...   SKIP<TAB>case<TAB>reason
# Env: CHAIN_UNDER_TEST (default ../scripts/chain.sh), STUB_ROOT (scratch dir; default a new mktemp -d).
# tests/chain-stubs.sh runs it in a clean env and maps the rows to the kit's ok/FAIL/skip lines.
# Process checks (pgrep for chain-stubtest-*, stub-claude) see the whole machine: run one copy at a time (the
# kit's suites run under the heavy lock, one test process at a time).
setopt NO_NOMATCH
zmodload zsh/datetime
HERE=${0:A:h}
SCRIPTS=${HERE:h}/scripts
CHAIN_FILE=${CHAIN_UNDER_TEST:-$SCRIPTS/chain.sh}; CHAIN="zsh $CHAIN_FILE"
HEAVY=$SCRIPTS/heavy.sh
ROOT=${STUB_ROOT:-$(mktemp -d "${TMPDIR:-/tmp}/chain-stubtests.XXXXXX")}
mkdir -p $ROOT; ROOT=${ROOT:A}
rm -rf $ROOT/repos $ROOT/scen $ROOT/state $ROOT/projects $ROOT/locks $ROOT/home $ROOT/refs $ROOT/calls.log $ROOT/notes.log $ROOT/results.tsv
mkdir -p $ROOT/repos $ROOT/scen $ROOT/state $ROOT/projects $ROOT/locks $ROOT/home $ROOT/refs
cp $HERE/stub-claude.sh $ROOT/stub-claude; chmod +x $ROOT/stub-claude
cat > $ROOT/notify.sh <<'N'
#!/bin/zsh
print -r -- "$1|$2" >> ${0:A:h}/notes.log
N
chmod +x $ROOT/notify.sh
: > $ROOT/calls.log; : > $ROOT/notes.log
# The generated prompts' templates: the skill's own references when they are there, else minimal ones that use
# the same placeholders (enough for the loop; the references' own wording is not under test here).
if [[ -f ${HERE:h}/references/prove-session.md && -f ${HERE:h}/references/fix-session.md && -f ${HERE:h}/references/review-session.md ]]; then
  REFS=${HERE:h}/references
else
  REFS=$ROOT/refs
  print -r -- 'Prove {{PREFIX}}{{N}} round {{ROUND}} in {{PROJECT}}; plan {{PLAN_DIR}}; report {{REPORT}}; shots {{SHOTS}}; handoff {{HANDOFF}}; ledger {{LEDGER}}; for you {{FOR_YOU}}.' > $REFS/prove-session.md
  print -r -- 'Fix {{PREFIX}}{{N}} round {{ROUND}} from {{REPORT}}; handoff {{HANDOFF}}; build handoff {{BUILD_HANDOFF}}; rounds {{ROUNDS_TSV}}.' > $REFS/fix-session.md
  print -r -- 'Review the run in {{PROJECT}} ({{REASON}}); write {{PLAN_DIR}}/REVIEW.md; logs {{LOGDIR}}; handoff {{HANDOFF}}; for you {{FOR_YOU}}.' > $REFS/review-session.md
fi

export HOME=$ROOT/home   # the chain's state dir is $HOME/.claude/palmface/state/palmface-chain/<name>
unset CHAIN_STATE_ROOT CHAIN_IGNORE CHAIN_LAUNCHER_WS CHAIN_NAME CHAIN_TAG CHAIN_PHASE CHAIN_SHOTS
print -r -- "runner env: CMUX_WORKSPACE_ID=${CMUX_WORKSPACE_ID-unset}"   # tests/chain-stubs.sh checks the stale id reached the runner
unset -m 'CMUX_*'
export CHAIN_CLAUDE=$ROOT/stub-claude CHAIN_NOTIFY_CMD=$ROOT/notify.sh CHAIN_SKIP_POWER=1 CHAIN_TEST_SCALE=300
export CHAIN_PROJECTS_DIR=$ROOT/projects CHAIN_MAX_LIVE=50 HEAVY_LOCKS=$ROOT/locks CHAIN_REFERENCES=$REFS
export GIT_AUTHOR_NAME=chain GIT_AUTHOR_EMAIL=c@example.com GIT_COMMITTER_NAME=chain GIT_COMMITTER_EMAIL=c@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
# Its own tmux server: stub sessions stay off any tmux server of yours, where they would count toward the live-chain
# cap. Short path (socket names max ~104 chars); -f /dev/null so no tmux.conf runs here. Killed at the end.
export TMUX_TMPDIR=$(mktemp -d /tmp/stubtmux.XXXX); unset TMUX TMUX_PANE
[[ $TMUX_TMPDIR == /tmp/stubtmux.?* && -d $TMUX_TMPDIR ]] || { print -u2 "no private tmux dir; not running"; exit 1; }
TSOCK=$TMUX_TMPDIR/tmux-$(id -u)/default
cleanup() {  # only ever the private server, named by its socket path
  [[ $TMUX_TMPDIR == /tmp/stubtmux.?* ]] || return 0
  [[ -S $TSOCK ]] && tmux -S $TSOCK kill-server 2>/dev/null
  rm -f $TSOCK; rmdir ${TSOCK:h} $TMUX_TMPDIR 2>/dev/null
}
trap cleanup EXIT; trap 'cleanup; exit 130' INT TERM
tmux -f /dev/null new-session -d -s stubtest-hold 'sleep 3600'

PERM=acceptEdits
PASS=0; FAIL=0; SKIP=0
chk() {  # case, assertion, evidence, then a command whose exit status is the verdict
  local c=$1 d=$2 ev=${3//$'\n'/ | } T=$'\t'; shift 3
  ev=${ev:0:220}
  if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); print -r -- "PASS$T$c$T$d$T$ev" | tee -a $ROOT/results.tsv
  else FAIL=$((FAIL+1)); print -r -- "FAIL$T$c$T$d$T$ev" | tee -a $ROOT/results.tsv; fi
}
skp() { local T=$'\t'; SKIP=$((SKIP+1)); print -r -- "SKIP$T$1$T$2" | tee -a $ROOT/results.tsv; }   # case, reason
G() { git -c user.name=t -c user.email=t@example.com "$@"; }
mk_repo() {  # name n-prompts
  local R=$ROOT/repos/$1; rm -rf $R; mkdir -p $R/plan; cd $R; git -c init.defaultBranch=main init -q
  echo init > README
  for ((i=1;i<=$2;i++)); do echo "DO build $i" > plan/v$i-session-prompt.md; done
  echo "mode: run" > plan/prove.md
  G add -A; G commit -qm init; cd $ROOT
}
scen() { cat > $ROOT/scen/stubtest-$1.zsh; }
launch() {  # name, flags...
  local n=$1; shift; local R=$ROOT/repos/$n
  ${=CHAIN} run $R/plan --name stubtest-$n --permission-mode $PERM "$@" > $ROOT/repos/$n.launch 2>&1
}
await() {  # name [timeout s]
  local n=$1 t=${2:-150} s=$EPOCHSECONDS
  while tmux has-session -t "=chain-stubtest-$n" 2>/dev/null; do
    (( EPOCHSECONDS - s > t )) && { tmux kill-session -t "=chain-stubtest-$n"; echo "TIMEOUT $n" >&2; return 1; }
    sleep 0.5
  done
}
marker_of() { local i; for i in {1..40}; do [[ -s $(LOG $1)/running ]] && { cat $(LOG $1)/running; return; }; sleep 0.25; done; }   # the loop marker, once the loop has written it
LOG() { print -r -- $HOME/.claude/palmface/state/palmface-chain/stubtest-$1; }
rc_of() { grep -o 'chain exited [0-9]*' $(LOG $1)/chain.log | tail -1 | awk '{print $3}'; }
cnt() { grep -c -- "$2" $(LOG $1)/chain.log; }       # lines of chain.log matching
notes() { grep -c -- "$2" $ROOT/notes.log; }         # notifications matching (all chains)
calls() { grep -c -- "^stubtest-$1 $2 " $ROOT/calls.log; }
order_ok() {  # case, then tags in order must appear in chain.log "start at" / "resume" lines in that order
  local c=$1; shift; local prev=0 t ln
  for t in "$@"; do ln=$(grep -n -- "$t" $(LOG $c)/chain.log | head -1 | cut -d: -f1); [[ -n $ln ]] && (( ln > prev )) || return 1; prev=$ln; done
}
note_count_for() { grep -c "^chain stubtest-$1|.*$2" $ROOT/notes.log; }
nolive() { test -z "$(tmux ls 2>/dev/null | grep "chain-stubtest-$1")"; }
# ------------------------------------------------------------------ cases
c_syntax() {
  zsh -n $CHAIN_FILE; local a=$?
  chk syntax "zsh -n passes on chain.sh" "chain=$a" test $a -eq 0
}
c_contract() {  # the kit's safety contract, checked on the file and at launch (no tmux session, no claude started)
  local B="--dangerously-skip"; B+="-permissions"
  chk contract "the permission-bypass flag appears nowhere in chain.sh" "hits=$(grep -c -- "$B" $CHAIN_FILE)" test "$(grep -c -- "$B" $CHAIN_FILE)" = 0
  local W="op"; W+="us|AUTO"; W+="NOMOUS|nex"; W+="us|/Us"; W+="ers/"   # assembled here so this file holds none of them
  chk contract "no model pinned and no owner word or home path in chain.sh (the AC-5 list)" "$(grep -n -i -E "$W" $CHAIN_FILE | head -2)" test "$(grep -c -i -E "$W" $CHAIN_FILE)" = 0
  mk_repo contract 1; local R=$ROOT/repos/contract out r
  out=$(${=CHAIN} run $R/plan --name stubtest-contract 2>&1); r=$?
  chk contract "run without --permission-mode: exit 2 and says it is required" "rc=$r $out" test $r -eq 2 -a -n "$(print -r -- "$out" | grep 'permission-mode is required')"
  out=$(${=CHAIN} run $R/plan --name stubtest-contract --permission-mode 'x;rm' 2>&1); r=$?
  chk contract "a permission mode that is not a word is refused (exit 2)" "rc=$r $out" test $r -eq 2
  out=$(${=CHAIN} run $R/plan --name ../../escape --permission-mode $PERM 2>&1); r=$?
  chk contract "a chain name that could leave the state folder is refused (exit 2)" "rc=$r $out" test $r -eq 2
  chk contract "none of these started a tmux session or a claude, or wrote a state dir" "calls=$(grep -c '^stubtest-contract ' $ROOT/calls.log) dirs=$(ls $HOME/.claude/palmface/state/palmface-chain 2>/dev/null | tr '\n' ' ')" test "$(grep -c '^stubtest-contract ' $ROOT/calls.log)" = 0 -a ! -e $(LOG contract) -a ! -e $HOME/.claude/palmface/escape -a ! -e $HOME/.claude/palmface/state/palmface-chain/escape
  out=$(${=CHAIN} run $R/plan --name stubtest-contract --permission-mode $PERM --dry-run 2>&1); r=$?
  chk contract "dry run: exit 0, PALMFACE_AUTOPILOT=on and the mode on the session line, nothing started or written" "rc=$r $(print -r -- "$out" | grep '^would run (session' | cut -c1-120)" test $r -eq 0 -a -n "$(print -r -- "$out" | grep '^would run (session 1' | grep 'PALMFACE_AUTOPILOT=on .* -p .*--permission-mode acceptEdits')" -a ! -e $(LOG contract) -a -z "$(tmux ls 2>/dev/null | grep chain-stubtest-contract)"
}
c_help() {  # the --help text for --claude-bin reads as plain words
  local out; out=$(${=CHAIN} --help 2>&1)
  chk help "--help: --claude-bin is the claude to run, by default the first on PATH that is not cmux's own wrapper" "$(print -r -- "$out" | grep -- '--claude-bin')" test -n "$(print -r -- "$out" | grep -F -- "--claude-bin PATH       the claude to run (default: the first claude on your PATH that is not cmux's own wrapper)")"
}
c_nostate() {  # a state file with no N= ends like every other stop: one run-ends line, one notification, nothing removed
  local k body n
  for k in empty noN; do
    n=nostate$k; mk_repo $n 1; mkdir -p $(LOG $n)
    case $k in empty) : > $(LOG $n)/state;; noN) print -r -- "PHASE=build ROUND=1 BEFORE=x UPDATED=2026-12-13T00:00:00" > $(LOG $n)/state;; esac
    body=$(<$(LOG $n)/state)
    ${=CHAIN} _loop $ROOT/repos/$n/plan --project $ROOT/repos/$n --name stubtest-$n --permission-mode $PERM --prove off --review off > $ROOT/repos/$n.loop 2>&1; local r=$?
    chk nostate "$k state file: the loop exits 67 and logs run ends: no position in the state file (exit 67)" "rc=$r $(tail -2 $(LOG $n)/chain.log | tr '\n' '|')" test $r -eq 67 -a -n "$(grep -F 'run ends: no position in the state file (exit 67)' $(LOG $n)/chain.log)"
    chk nostate "$k state file: exactly one notification, and the state file is left as it was" "notes=$(note_count_for $n 'no position') state=$(<$(LOG $n)/state)" test "$(note_count_for $n 'no position in the state file')" = 1 -a -f $(LOG $n)/state -a "$(<$(LOG $n)/state)" = "$body"
  done
  chk nostate "state_write writes a temp file and moves it into place" "$(grep -n '^state_write()' $CHAIN_FILE | cut -c1-160)" test -n "$(grep -A2 '^state_write()' $CHAIN_FILE | grep 'mv -f')"
}
c_range() {  # --until before --from is refused; the printed loop command has no doubled space (dry runs and refusals only)
  mk_repo range 3; local R=$ROOT/repos/range out r
  out=$(${=CHAIN} run $R/plan --name stubtest-range --permission-mode $PERM --from 2 --until 1 --dry-run 2>&1); r=$?
  chk range "dry run --from 2 --until 1: exit 2, says --until is before --from, promises no session" "rc=$r $out" test $r -eq 2 -a -n "$(print -r -- "$out" | grep -- '--until 1 is before --from 2')" -a -z "$(print -r -- "$out" | grep '^would run')"
  out=$(${=CHAIN} run $R/plan --name stubtest-range --permission-mode $PERM --from 2 --until 1 2>&1); r=$?
  chk range "launch --from 2 --until 1: exit 2, no launch line, no tmux session, no state dir" "rc=$r $out" test $r -eq 2 -a -z "$(print -r -- "$out" | grep '^launching')" -a ! -e $(LOG range) -a -z "$(tmux ls 2>/dev/null | grep chain-stubtest-range)"
  out=$(${=CHAIN} _loop $R/plan --name stubtest-range --permission-mode $PERM --from 2 --until 1 2>&1); r=$?
  chk range "the loop itself refuses --from 2 --until 1 (exit 2) before it writes anything" "rc=$r $out" test $r -eq 2 -a ! -e $(LOG range)
  print "handoff v1" > $R/plan/v1-handoff.md; (cd $R; G add -A; G commit -qm h1)
  out=$(${=CHAIN} run $R/plan --name stubtest-range --permission-mode $PERM --until 1 --dry-run 2>&1); r=$?
  chk range "v1 handed off and --until 1: nothing to run (exit 67), no session promised" "rc=$r $out" test $r -eq 67 -a -z "$(print -r -- "$out" | grep '^would run')"
  out=$(${=CHAIN} run $R/plan --name stubtest-range --permission-mode $PERM --dry-run 2>&1); r=$?
  chk range "dry run without --until: the printed loop command has no doubled space" "rc=$r $(print -r -- "$out" | grep '^would run: tmux' | grep -o -- '--from.*--prefix')" test $r -eq 0 -a -n "$(print -r -- "$out" | grep '^would run: tmux')" -a -z "$(print -r -- "$out" | grep '^would run: tmux' | grep '  ')"
  mkdir -p $(LOG range); print -r -- $R/plan > $(LOG range)/prompt-dir
  print -r -- "N=2 PHASE=build ROUND=0 BEFORE=x UPDATED=2026-01-01T00:00:00" > $(LOG range)/state
  out=$(${=CHAIN} run $R/plan --name stubtest-range --permission-mode $PERM --dry-run 2>&1); r=$?
  chk range "dry run of a saved-position resume: the printed loop command has no doubled space" "rc=$r $(print -r -- "$out" | grep '^would run: tmux' | grep -o -- '--permission-mode.*--prefix')" test $r -eq 0 -a -n "$(print -r -- "$out" | grep '^would run: tmux')" -a -z "$(print -r -- "$out" | grep '^would run: tmux' | grep '  ')"
  out=$(${=CHAIN} run $R/plan --name stubtest-range --permission-mode $PERM --until 1 --dry-run 2>&1); r=$?
  chk range "dry run: a saved position (v2) past --until 1 is nothing to run (exit 67), no session promised" "rc=$r $out" test $r -eq 67 -a -z "$(print -r -- "$out" | grep '^would')"
  out=$(${=CHAIN} run $R/plan --name stubtest-range --permission-mode $PERM --until 1 2>&1); r=$?
  chk range "launch: a saved position past --until is refused the same way (67), no tmux session, the position kept" "rc=$r $out" test $r -eq 67 -a -z "$(print -r -- "$out" | grep '^launching')" -a -z "$(tmux ls 2>/dev/null | grep chain-stubtest-range)" -a -n "$(grep '^N=2 ' $(LOG range)/state 2>/dev/null)"
  print -r -- "N=3 PHASE=build ROUND=0 BEFORE=x UPDATED=2026-01-01T00:00:00" > $(LOG range)/state
  out=$(${=CHAIN} run $R/plan --name stubtest-range --permission-mode $PERM --until 3 --dry-run 2>&1); r=$?
  chk range "dry run of a saved position N=3: says would resume v3 (the real number), never the literal vN" "rc=$r $(print -r -- "$out" | grep '^dry run')" test $r -eq 0 -a -n "$(print -r -- "$out" | grep '^dry run: would resume v3 from')" -a -z "$(print -r -- "$out" | grep 'vN')"
  rm -rf $(LOG range)
}
warn_lines() { print -r -- "$1" | grep -c '^warning: .*prove.*may be denied tools'; }   # the pre-flight prove warning lines in an output
c_warn() {  # the pre-flight prove warning: --prove every|end under a mode other than bypassPermissions or auto (dry runs, one launch)
  mk_repo warn 1; local R=$ROOT/repos/warn out r m
  out=$(${=CHAIN} run $R/plan --name stubtest-warn --permission-mode acceptEdits --dry-run 2>&1); r=$?
  chk warn "acceptEdits with --prove every (the default): exactly one prove warning line (sessions may be denied tools)" "rc=$r $(print -r -- "$out" | grep '^warning')" test $r -eq 0 -a "$(warn_lines "$out")" = 1
  chk warn "the prove warning names the mode and the way out (allow rules, or --prove off), and the dry run still goes on" "$(print -r -- "$out" | grep '^warning' | cut -c1-200)" test -n "$(print -r -- "$out" | grep '^warning: ' | grep -- 'acceptEdits' | grep 'allow rules' | grep -- '--prove off')" -a -n "$(print -r -- "$out" | grep '^dry run: sessions v1\.\.v1')"
  out=$(${=CHAIN} run $R/plan --name stubtest-warn --permission-mode dontAsk --prove end --dry-run 2>&1); r=$?
  chk warn "dontAsk with --prove end: the prove warning names dontAsk" "rc=$r $(print -r -- "$out" | grep '^warning' | cut -c1-120)" test $r -eq 0 -a "$(warn_lines "$out")" = 1 -a -n "$(print -r -- "$out" | grep '^warning: ' | grep dontAsk)"
  for m in bypassPermissions auto; do
    out=$(${=CHAIN} run $R/plan --name stubtest-warn --permission-mode $m --prove every --dry-run 2>&1); r=$?
    chk warn "$m with --prove every: no prove warning" "rc=$r $(print -r -- "$out" | grep '^warning' | cut -c1-120)" test $r -eq 0 -a "$(warn_lines "$out")" = 0
  done
  out=$(${=CHAIN} run $R/plan --name stubtest-warn --permission-mode acceptEdits --prove off --dry-run 2>&1); r=$?
  chk warn "acceptEdits with --prove off: no prove warning" "rc=$r $(print -r -- "$out" | grep '^warning' | cut -c1-120)" test $r -eq 0 -a "$(warn_lines "$out")" = 0
  out=$(${=CHAIN} run $R/plan --name stubtest-warn --permission-mode acceptEdits --from 2 --until 1 2>&1); r=$?
  chk warn "a launch refused in pre-flight (exit 2) prints no prove warning" "rc=$r $(print -r -- "$out" | grep '^warning' | cut -c1-120)" test $r -eq 2 -a "$(warn_lines "$out")" = 0
  out=$(${=CHAIN} run $R/plan --name stubtest-warn --permission-mode acceptEdits --dry-run 2>&1)
  chk warn "the prove warning points at the installed skill's SKILL.md path, then --prove off" "$(print -r -- "$out" | grep '^warning' | cut -c80-260)" test -n "$(print -r -- "$out" | grep '^warning: ' | grep -F '(see ~/.claude/skills/palmface-chain/SKILL.md), or pass --prove off')"
  launch warn --review off; await warn
  chk warn "the launch line says resume: no (a word, not 0 or 1)" "$(grep '^launching' $ROOT/repos/warn.launch | grep -o 'resume[^,]*')" test -n "$(grep '^launching' $ROOT/repos/warn.launch | grep -F ', resume: no, ')" -a -z "$(grep '^launching' $ROOT/repos/warn.launch | grep -E 'resume [01],')"
  chk warn "a real launch under acceptEdits warns once before its launch line, and the run goes on (prove ran, exit 0)" "rc=$(rc_of warn) $(grep -n -E '^warning|^launching' $ROOT/repos/warn.launch | cut -c1-60 | tr '\n' '|')" test "$(warn_lines "$(cat $ROOT/repos/warn.launch)")" = 1 -a "$(grep -n '^warning: ' $ROOT/repos/warn.launch | head -1 | cut -d: -f1)" -lt "$(grep -n '^launching' $ROOT/repos/warn.launch | head -1 | cut -d: -f1)" -a "$(rc_of warn)" = 0 -a "$(grep -c '^stubtest-warn [^ ]* phase=prove' $ROOT/calls.log)" -ge 1
}
c_env() {  # build only: env, flags, state dir, transcript path facts
  mk_repo env 1; launch env --prove off --review off; await env
  chk env "run completes, exit 0" "rc=$(rc_of env)" test "$(rc_of env)" = 0
  chk env "session got PALMFACE_AUTOPILOT=on, bg-wait ceiling 0, --session-id, --name" "$(grep '^stubtest-env v1 ' $ROOT/calls.log)" grep -q '^stubtest-env v1 .*autopilot=on bgwait=0 mcp= uuid=yes name=chain-stubtest-env-v1' $ROOT/calls.log
  chk env "session got --permission-mode acceptEdits and no bypass flag, no MCP config" "$(grep '^stubtest-env v1 ' $ROOT/calls.log | grep -o 'perm=[^ ]* bypass=[0-9]')" grep -q '^stubtest-env v1 .*mcp= .*perm=acceptEdits bypass=0' $ROOT/calls.log
  chk env "no --model or --fallback-model when none was given" "$(grep '^stubtest-env v1 ' $ROOT/calls.log | grep -o 'model=[^ ]* fb=[^ ]*')" grep -q '^stubtest-env v1 .* model= fb= ' $ROOT/calls.log
  chk env "CHAIN_PHASE=build and CHAIN_TAG=v1 reached the session" "$(grep '^stubtest-env ' $ROOT/calls.log | head -1 | cut -c1-60)" grep -q '^stubtest-env v1 phase=build' $ROOT/calls.log
  chk env "the log is under the state dir (~/.claude/palmface/state/palmface-chain/<name>/chain.log), none in the repo" "$(ls $(LOG env) 2>&1 | tr '\n' ' ')" test -f $(LOG env)/chain.log -a -f $(LOG env)/v1.out -a ! -e $ROOT/repos/env/.handoff
  chk env "the session got that state dir as --add-dir (it writes generated handoffs there)" "$(grep '^stubtest-env v1 ' $ROOT/calls.log | grep -o 'adddir=[^ ]*')" grep -q "^stubtest-env v1 .*adddir=$(LOG env) " $ROOT/calls.log
  chk env "<statedir>/prompt-dir holds the absolute prompt dir" "$(cat $(LOG env)/prompt-dir 2>&1)" test "$(cat $(LOG env)/prompt-dir 2>/dev/null)" = "$ROOT/repos/env/plan"
  chk env "the state dir is the user's alone (umask 077)" "$(stat -f %Lp $(LOG env) 2>&1) $(stat -f %Lp $(LOG env)/chain.log 2>&1)" test "$(stat -f %Lp $(LOG env))" = 700 -a "$(stat -f %Lp $(LOG env)/chain.log)" = 600
  chk env "transcript written where the chain looks (uuid.jsonl under the projects dir)" "$(ls $ROOT/projects/-stub | head -1)" test -n "$(ls $ROOT/projects/-stub 2>/dev/null)"
  chk env "--prove off --review off: no prove, no review, still a notification on exit" "notes=$(notes env 'done')" grep -q '^chain stubtest-env|done' $ROOT/notes.log
  chk env "state file removed on a finished run; chain.log ends with run ends and chain exited" "$(tail -2 $(LOG env)/chain.log | tr '\n' '|')" test ! -f $(LOG env)/state -a -n "$(tail -2 $(LOG env)/chain.log | grep 'run ends: done.*(exit 0)')" -a "$(tail -1 $(LOG env)/chain.log)" = "chain exited 0"
}
c_model() {
  mk_repo model 1; launch model --model stub-model --fallback stub-fb --prove off --review off; await model
  chk model "--model and --fallback pass through as --model and --fallback-model" "$(grep '^stubtest-model v1 ' $ROOT/calls.log | grep -o 'model=[^ ]* fb=[^ ]*')" grep -q '^stubtest-model v1 .* model=stub-model fb=stub-fb ' $ROOT/calls.log
}
c_cmux() {  # stale cmux ids in the caller's env and in the tmux server's global env reach no session
  mk_repo cmux 1; scen cmux <<'S'
scenario() { [[ $1 == v1 ]] && tmux show-environment -t '=chain-stubtest-cmux' > $ROOT/cmux.sessionenv 2>&1; return 1; }
S
  tmux set-environment -g CMUX_WORKSPACE_ID STALE-FROM-TMUX-GLOBAL; tmux set-environment -g CMUX_SURFACE_ID stale-surface
  env CMUX_WORKSPACE_ID=stale-from-caller CMUX_SOCKET_PATH=$ROOT/fake-cmux.sock zsh $CHAIN_FILE run $ROOT/repos/cmux/plan --name stubtest-cmux --permission-mode $PERM --prove off --review off > $ROOT/repos/cmux.launch 2>&1
  await cmux
  tmux set-environment -gu CMUX_WORKSPACE_ID; tmux set-environment -gu CMUX_SURFACE_ID
  chk cmux "the session saw no CMUX_WORKSPACE_ID and no CMUX_SOCKET_PATH" "$(grep '^stubtest-cmux v1 ' $ROOT/calls.log | grep -o 'cmuxws=.*')" grep -q '^stubtest-cmux v1 .*cmuxws=unset cmuxsock=unset' $ROOT/calls.log
  chk cmux "the tmux session was created with CMUX_WORKSPACE_ID and CMUX_SURFACE_ID set empty (new-session -e)" "$(grep CMUX_ $ROOT/cmux.sessionenv 2>&1 | tr '\n' ' ')" test -n "$(grep -x 'CMUX_WORKSPACE_ID=' $ROOT/cmux.sessionenv)" -a -n "$(grep -x 'CMUX_SURFACE_ID=' $ROOT/cmux.sessionenv)" -a -n "$(grep -x 'CMUX_SOCKET_PATH=' $ROOT/cmux.sessionenv)"
  chk cmux "run exits 0, and a non-UUID workspace id writes no launcher file" "rc=$(rc_of cmux) $(ls $(LOG cmux) | tr '\n' ' ')" test "$(rc_of cmux)" = 0 -a ! -e $(LOG cmux)/launcher
}
c_samename() {  # the same chain name from another prompt dir is refused; the first one's state is untouched
  mk_repo samename 1; launch samename --prove off --review off; await samename
  mk_repo samename2 1
  local out r; out=$(${=CHAIN} run $ROOT/repos/samename2/plan --name stubtest-samename --permission-mode $PERM --prove off --review off 2>&1); r=$?
  chk samename "run with a name another prompt dir owns: exit 68 and says whose it is" "rc=$r $out" test $r -eq 68 -a -n "$(print -r -- "$out" | grep "belongs to $ROOT/repos/samename/plan")"
  out=$(${=CHAIN} run $ROOT/repos/samename2/plan --name stubtest-samename --permission-mode $PERM --dry-run 2>&1); r=$?
  chk samename "the dry run refuses it the same way (exit 68)" "rc=$r" test $r -eq 68
  chk samename "the owner's prompt-dir and log are unchanged, and no session ran for the second repo" "$(cat $(LOG samename)/prompt-dir)" test "$(cat $(LOG samename)/prompt-dir)" = "$ROOT/repos/samename/plan" -a "$(grep -c '^stubtest-samename v1 ' $ROOT/calls.log)" = 1 -a "$(rc_of samename)" = 0
  out=$(${=CHAIN} status $ROOT/repos/samename2/plan --name stubtest-samename 2>&1); r=$?
  chk samename "status with that name from the other dir says where the chain came from" "rc=$r $(print -r -- "$out" | head -2 | tr '\n' '|')" test $r -eq 0 -a -n "$(print -r -- "$out" | grep 'was launched from')"
}
c_spaces() {  # a repo and a prompt dir with spaces in their paths; a basename with a space needs --name
  local R="$ROOT/repos/sp ace"; rm -rf "$R"; mkdir -p "$R/my plan" "$R/plan"; cd "$R"; git -c init.defaultBranch=main init -q
  echo init > README; echo "DO build 1" > plan/v1-session-prompt.md; echo "DO build 1" > "my plan/v1-session-prompt.md"
  G add -A; G commit -qm init; cd $ROOT
  local out r; out=$(${=CHAIN} run "$R/my plan" --permission-mode $PERM --dry-run 2>&1); r=$?
  chk spaces "a prompt dir whose name has a space, with no --name: exit 2 and asks for --name" "rc=$r $(print -r -- "$out" | head -1)" test $r -eq 2 -a -n "$(print -r -- "$out" | grep -- '--name')"
  ${=CHAIN} run "$R/plan" --name stubtest-spaces --permission-mode $PERM --prove off --review off > $ROOT/repos/spaces.launch 2>&1
  await spaces
  chk spaces "a repo path with a space: the chain runs in it and exits 0" "rc=$(rc_of spaces) $(grep -o 'cwd=[^=]*' $ROOT/calls.log | grep 'sp ace' | head -1)" test "$(rc_of spaces)" = 0 -a "$(cat $(LOG spaces)/prompt-dir)" = "$R/plan" -a "$(grep -c '^stubtest-spaces v1 ' $ROOT/calls.log)" = 1
}
c_twelve() {
  mk_repo twelve 12; launch twelve --prove off --review off; await twelve 200
  chk twelve "12 build prompts all run" "rc=$(rc_of twelve) sessions=$(grep -c '^stubtest-twelve v[0-9]* phase=build' $ROOT/calls.log)" test "$(grep -c '^stubtest-twelve v[0-9]* phase=build' $ROOT/calls.log)" = 12
  chk twelve "exit 0 and chain complete" "$(tail -3 $(LOG twelve)/chain.log | tr '\n' '|')" test "$(rc_of twelve)" = 0
}
c_net() {
  mk_repo net 1; scen net <<'S'
scenario() { case "$1:$2" in v1:1|v1:2) fail_net;; esac; return 1; }
S
  launch net --prove off --review off; await net
  chk net "ENOTFOUND twice then OK: finishes, exit 0" "rc=$(rc_of net)" test "$(rc_of net)" = 0
  chk net "two waits logged (network)" "waits=$(cnt net 'environmental failure (network)')" test "$(cnt net 'environmental failure (network)')" = 2
  chk net "retries not consumed (no resume leg)" "resume lines=$(cnt net 'entering recovery leg')" test "$(cnt net 'entering recovery leg')" = 0
  chk net "same session ran 3 times (rerun, not resume)" "calls=$(grep -c '^stubtest-net v1 ' $ROOT/calls.log)" test "$(grep -c '^stubtest-net v1 ' $ROOT/calls.log)" = 3
  chk net "one notification for the wait kind" "$(grep -c 'stubtest-net|paused: network' $ROOT/notes.log)" test "$(grep -c 'stubtest-net|paused: network' $ROOT/notes.log)" = 1
}
c_usage_time() {  # printed reset time a couple of minutes ahead
  local when=$(date -v+2M '+%-I:%M%p' | tr 'APM' 'apm')
  mk_repo usaget 1; scen usaget <<S
scenario() { case "\$1:\$2" in v1:1) fail_usage "Your limit resets $when";; esac; return 1; }
S
  launch usaget --prove off --review off; await usaget
  chk usaget "usage limit with a printed reset time then OK: exit 0" "reset text '$when', rc=$(rc_of usaget)" test "$(rc_of usaget)" = 0
  chk usaget "one wait logged as usage, parsed time (not the 30 min poll)" "$(grep 'environmental failure (usage)' $(LOG usaget)/chain.log | cut -c1-150)" grep -qE 'usage\); waiting ~[0-3] min' $(LOG usaget)/chain.log
  chk usaget "exactly one notification" "n=$(grep -c 'stubtest-usaget|paused: usage' $ROOT/notes.log)" test "$(grep -c 'stubtest-usaget|paused: usage' $ROOT/notes.log)" = 1
  chk usaget "no retry consumed" "$(cnt usaget 'entering recovery leg')" test "$(cnt usaget 'entering recovery leg')" = 0
}
c_usage_model() {  # the CLI's per-model wording with a dated reset ("hit your <model> limit · resets Dec 7 at 5am")
  local when=$(LC_ALL=C date -v+2M '+%b %-d at %-I:%M%p' | sed 's/AM$/am/;s/PM$/pm/')
  mk_repo usagem 1; scen usagem <<S
scenario() { case "\$1:\$2" in v1:1) fail_raw "You've hit your Fable limit · resets $when (UTC). Switch to another model, or manage usage credits at https://claude.ai/settings/usage, to continue.";; esac; return 1; }
S
  launch usagem --prove off --review off; await usagem
  chk usagem "per-model limit with a dated reset, then OK: exit 0" "reset text '$when', rc=$(rc_of usagem)" test "$(rc_of usagem)" = 0
  chk usagem "classified as usage, dated time parsed (not the 30 min poll)" "$(grep 'environmental failure' $(LOG usagem)/chain.log | cut -c1-150)" grep -qE 'usage\); waiting ~[0-3] min' $(LOG usagem)/chain.log
  chk usagem "no retry consumed" "$(cnt usagem 'entering recovery leg')" test "$(cnt usagem 'entering recovery leg')" = 0
}
c_usage_poll() {  # no time printed: 30-min polls, two limit hits, still one notification
  mk_repo usagep 1; scen usagep <<'S'
scenario() { case "$1:$2" in v1:1|v1:2) fail_usage "";; esac; return 1; }
S
  launch usagep --prove off --review off; await usagep
  chk usagep "usage limit without a time: 30-min polls, then OK" "$(grep 'environmental failure (usage)' $(LOG usagep)/chain.log | cut -c1-140 | tr '\n' '|')" grep -q 'waiting ~30 min' $(LOG usagep)/chain.log
  chk usagep "two waits, one notification (per kind)" "waits=$(cnt usagep 'environmental failure (usage)') notes=$(grep -c 'stubtest-usagep|paused: usage' $ROOT/notes.log)" test "$(cnt usagep 'environmental failure (usage)')" = 2 -a "$(grep -c 'stubtest-usagep|paused: usage' $ROOT/notes.log)" = 1
  chk usagep "exit 0" "rc=$(rc_of usagep)" test "$(rc_of usagep)" = 0
}
c_usage_early() {  # a weekly reset days away, but usage comes back early: a probe sees it and the chain resumes
  local when=$(LC_ALL=C date -v+3d '+%b %-d at %-I:%M%p' | sed 's/AM$/am/;s/PM$/pm/')
  mk_repo usagee 1; scen usagee <<S
scenario() { case "\$1:\$2" in
  v1:1) fail_raw "You've hit your weekly limit · resets $when (UTC) · out of usage credits";;
  probe:1) fail_raw "You've hit your weekly limit · resets $when (UTC) · out of usage credits";;
  probe:2) print ok; exit 0;;
esac; return 1; }
S
  launch usagee --prove off --review off; await usagee 90
  chk usagee "weekly reset 3 days away, usage back early: exit 0 long before the reset" "reset text '$when', rc=$(rc_of usagee)" test "$(rc_of usagee)" = 0
  chk usagee "two probes: the first still limited, the second ok, and the early resume is logged" "probes=$(grep -c '^stubtest-usagee probe' $ROOT/calls.log) $(grep 'usage is back early' $(LOG usagee)/chain.log | cut -c1-120)" test "$(grep -c '^stubtest-usagee probe' $ROOT/calls.log)" = 2 -a "$(cnt usagee 'usage is back early')" = 1
  chk usagee "no retry consumed; the probes carried the permission mode" "$(cnt usagee 'entering recovery leg') $(grep '^stubtest-usagee probe' $ROOT/calls.log | grep -o 'perm=[^ ]*' | sort -u | tr '\n' ' ')" test "$(cnt usagee 'entering recovery leg')" = 0 -a "$(grep '^stubtest-usagee probe' $ROOT/calls.log | grep -c 'perm=acceptEdits')" = 2
}
c_unknown() {
  mk_repo unknown 1; scen unknown <<'S'
scenario() { case "$1:$2" in v1:1) fail_unknown;; esac; return 1; }
S
  launch unknown --prove off --review off; await unknown
  chk unknown "unknown fast failure (non-zero, fast, no transcript turns) is treated as environmental" "$(grep 'environmental' $(LOG unknown)/chain.log | cut -c1-140)" grep -q 'environmental failure (unknown)' $(LOG unknown)/chain.log
  chk unknown "5 min first backoff, retries not consumed, then OK" "rc=$(rc_of unknown) recovery=$(cnt unknown 'entering recovery leg')" test "$(rc_of unknown)" = 0 -a "$(cnt unknown 'entering recovery leg')" = 0
}
c_auth() {
  mk_repo auth 1; scen auth <<'S'
scenario() { case "$1:$2" in v1:1|v1:2) fail_auth;; esac; return 1; }
S
  launch auth --prove off --review off; await auth
  chk auth "auth error: waits (15 min schedule), one notification" "waits=$(cnt auth 'environmental failure (auth)') notes=$(grep -c 'stubtest-auth|paused: auth' $ROOT/notes.log)" test "$(cnt auth 'environmental failure (auth)')" = 2 -a "$(grep -c 'stubtest-auth|paused: auth' $ROOT/notes.log)" = 1
  chk auth "finishes after the waits, exit 0, no retry used" "rc=$(rc_of auth)" test "$(rc_of auth)" = 0 -a "$(cnt auth 'entering recovery leg')" = 0
}
c_work() {  # a work failure uses --retries; exhausted -> exit 5, review still runs
  mk_repo work 1; scen work <<'S'
scenario() { case "$1" in v1|v1-resume-*) fail_work;; esac; return 1; }
S
  launch work --prove off --retries 1; await work
  chk work "work failure retries once (resume 1/1) then gives up, exit 5" "rc=$(rc_of work)" test "$(rc_of work)" = 5 -a "$(cnt work 'resume 1/1')" = 1
  chk work "the review still runs after giving up" "calls=$(grep -c '^stubtest-work review ' $ROOT/calls.log) REVIEW.md=$(ls $ROOT/repos/work/plan/REVIEW.md 2>&1 | tail -1)" test -f $ROOT/repos/work/plan/REVIEW.md -a "$(grep -c '^stubtest-work review ' $ROOT/calls.log)" -ge 1
  chk work "notification carries the reason" "$(grep 'stubtest-work|' $ROOT/notes.log | tail -1)" grep -q 'stubtest-work|gave up' $ROOT/notes.log
  chk work "state kept after giving up (relaunch can resume)" "$(cat $(LOG work)/state)" test -f $(LOG work)/state
}
c_stall() {
  mk_repo stall 1; scen stall <<'S'
scenario() { case "$1" in v1) hang;; esac; return 1; }
S
  launch stall --prove off --review off --stall 45; local mk; mk=$(marker_of stall); await stall 90
  chk stall "loop marker without --until has an open end (v1..) and no 999" "$mk" test -n "$mk" -a -z "$(print -r -- $mk | grep 999)" -a "$(print -r -- $mk | awk '{print $NF}')" = 'v1..'
  chk stall "silent sleep with no CPU is killed at the stall limit" "$(cat $(LOG stall)/v1.stalled 2>&1 | cut -c1-120)" test -f $(LOG stall)/v1.stalled
  chk stall "logged STALLED and the stall counted as a retry (resume 1/2)" "$(grep -E 'STALLED|resume 1' $(LOG stall)/chain.log | cut -c1-120 | tr '\n' '|')" grep -q 'resume 1/2' $(LOG stall)/chain.log
  chk stall "recovery leg then finished the session, exit 0" "rc=$(rc_of stall)" test "$(rc_of stall)" = 0
  chk stall "killed stub left nothing running" "$(pgrep -fl 'stub-claude.*stubtest-stall' | head -2)" test -z "$(pgrep -f 'stub-claude.*chain-stubtest-stall-v1 ')"
}
c_timeout() {  # --timeout is the wall-clock backstop: a hung session is killed, it counts as a retry, and it is no stall
  mk_repo timeout 1; scen timeout <<'S'
scenario() { case "$1" in v1) hang;; esac; return 1; }
S
  mk_repo tmo0 1; scen tmo0 <<'S'
scenario() { case "$1" in v1|v1-resume-*) hang;; esac; return 1; }
S
  launch timeout --prove off --review off --stall 0 --timeout 1800; await timeout 90
  chk timeout "a session past --timeout 1800 (6 s at the test scale) is killed: claude exit 124, the wall clock named" "$(grep -E 'claude exit 124|wall clock' $(LOG timeout)/chain.log | cut -c1-110 | tr '\n' '|')" test -n "$(grep 'v1: claude exit 124' $(LOG timeout)/chain.log)" -a -n "$(grep 'v1: killed by the 1800s wall clock; entering recovery leg' $(LOG timeout)/chain.log)"
  chk timeout "the kill counts as a retry: resume 1/2, and the resume prompt says the wall clock stopped it" "$(grep 'resume 1/2' $(LOG timeout)/chain.log | cut -c1-90)" test -n "$(grep 'v1: resume 1/2' $(LOG timeout)/chain.log)" -a -n "$(grep -l 'killed by the 1800s wall clock' $(LOG timeout)/v1-resume-1.md 2>/dev/null)"
  chk timeout "a wall-clock kill is not a stall (no .stalled file, no STALLED), and the recovery leg finished: exit 0" "rc=$(rc_of timeout) $(ls $(LOG timeout) | tr '\n' ' ')" test "$(rc_of timeout)" = 0 -a ! -e $(LOG timeout)/v1.stalled -a -z "$(grep STALLED $(LOG timeout)/chain.log)"
  launch tmo0 --prove off --review off --stall 0 --timeout 1800 --retries 0; await tmo0 90
  chk timeout "with --retries 0 a wall-clock kill gives up with exit 5 (a stall would be 11)" "rc=$(rc_of tmo0) $(grep 'retries exhausted' $(LOG tmo0)/chain.log | cut -c1-90)" test "$(rc_of tmo0)" = 5 -a -n "$(grep 'v1: killed by the 1800s wall clock; retries exhausted' $(LOG tmo0)/chain.log)"
  chk timeout "the killed stubs left nothing running" "$(pgrep -fl 'stub-claude.*stubtest-t' | head -2)" test -z "$(pgrep -f 'stub-claude.*chain-stubtest-(timeout|tmo0)-')"
}
c_cpu() {
  mk_repo cpu 1; scen cpu <<'S'
scenario() { case "$1" in v1) busy 20; ok_build;; esac; return 1; }
S
  launch cpu --prove off --review off --stall 45 --until 1; local mk; mk=$(marker_of cpu); await cpu 120   # 45 min / 300 = 9 s; the stub burns CPU for 20 s without writing a file
  chk cpu "loop marker with --until 1 reads v1..v1 (a known total), no 999" "$mk" test "$(print -r -- $mk | awk '{print $NF}')" = 'v1..v1'
  chk cpu "CPU busy with no file writes for 2x the stall limit is not killed" "stalled=$(ls $(LOG cpu)/*.stalled 2>/dev/null | wc -l) rc=$(rc_of cpu)" test ! -f $(LOG cpu)/v1.stalled -a "$(rc_of cpu)" = 0
  chk cpu "single attempt (no resume)" "calls=$(grep -c '^stubtest-cpu v1 ' $ROOT/calls.log)" test "$(grep -c '^stubtest-cpu v1 ' $ROOT/calls.log)" = 1
}
c_loop() {  # build -> prove FIXABLE A=2 -> fix -> prove FIXABLE A=2 (no shrink) -> rounds stop -> next build -> prove CLEAN -> review -> 0
  mk_repo loop 2; scen loop <<'S'
scenario() { case "$1" in
  v1-prove-1) ok_prove FIXABLE 2 0 1 1;;
  v1-prove-2) ok_prove FIXABLE 2 0 1 1;;
  v2-prove-1) ok_prove CLEAN 0 0;;
esac; return 1; }
S
  launch loop; await loop 200
  chk loop "the launch line names the real last session (v1..v2), never the v999 bound" "$(grep launching $ROOT/repos/loop.launch | cut -c1-70)" grep -q 'launching chain-stubtest-loop: v1\.\.v2 from' $ROOT/repos/loop.launch
  chk loop "exit 0" "rc=$(rc_of loop)" test "$(rc_of loop)" = 0
  chk loop "order: build1 prove1 fix1 prove2 build2 prove(2-1) review" "$(grep -E ': start at' $(LOG loop)/chain.log | sed 's/.* \(v[0-9a-z-]*\): start.*/\1/' | tr '\n' ' ')" order_ok loop 'v1: start' 'v1-prove-1: start' 'v1-fix-1: start' 'v1-prove-2: start' 'v2: start' 'v2-prove-1: start' 'review: start'
  chk loop "no fix after the non-shrinking round (only one fix session)" "fix calls=$(grep -c '^stubtest-loop v[0-9]*-fix' $ROOT/calls.log)" test "$(grep -c '^stubtest-loop v[0-9]*-fix' $ROOT/calls.log)" = 1
  chk loop "rounds.tsv has 3 rows with counts" "$(cat $(LOG loop)/rounds.tsv | cut -f1-7 | tr '\t' ',' | tr '\n' ' ')" test "$(wc -l < $(LOG loop)/rounds.tsv | tr -d ' ')" = 3
  chk loop "must-shrink note appended to for-you.md and committed" "$(grep -c 'Round stopped at 1-2' $ROOT/repos/loop/plan/for-you.md)" grep -q 'Round stopped at 1-2' $ROOT/repos/loop/plan/for-you.md
  chk loop "for-you.md is committed (tree clean afterwards)" "status=$(cd $ROOT/repos/loop; git status --porcelain | wc -l)" test -z "$(cd $ROOT/repos/loop; git status --porcelain)"
  chk loop "review ran last and wrote REVIEW.md" "$(ls $ROOT/repos/loop/plan/REVIEW.md)" test -f $ROOT/repos/loop/plan/REVIEW.md
  chk loop "no unreplaced {{placeholders}} in any generated prompt" "$(grep -c '^stubtest-loop .*unreplaced=1' $ROOT/calls.log)" test "$(grep -c '^stubtest-loop .*unreplaced=1' $ROOT/calls.log)" = 0
  chk loop "no session got an MCP config, and every one got the permission mode" "mcp=$(grep '^stubtest-loop' $ROOT/calls.log | grep -c 'mcp=yes') perm=$(grep '^stubtest-loop' $ROOT/calls.log | grep -vc 'perm=acceptEdits bypass=0')" test "$(grep '^stubtest-loop' $ROOT/calls.log | grep -c 'mcp=yes')" = 0 -a "$(grep '^stubtest-loop' $ROOT/calls.log | grep -vc 'perm=acceptEdits bypass=0')" = 0
  chk loop "prove sessions got CHAIN_SHOTS (dir created before the session, under the state dir), others none" "$(ls -d $(LOG loop)/shots/* | head -3 | tr '\n' ' ')" test -d $(LOG loop)/shots/1-1 -a "$(grep -c '^stubtest-loop v[0-9]*-prove-[0-9]* .*shots=yes' $ROOT/calls.log)" = 3 -a "$(grep '^stubtest-loop' $ROOT/calls.log | grep -v phase=prove | grep -c 'shots=yes')" = 0
  chk loop "an untracked OUTBOX.md does not trip the dirty check" "$(grep -c 'not clean' $(LOG loop)/chain.log)" test "$(grep -c 'not clean' $(LOG loop)/chain.log)" = 0
  chk loop "every phase reached CHAIN_PHASE (build, prove, fix, review)" "$(grep '^stubtest-loop' $ROOT/calls.log | sed 's/.*phase=\([a-z]*\).*/\1/' | sort -u | tr '\n' ' ')" test "$(grep '^stubtest-loop' $ROOT/calls.log | sed 's/.*phase=\([a-z]*\).*/\1/' | sort -u | tr '\n' ' ')" = "build fix prove review "
  chk loop "exactly one notification on exit, reason 'done'" "$(grep -c '^chain stubtest-loop|' $ROOT/notes.log)" test "$(grep -c '^chain stubtest-loop|done' $ROOT/notes.log)" = 1
}
c_shrink() {  # A 3 -> fix -> A 1 -> fix -> CLEAN, then max-rounds
  mk_repo shrink 1; scen shrink <<'S'
scenario() { case "$1" in
  v1-prove-1) ok_prove FIXABLE 3 0;;
  v1-prove-2) ok_prove FIXABLE 1 0;;
  v1-prove-3) ok_prove CLEAN 0 0;;
esac; return 1; }
S
  launch shrink --review off; await shrink 150
  chk shrink "shrinking rounds keep going to CLEAN (two fixes), exit 0" "rc=$(rc_of shrink) fixes=$(grep -c '^stubtest-shrink v1-fix' $ROOT/calls.log)" test "$(rc_of shrink)" = 0 -a "$(grep -c '^stubtest-shrink v1-fix' $ROOT/calls.log)" = 2
  mk_repo maxr 1; scen maxr <<'S'
scenario() { case "$1" in
  v1-prove-1) ok_prove FIXABLE 3 0;;
  v1-prove-2) ok_prove FIXABLE 1 0;;
esac; return 1; }
S
  launch maxr --review off --rounds 2; await maxr 150
  chk maxr "--rounds 2: still FIXABLE at round 2 stops the rounds (max-rounds rule), note appended" "$(tail -2 $ROOT/repos/maxr/plan/for-you.md | tr '\n' ' ' | cut -c1-140)" grep -q 'last allowed round' $ROOT/repos/maxr/plan/for-you.md
  chk maxr "no third prove, exit 0" "proves=$(grep -c '^stubtest-maxr v1-prove' $ROOT/calls.log) rc=$(rc_of maxr)" test "$(grep -c '^stubtest-maxr v1-prove' $ROOT/calls.log)" = 2 -a "$(rc_of maxr)" = 0
}
c_nolines() {
  mk_repo nolines 2; scen nolines <<'S'
scenario() { case "$1" in
  v1-prove-1) ok_prove FIXABLE 1 0 0 0 nolines;;
  v1-prove-1-resume-1) ok_prove CLEAN 0 0;;
esac; return 1; }
S
  launch nolines --review off; await nolines 150
  chk nolines "prove report without machine lines = failed session, recovery leg (not clean)" "$(grep -E 'machine lines|resume' $(LOG nolines)/chain.log | head -2 | cut -c1-150 | tr '\n' '|')" grep -q 'does not end with the two machine lines' $(LOG nolines)/chain.log
  chk nolines "resume ran as v1-prove-1-resume-1 and then the loop went on to build 2" "rc=$(rc_of nolines)" test -n "$(grep '^stubtest-nolines v1-prove-1-resume-1 ' $ROOT/calls.log)" -a "$(rc_of nolines)" = 0
  mk_repo nolines2 1; scen nolines2 <<'S'
scenario() { case "$1" in v1-prove-1*) ok_prove FIXABLE 1 0 0 0 nolines;; esac; return 1; }
S
  launch nolines2 --review off --retries 1; await nolines2 150
  chk nolines2 "machine lines never appear: gives up, exit 5, never treated as clean" "rc=$(rc_of nolines2)" test "$(rc_of nolines2)" = 5
}
c_broken() {
  mk_repo broken 2; scen broken <<'S'
scenario() { case "$1" in v1-prove-1) ok_prove BROKEN 0 0;; esac; return 1; }
S
  launch broken; await broken 100
  chk broken "VERDICT BROKEN: review, then exit 10" "rc=$(rc_of broken) review=$(grep -c '^stubtest-broken review' $ROOT/calls.log)" test "$(rc_of broken)" = 10 -a -f $ROOT/repos/broken/plan/REVIEW.md -a "$(grep -c '^stubtest-broken review' $ROOT/calls.log)" -ge 1
  chk broken "build 2 never ran" "$(grep -c '^stubtest-broken v2 ' $ROOT/calls.log)" test "$(grep -c '^stubtest-broken v2 ' $ROOT/calls.log)" = 0
}
c_gate_fix() {
  mk_repo gatefix 2; scen gatefix <<'S'
scenario() { case "$1" in
  v1-prove-1) ok_prove FIXABLE 2 0;;
  v1-fix-1) ok_fix "needs live data";;
esac; return 1; }
S
  launch gatefix; await gatefix 100
  chk gatefix "GATE: line in a fix handoff: review, then exit 10" "rc=$(rc_of gatefix) review=$(grep -c '^stubtest-gatefix review' $ROOT/calls.log)" test "$(rc_of gatefix)" = 10 -a -f $ROOT/repos/gatefix/plan/REVIEW.md -a "$(grep -c '^stubtest-gatefix review' $ROOT/calls.log)" -ge 1
  chk gatefix "no prove 2 after the gate" "$(grep -c '^stubtest-gatefix v1-prove-2' $ROOT/calls.log)" test "$(grep -c '^stubtest-gatefix v1-prove-2' $ROOT/calls.log)" = 0
  chk gatefix "notification says gate with the reason" "$(grep 'stubtest-gatefix|' $ROOT/notes.log | tail -1)" grep -q 'stubtest-gatefix|gate:.*needs live data' $ROOT/notes.log
}
c_gate_prompt() {
  mk_repo gatep 3; print '⚠️ HUMAN GATE. The owner approves the data edit.\nmore' > $ROOT/repos/gatep/plan/v2-session-prompt.md; (cd $ROOT/repos/gatep; G add -A; G commit -qm gate)
  launch gatep --prove off; await gatep 100
  chk gatep "HUMAN GATE line in prompt 2: build 1 runs, review, exit 10, build 2 never runs" "rc=$(rc_of gatep)" test "$(rc_of gatep)" = 10 -a "$(grep -c '^stubtest-gatep v2 ' $ROOT/calls.log)" = 0 -a -f $ROOT/repos/gatep/plan/REVIEW.md
  chk gatep "the launch line reads v1..v1 (the gate stops the range), not v999" "$(grep launching $ROOT/repos/gatep.launch | cut -c1-70)" test -n "$(grep 'launching chain-stubtest-gatep: v1\.\.v1 from' $ROOT/repos/gatep.launch)" -a -z "$(grep 999 $ROOT/repos/gatep.launch)"
  chk gatep "the launch said the chain will stop before v2" "$(grep HUMAN $ROOT/repos/gatep.launch)" grep -q 'note: v2 is a HUMAN GATE; the chain will stop before it' $ROOT/repos/gatep.launch
  local out r; out=$(${=CHAIN} run $ROOT/repos/gatep/plan --name stubtest-gatep2 --permission-mode $PERM --from 2 2>&1); r=$?
  chk gatep "starting at a HUMAN GATE prompt is refused (exit 71)" "rc=$r $out" test $r -eq 71
}
c_dirty() {  # dirty at launch: 69; a build that leaves an untracked file: the loop stops before the next build, exit 3
  mk_repo dirty 2; print wip > $ROOT/repos/dirty/wip.txt
  local out r; out=$(${=CHAIN} run $ROOT/repos/dirty/plan --name stubtest-dirty --permission-mode $PERM --prove off --review off 2>&1); r=$?
  chk dirty "an untracked file refuses the launch (exit 69, 'not clean'), and no session ran" "rc=$r $out" test $r -eq 69 -a -n "$(print -r -- "$out" | grep 'not clean')" -a "$(grep -c '^stubtest-dirty ' $ROOT/calls.log)" = 0
  rm -f $ROOT/repos/dirty/wip.txt
  mkdir -p $ROOT/repos/dirty/.autopilot; print x > $ROOT/repos/dirty/.autopilot/decisions.md; print x > $ROOT/repos/dirty/REVIEW.md; print x > $ROOT/repos/dirty/OUTBOX.md
  local hd=$ROOT/repos/dirty/.handoff; mkdir -p $hd; print x > $hd/report.md   # subagent reports, not in .gitignore
  scen dirty <<'S'
scenario() { case "$1" in v1) turn; print "handoff v1" > $PLAN/v1-handoff.md; G add plan; G commit -qm v1; print stray > stray.txt; exit 0;; esac; return 1; }
S
  launch dirty --prove off --review on; await dirty
  chk dirty "the autopilot record (.autopilot, .handoff, REVIEW.md, OUTBOX.md; none gitignored) is not a dirty tree: v1 ran" "$(grep -c '^stubtest-dirty v1 ' $ROOT/calls.log) $(head -3 $ROOT/repos/dirty.launch | tr '\n' '|')" test "$(grep -c '^stubtest-dirty v1 ' $ROOT/calls.log)" = 1
  chk dirty "a build that leaves an untracked file: the loop stops before the next build, exit 3" "rc=$(rc_of dirty) v2=$(grep -c '^stubtest-dirty v2 ' $ROOT/calls.log)" test "$(rc_of dirty)" = 3 -a "$(grep -c '^stubtest-dirty v2 ' $ROOT/calls.log)" = 0 -a -n "$(grep 'dirty working tree before v2' $(LOG dirty)/chain.log)"
  chk dirty "a dirty tree ends with the notification only: no review session, no plan REVIEW.md, one notification" "review=$(grep -c '^stubtest-dirty review' $ROOT/calls.log) REVIEW.md=$(ls $ROOT/repos/dirty/plan/REVIEW.md 2>&1 | tail -1) notes=$(grep -c 'dirty working tree before v2' $ROOT/notes.log)" test "$(grep -c '^stubtest-dirty review' $ROOT/calls.log)" = 0 -a ! -e $ROOT/repos/dirty/plan/REVIEW.md -a "$(grep -c 'dirty working tree before v2' $ROOT/notes.log)" = 1
  mk_repo none 1; print done > $ROOT/repos/none/plan/v1-handoff.md; (cd $ROOT/repos/none; G add -A; G commit -qm h)
  out=$(${=CHAIN} run $ROOT/repos/none/plan --name stubtest-none --permission-mode $PERM 2>&1); r=$?
  chk dirty "every prompt has a handoff: nothing to run (exit 67)" "rc=$r $out" test $r -eq 67
}
c_review_fail() {
  mk_repo revfail 1; scen revfail <<'S'
scenario() { case "$1" in review*) fail_work;; esac; return 1; }
S
  launch revfail --prove off --retries 1; await revfail 100
  chk revfail "review session fails: chain.sh writes a minimal REVIEW.md itself" "$(head -1 $ROOT/repos/revfail/plan/REVIEW.md 2>&1 | cut -c1-80)" grep -q 'minimal' $ROOT/repos/revfail/plan/REVIEW.md
  chk revfail "minimal review is committed, and the run still exits 0 with a notification" "rc=$(rc_of revfail) notes=$(grep -c '^chain stubtest-revfail|' $ROOT/notes.log)" test "$(rc_of revfail)" = 0 -a -z "$(cd $ROOT/repos/revfail; git status --porcelain)" -a "$(grep -c '^chain stubtest-revfail|' $ROOT/notes.log)" -ge 1
  chk revfail "the minimal review points at for-you.md, never another name" "$(grep -A1 '^## For' $ROOT/repos/revfail/plan/REVIEW.md | tr '\n' '|')" grep -q '^## For you' $ROOT/repos/revfail/plan/REVIEW.md
}
c_killmid() {
  mk_repo killmid 2; scen killmid <<'S'
scenario() { case "$1" in
  v1-prove-1) ok_prove FIXABLE 2 0;;
  v1-fix-1) hang;;
  v1-prove-2) ok_prove CLEAN 0 0;;
esac; return 1; }
S
  launch killmid --review off; local s=$EPOCHSECONDS
  while ! grep -q '^stubtest-killmid v1-fix-1 ' $ROOT/calls.log 2>/dev/null && (( EPOCHSECONDS - s < 60 )); do sleep 0.5; done
  sleep 1
  chk killmid "state says fix at the moment of the kill" "$(cat $(LOG killmid)/state)" grep -q 'N=1 PHASE=fix ROUND=1' $(LOG killmid)/state
  chk killmid "status <prompt-dir> (no --name: found through prompt-dir) shows the position" "$(${=CHAIN} status $ROOT/repos/killmid/plan 2>&1 | grep position)" test -n "$(${=CHAIN} status $ROOT/repos/killmid/plan 2>&1 | grep 'position: N=1 PHASE=fix')"
  ${=CHAIN} stop $ROOT/repos/killmid/plan --name stubtest-killmid > $ROOT/repos/killmid.stop 2>&1
  chk killmid "stop killed the tmux session and the stub" "$(head -3 $ROOT/repos/killmid.stop | tr '\n' '|')" test -z "$(pgrep -f 'stub-claude.*chain-stubtest-killmid')" -a -z "$(tmux ls 2>/dev/null | grep chain-stubtest-killmid)"
  launch killmid --review off; await killmid 150     # no --from: resumes from state
  chk killmid "relaunch without --from resumed from state at the fix" "$(grep -E 'resuming from state|relaunch' $(LOG killmid)/chain.log | cut -c1-140 | tr '\n' '|')" grep -q 'resuming from state: N=1 PHASE=fix ROUND=1' $(LOG killmid)/chain.log
  chk killmid "the fix ran as a resume (v1-fix-1-resume-1), then prove 2 CLEAN, then build 2" "rc=$(rc_of killmid)" test -n "$(grep '^stubtest-killmid v1-fix-1-resume-1 ' $ROOT/calls.log)" -a -n "$(grep '^stubtest-killmid v1-prove-2 ' $ROOT/calls.log)" -a -n "$(grep '^stubtest-killmid v2 ' $ROOT/calls.log)" -a "$(rc_of killmid)" = 0
  chk killmid "build 1 and the first prove were not run again" "v1 calls=$(grep -c '^stubtest-killmid v1 ' $ROOT/calls.log) prove1=$(grep -c '^stubtest-killmid v1-prove-1 ' $ROOT/calls.log)" test "$(grep -c '^stubtest-killmid v1 ' $ROOT/calls.log)" = 1 -a "$(grep -c '^stubtest-killmid v1-prove-1 ' $ROOT/calls.log)" = 1
  # --from clears the state
  mk_repo fromclr 1; mkdir -p $(LOG fromclr); print "N=9 PHASE=fix ROUND=1 BEFORE=x" > $(LOG fromclr)/state
  launch fromclr --from 1 --prove off --review off; await fromclr
  chk fromclr "--from clears the saved state and runs from that session" "rc=$(rc_of fromclr) v1 calls=$(grep -c '^stubtest-fromclr v1 ' $ROOT/calls.log)" test "$(rc_of fromclr)" = 0 -a "$(grep -c '^stubtest-fromclr v1 ' $ROOT/calls.log)" = 1
}
cleared_ok() { test $1 -eq 0 && grep -q 'cleared a stale lock' $2; }
await_file() { local i; for i in {1..100}; do [[ -s $1 ]] && return 0; sleep 0.1; done; return 1; }   # up to 10 s
c_heavy() {  # the heavy lock: one heavy job at a time machine-wide; exit 75 when not obtained in time; stale holders cleared
  local r L=$ROOT/locks/heavy-lock
  [[ -f $HEAVY ]]; r=$?
  chk heavy "heavy.sh is in the skill next to chain.sh" "$HEAVY exists=$r" test $r -eq 0
  zsh -n $HEAVY 2>/dev/null; r=$?
  chk heavy "zsh -n passes on heavy.sh" "rc=$r" test $r -eq 0
  local H="env HEAVY_LOCKS=$ROOT/locks CHAIN_TEST_SCALE=50 HEAVY_WAIT_MIN=10 zsh $HEAVY"
  rm -rf $L; : > $ROOT/heavy.order
  CHAIN_TAG=first ${=H} sh -c "echo first-start >> $ROOT/heavy.order; sleep 3; echo first-end >> $ROOT/heavy.order" &
  await_file $L/holder
  CHAIN_TAG=second ${=H} sh -c "echo second-start >> $ROOT/heavy.order; echo second-end >> $ROOT/heavy.order" 2> $ROOT/heavy.second.err &
  wait
  chk heavy "two jobs on the heavy lock: the second waits until the first ends" "$(tr '\n' ' ' < $ROOT/heavy.order)" test "$(tr '\n' ' ' < $ROOT/heavy.order)" = "first-start first-end second-start second-end "
  chk heavy "the waiter said who holds the lock" "$(head -1 $ROOT/heavy.second.err 2>&1 | cut -c1-110)" grep -q 'waiting for the heavy lock (holder: [0-9]* .* first ' $ROOT/heavy.second.err
  chk heavy "lock released afterwards" "$(ls $ROOT/locks)" test ! -d $L
  ${=H} sh -c 'exit 7'; r=$?
  chk heavy "the command's exit code passes through" "rc=$r" test $r -eq 7
  CHAIN_TAG=holder env HEAVY_LOCKS=$ROOT/locks zsh $HEAVY sleep 6 & local hp=$!
  await_file $L/holder
  local out; out=$(env HEAVY_LOCKS=$ROOT/locks CHAIN_TEST_SCALE=50 HEAVY_WAIT_MIN=0.2 zsh $HEAVY echo never 2>$ROOT/heavy.tmo.err); r=$?
  chk heavy "timeout while a live holder keeps the lock: exit 75, the command never ran, the reason names the holder" "rc=$r out=$out $(tail -1 $ROOT/heavy.tmo.err)" test $r -eq 75 -a -z "$out" -a -n "$(grep 'could not get the heavy lock.*holder: [0-9]* .* holder ' $ROOT/heavy.tmo.err)"
  out=$(env HEAVY_LOCKS=$ROOT/locks HEAVY_WAIT_MIN=0 zsh $HEAVY echo never 2>/dev/null); r=$?
  chk heavy "a nested call under a held lock with HEAVY_WAIT_MIN=0 exits 75 at once" "rc=$r out=$out" test $r -eq 75 -a -z "$out"
  kill $hp 2>/dev/null; wait $hp 2>/dev/null
  chk heavy "SIGTERM to the wrapper releases the lock" "$(ls $ROOT/locks)" test ! -d $L
  mkdir -p $L; printf '%s\t%s\t%s\t%s\n' 999999 "Mon Jan  1 00:00:00 2001" ghost "sleep 1" > $L/holder
  ${=H} echo ran-after-dead >/dev/null 2>$ROOT/heavy.dead.err; r=$?
  chk heavy "a lock whose pid is dead is cleared" "rc=$r $(head -1 $ROOT/heavy.dead.err | cut -c1-80)" cleared_ok $r $ROOT/heavy.dead.err
  sleep 30 & local live=$!
  mkdir -p $L; printf '%s\t%s\t%s\t%s\n' $live "Mon Jan  1 00:00:00 2001" reused "sleep 1" > $L/holder
  ${=H} echo ran-after-reuse >/dev/null 2>$ROOT/heavy.reuse.err; r=$?
  chk heavy "a lock whose pid was reused (start time differs) is cleared" "rc=$r pid $live alive=$(kill -0 $live 2>/dev/null && echo yes)" cleared_ok $r $ROOT/heavy.reuse.err
  kill $live 2>/dev/null; wait $live 2>/dev/null
  mkdir -p $L
  out=$(env HEAVY_LOCKS=$ROOT/locks CHAIN_TEST_SCALE=50 HEAVY_WAIT_MIN=0.05 zsh $HEAVY echo never 2>&1); r=$?
  chk heavy "a lock with no holder file yet is not cleared while it is young (exit 75, left in place)" "rc=$r $(print -r -- "$out" | tail -1)" test $r -eq 75 -a -d $L
  rm -rf $L
  local LB=$ROOT/locks-ro; rm -rf $LB; mkdir -p $LB/heavy-lock; touch -t 200101010000 $LB/heavy-lock; chmod 555 $LB
  out=$(env HEAVY_LOCKS=$LB CHAIN_TEST_SCALE=50 HEAVY_WAIT_MIN=0.05 perl -e 'alarm shift; exec @ARGV' 10 zsh $HEAVY echo never 2>&1); r=$?
  chmod 755 $LB; rm -rf $LB
  chk heavy "a stale lock that cannot be cleared does not spin: the wait still times out (exit 75, not killed by a 10 s alarm)" "rc=$r $(print -r -- "$out" | tail -1)" test $r -eq 75 -a -z "$(print -r -- "$out" | grep -x never)"
  CHAIN_TAG=fmt env HEAVY_LOCKS=$ROOT/locks zsh $HEAVY sh -c "cat $L/holder > $ROOT/heavy.holder"
  chk heavy "holder file is pid<TAB>lstart<TAB>tag<TAB>command" "$(tr '\t' '|' < $ROOT/heavy.holder)" test "$(awk -F'\t' '{print NF, $3, $4}' $ROOT/heavy.holder)" = "4 fmt sh -c cat $L/holder > $ROOT/heavy.holder"
  local DH=$ROOT/heavyhome; rm -rf $DH; mkdir -p $DH
  out=$(env -u HEAVY_LOCKS HOME=$DH zsh $HEAVY sh -c 'cat "$HOME/.claude/palmface/state/heavy-lock/holder"' 2>&1); r=$?
  chk heavy "the default lock is ~/.claude/palmface/state/heavy-lock (holder inside), gone afterwards" "rc=$r holder=$(print -r -- "$out" | cut -f1,3) left=$(ls -A $DH/.claude/palmface/state 2>&1)" test $r -eq 0 -a -n "$out" -a ! -e $DH/.claude/palmface/state/heavy-lock
  out=$(zsh $HEAVY 2>&1); r=$?
  chk heavy "no command: usage line, exit 64" "rc=$r $out" test $r -eq 64 -a -n "$(print -r -- "$out" | grep 'usage: heavy.sh')"
  rm -rf $DH $L
}
c_two() {  # two live chains; status and stop find each by its prompt dir, and refuse when one prompt dir ran under two names
  mk_repo twoa 1; mk_repo twob 1
  for n in twoa twob twoc; do scen $n <<'S'
scenario() { case "$1" in v1) hang;; esac; return 1; }
S
  done
  launch twoa --prove off --review off --stall 0; launch twob --prove off --review off --stall 0
  sleep 2
  chk two "two named chains are both live" "$(tmux ls 2>/dev/null | grep chain-stubtest-two | cut -d: -f1 | tr '\n' ' ')" test "$(tmux ls 2>/dev/null | grep -c chain-stubtest-two)" = 2
  local out r
  out=$(${=CHAIN} status $ROOT/repos/twoa/plan 2>&1); r=$?
  chk two "status <prompt-dir> without --name finds that prompt dir's chain while another is live" "rc=$r $(print -r -- "$out" | head -1)" test $r -eq 0 -a -n "$(print -r -- "$out" | grep '^tmux chain-stubtest-twoa: running')"
  out=$(env CHAIN_MAX_LIVE=2 zsh $CHAIN_FILE run $ROOT/repos/twoa/plan --name stubtest-twox --permission-mode $PERM --prove off --review off 2>&1); r=$?
  chk two "a third chain over CHAIN_MAX_LIVE=2 is refused (exit 72)" "rc=$r $out" test $r -eq 72
  out=$(${=CHAIN} run $ROOT/repos/twoa/plan --name stubtest-twoa --permission-mode $PERM 2>&1); r=$?
  chk two "a second launch under a live chain's name is refused (exit 68)" "rc=$r $out" test $r -eq 68
  # a third chain from twoa's prompt dir under another name: status/stop without --name can no longer tell
  ${=CHAIN} run $ROOT/repos/twoa/plan --name stubtest-twoc --permission-mode $PERM --prove off --review off --stall 0 > $ROOT/repos/twoc.launch 2>&1
  sleep 2
  out=$(${=CHAIN} status $ROOT/repos/twoa/plan 2>&1); r=$?
  chk two "status without --name refuses when two live chains ran from that prompt dir (exit 2)" "rc=$r $(print -r -- "$out" | head -1 | cut -c1-100)" test $r -eq 2
  ${=CHAIN} stop $ROOT/repos/twoa/plan > $ROOT/two.stop 2>&1; r=$?
  chk two "stop without --name refuses too, and kills nothing" "rc=$r live=$(tmux ls 2>/dev/null | grep -c 'chain-stubtest-two')" test $r -eq 2 -a "$(tmux ls 2>/dev/null | grep -c 'chain-stubtest-two')" = 3
  ${=CHAIN} stop $ROOT/repos/twoa/plan --name stubtest-twoa > $ROOT/two.stop 2>&1
  sleep 1
  chk two "stop --name kills only that chain (its tmux session and its stub)" "A: tmux=$(tmux ls 2>/dev/null | grep -c chain-stubtest-twoa) stub=$(pgrep -f 'stub-claude.*chain-stubtest-twoa' | wc -l | tr -d ' ')" test "$(tmux ls 2>/dev/null | grep -c chain-stubtest-twoa)" = 0 -a -z "$(pgrep -f 'stub-claude.*chain-stubtest-twoa')"
  chk two "the other chains are untouched: tmux sessions and stubs still alive" "B: tmux=$(tmux ls 2>/dev/null | grep -c chain-stubtest-twob) stub=$(pgrep -f 'stub-claude.*chain-stubtest-twob' | wc -l | tr -d ' ')" test "$(tmux ls 2>/dev/null | grep -c chain-stubtest-twob)" = 1 -a -n "$(pgrep -f 'stub-claude.*chain-stubtest-twob')" -a -n "$(pgrep -f 'stub-claude.*chain-stubtest-twoc')"
  local sa sb
  sa=$(${=CHAIN} status $ROOT/repos/twoa/plan --name stubtest-twoa); sb=$(${=CHAIN} status $ROOT/repos/twob/plan --name stubtest-twob)
  chk two "status --name reports the claude count per chain (A: 0, B: 1)" "$(print -r -- "$sa" | grep 'processes') / $(print -r -- "$sb" | grep 'processes')" test "$(print -r -- "$sa" | grep -c 'this chain): 0')" = 1 -a "$(print -r -- "$sb" | grep -c 'this chain): 1')" = 1
  ${=CHAIN} stop $ROOT/repos/twob/plan --name stubtest-twob > /dev/null 2>&1
  ${=CHAIN} stop $ROOT/repos/twoa/plan --name stubtest-twoc > /dev/null 2>&1
  sleep 1
  chk two "cleanup: every chain gone" "$(tmux ls 2>/dev/null | grep -c chain-stubtest-two)" test "$(tmux ls 2>/dev/null | grep -c chain-stubtest-two)" = 0
}
c_power() {
  mk_repo power 1
  cat > $ROOT/pmset-stub <<P
#!/bin/zsh
[[ -f $ROOT/on-battery ]] && echo "Now drawing from 'Battery Power'" || echo "Now drawing from 'AC Power'"
P
  chmod +x $ROOT/pmset-stub
  touch $ROOT/on-battery
  env CHAIN_SKIP_POWER=0 CHAIN_PMSET=$ROOT/pmset-stub CHAIN_IOREG=/usr/bin/true zsh $CHAIN_FILE run $ROOT/repos/power/plan --name stubtest-power --permission-mode $PERM --prove off --review off > $ROOT/repos/power.launch 2>&1
  sleep 5
  chk power "on battery: the chain waits before the first session (no claude yet)" "calls=$(grep -c '^stubtest-power ' $ROOT/calls.log)" test "$(grep -c '^stubtest-power ' $ROOT/calls.log)" = 0 -a -n "$(grep 'power: on battery' $(LOG power)/chain.log)"
  rm -f $ROOT/on-battery; await power 60
  chk power "AC again: session runs, exit 0, one notification" "rc=$(rc_of power) notes=$(grep -c 'stubtest-power|paused: on battery' $ROOT/notes.log)" test "$(rc_of power)" = 0 -a "$(grep -c 'stubtest-power|paused: on battery' $ROOT/notes.log)" = 1
}
c_launcher() {  # run writes <statedir>/launcher (the cmux row that launched it; chain rows put the bar there too)
  local LOW=0000aaaa-1111-2222-3333-44445555beef UP=0000AAAA-1111-2222-3333-44445555BEEF WS=9999CCCC-8888-7777-6666-555544443333
  local OLD="DEADBEEF-0000-0000-0000-000000000000 2026-01-01T00:00:00" PRIV="" pid n rcd
  # (b) and (c) set TMUX. It must name this suite's private server (TMUX_TMPDIR), never another one; without it they fail.
  if [[ -n ${TMUX_TMPDIR:-} ]]; then
    tmux -f /dev/null new-session -d -s stubtest-launcher-hold 'sleep 600' 2>/dev/null
    pid=$(tmux display-message -p -t '=stubtest-launcher-hold' '#{pid}' 2>/dev/null)
    [[ -S $TMUX_TMPDIR/tmux-$(id -u)/default && -n $pid ]] && PRIV="$TMUX_TMPDIR/tmux-$(id -u)/default,$pid,0"
  fi
  for n in lcmux ltmux lws lnone lbad; do mk_repo $n 1; done
  mkdir -p $(LOG lnone) $(LOG lbad); print -r -- $OLD > $(LOG lnone)/launcher; print -r -- $OLD > $(LOG lbad)/launcher
  launch_env lcmux CMUX_WORKSPACE_ID=$LOW
  chk launcher "(a) CMUX_WORKSPACE_ID set, TMUX unset: launcher holds the upper-cased id and the time" "$(cat $(LOG lcmux)/launcher 2>&1)" launcher_is $(LOG lcmux)/launcher $UP
  if [[ -n $PRIV ]]; then
    launch_env ltmux CMUX_WORKSPACE_ID=$LOW TMUX=$PRIV
    chk launcher "(b) CMUX_WORKSPACE_ID and TMUX (the private server) both set: no launcher file" "$(ls $(LOG ltmux) 2>&1 | tr '\n' ' ')" test ! -e $(LOG ltmux)/launcher
    launch_env lws CHAIN_LAUNCHER_WS=${(L)WS} CMUX_WORKSPACE_ID=$LOW TMUX=$PRIV
    chk launcher "(c) CHAIN_LAUNCHER_WS set, TMUX set: launcher holds it, upper-cased" "$(cat $(LOG lws)/launcher 2>&1)" launcher_is $(LOG lws)/launcher $WS
  else
    chk launcher "(b) TMUX set: needs the suite's private tmux server (TMUX_TMPDIR)" "TMUX_TMPDIR=${TMUX_TMPDIR:-unset}, private server pid=${pid:-none}" false
    chk launcher "(c) CHAIN_LAUNCHER_WS set, TMUX set: needs the suite's private tmux server (TMUX_TMPDIR)" "TMUX_TMPDIR=${TMUX_TMPDIR:-unset}" false
  fi
  launch_env lnone; rcd=$?
  chk launcher "(d) nothing set: the old launcher file is removed, run exits 0" "rc=$rcd $(ls $(LOG lnone) 2>&1 | tr '\n' ' ')" test $rcd -eq 0 -a ! -e $(LOG lnone)/launcher
  launch_env lbad CMUX_WORKSPACE_ID=workspace:3
  chk launcher "(e) a non-UUID (a ref): no launcher file (the old one removed)" "$(ls $(LOG lbad) 2>&1 | tr '\n' ' ')" test ! -e $(LOG lbad)/launcher
  for n in lcmux lnone lbad ${PRIV:+ltmux} ${PRIV:+lws}; do await $n; done
  chk launcher "the launcher file outlives the run (the EXIT trap leaves it), and every case ran to exit 0" "$(cat $(LOG lcmux)/launcher 2>&1) rc: $(for n in lcmux lnone lbad ${PRIV:+ltmux} ${PRIV:+lws}; do print -n "$n=$(rc_of $n) "; done)" launcher_rcs_ok $UP lcmux lnone lbad ${PRIV:+ltmux} ${PRIV:+lws}
  tmux kill-session -t '=stubtest-launcher-hold' 2>/dev/null
  return 0
}
launch_env() {  # name, then VAR=value words for `chain.sh run` (TMUX, CMUX_WORKSPACE_ID and CHAIN_LAUNCHER_WS start unset)
  local n=$1; shift; local R=$ROOT/repos/$n
  env -u TMUX -u CMUX_WORKSPACE_ID -u CHAIN_LAUNCHER_WS "$@" zsh $CHAIN_FILE run $R/plan --name stubtest-$n --permission-mode $PERM --prove off --review off > $ROOT/repos/$n.launch 2>&1
}
launcher_is() {  # file, UUID: the file is "<UUID> <YYYY-MM-DDTHH:MM:SS>"
  local re="^$2 [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\$"
  [[ -f $1 && "$(<$1)" =~ $re ]]
}
launcher_rcs_ok() {  # UUID of lcmux, then case names: lcmux's file is still there and every case exited 0
  local up=$1 n; shift
  launcher_is $(LOG lcmux)/launcher $up || return 1
  for n in "$@"; do [[ "$(rc_of $n)" == 0 ]] || return 1; done
}

ALL=(syntax contract help nostate range warn env model cmux samename spaces twelve net usage_time usage_model usage_poll usage_early unknown auth work stall timeout cpu loop shrink nolines broken gate_fix gate_prompt dirty review_fail killmid heavy two power launcher)
SEL=(${@:-$ALL})
for c in $SEL; do print "== $c"; c_$c; done

# Canary: every claude session of the suite was the stub. A real claude would carry a chain-stubtest session name
# but no stub-claude path; none may be running now, and every logged call came through the stub.
NEWREAL=$(pgrep -fl -- '--name chain-stubtest' 2>/dev/null | grep -v stub-claude | head -3)
FULLRUN=0; (( $# == 0 )) && FULLRUN=1
chk suite "no claude other than the stub was started (no chain-stubtest session outside stub-claude)" "${NEWREAL:-none}; stub calls=$(wc -l < $ROOT/calls.log | tr -d ' ')" test -z "$NEWREAL" -a \( $FULLRUN = 0 -o -s $ROOT/calls.log \)
print "\nTOTAL pass=$PASS fail=$FAIL skip=$SKIP   (results: $ROOT/results.tsv)"
cleanup; trap - EXIT
(( FAIL == 0 ))
