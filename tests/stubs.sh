#!/bin/bash
# shellcheck disable=SC1091,SC2016,SC2034  # lib.sh is sourced by path; check() evals its condition later
# stubs.sh: the stub library (cmux, launchctl, claude), the sealed environment and the sandbox
# deny that keep every test off the real machine. Fake homes only. Never runs a real cmux,
# launchctl, osascript or claude: the canaries below run only after a probe proved the sandbox
# denies process-exec, and the real binaries are named there only to be denied.
#
# The lock script that serialises heavy runs is never called by a suite. This file only
# proves that a suite can run beneath it: the path comes from $HEAVY, else from the kit's own
# skills dir; with neither present that check is a counted skip.
#
# Usage: tests/stubs.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=tests/lib.sh
. "$HERE/lib.sh"

# /usr/bin/python3 is only the Command Line Tools installer stub until those tools are there, and
# the cmux stub and the Python canaries run on it: never call it then (as agent-rows.sh does).
if ! xcode-select -p > /dev/null 2>&1 || [ ! -x /usr/bin/python3 ]; then
  lib_skip "stubs: the system python is not available (no Command Line Tools); the cmux stub needs it, suite not run"
  summary stubs; exit $?
fi

H=$(new_home)
W=$(mktemp -d "$TMP_ROOT/palmface-stubw.XXXXXX") || die "mktemp failed"
trap 'rm_home "$H"; rm -rf "$W"' EXIT
make_stubs "$W/bin"
STUB_LOG="$W/stub.log"
: > "$STUB_LOG"
SURF="$KIT/tests/fixtures/cmux-0.65.x-surface.tsv"
TAB=$(printf '\t')
json_ok() { /usr/bin/python3 -c 'import json,sys; json.load(sys.stdin)' > /dev/null 2>&1; }

# make_stubs
modes=$(stat -f %Lp "$STUB_DIR/cmux" "$STUB_DIR/launchctl" "$STUB_DIR/claude" | tr '\n' ' ')
check "make_stubs: cmux, launchctl and claude are mode 755" '[ "$modes" = "755 755 755 " ]' "$modes"

# cmux stub
out=$(with_stubs "$H" cmux --version 2> /dev/null)
check "cmux --version answers cmux 0.65.2" '[ "$out" = "cmux 0.65.2" ]' "$out"
last=$(tail -n 1 "$STUB_LOG")
check "cmux --version is logged as tool, argv and cwd" '[ "$last" = "cmux${TAB}--version${TAB}$H" ]' "$last"
check "cmux list --json prints valid JSON" 'with_stubs "$H" cmux list --json | json_ok'
check "cmux workspace list --json (the spelling cmuxcli.py uses) prints valid JSON" 'with_stubs "$H" cmux workspace list --json | json_ok'
check "cmux workspace-group list --json (the picker's group lookup) prints a groups list with a name and a ref" \
  'with_stubs "$H" cmux workspace-group list --json | /usr/bin/python3 -I -B -c "import json,sys; g=json.load(sys.stdin)[\"groups\"]; sys.exit(0 if g and all(x.get(\"name\") and x.get(\"ref\") for x in g) else 1)"'
check "cmux identify prints valid JSON" 'with_stubs "$H" cmux identify | json_ok'
out=$(with_stubs "$H" cmux settings path 2> /dev/null)
out2=$(with_stubs "$H" STUB_CMUX_SETTINGS="$H/.config/cmux/cmux.json" cmux settings path 2> /dev/null)
check "cmux settings path prints nothing, or a primary: line naming the file STUB_CMUX_SETTINGS names" '[ -z "$out" ] && printf "%s\n" "$out2" | grep -qxF "  primary:  $H/.config/cmux/cmux.json"' "plain=$out seam=$out2"
err=$(with_stubs "$H" cmux frobnicate --now 2>&1 > /dev/null)
rc=$?
check "an unknown cmux spelling exits 64 with the stub message" '[ "$rc" = 64 ] && [ "$err" = "stub: unknown cmux spelling: frobnicate --now" ]' "rc=$rc $err"
with_stubs "$H" cmux list > /dev/null 2>&1
check "list without --json is not a known spelling (exit 64)" '[ $? = 64 ]'
bad_spell=""
while IFS="$TAB" read -r spell _; do
  case "$spell" in '#'* | '') continue ;; esac
  # shellcheck disable=SC2086  # the spelling is words on purpose
  with_stubs "$H" cmux $spell > /dev/null 2>&1 || bad_spell="$bad_spell [$spell]"
