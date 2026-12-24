#!/bin/bash
# shellcheck disable=SC2016,SC2034,SC2086  # check() conditions are single-quoted on purpose (eval'd later); FLAGS and a hook's args split on spaces on purpose
# mac-golden.sh: the v0.2 behaviour on a Mac stays as it was. Installs v0.2.0 (8ca0107, from git archive) and this
# tree with the same flags into the same fake home, seeded the same way, one after the other, and compares:
#   - the two homes (snapshot: type, mode, sha256 / link target of every path). Only an explicit list may differ:
#     the six new skills, the grown v0.2 skills and reference files, and in ~/.palmface-backup the uninstaller,
#     jsonc.py, the manifest bytes and kept/, and the statusline's package.json (its version line only, checked
#     on its own). Any other difference fails and is named.
#   - the nine v0.2 hooks, run from each installed home with the command lines of claude/settings.template.json and
#     the same recorded JSON (tests/fixtures/golden/*.json, invented text): stdout, stderr and exit status equal.
#
# Usage: tests/mac-golden.sh            Flags: --terminal --claude --extras --no-post (never cmux or rows).
# The kit path and the home path are the same for both installs, so a path written into a file does not count
# as a difference; the backup folder's timestamp and clock times in hook output are masked.
# Fake homes only (tests/lib.sh); the hooks run in a clean env with the kit's stubs and an afplay stub first on
# PATH, so no sound plays. Takes no lock of its own: the caller wraps it in the machine-wide heavy lock once.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
V02=8ca0107
FLAGS="--terminal --claude --extras --no-post"
SEED=4242   # RANDOM seed for every hook run (the critter hook picks at random)
echo "mac-golden: v0.2.0 ($V02) and this tree, installed with $FLAGS into the same fake home"

# The differences v0.3 is allowed to make in a home installed with the flags above (paths as in snapshot()).
EXPECTED='^\./\.claude/skills/palmface-code-review(/|$)
^\./\.claude/skills/palmface-deep-research(/|$)
^\./\.claude/skills/palmface-prompt-engineer(/|$)
^\./\.claude/skills/palmface-research-methodology(/|$)
^\./\.claude/skills/palmface-scaffold(/|$)
^\./\.claude/skills/palmface-ultimate-plan(/|$)
^\./\.claude/skills/palmface-chain(/|$)
^\./\.claude/skills/palmface-prove/SKILL\.md$
^\./\.claude/skills/palmface-transcript/SKILL\.md$
^\./\.claude/palmface/references/(autopilot|hooks|skills|terminal-style)\.md$
^\./\.claude/palmface/statusline/package\.json$
^\./\.palmface-backup/uninstall\.sh$
^\./\.palmface-backup/jsonc\.py$
^\./\.palmface-backup/manifest\.tsv$
^\./\.palmface-backup/kept(/|$)'

# event | fixture | hook command (as in claude/settings.template.json, minus "/bin/bash $HOME/.claude/palmface/hooks/")
RUNS='UserPromptSubmit|prompt-plain|critter-of-the-turn.sh
UserPromptSubmit|prompt-plain|judgment-preflight.sh
UserPromptSubmit|prompt-plain|closing-drip.sh prompt
UserPromptSubmit|prompt-plain|context-size.sh
UserPromptSubmit|prompt-assess|critter-of-the-turn.sh
UserPromptSubmit|prompt-assess|judgment-preflight.sh
UserPromptSubmit|prompt-assess|closing-drip.sh prompt
UserPromptSubmit|prompt-assess|context-size.sh
Stop|stop-agree|vibe-sound.sh stop
Stop|stop-agree|sycophancy-stop.sh
Stop|stop-agree|closing-drip.sh stop
Stop|stop-agree|anti-guessing.sh
Stop|stop-agree|cost-tracker.sh
Stop|stop-plain|vibe-sound.sh stop
Stop|stop-plain|sycophancy-stop.sh
Stop|stop-plain|closing-drip.sh stop
Stop|stop-plain|anti-guessing.sh
Stop|stop-plain|cost-tracker.sh
Notification|notification|vibe-sound.sh notification
PreCompact|precompact|context-guardian.sh save
SessionStart|sessionstart-compact|context-guardian.sh restore'

