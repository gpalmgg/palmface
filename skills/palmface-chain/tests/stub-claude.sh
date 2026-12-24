#!/bin/zsh
# Stand-in for `claude -p`, used by run-stub-tests.sh. Never talks to any API and never runs a real claude.
# Behaviour comes from $ROOT/scen/<CHAIN_NAME>.zsh (function `scenario TAG CALL`, return 1 = default action).
# Every call is logged to $ROOT/calls.log. Needs the chain's session env: CHAIN_NAME CHAIN_TAG CHAIN_PHASE.
zmodload zsh/datetime
ROOT=${0:A:h}
PROMPT=$2
UUID=""; MCP=""; SAWNAME=""; SAWMODEL=""; SAWFB=""; SAWPERM=""; SAWADD=""; BYPASS=0
for ((i=1;i<=$#;i++)); do
  case ${argv[i]} in
    --session-id) UUID=${argv[i+1]};; --mcp-config) MCP=${argv[i+1]};; --name) SAWNAME=${argv[i+1]};;
    --model) SAWMODEL=${argv[i+1]};; --fallback-model) SAWFB=${argv[i+1]};; --permission-mode) SAWPERM=${argv[i+1]};;
    --add-dir) SAWADD=${argv[i+1]};; --dangerously*) BYPASS=1;;
  esac
done
TAG=${CHAIN_TAG:-none}; PHASE=${CHAIN_PHASE:-none}; NM=${CHAIN_NAME:-none}
PROJ=$PWD; PLAN=$PROJ/plan; LOGD=${SAWADD:-$HOME/.claude/palmface/state/palmface-chain/$NM}
base_tag=${TAG%%-resume-*}
mkdir -p $ROOT/state/$NM
CF=$ROOT/state/$NM/$TAG.count
CALL=$(( $(cat $CF 2>/dev/null || echo 0) + 1 )); echo $CALL > $CF
UNREPL=0; [[ "$PROMPT" == *'{{'* ]] && UNREPL=1
print -r -- "$NM $TAG phase=$PHASE call=$CALL autopilot=${PALMFACE_AUTOPILOT:-} bgwait=${CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS:-} mcp=${MCP:+yes} uuid=${UUID:+yes} name=$SAWNAME shots=${CHAIN_SHOTS:+$([[ -d $CHAIN_SHOTS ]] && echo yes)} unreplaced=$UNREPL cwd=${PWD:t} model=$SAWMODEL fb=$SAWFB perm=$SAWPERM bypass=$BYPASS adddir=$SAWADD cmuxws=${CMUX_WORKSPACE_ID-unset} cmuxsock=${CMUX_SOCKET_PATH-unset}" >> $ROOT/calls.log

G() { git -c user.name=stub -c user.email=stub@example.com "$@"; }
turn() { local d=$CHAIN_PROJECTS_DIR/-stub; mkdir -p $d; print -r -- '{"type":"assistant","message":"x"}' >> $d/$UUID.jsonl; }
busy() { local end=$(( EPOCHREALTIME + $1 )); while (( EPOCHREALTIME < end )); do :; done; }
nn=${base_tag#v}; nn=${nn%%-*}; rr=${base_tag##*-}
gen_handoff() { print -r -- "$LOGD/$base_tag-handoff.md"; }

ok_build() { turn; print "built $base_tag" > work-$base_tag.txt; print "handoff $base_tag" > $PLAN/$base_tag-handoff.md; G add -A; G commit -qm "$base_tag"; exit 0; }
ok_prove() {  # VERDICT A B [C D] [nolines]
  local v=$1 a=$2 b=$3 c=${4:-0} d=${5:-0}
  turn; mkdir -p $PLAN/prove/$nn-$rr
  { print "# prove $nn-$rr"; print "findings..."; [[ "${6:-}" == nolines ]] || { print "VERDICT: $v"; print "COUNTS: A=$a B=$b C=$c D=$d"; } } > $PLAN/prove/$nn-$rr/report.md
  print "prove $nn-$rr $v" > $(gen_handoff)
  G add -A; G commit -qm "chain: prove $nn-$rr ($v, A=$a B=$b)"; exit 0
}
ok_fix() {  # [gate-reason]
  turn; print "held" > $PROJ/OUTBOX.md; print "fixed $base_tag" > fix-$base_tag.txt
  { print "F1 fixed"; [[ -n "${1:-}" ]] && print "GATE: $1"; } > $(gen_handoff)
  G add -A; G commit -qm "chain: fix $nn-$rr: stub"; exit 0
}
ok_review() { turn; print "# REVIEW (stub)" > $PLAN/REVIEW.md; print "review done" > $(gen_handoff); G add -A; G commit -qm "chain: review (stub)"; exit 0; }
fail_net() { print -u2 "Error: getaddrinfo ENOTFOUND api.anthropic.com"; exit 1; }
fail_auth() { print "Failed to authenticate. API Error: 401 authentication_error"; exit 1; }
fail_usage() {  # [reset text]
  print "Claude AI usage limit reached. ${1:-}"; exit 1; }
fail_raw() { print -r -- "$1"; exit 1; }   # a limit message in the CLI's own words
fail_unknown() { print "kaboom: something nobody has ever seen"; exit 1; }
fail_work() { turn; print "the tests do not pass and I gave up"; exit 1; }
silent_exit_ok() { turn; exit 0; }       # exits 0 but does nothing
hang() { sleep 900; exit 0; }
default_action() {
  case $PHASE in
    build) ok_build;; prove) ok_prove CLEAN 0 0;; fix) ok_fix;; review) ok_review;; *) exit 0;;
  esac
}
[[ -f $ROOT/scen/$NM.zsh ]] && source $ROOT/scen/$NM.zsh
if whence -w scenario >/dev/null 2>&1; then scenario "$TAG" "$CALL"; fi
default_action