done < "$SURF"
check "every spelling in the surface file is accepted" '[ -z "$bad_spell" ]' "refused:$bad_spell"
check "the surface file header says tested with cmux 0.65.2" 'head -n 1 "$SURF" | grep -q "tested with cmux 0.65.2"'

# launchctl stub
with_stubs "$H" launchctl print gui/501/com.example.demo > /dev/null 2>&1
check "launchctl print of a label that is not loaded exits 113" '[ $? = 113 ]'
printf '<plist><dict><key>Label</key><string>com.example.demo</string></dict></plist>\n' > "$H/demo.plist"
with_stubs "$H" launchctl bootstrap gui/501 "$H/demo.plist" > /dev/null 2>&1
rc1=$?
with_stubs "$H" launchctl print gui/501/com.example.demo > /dev/null 2>&1
rc2=$?
with_stubs "$H" launchctl bootout gui/501/com.example.demo > /dev/null 2>&1
rc3=$?
with_stubs "$H" launchctl print gui/501/com.example.demo > /dev/null 2>&1
rc4=$?
check "launchctl bootstrap then print is 0, bootout then print is 113" '[ "$rc1 $rc2 $rc3 $rc4" = "0 0 0 113" ]' "$rc1 $rc2 $rc3 $rc4"
check "launchctl calls are logged" 'grep -q "^launchctl${TAB}bootstrap gui/501 $H/demo.plist${TAB}$H$" "$STUB_LOG"'

# claude stub
out=$(with_stubs "$H" claude -p --model haiku "name this" 2> /dev/null)
check "claude -p prints the fixed session name" '[ "$out" = stub-session-name ]' "$out"
check "claude records its full argv" 'grep -q "^claude${TAB}-p --model haiku name this${TAB}$H$" "$STUB_LOG"'
out=$(with_stubs "$H" claude --resume abc 2> /dev/null)
check "claude without -p prints nothing" '[ -z "$out" ]' "$out"

# clean_env
n=$(CMUX_WORKSPACE_ID=live CMUX_SOCKET_PATH=/live/sock clean_env env | grep -c '^CMUX_')
check "clean_env drops CMUX_* even when exported" '[ "$n" = 0 ]' "$n left"
n=$(CMUX_WORKSPACE_ID=live bash -c ". '$KIT/tests/lib.sh'; clean_env env | grep -c '^CMUX_'")
check "the documented one-liner prints 0" '[ "$n" = 0 ]' "$n"
export TMUX=/tmp/t,1,0 TMUX_PANE=%1 CLAUDECODE=1 AUTONOMOUS=1 PALMFACE_AUTOPILOT=1 PALMFACE_X=1 CHAIN_CLAUDE=/x
n=$(clean_env env | grep -c -E '^(TMUX|TMUX_PANE|CLAUDECODE|AUTONOMOUS|PALMFACE_[A-Z_]*|CHAIN_[A-Z_]*)=')
unset TMUX TMUX_PANE CLAUDECODE AUTONOMOUS PALMFACE_AUTOPILOT PALMFACE_X CHAIN_CLAUDE
check "clean_env drops TMUX, CLAUDECODE, AUTONOMOUS, PALMFACE_* and CHAIN_*" '[ "$n" = 0 ]' "$n left"
out=$(clean_env PALMFACE_X=yes env | grep '^PALMFACE_X=')
check "clean_env keeps an explicit VAR=val argument" '[ "$out" = PALMFACE_X=yes ]' "$out"
out=$(clean_env env | grep '^PATH=')
check "clean_env PATH starts with the stub dir" '[ "$out" = "PATH=$STUB_DIR:/usr/bin:/bin:/usr/sbin:/sbin" ]' "$out"