W=$(mktemp -d "$TMP_ROOT/palmface-golden.XXXXXX") || die "mktemp failed"
W=$(cd "$W" && pwd -P)
H=$(new_home)
trap 'rm_home "$H"; chmod -R u+w "$W" 2> /dev/null; rm -rf "$W"' EXIT
K="$W/kit"
make_stubs "$W/stubs"
printf '#!/bin/sh\necho "afplay $*" >> "%s"\n' "$W/afplay.log" > "$STUB_DIR/afplay"
chmod 755 "$STUB_DIR/afplay"
: > "$STUB_LOG"

reset_home() { # empty the fake home in place (the same path for both installs) and seed it the same way
  guard_home "$H"
  chmod -R u+w "$H" 2> /dev/null
  find "$H" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  seed_home "$H"
}
mask_snap() { sed -E 's#/[0-9]{8}-[0-9]{6}(/| |$)#/<TS>\1#g'; }
mask_out() { sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}/<DATE>/g; s/[0-9]{2}:[0-9]{2}(:[0-9]{2})?/<TIME>/g'; }

# the critter hook picks at random, and bash gives each $(...) a fresh seed, so seeding RANDOM does not fix its pick.
# What both trees must agree on is the shape: the header line with the kind, and art that is exactly the bank's record
# for the name it printed. critter_norm HOME < stdout: the header with the name masked, then "art: the bank's record"
# or "art: NOT the bank's record for <name>".
critter_norm() {
  local out label kind name art rec
  out=$(cat)
  [ -n "$out" ] || return 0
  label=$(printf '%s\n' "$out" | sed -n -E '1s/^Critter for this reply \((.*)\)\. Include it in a code block if the reply has room:$/\1/p')
  if [ -z "$label" ]; then printf '%s\n' "$out"; return 0; fi
  kind=${label%% · *}
  name=""
  case "$label" in *' · '*) name=${label#* · } ;; esac
  art=$(printf '%s\n' "$out" | sed 1d)
  rec=$(/usr/bin/awk -v kind="$kind" -v name="$name" '
    { sub(/\r$/, "") }
    FNR == 1 { inrec = 0 }
    /^@ / { k = $2; nm = $0; sub(/^@ [^ ]+ */, "", nm); inrec = (k == kind && nm == name && !done); next }
    inrec && /^[[:space:]]*$/ { inrec = 0; done = 1; next }
    inrec { print }' "$1/.claude/palmface/critters.txt" "$1/.claude/palmface-local/critters.txt" 2> /dev/null)
  printf 'Critter for this reply (%s · <name>). Include it in a code block if the reply has room:\n' "$kind"
  if [ -n "$art" ] && [ "$art" = "$rec" ]; then echo "art: the bank's record"; else echo "art: NOT the bank's record for $name"; fi
}

side() { # name: install from $K into the reset home, snapshot it, run the hooks; files under $W/<name>.*
  local n=$1 ev fx cmd i=0 rc in
  reset_home
  with_stubs "$H" /bin/bash "$K/install.sh" $FLAGS > "$W/$n.install" 2>&1
  echo $? > "$W/$n.install.rc"
  snapshot "$H" | mask_snap > "$W/$n.snap"
  cp "$H/.claude/palmface/statusline/package.json" "$W/$n.package.json" 2> /dev/null
  mkdir -p "$H/Projects/demo"
  cp "$KIT/tests/fixtures/golden/transcript.jsonl" "$W/transcript.jsonl"
  mkdir -p "$W/$n.hooks"
  while IFS='|' read -r ev fx cmd; do
    i=$((i + 1))
    in="$W/$n.hooks/$i.in"
    sed -e "s#@TRANSCRIPT@#$W/transcript.jsonl#g" -e "s#@CWD@#$H/Projects/demo#g" "$KIT/tests/fixtures/golden/$fx.json" > "$in"
    # shellcheck disable=SC2086  # the hook's arguments are words on purpose
    args=""
    case "$cmd" in *' '*) args=${cmd#* } ;; esac
    # sourced from a seeded shell so a bare $RANDOM repeats (not one inside $(...): see critter_norm); $0 stays the hook's own path
    with_stubs "$H" /bin/bash -c 'RANDOM=$1; shift; . "$0" "$@"' "$H/.claude/palmface/hooks/${cmd%% *}" "$SEED" $args \
      < "$in" > "$W/$n.hooks/$i.out" 2> "$W/$n.hooks/$i.err"
    rc=$?
    if [ "${cmd%% *}" = critter-of-the-turn.sh ]; then
      { echo "rc $rc"; echo "--- stdout"; critter_norm "$H" < "$W/$n.hooks/$i.out"; echo "--- stderr"; mask_out < "$W/$n.hooks/$i.err"; } > "$W/$n.hooks/$i.res"
    else
      { echo "rc $rc"; echo "--- stdout"; mask_out < "$W/$n.hooks/$i.out"; echo "--- stderr"; mask_out < "$W/$n.hooks/$i.err"; } > "$W/$n.hooks/$i.res"
    fi
  done <<EOF
$RUNS
EOF
  # the home again, after the hooks wrote their state: paths and types only, since hook logs and checkpoints carry
  # the clock in their bytes
  snapshot "$H" | mask_snap | sed -E 's/^F [0-7]+ [0-9a-f]+ /F /; s/^D [0-7]+ /D /' > "$W/$n.snap2"
}

# ---------------------------------------------------------------- v0.2.0
mkdir -p "$K"
git -C "$KIT" archive "$V02" | tar -x -C "$K"
check "v0.2.0 ($V02) comes out of git archive with its install.sh" '[ -f "$K/install.sh" ] && [ ! -e "$K/tools/jsonc.py" ]'
side old
check "v0.2.0 installs with $FLAGS (exit 0)" '[ "$(cat "$W/old.install.rc")" = 0 ]' "$(tail -n 3 "$W/old.install")"

# ---------------------------------------------------------------- this tree (tracked and untracked-not-ignored files)
chmod -R u+w "$K" && rm -rf "$K" && mkdir -p "$K"
(cd "$KIT" && git ls-files -co --exclude-standard) | while IFS= read -r f; do
  [ -e "$KIT/$f" ] || [ -L "$KIT/$f" ] || continue
  mkdir -p "$K/$(dirname "$f")" && cp -pP "$KIT/$f" "$K/$f"
done
check "this tree is copied to the same kit path, with tools/jsonc.py" '[ -f "$K/install.sh" ] && [ -f "$K/tools/jsonc.py" ]'
side new
check "this tree installs with $FLAGS (exit 0)" '[ "$(cat "$W/new.install.rc")" = 0 ]' "$(tail -n 3 "$W/new.install")"

# ---------------------------------------------------------------- the homes
diff "$W/old.snap" "$W/new.snap" | sed -n 's/^[<>] //p' | while IFS= read -r line; do
  case "$line" in
    F\ *) printf '%s\n' "$line" | cut -d' ' -f4- ;;
    D\ *) printf '%s\n' "$line" | cut -d' ' -f3- ;;
    L\ *) printf '%s\n' "$line" | sed 's/^L //; s/ -> .*//' ;;
  esac
done | LC_ALL=C sort -u > "$W/changed"
printf '%s\n' "$EXPECTED" > "$W/expected"
grep -v -E -f "$W/expected" "$W/changed" > "$W/unexpected" || true
check "the two homes differ only in the explicit list (new skills, grown v0.2 skills and references, backup bytes)" \
  '[ ! -s "$W/unexpected" ]' "$(head -n 8 "$W/unexpected" | tr '\n' ' ')"
check "the two homes do differ (the comparison is not vacuous)" '[ -s "$W/changed" ]'
check "all six new skills are in the v0.3 home and none in the v0.2 home" \
  '[ "$(grep -c -E "^D [0-7]+ \./\.claude/skills/palmface-(code-review|deep-research|prompt-engineer|research-methodology|scaffold|ultimate-plan)$" "$W/new.snap")" = 6 ] && [ "$(grep -c -E "^D [0-7]+ \./\.claude/skills/palmface-(code-review|deep-research|prompt-engineer|research-methodology|scaffold|ultimate-plan)$" "$W/old.snap")" = 0 ]'
check "jsonc.py is copied into ~/.palmface-backup by v0.3 only" \
  'grep -q " \./\.palmface-backup/jsonc\.py$" "$W/new.snap" && ! grep -q " \./\.palmface-backup/jsonc\.py$" "$W/old.snap"'
check "every v0.2 hook file is byte-identical in the two homes" \
  '[ -z "$(grep -E "^\./\.claude/palmface/hooks/" "$W/changed")" ] && [ "$(grep -c -E "^F [0-7]+ [0-9a-f]+ \./\.claude/palmface/hooks/[a-z-]+\.sh$" "$W/new.snap")" -ge 10 ]'