# sandbox deny, with canaries that never run a real binary unsealed
if sealed_ready; then
  out=$(sealed_cmux "$H" /bin/launchctl print system 2>&1)
  rc=$?
  check "sealed_cmux: the real /bin/launchctl is denied" '[ "$rc" != 0 ] && printf "%s" "$out" | grep -q "not permitted"' "rc=$rc $out"
  out=$(sealed_cmux "$H" /usr/bin/osascript -e 'return 1' 2>&1)
  rc=$?
  check "sealed_cmux: the real /usr/bin/osascript is denied" '[ "$rc" != 0 ] && printf "%s" "$out" | grep -q "not permitted"' "rc=$rc $out"
  mkdir -p "$W/elsewhere"
  printf '#!/bin/bash\nexit 0\n' > "$W/elsewhere/claude"
  chmod 755 "$W/elsewhere/claude"
  sealed_cmux "$H" "$W/elsewhere/claude" > /dev/null 2>&1
  rc=$?
  check "sealed_cmux: a claude outside the stub dir is denied" '[ "$rc" != 0 ]' "rc=$rc"
  sealed_cmux "$H" "$STUB_DIR/claude" -p x > /dev/null 2>&1
  check "sealed_cmux: the stub claude runs" '[ $? = 0 ]'
  out=$(sealed_cmux "$H" /usr/bin/python3 -I -B -c "
import subprocess
try:
    subprocess.run(['/bin/launchctl', 'print', 'system'])
    print('ran')
except PermissionError:
    print('PermissionError')" 2>&1)
  check "a python subprocess to the real launchctl raises PermissionError" '[ "$out" = PermissionError ]' "$out"
  : > "$STUB_LOG"
  sealed_cmux "$H" cmux list --json > /dev/null 2>&1
  sealed_cmux "$H" launchctl print gui/501/com.example.demo > /dev/null 2>&1
  stray=$(grep -F "$REAL_HOME" "$STUB_LOG" | grep -vF "$KIT")
  check "after a sealed stubbed run the log is non-empty and holds no real-home path" '[ -s "$STUB_LOG" ] && [ -z "$stray" ]' "$stray"
else
  : > "$STUB_LOG"
  with_stubs "$H" cmux list --json > /dev/null 2>&1
  stray=$(grep -F "$REAL_HOME" "$STUB_LOG" | grep -vF "$KIT")
  check "after a stubbed run the log is non-empty and holds no real-home path" '[ -s "$STUB_LOG" ] && [ -z "$stray" ]' "$stray"
fi
check "agent-rows.sh runs its tests through sealed_cmux" 'grep -q "^sealed_cmux " "$HERE/agent-rows.sh"'

# tracked fixtures
odd=$(git -C "$KIT" ls-files tests/fixtures/stubs | grep -v -E '\.(py|sh|sb|md|tsv)$')
odd2=""
for f in "$KIT"/tests/fixtures/stubs/*; do
  case "$f" in *.py | *.sh | *.sb | *.md | *.tsv) ;; *) odd2="$odd2 $f" ;; esac
done
check "no extensionless file under tests/fixtures/stubs" '[ -z "$odd$odd2" ]' "$odd $odd2"
check "stub fixtures are LF-only" '! grep -l "$(printf "\r")" "$KIT"/tests/fixtures/stubs/* "$SURF" | grep -q .'
/usr/bin/python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$KIT/tests/fixtures/stubs/cmux.stub.py"
check "cmux.stub.py parses" '[ $? = 0 ]'

# no nested lock
hits=$(cd "$KIT" && grep -n 'heavy.sh' tests/*.sh | grep -v -E '^tests/(stubs|framework)\.sh')
check "no suite under tests/ other than stubs.sh and framework.sh names the lock script" '[ -z "$hits" ]' "$hits"
LOCK=${HEAVY:-$KIT/skills/palmface-chain/scripts/heavy.sh}
if [ -f "$LOCK" ]; then
  LD=$(mktemp -d "$TMP_ROOT/palmface-locks.XXXXXX") || die "mktemp failed"
  out=$(HEAVY_LOCKS="$LD" HEAVY_WAIT_MIN=0 perl -e 'alarm shift; exec @ARGV' 30 /bin/zsh "$LOCK" /bin/bash "$KIT/tests/floors.sh" --list 2>&1)
  rc=$?
  check "floors.sh --list runs beneath the lock once, exit 0, lists framework" '[ "$rc" = 0 ] && printf "%s" "$out" | grep -q framework' "rc=$rc $(printf '%s' "$out" | head -n 5)"
  # negative control: the same held lock does catch a nested call (exit 75 at once), so the
  # check above would fail if floors.sh took the lock itself
  out=$(HEAVY_LOCKS="$LD" HEAVY_WAIT_MIN=0 perl -e 'alarm shift; exec @ARGV' 30 /bin/zsh "$LOCK" /bin/zsh "$LOCK" /usr/bin/true 2>&1)
  rc=$?
  rm -rf "$LD"
  check "negative control: a nested lock call beneath the held lock exits 75 at once" '[ "$rc" = 75 ]' "rc=$rc $out"
else
  lib_skip "lock check: no lock script (set HEAVY, or have skills/palmface-chain/scripts in the kit)"
fi

summary stubs