check "the statusline's package.json differs only in its version line (0.2.0 in v0.2, 0.3.0 in this tree)" \
  '[ "$(diff "$W/old.package.json" "$W/new.package.json" | grep "^[<>]")" = "$(printf "<   \"version\": \"0.2.0\",\n>   \"version\": \"0.3.0\",")" ]' \
  "$(diff "$W/old.package.json" "$W/new.package.json" 2>&1 | head -n 4 | tr '\n' ' ')"
check "settings.json, CLAUDE.md and the shell files are byte-identical in the two homes" \
  '[ -z "$(grep -E "^\./(\.claude/settings\.json|\.claude/CLAUDE\.md|\.zshrc|\.zprofile|\.tmux\.conf|\.config/ghostty/config)$" "$W/changed")" ]'

# ---------------------------------------------------------------- the hooks
i=0
while IFS='|' read -r ev fx cmd; do
  i=$((i + 1))
  check "$ev hook '$cmd' on $fx.json: the same stdout, stderr and exit status from both trees" \
    'cmp -s "$W/old.hooks/'"$i"'.res" "$W/new.hooks/'"$i"'.res"' "$(diff "$W/old.hooks/$i.res" "$W/new.hooks/$i.res" | head -n 4 | tr '\n' ' ')"
done <<EOF
$RUNS
EOF
# the runs that must speak on these fixtures (stdout or stderr, in both trees): 1 and 5 the critter, 6 judgment-preflight
# on an assessment-and-done prompt, 10 sycophancy-stop, 11 closing-drip and 12 anti-guessing on a reply that agrees,
# hands work back and assumes. The assess prompt comes last before the stops: closing-drip's prompt side (7) says
# nothing and only leaves the flag that its stop side (11) needs. The others may be silent here, and their silence is
# compared like the rest.
SPEAK=""
for i in 1 5 6 10 11 12; do
  for n in old new; do [ -s "$W/$n.hooks/$i.out" ] || [ -s "$W/$n.hooks/$i.err" ] || SPEAK="$SPEAK $n:$i"; done
done
check "the comparison is not vacuous: runs 1, 5, 6, 10, 11 and 12 speak in both trees" '[ -z "$SPEAK" ]' "silent:$SPEAK"
check "the critter runs (1 and 5) print a record that is in the installed bank, in both trees" \
  '[ "$(cat "$W/old.hooks/1.res" "$W/old.hooks/5.res" "$W/new.hooks/1.res" "$W/new.hooks/5.res" | grep -c -x "art: the bank'"'"'s record")" = 4 ]' \
  "$(cat "$W/old.hooks/1.res" "$W/new.hooks/5.res" | tr '\n' ' ')"
QUIET=""
i=0
while IFS='|' read -r ev fx cmd; do
  i=$((i + 1)); [ -s "$W/new.hooks/$i.out" ] || [ -s "$W/new.hooks/$i.err" ] || QUIET="$QUIET $i"
done <<EOF
$RUNS
EOF
echo "  (runs silent on these fixtures in both trees:${QUIET:- none})"
# the hooks' own state (checkpoints, logs, counters) after the same runs: the same explicit list may differ, no more
diff "$W/old.snap2" "$W/new.snap2" | sed -n 's/^[<>] //p' | while IFS= read -r line; do
  case "$line" in
    F\ * | D\ *) printf '%s\n' "$line" | cut -d' ' -f2- ;;
    L\ *) printf '%s\n' "$line" | sed 's/^L //; s/ -> .*//' ;;
  esac
done | LC_ALL=C sort -u > "$W/changed2"
grep -v -E -f "$W/expected" "$W/changed2" > "$W/unexpected2" || true
check "after the hooks ran, the two homes hold the same paths outside the explicit list (the hooks wrote the same files)" \
  '[ ! -s "$W/unexpected2" ]' "$(head -n 8 "$W/unexpected2" | tr '\n' ' ')"
check "the hooks did write files into the home (the second comparison is not vacuous)" \
  '[ "$(sed -E "s/^F [0-7]+ [0-9a-f]+ /F /; s/^D [0-7]+ /D /" "$W/new.snap" | LC_ALL=C sort | cksum)" != "$(LC_ALL=C sort "$W/new.snap2" | cksum)" ]'
check "no stub of cmux, launchctl or claude was called, and no sound played (afplay is the stub)" \
  '[ ! -s "$STUB_LOG" ] && [ -z "$(grep -v "^afplay " "$W/afplay.log" 2> /dev/null)" ]'

summary mac-golden
