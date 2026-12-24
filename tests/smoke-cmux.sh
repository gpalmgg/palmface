#!/bin/bash
# shellcheck disable=SC2016,SC2034,SC2088  # check() conditions are eval'd later; descriptions name ~ paths
# smoke-cmux.sh: install the cmux layer into fake homes and use it the way a stranger's Mac would:
# the cmux.json fragment (a JSONC splice that keeps the user's comments and values), the .zshrc
# block (cmux's claude shim inside cmux only, the kit's cmux tools on PATH) and the post note
# (macOS version, the cmux.app version, never cmux itself). Then uninstall puts each home back.
# Never touches the real home (see tests/lib.sh), never runs cmux, launchctl or claude (stubs
# first on PATH, a clean env, sandbox-exec where it works) and never reads the real /Applications.
#
# Usage: tests/smoke-cmux.sh
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

# The jsonc row runs tools/jsonc.py on /usr/bin/python3, which is only the Command Line Tools
# installer stub until those tools are there.
if ! xcode-select -p > /dev/null 2>&1 || [ ! -x /usr/bin/python3 ]; then
  lib_skip "smoke-cmux: the system python is not available (no Command Line Tools); the cmux.json row needs it, suite not run"
  summary "smoke-cmux"
  exit 0
fi

WORK=$(mktemp -d "$TMP_ROOT/palmface-smoke-cmux.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
make_stubs "$WORK/stubs"
: > "$STUB_LOG"
sw_stub() { printf '#!/bin/sh\necho %s\n' "$2" > "$WORK/$1"; chmod 755 "$WORK/$1"; }
sw_stub sw13 13.6.1
sw_stub sw15 15.2
fake_app() { # dir, version: a cmux.app holding only an Info.plist (never the real one)
  mkdir -p "$1/cmux.app/Contents"
  /usr/bin/plutil -create xml1 "$1/cmux.app/Contents/Info.plist"
  /usr/bin/plutil -insert CFBundleShortVersionString -string "$2" "$1/cmux.app/Contents/Info.plist"
}
OUT="" RC=0 XENV=""
inst() { # home, sw_vers stub, args...: install.sh sealed, stubs first, a clean env; sets OUT and RC
  local h=$1 sw=$2
  shift 2
  # shellcheck disable=SC2086 # XENV is empty or one VAR=value word, set by a case that needs it
  OUT=$(sealed_cmux "$h" PALMFACE_SW_VERS="$WORK/$sw" PALMFACE_APP_DIRS="$h/Applications" $XENV /bin/bash "$KIT/install.sh" "$@" 2>&1)
  RC=$?
}
uninst() { # home: uninstall.sh the same way; sets OUT and RC
  OUT=$(sealed_cmux "$1" /bin/bash "$KIT/uninstall.sh" 2>&1)
  RC=$?
}
plain() { /usr/bin/python3 -I -B "$KIT/tools/jsonc.py" strip "$1"; } # JSONC file -> plain JSON
key() { plain "$1" | /usr/bin/plutil -extract "$2" raw -o - - 2> /dev/null; } # file, dotted key -> value
btns() { # JSONC file -> ui.surfaceTabBar.buttons as "a,b,c" ("none" when the list is absent)
  plain "$1" | /usr/bin/python3 -I -B -c 'import json, sys
o = json.load(sys.stdin)
b = ((o.get("ui") or {}).get("surfaceTabBar") or {}).get("buttons")
print("none" if b is None else ",".join(x if isinstance(x, str) else json.dumps(x) for x in b))'
}
DEFBTN=cmux.newTerminal,cmux.newBrowser,cmux.splitRight,cmux.splitDown
sealed_ready || true # once, in this shell: a sandbox that cannot run prints one counted skip here, not inside $(...)
FRAG="$KIT/cmux/cmux.fragment.jsonc"
KITP=$(cd "$KIT" && pwd -P)
BLOCK="$KIT/cmux/zshrc.block"
CJ=.config/cmux/cmux.json
NMR=.claude/palmface/hooks/session-namer

echo "1. the layer's files"
check "the fragment is valid JSONC and sets schemaVersion 1, sidebar.compactAgentStatus true, sidebar.showPorts false" \
  '[ "$(key "$FRAG" schemaVersion)" = 1 ] && [ "$(key "$FRAG" sidebar.compactAgentStatus)" = true ] && [ "$(key "$FRAG" sidebar.showPorts)" = false ]' \
  "$(plain "$FRAG" 2>&1)"
check "the fragment sets no \$schema, app, automation or telemetry key, and names no home path" \
  '[ -s "$FRAG" ] && ! grep -q -E "\\\$schema|\"app\"|appearance|automation|[Tt]elemetry|/Users/|\\\$HOME|~/" "$FRAG"' "$(cat "$FRAG")"
check "the .zshrc block parses as zsh (zsh -n)" '/bin/zsh -n "$BLOCK"' "$(/bin/zsh -n "$BLOCK" 2>&1)"
check "the .zshrc block defines no shell function named claude (cmux's wrapper would clobber it)" \
  '[ "$(grep -c -E "function +claude|(^|[;&|[:space:]])claude *\(\)" "$BLOCK")" = 0 ]' "$(cat "$BLOCK")"
check "nothing in the cmux layer's fragment, block or layer file sets a shader, a shader animation or a background image" \
  '[ -s "$BLOCK" ] && [ -s "$KIT/cmux/layer.tsv" ] && ! grep -qi -E "shader|background-image" "$FRAG" "$BLOCK" "$KIT/cmux/layer.tsv"' \
  "$(grep -ni -E "shader|background-image" "$FRAG" "$BLOCK" "$KIT/cmux/layer.tsv")"

check "the fragment holds no home path (no /Users/, \$HOME or ~/ in it)" '[ -s "$FRAG" ] && [ "$(grep -c "/Users/\\|\\\$HOME\\|~/" "$FRAG")" = 0 ]' "$(grep -n "/Users/\\|\\\$HOME\\|~/" "$FRAG")"
check "the fragment's actions: palmface-new-session runs palmface-pick, palmface-doctor runs palmface-rows doctor, the + button (ui.newWorkspace.action) is palmface-new-session" \
  '[ "$(key "$FRAG" actions.palmface-new-session.command)" = palmface-pick ] && [ "$(key "$FRAG" actions.palmface-doctor.command)" = "palmface-rows doctor" ] &&
   [ "$(key "$FRAG" ui.newWorkspace.action)" = palmface-new-session ]' "$(plain "$FRAG" 2>&1)"
check "the fragment's sleep actions: palmface-sleep runs palmface-rows sleep, palmface-sleep-many runs palmface-rows sleep-pick, each a palette command in a new tab that closes after it (; exit)" \
  '[ "$(key "$FRAG" actions.palmface-sleep.command)" = "palmface-rows sleep; exit" ] && [ "$(key "$FRAG" actions.palmface-sleep-many.command)" = "palmface-rows sleep-pick; exit" ] &&
   [ "$(key "$FRAG" actions.palmface-sleep.type)" = command ] && [ "$(key "$FRAG" actions.palmface-sleep-many.type)" = command ] &&
   [ "$(key "$FRAG" actions.palmface-sleep.palette)" = true ] && [ "$(key "$FRAG" actions.palmface-sleep-many.palette)" = true ] &&
   [ "$(key "$FRAG" actions.palmface-sleep.target)" = newTabInCurrentPane ] && [ "$(key "$FRAG" actions.palmface-sleep-many.target)" = newTabInCurrentPane ]' "$(plain "$FRAG" 2>&1)"
check "the fragment's tab-bar buttons are cmux's four defaults, then palmface-sleep (a list there replaces cmux's default one)" \
  '[ "$(btns "$FRAG")" = "$DEFBTN,palmface-sleep" ]' "$(btns "$FRAG")"
check "nothing in cmux/lib/agent_rows names an idle rule, a timer or a schedule (a session sleeps only when you ask)" \
  '[ -d "$KIT/cmux/lib/agent_rows" ] && [ -z "$(grep -rn -E "idle|max_awake|timer|schedule" "$KIT/cmux/lib/agent_rows")" ]' "$(grep -rn -E "idle|max_awake|timer|schedule" "$KIT/cmux/lib/agent_rows")"
PICK="$KIT/cmux/bin/palmface-pick"
check "the picker parses as zsh (zsh -n cmux/bin/palmface-pick)" '/bin/zsh -n "$PICK"' "$(/bin/zsh -n "$PICK" 2>&1)"
NEEDLE='\.config/claude''-pick'
check "no file in cmux or tests names the retired picker folder" '[ -z "$(grep -rn "$NEEDLE" "$KIT/cmux" "$KIT/tests" 2> /dev/null)" ]' "$(grep -rn "$NEEDLE" "$KIT/cmux" "$KIT/tests" 2> /dev/null)"
check "no shell function named claude anywhere in the cmux layer (block, picker, fragment, commands)" \
  '[ -z "$(grep -rn -E "function claude|(^|[;[:space:]])claude[[:space:]]*\\(\\)" "$KIT/cmux")" ]' "$(grep -rn -E "function claude|(^|[;[:space:]])claude[[:space:]]*\\(\\)" "$KIT/cmux")"
check "the picker starts claude by name, as its last command (exec claude)" '[ "$(grep -v "^[[:space:]]*#" "$PICK" | grep -v "^[[:space:]]*\$" | tail -1)" = "exec claude" ]' "$(tail -3 "$PICK")"

echo "2. the dry run"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
inst "$H" sw15 --all --dry-run
check "--all --dry-run exits 0 and writes nothing" '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S0" ]' "$OUT"
# The agent_rows package lands file by file (a tree row), so its lines come from cmux/lib itself.
LIBL=$(cd "$KIT/cmux" && find lib -type f ! -name .DS_Store | LC_ALL=C sort | sed 's#^lib/#would copy  ~/.config/palmface/cmux/lib/#')
NLIB=$(printf '%s\n' "$LIBL" | grep -c .)
check "--all --dry-run lists the cmux rows, in order: the cmux.json splice, the .zshrc block, the agent_rows files ($NLIB), palmface-rows, palmface-pick, folders.example.tsv, the namer's four files, its settings.json merge, the post note" \
  '[ "$NLIB" -gt 0 ] && [ "$(printf "%s\n" "$OUT" | grep -A$((NLIB + 10)) "^would jsonc  ~/$CJ\$")" = "would jsonc  ~/$CJ
would block  ~/.zshrc
$LIBL
would copy  ~/.config/palmface/cmux/bin/palmface-rows
would copy  ~/.config/palmface/cmux/bin/palmface-pick
would copy  ~/.config/palmface/cmux/folders.example.tsv
would copy  ~/$NMR/applier.sh
would copy  ~/$NMR/hook.py
would copy  ~/$NMR/hook.sh
would copy  ~/$NMR/namer.py
would json  ~/.claude/settings.json
would run  cmux/post/cmux-check.sh" ]' "$OUT"
# "rows/" here is the rows layer's own folder (rows/post/...), never the agent_rows package dir.
check "--all --dry-run prints no Library/LaunchAgents line and nothing from the rows layer" \
  '! printf "%s\n" "$OUT" | grep -q -E "LaunchAgents|(^|[^_[:alnum:]])rows/|agent-rows"' "$(printf '%s\n' "$OUT" | grep -E 'LaunchAgents|(^|[^_[:alnum:]])rows/|agent-rows')"
inst "$H" sw15 --cmux --dry-run
check "--cmux --dry-run plans exactly the cmux rows (the splice, the block, the agent_rows files, palmface-rows, palmface-pick, folders.example.tsv, four namer files, the settings merge, the post) and nothing else" \
  '[ $RC -eq 0 ] && [ "$(printf "%s\n" "$OUT" | grep -c "^would ")" = $((NLIB + 11)) ] && printf "%s\n" "$OUT" | grep -q "^dry run: $((NLIB + 10)) to write"' "$OUT"
rm_home "$H"

echo "3. --cmux in an empty home (macOS 15, cmux not installed yet)"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
inst "$H" sw15 --cmux
check "install --cmux exits 0" '[ $RC -eq 0 ]' "$OUT"
check "~/$CJ is the fragment as it is (a missing file gets the fragment)" 'cmp -s "$FRAG" "$H/$CJ"' "$(cat "$H/$CJ" 2> /dev/null)"
between() { awk '/^# >>> palmface:cmux >>>$/ { on = 1; next } /^# <<< palmface:cmux <<<$/ { on = 0 } on' "$1"; }
check "~/.zshrc holds the palmface:cmux block once, and between its markers exactly the layer's zshrc.block" \
  '[ "$(grep -c "^# >>> palmface:cmux >>>\$" "$H/.zshrc")" = 1 ] && [ "$(grep -c "^# <<< palmface:cmux <<<\$" "$H/.zshrc")" = 1 ] &&
   [ "$(between "$H/.zshrc")" = "$(cat "$BLOCK")" ]' "$(cat "$H/.zshrc" 2> /dev/null)"
check "the post note says cmux is not installed yet and how to get it, and where cmux's telemetry switch is" \
  'printf "%s\n" "$OUT" | grep -q "cmux: not installed yet. brew bundle" && printf "%s\n" "$OUT" | grep -q "sendAnonymousTelemetry to false"' "$OUT"
check "with no cmux.app the post note prints no reload-config line; palmface-rows landed, so it gives the doctor hint" \
  '! printf "%s\n" "$OUT" | grep -q "reload-config" && printf "%s\n" "$OUT" | grep -qF "palmface-rows doctor"' "$OUT"
check "palmface-rows and the agent_rows package land in the kit root, the command executable" \
  '[ -x "$H/.config/palmface/cmux/bin/palmface-rows" ] && cmp -s "$KIT/cmux/bin/palmface-rows" "$H/.config/palmface/cmux/bin/palmface-rows" &&
   [ "$(cd "$H/.config/palmface/cmux" && find lib -type f | LC_ALL=C sort)" = "$(cd "$KIT/cmux" && find lib -type f ! -name .DS_Store | LC_ALL=C sort)" ]' \
  "$(ls -lR "$H/.config/palmface/cmux" 2> /dev/null)"
check "the picker (palmface-pick) lands executable and byte-identical, folders.example.tsv lands, and the kit never writes folders.tsv" \
  '[ -x "$H/.config/palmface/cmux/bin/palmface-pick" ] && cmp -s "$KIT/cmux/bin/palmface-pick" "$H/.config/palmface/cmux/bin/palmface-pick" &&
   cmp -s "$KIT/cmux/folders.example.tsv" "$H/.config/palmface/cmux/folders.example.tsv" && [ ! -e "$H/.config/palmface/cmux/folders.tsv" ]' \
  "$(ls -lR "$H/.config/palmface/cmux" 2> /dev/null)"
check_manifest "$H"
new=$(snap_diff "$S0" "$(snapshot "$H")" | grep '^+' | grep -v '^+++' | awk '{ print $NF }' |
  grep -v -E '^\./(\.config/palmface|\.claude/palmface|\.palmface-backup)(/|$)' |
  grep -v -x -E '\./(\.config|\.config/cmux|\.config/cmux/cmux\.json|\.claude|\.claude/settings\.json|\.zshrc)')
added=$(snap_diff "$S0" "$(snapshot "$H")" | grep -c '^+[DFL] ')
check "the layer writes nothing outside the kit roots but ~/$CJ, the ~/.zshrc block and the namer's ~/.claude/settings.json entries" '[ "$added" -gt 0 ] && [ -z "$new" ]' "added $added; outside: $new"
S1=$(snapshot "$H")
inst "$H" sw15 --cmux
check "a second install --cmux exits 0 and changes nothing (the block is still there once)" \
  '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S1" ] && [ "$(grep -c "^# >>> palmface:cmux >>>\$" "$H/.zshrc")" = 1 ]' \
  "$OUT$(snap_diff "$S1" "$(snapshot "$H")")"
uninst "$H"
check "uninstall exits 0 and puts the empty home back exactly" '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S0" ]' \
  "$OUT$(snap_diff "$S0" "$(snapshot "$H")")"
rm_home "$H"

echo "3b. the installed palmface-rows leaves no bytecode, not even the system python's own"
# The Command Line Tools' python 3.9 writes .pyc files of its startup modules under
# ~/Library/Caches/com.apple.python unless it starts with -B, so the command must start it so.
# doctor calls the stubs on purpose: keep the log as sections 1 to 3 left it, and put it back after
cp "$STUB_LOG" "$STUB_LOG.pre3b"
H=$(new_home) || exit 2
SE=$(snapshot "$H")
inst "$H" sw15 --cmux
PR="$H/.config/palmface/cmux/bin/palmface-rows"
S0=$(snapshot "$H")
DOUT=$(with_stubs "$H" "$PR" doctor 2>&1); DRC=$?
VOUT=$(with_stubs "$H" "$PR" --version 2>&1); VRC=$?
HOUT=$(with_stubs "$H" "$PR" --help 2>&1); HRC=$?
S1=$(snapshot "$H")
check "palmface-rows doctor, --version and --help run and exit 0" \
  '[ $VRC -eq 0 ] && [ $HRC -eq 0 ] && [ $DRC -eq 0 ] && printf "%s\n" "$HOUT" | grep -q "^usage: palmface-rows"' "doctor rc=$DRC: $DOUT --version rc=$VRC: $VOUT"
check "running them changes nothing in the home: no Library/Caches/com.apple.python, no __pycache__, no .pyc" \
  '[ "$S1" = "$S0" ] && [ ! -e "$H/Library" ]' "$(snap_diff "$S0" "$S1")"
uninst "$H"
check "uninstall after those runs gives back the empty home exactly (nothing the command wrote is left)" \
  '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$SE" ]' "$OUT$(snap_diff "$SE" "$(snapshot "$H")")"
rm_home "$H"
mv "$STUB_LOG.pre3b" "$STUB_LOG" # the later "stub log is empty" checks still see sections 1 to 3

echo "4. the post note on other Macs"
H=$(new_home) || exit 2
inst "$H" sw13 --cmux
check "macOS 13: install exits 0 and the note says cmux needs macOS 14 and Ghostty stays" \
  '[ $RC -eq 0 ] && printf "%s\n" "$OUT" | grep -qF "cmux needs macOS 14; Palmface keeps Ghostty here"' "$OUT"
check "macOS 13: the layer's other effects still land (cmux.json, the block) and no app or telemetry line follows" \
  '[ -f "$H/$CJ" ] && grep -q "^# >>> palmface:cmux >>>\$" "$H/.zshrc" && ! printf "%s\n" "$OUT" | grep -q -E "cmux: not installed|sendAnonymous|reload-config"' "$OUT"
fake_app "$H/Applications" 0.66.0
inst "$H" sw15 --cmux
check "cmux 0.66.0 in ~/Applications: the note names the version and says it was tested with 0.65.2" \
  'printf "%s\n" "$OUT" | grep -qF "cmux: 0.66.0 found in ~/Applications; tested with 0.65.2; cmux updates itself, so newer versions may differ."' "$OUT"
check "with cmux.app there the note reminds to run cmux reload-config" 'printf "%s\n" "$OUT" | grep -qF "cmux reload-config"' "$OUT"
rm -rf "$H/Applications/cmux.app"
fake_app "$H/Applications" 0.65.2
mkdir -p "$H/.config/palmface/cmux/bin"
printf '#!/bin/sh\nexit 0\n' > "$H/.config/palmface/cmux/bin/palmface-rows"
chmod 755 "$H/.config/palmface/cmux/bin/palmface-rows"
inst "$H" sw15 --cmux
check "cmux 0.65.2: no version warning; with palmface-rows installed the note gives the doctor hint" \
  'printf "%s\n" "$OUT" | grep -qF "cmux: 0.65.2 found in ~/Applications." && ! printf "%s\n" "$OUT" | grep -q "tested with" &&
   printf "%s\n" "$OUT" | grep -qF "palmface-rows doctor"' "$OUT"
check "the post note never ran cmux, launchctl or claude (the stub log is empty)" '[ ! -s "$STUB_LOG" ]' "$(cat "$STUB_LOG")"
rm_home "$H"

echo "5. a seeded home with a commented cmux.json of the user's own"
seed_cmux() { # home: the user's own cmux.json, JSONC with comments, a trailing comma and their own sidebar values
  mkdir -p "$1/.config/cmux"
  cat > "$1/$CJ" << 'JSONC'
// my cmux settings (invented values)
{
  "schemaVersion": 1,
  /* an action of my own */
  "actions": {
    "user.mine": { "type": "command", "command": "echo mine" },
  },
  "sidebar": {
    "width": 300, // I set this myself
    "showPorts": true
  },
}
JSONC
}
for flags in "--cmux" "--all --no-post"; do
  H=$(new_home) || exit 2
  seed_home "$H"
  seed_cmux "$H"
  S0=$(snapshot "$H")
  # shellcheck disable=SC2086 # the flags split on purpose
  inst "$H" sw15 $flags
  check "[$flags] install exits 0 on a home with its own commented cmux.json" '[ $RC -eq 0 ]' "$OUT"
  check "[$flags] the user's comments and their own action are still in cmux.json, byte for byte" \
    'grep -qxF "// my cmux settings (invented values)" "$H/$CJ" && grep -qxF "  /* an action of my own */" "$H/$CJ" &&
     grep -qF "\"width\": 300, // I set this myself" "$H/$CJ" && grep -qxF "    \"user.mine\": { \"type\": \"command\", \"command\": \"echo mine\" }," "$H/$CJ"' "$(cat "$H/$CJ")"
  check "[$flags] the user's scalar wins (showPorts stays true) and the kit's missing key is added" \
    '[ "$(key "$H/$CJ" sidebar.showPorts)" = true ] && [ "$(key "$H/$CJ" sidebar.compactAgentStatus)" = true ] &&
     [ "$(key "$H/$CJ" sidebar.width)" = 300 ]' "$(cat "$H/$CJ")"
  check "[$flags] ~/.zshrc keeps the user's lines and holds the palmface:cmux block once" \
    'grep -qxF "export EDITOR=vim" "$H/.zshrc" && [ "$(grep -c "^# >>> palmface:cmux >>>\$" "$H/.zshrc")" = 1 ]' "$(cat "$H/.zshrc")"
  check "[$flags] the picker's two actions and ui.newWorkspace.action = palmface-new-session are in cmux.json beside the user's own user.mine action" \
    '[ "$(key "$H/$CJ" actions.palmface-new-session.command)" = palmface-pick ] && [ "$(key "$H/$CJ" actions.palmface-doctor.command)" = "palmface-rows doctor" ] &&
     [ "$(key "$H/$CJ" ui.newWorkspace.action)" = palmface-new-session ] && grep -qF "\"user.mine\": { \"type\": \"command\", \"command\": \"echo mine\" }" "$H/$CJ"' "$(cat "$H/$CJ")"
  check "[$flags] the two sleep actions are in cmux.json too, and the tab bar gets cmux's four defaults then palmface-sleep" \
    '[ "$(key "$H/$CJ" actions.palmface-sleep.command)" = "palmface-rows sleep; exit" ] && [ "$(key "$H/$CJ" actions.palmface-sleep-many.command)" = "palmface-rows sleep-pick; exit" ] &&
     [ "$(btns "$H/$CJ")" = "$DEFBTN,palmface-sleep" ]' "$(cat "$H/$CJ")"
  uninst "$H"
  check "[$flags] uninstall exits 0 and puts the seeded home back exactly (cmux.json byte for byte)" \
    '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S0" ]' "$OUT$(snap_diff "$S0" "$(snapshot "$H")")"
  rm_home "$H"
done

echo "5a. the user already chose their own + button action"
H=$(new_home) || exit 2
seed_home "$H"
mkdir -p "$H/.config/cmux"
cat > "$H/$CJ" << 'JSONC'
// my cmux settings (invented values)
{
  "ui": {
    "newWorkspace": {
      "action": "user.mine" // my + button, leave it
    }
  },
  "actions": { "user.mine": { "type": "command", "command": "echo mine" } }
}
JSONC
S0=$(snapshot "$H")
inst "$H" sw15 --cmux
check "[own + button] install exits 0 and the user's ui.newWorkspace.action stays user.mine (their value wins over the picker's)" \
  '[ $RC -eq 0 ] && [ "$(key "$H/$CJ" ui.newWorkspace.action)" = user.mine ] && grep -qF "\"action\": \"user.mine\" // my + button, leave it" "$H/$CJ"' "$OUT$(cat "$H/$CJ")"
check "[own + button] the picker's two actions are still added, and the user's own action and comment stay" \
  '[ "$(key "$H/$CJ" actions.palmface-new-session.command)" = palmface-pick ] && [ "$(key "$H/$CJ" actions.palmface-doctor.command)" = "palmface-rows doctor" ] &&
   grep -qF "\"user.mine\": { \"type\": \"command\", \"command\": \"echo mine\" }" "$H/$CJ" && grep -qxF "// my cmux settings (invented values)" "$H/$CJ"' "$(cat "$H/$CJ")"
check "[own + button] the user's ui has no tab-bar list: it is created with cmux's four defaults, then palmface-sleep" \
  '[ "$(btns "$H/$CJ")" = "$DEFBTN,palmface-sleep" ]' "$(cat "$H/$CJ")"
uninst "$H"
check "[own + button] uninstall exits 0 and gives the snapshot back exactly (cmux.json byte for byte)" \
  '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S0" ]' "$OUT$(snap_diff "$S0" "$(snapshot "$H")")"
rm_home "$H"

echo "5b. a cmux.json the jsonc helper refuses stops the install before anything is written"
H=$(new_home) || exit 2
seed_home "$H"
mkdir -p "$H/.config/cmux"
printf '// only a comment\n// and another\n' > "$H/$CJ"
S0=$(snapshot "$H")
inst "$H" sw15 --all --no-post
check "--all with a comments-only cmux.json exits non-zero and names ~/$CJ" \
  '[ $RC -ne 0 ] && printf "%s\n" "$OUT" | grep -qF "~/$CJ holds only comments"' "$OUT"
check "--all with a comments-only cmux.json writes nothing: no backup folder, cmux.json byte for byte, the home unchanged" \
  '[ ! -e "$H/.palmface-backup" ] && [ "$(snapshot "$H")" = "$S0" ]' "$(snap_diff "$S0" "$(snapshot "$H")")"
check "--all with a comments-only cmux.json prints no done line" '! printf "%s\n" "$OUT" | grep -q "^done"' "$OUT"
inst "$H" sw15 --all --dry-run
check "--all --dry-run with a comments-only cmux.json exits non-zero, names ~/$CJ and writes nothing" \
  '[ $RC -ne 0 ] && printf "%s\n" "$OUT" | grep -qF "~/$CJ holds only comments" && [ "$(snapshot "$H")" = "$S0" ]' "$OUT"
inst "$H" sw15 --cmux
check "--cmux with a comments-only cmux.json still stops, writing nothing" \
  '[ $RC -ne 0 ] && [ "$(snapshot "$H")" = "$S0" ]' "$OUT"
printf '{}' > "$H/$CJ"
S1=$(snapshot "$H")
inst "$H" sw15 --all --no-post
check "after the file is {} , --all installs" '[ $RC -eq 0 ] && [ -d "$H/.palmface-backup" ]' "$OUT"
uninst "$H"
check "uninstall puts the home back exactly (cmux.json is {} again)" \
  '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S1" ]' "$OUT$(snap_diff "$S1" "$(snapshot "$H")")"
rm_home "$H"

echo "5c. a cmux.json row that install skips: the post note must not say the settings landed"
NW="Palmface's settings were not written to ~/.config/cmux/cmux.json"
H=$(new_home) || exit 2
seed_home "$H"
fake_app "$H/Applications" 0.65.2
mkdir -p "$H/.config/cmux" "$H/dotfiles"
printf '{ "schemaVersion": 1 }\n' > "$H/dotfiles/cmux.json"
ln -s "$H/dotfiles/cmux.json" "$H/$CJ"
T0=$(cat "$H/dotfiles/cmux.json")
S0=$(snapshot "$H")
inst "$H" sw15 --cmux
check "(a) symlinked cmux.json, cmux.app found: install exits 0 and prints the skip line" \
  '[ $RC -eq 0 ] && printf "%s\n" "$OUT" | grep -qF "skipped ~/$CJ: ~/$CJ is a symlink"' "$OUT"
check "(a) the note does not tell the user to load Palmface's settings, and still names the cmux version" \
  '! printf "%s\n" "$OUT" | grep -qF "to load Palmface'"'"'s settings" && printf "%s\n" "$OUT" | grep -qF "cmux: 0.65.2 found in ~/Applications."' "$OUT"
check "(a) the note says the settings were not written to ~/.config/cmux/cmux.json, once" \
  '[ "$(printf "%s\n" "$OUT" | grep -cF "$NW")" = 1 ]' "$OUT"
check "(a) the symlink and its target are untouched" \
  '[ -L "$H/$CJ" ] && [ "$(cat "$H/dotfiles/cmux.json")" = "$T0" ]' "$(cat "$H/dotfiles/cmux.json")"
uninst "$H"
check "(a) uninstall exits 0 and puts the home back exactly" \
  '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S0" ]' "$OUT$(snap_diff "$S0" "$(snapshot "$H")")"
rm_home "$H"

H=$(new_home) || exit 2
seed_home "$H"
S0=$(snapshot "$H")
XENV=PALMFACE_PYTHON=/nonexistent
inst "$H" sw15 --cmux
XENV=""
check "(b) PALMFACE_PYTHON=/nonexistent, no cmux.app: install exits 0 and prints the skip line" \
  '[ $RC -eq 0 ] && printf "%s\n" "$OUT" | grep -qF "skipped ~/$CJ: the jsonc helper needs Python 3.6 or later"' "$OUT"
check "(b) the note keeps the brew line but does not say the settings are ready for it" \
  'printf "%s\n" "$OUT" | grep -qF "cmux: not installed yet. brew bundle --file=\"$KITP/Brewfile\" installs it (cask \"cmux\")" &&
   ! printf "%s\n" "$OUT" | grep -qF "the settings are ready for it"' "$OUT"
check "(b) the note says the settings were not written to ~/.config/cmux/cmux.json, once" \
  '[ "$(printf "%s\n" "$OUT" | grep -cF "$NW")" = 1 ] && [ ! -e "$H/$CJ" ]' "$OUT"
uninst "$H"
check "(b) uninstall exits 0 and puts the home back exactly" \
  '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S0" ]' "$OUT$(snap_diff "$S0" "$(snapshot "$H")")"
rm_home "$H"

H=$(new_home) || exit 2
seed_home "$H"
inst "$H" sw15 --cmux
check "(c) an ordinary install, no cmux.app: 'the settings are ready for it' stays and there is no not-written line" \
  '[ $RC -eq 0 ] && printf "%s\n" "$OUT" | grep -qF "the settings are ready for it" && ! printf "%s\n" "$OUT" | grep -qF "were not written"' "$OUT"
rm_home "$H"
H=$(new_home) || exit 2
seed_home "$H"
fake_app "$H/Applications" 0.65.2
inst "$H" sw15 --cmux
check "(c) an ordinary install with cmux.app: the reload line stays and there is no not-written line" \
  '[ $RC -eq 0 ] && printf "%s\n" "$OUT" | grep -qF "to load Palmface'"'"'s settings" && ! printf "%s\n" "$OUT" | grep -qF "were not written"' "$OUT"
rm_home "$H"

echo "5d. the user's own tab-bar buttons"
H=$(new_home) || exit 2
seed_home "$H"
mkdir -p "$H/.config/cmux"
cat > "$H/$CJ" << 'JSONC'
// my cmux settings (invented values)
{
  "ui": {
    "surfaceTabBar": {
      "buttons": ["cmux.newTerminal"] // only the one I use
    }
  }
}
JSONC
S0=$(snapshot "$H")
inst "$H" sw15 --cmux
check "[own buttons] install exits 0, palmface-sleep is appended to the user's own list, and cmux's other default buttons are not put back" \
  '[ $RC -eq 0 ] && [ "$(btns "$H/$CJ")" = "cmux.newTerminal,palmface-sleep" ]' "$OUT$(cat "$H/$CJ")"
check "[own buttons] the user's comment stays and both sleep actions are added" \
  'grep -qF "// only the one I use" "$H/$CJ" && grep -qxF "// my cmux settings (invented values)" "$H/$CJ" &&
   [ "$(key "$H/$CJ" actions.palmface-sleep.command)" = "palmface-rows sleep; exit" ] && [ "$(key "$H/$CJ" actions.palmface-sleep-many.command)" = "palmface-rows sleep-pick; exit" ]' "$(cat "$H/$CJ")"
S1=$(snapshot "$H")
inst "$H" sw15 --cmux
check "[own buttons] a second install changes nothing (palmface-sleep is in the list once)" \
  '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S1" ] && [ "$(btns "$H/$CJ")" = "cmux.newTerminal,palmface-sleep" ]' "$OUT$(snap_diff "$S1" "$(snapshot "$H")")"
uninst "$H"
check "[own buttons] uninstall exits 0 and gives the snapshot back exactly (cmux.json byte for byte)" \
  '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S0" ]' "$OUT$(snap_diff "$S0" "$(snapshot "$H")")"
rm_home "$H"

echo "5e. other tab-bar lists: one that holds palmface-sleep, an empty one, the object form, cmux's older spelling"
seed_buttons() { # home, case: the user's cmux.json with that tab-bar setting
  mkdir -p "$1/.config/cmux"
  case $2 in
    has) printf '{\n  "ui": { "surfaceTabBar": { "buttons": ["palmface-sleep", "cmux.newTerminal"] } }\n}\n' ;;
    empty) printf '{\n  "ui": { "surfaceTabBar": { "buttons": [] } }\n}\n' ;;
    object) printf '{\n  "ui": { "surfaceTabBar": { "buttons": [{ "action": "palmface-sleep" }] } }\n}\n' ;;
    legacy) printf '{\n  "surfaceTabBarButtons": ["cmux.newTerminal"]\n}\n' ;;
  esac > "$1/$CJ"
}
for c in has:palmface-sleep,cmux.newTerminal empty:palmface-sleep 'object:{"action": "palmface-sleep"}' legacy:none; do
  H=$(new_home) || exit 2
  seed_home "$H"
  seed_buttons "$H" "${c%%:*}"
  S0=$(snapshot "$H")
  inst "$H" sw15 --cmux
  check "[${c%%:*} list] install exits 0 and the tab-bar list reads ${c#*:} (palmface-sleep at most once; the older top-level spelling gets no new list beside it)" \
    '[ $RC -eq 0 ] && [ "$(btns "$H/$CJ")" = "${c#*:}" ] && [ "$(key "$H/$CJ" actions.palmface-sleep.command)" = "palmface-rows sleep; exit" ]' "$OUT$(cat "$H/$CJ")"
  uninst "$H"
  check "[${c%%:*} list] uninstall exits 0 and gives the snapshot back exactly" '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S0" ]' "$OUT$(snap_diff "$S0" "$(snapshot "$H")")"
  rm_home "$H"
done

echo "5f. a tab-bar list install created, then edited by hand: uninstall keeps cmux's defaults and the user's button"
H=$(new_home) || exit 2
seed_home "$H"
seed_cmux "$H"
inst "$H" sw15 --cmux
/usr/bin/perl -0pi -e 's/("palmface-sleep")(\s*\])/$1, "user.mine"$2/' "$H/$CJ"
check "[edited list] install made the list and the hand edit appended user.mine" '[ $RC -eq 0 ] && [ "$(btns "$H/$CJ")" = "$DEFBTN,palmface-sleep,user.mine" ]' "$OUT$(cat "$H/$CJ")"
uninst "$H"
check "[edited list] uninstall exits 0, takes palmface-sleep and the sleep actions out, and leaves cmux's four defaults and user.mine" \
  '[ $RC -eq 0 ] && [ "$(btns "$H/$CJ")" = "$DEFBTN,user.mine" ] && [ -z "$(key "$H/$CJ" actions.palmface-sleep.command)" ] &&
   grep -qxF "// my cmux settings (invented values)" "$H/$CJ"' "$OUT$(cat "$H/$CJ")"
rm_home "$H"

echo "6. the .zshrc block in zsh"
H=$(new_home) || exit 2
inst "$H" sw15 --cmux
mkdir -p "$H/shim"
printf '#!/bin/sh\nexit 0\n' > "$H/shim/claude"
chmod 755 "$H/shim/claude"
zrc() { with_stubs "$H" "$@" /bin/zsh -f -c 'source ~/.zshrc; source ~/.zshrc; print -r -- "$PATH"; whence -w claude'; }
p=$(zrc)
bin="$H/.config/palmface/cmux/bin"
check "outside cmux: sourced twice, ~/.config/palmface/cmux/bin is on PATH once and nothing else moves" \
  '[ "$(printf "%s\n" "$p" | head -1)" = "$STUB_DIR:/usr/bin:/bin:/usr/sbin:/sbin:$bin" ]' "$p"
check "after the block, claude is the PATH command, never a shell function" \
  '[ "$(printf "%s\n" "$p" | tail -1)" = "claude: command" ]' "$p"
p=$(zrc CMUX_CLAUDE_WRAPPER_SHIM_ROOT="$H/shim")
check "inside cmux (the shim root set, its claude executable): the shim root goes first on PATH, once" \
  '[ "$(printf "%s\n" "$p" | head -1)" = "$H/shim:$STUB_DIR:/usr/bin:/bin:/usr/sbin:/sbin:$bin" ]' "$p"
p=$(zrc CMUX_CLAUDE_WRAPPER_SHIM_ROOT="$H/no-shim")
check "a shim root without an executable claude changes nothing" \
  '[ "$(printf "%s\n" "$p" | head -1)" = "$STUB_DIR:/usr/bin:/bin:/usr/sbin:/sbin:$bin" ]' "$p"
mkdir -p "$H/shim dir [x]"
printf '#!/bin/sh\nexit 0\n' > "$H/shim dir [x]/claude"
chmod 755 "$H/shim dir [x]/claude"
mkdir -p "$H/dir-shim/claude"
p=$(with_stubs "$H" CMUX_CLAUDE_WRAPPER_SHIM_ROOT="$H/shim dir [x]" /bin/zsh -f -c \
  'setopt nounset glob_subst; path=("$HOME/shim dir [x]" $path); source ~/.zshrc; source ~/.zshrc; print -r -- "$PATH"' 2>&1)
check "under setopt nounset glob_subst, a shim root with a space and brackets, already on PATH, ends up first and once" \
  '[ "$p" = "$H/shim dir [x]:$STUB_DIR:/usr/bin:/bin:/usr/sbin:/sbin:$bin" ]' "$p"
p=$(zrc CMUX_CLAUDE_WRAPPER_SHIM_ROOT="$H/dir-shim")
check "a shim root whose claude is a directory changes nothing" \
  '[ "$(printf "%s\n" "$p" | head -1)" = "$STUB_DIR:/usr/bin:/bin:/usr/sbin:/sbin:$bin" ]' "$p"
check "sourcing the block ran no cmux, launchctl or claude (the stub log is empty)" '[ ! -s "$STUB_LOG" ]' "$(cat "$STUB_LOG")"
rm_home "$H"

echo "7. the session namer: its settings.json entries, the off switch, one fed payload"
NS=.claude/settings.json
nam() { # settings.json -> "<hook.sh in UserPromptSubmit> <applier in UserPromptSubmit> <applier in SessionStart> <hook.sh async> <user Stop hook kept> <user prompt hook kept>"
  /usr/bin/python3 -I -B -c 'import json, sys
h = json.load(open(sys.argv[1])).get("hooks", {})
def cmds(ev): return [x for g in h.get(ev, []) for x in g.get("hooks", [])]
ups, ss = cmds("UserPromptSubmit"), cmds("SessionStart")
hk = [x for x in ups if "session-namer/hook.sh" in x.get("command", "")]
print(len(hk), len([x for x in ups if "session-namer/applier.sh" in x.get("command", "")]),
      len([x for x in ss if "session-namer/applier.sh" in x.get("command", "")]),
      all(x.get("async") is True for x in hk), any("echo mine" in x.get("command", "") for x in cmds("Stop")),
      any("echo my-prompt-hook" in x.get("command", "") for x in ups))' "$1" 2>&1
}
printf '%s\n' '{"model":"x","hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo mine"}]}],"UserPromptSubmit":[{"hooks":[{"type":"command","command":"echo my-prompt-hook"}]}]}}' > "$WORK/user-settings.json"
H=$(new_home) || exit 2
mkdir -p "$H/.claude"
cp "$WORK/user-settings.json" "$H/$NS"
S0=$(snapshot "$H")
inst "$H" sw15 --cmux --no-post
check "install --cmux merges the namer's three entries into the user's settings.json (hook.sh async, the applier on UserPromptSubmit and SessionStart) and keeps the user's own hooks" \
  '[ $RC -eq 0 ] && [ "$(nam "$H/$NS")" = "1 1 1 True True True" ]' "$OUT$(cat "$H/$NS")"
check "every namer command runs /bin/bash on a file under ~/$NMR through \$HOME, and no claude path is baked in" \
  '[ "$(grep -c "session-namer/" "$H/$NS")" -ge 1 ] && ! grep -q -E "SESSION_NAMER_CLAUDE_BIN|$H|/Users/" "$H/$NS" && [ -f "$H/$NMR/hook.sh" ] && [ -f "$H/$NMR/applier.sh" ] && [ -f "$H/$NMR/hook.py" ] && [ -f "$H/$NMR/namer.py" ]' "$(cat "$H/$NS")"
inst "$H" sw15 --cmux --no-post
check "a second install --cmux adds no second set of namer entries" '[ $RC -eq 0 ] && [ "$(nam "$H/$NS")" = "1 1 1 True True True" ]' "$OUT$(cat "$H/$NS")"
mkdir -p "$H/.claude/palmface/state/session-names"
printf 'x\n' > "$H/.claude/palmface/state/session-names/a.name"
uninst "$H"
check "uninstall removes only the namer's entries: the user's settings.json is back byte for byte, the namer's names are gone, the home is as before" \
  '[ $RC -eq 0 ] && cmp -s "$WORK/user-settings.json" "$H/$NS" && [ "$(snapshot "$H")" = "$S0" ]' "$OUT$(snap_diff "$S0" "$(snapshot "$H")")"
rm_home "$H"

H=$(new_home) || exit 2
mkdir -p "$H/.claude"
cp "$WORK/user-settings.json" "$H/$NS"
XENV=PALMFACE_NAMER=off
inst "$H" sw15 --cmux --no-post
XENV=""
check "PALMFACE_NAMER=off at install: exit 0, no namer entry in settings.json, the user's hooks kept" \
  '[ $RC -eq 0 ] && ! grep -q "session-namer" "$H/$NS" && [ "$(nam "$H/$NS")" = "0 0 0 True True True" ]' "$OUT$(cat "$H/$NS")"
rm_home "$H"

H=$(new_home) || exit 2
inst "$H" sw15 --all --no-post
stops=$(/usr/bin/python3 -I -B -c 'import json, sys
h = json.load(open(sys.argv[1]))["hooks"]
print(len([x for g in h["Stop"] for x in g["hooks"] if "/.claude/palmface/hooks/" in x["command"]]))' "$H/$NS" 2>&1)
check "install --all: the five Stop hooks are still there and the namer's three entries come on top (UserPromptSubmit, SessionStart)" \
  '[ $RC -eq 0 ] && [ "$stops" = 5 ] && [ "$(nam "$H/$NS" | cut -d" " -f1-4)" = "1 1 1 True" ]' "$OUT stops=$stops $(nam "$H/$NS")"
rm_home "$H"

CLTPY=/Library/Developer/CommandLineTools/usr/bin/python3
if [ ! -x "$CLTPY" ]; then
  lib_skip "namer fed payload: the Command Line Tools' python3 is missing, so hook.sh stays quiet by design"
else
  H=$(new_home) || exit 2
  inst "$H" sw15 --cmux --no-post
  FP="$WORK/fake-parent"
  mkdir -p "$FP"
  ln -s /bin/bash "$FP/claude"
  fed() { # home, script, payload, VAR=val...: the installed script under with_stubs, its nearest "claude" ancestor an interactive one (no -p)
    local h=$1 sc=$2
    printf '%s' "$3" > "$WORK/payload.json"
    shift 3
    # the trailing "exit" keeps bash from exec-ing the script, so the fake claude stays its parent
    with_stubs "$h" SESSION_NAMER_CLAUDE_BIN="$STUB_DIR/claude" "$@" "$FP/claude" -c \
      '/bin/bash "$HOME/.claude/palmface/hooks/session-namer/$1" < "$2"; exit $?' fake-claude "$sc" "$WORK/payload.json"
  }
  calls() { grep -c "^claude	" "$STUB_LOG" 2> /dev/null || true; }
  SID=00000000-0000-4000-8000-0000000000c9
  c0=$(calls)
  out=$(fed "$H" hook.sh '{"session_id":"'"$SID"'","hook_event_name":"UserPromptSubmit","prompt":"Set up the sidebar groups for my projects"}' STUB_CLAUDE_REPLY='🦉 cmux setup'); rc=$?
  flags='claude	-p --model haiku --tools  --disable-slash-commands --strict-mcp-config --setting-sources project --settings {"disableAllHooks":true} --no-session-persistence --system-prompt You name Claude Code sessions'
  check "a fed first prompt: hook.sh exits 0, prints nothing, makes exactly one claude call with the exact flag list, and leaves the name" \
    '[ $rc -eq 0 ] && [ -z "$out" ] && [ "$(calls)" = $((c0 + 1)) ] && [ "$(grep -c -F "$flags" "$STUB_LOG")" = 1 ] && [ "$(cat "$H/.claude/palmface/state/session-names/$SID.name" 2> /dev/null)" = "🦉 cmux setup" ]' \
    "rc=$rc out=$out calls=$(calls) $(cat "$STUB_LOG")"
  out=$(fed "$H" applier.sh '{"session_id":"'"$SID"'","hook_event_name":"UserPromptSubmit"}'); rc=$?
  check "then the applier prints one sessionTitle line, and calls nothing" \
    '[ $rc -eq 0 ] && [ "$out" = "{\"hookSpecificOutput\":{\"hookEventName\":\"UserPromptSubmit\",\"sessionTitle\":\"🦉 cmux setup\"}}" ] && [ "$(calls)" = $((c0 + 1)) ]' "rc=$rc out=$out"
  SID2=00000000-0000-4000-8000-0000000000d9
  for sw in PALMFACE_NAMER=off PALMFACE_HOOKS=off; do
    c1=$(calls)
    out=$(fed "$H" hook.sh '{"session_id":"'"$SID2"'","hook_event_name":"UserPromptSubmit","prompt":"Set up the sidebar groups for my projects"}' "$sw"); rc=$?
    out2=$(printf '{"session_id":"%s"}' "$SID" > "$WORK/p2.json"; with_stubs "$H" "$sw" /bin/bash "$H/$NMR/applier.sh" < "$WORK/p2.json")
    check "under $sw: hook.sh makes no claude call and leaves no name; the applier prints nothing" \
      '[ $rc -eq 0 ] && [ -z "$out" ] && [ "$(calls)" = "$c1" ] && [ ! -e "$H/.claude/palmface/state/session-names/$SID2.name" ] && [ -z "$out2" ]' "rc=$rc out=$out out2=$out2 $(cat "$STUB_LOG")"
  done
  rm_home "$H"
fi

echo "8. the picker, installed in a fake home"
H=$(new_home) || exit 2
inst "$H" sw15 --cmux --no-post
IPK="$H/.config/palmface/cmux/bin/palmface-pick"
FZD="$WORK/fakefzf"
mkdir -p "$FZD"
cat > "$FZD/fzf" << 'SH'
#!/bin/sh
# fake fzf: save stdin, print the input line whose first TAB field contains $FAKE_FZF_PICK (empty = Esc)
cat > "$FAKE_FZF_IN"
[ -n "$FAKE_FZF_PICK" ] || exit 130
while IFS= read -r l; do
  f=${l%%	*}
  case "$f" in *"$FAKE_FZF_PICK"*) printf '%s\n' "$l"; exit 0 ;; esac
done < "$FAKE_FZF_IN"
exit 1
SH
chmod 755 "$FZD/fzf"
FIN="$WORK/fzf-in.txt"
mkdir -p "$H/Projects/alpha" "$H/Projects/beta/inner" "$H/.config/palmface/cmux"
touch -t 202401010000 "$H/Projects/alpha"
touch -t 202402010000 "$H/Projects/beta"
touch -t 202403010000 "$H/Projects/beta/inner"
cp "$KIT/tests/fixtures/cmux/folders.sample.tsv" "$H/.config/palmface/cmux/folders.tsv"
SNAP8=$(snapshot "$H")
CT=$(printf '\t')
: > "$STUB_LOG"
# run the installed picker sealed: pk <stdin text> VAR=val... (PATH comes from the caller as a VAR=val)
pk() { local in=$1; shift; printf '%s' "$in" | sealed_cmux "$H" "$@" CLAUDE_PICK_DRY=1 PYTHONDONTWRITEBYTECODE=1 /bin/zsh -f "$IPK" 2> "$WORK/pk.err"; }
# jq for the filing cases comes from the suite's own PATH (macOS 14 has no /usr/bin/jq; the Brewfile installs one)
JQD="$WORK/jqdir"
mkdir -p "$JQD"
JQBIN=$(command -v jq 2> /dev/null) && ln -s "$JQBIN" "$JQD/jq"
FZPATH="$STUB_DIR:$FZD:$JQD:/usr/bin:/bin"
CMUXENV="CMUX_WORKSPACE_ID=ws-test"

out=$(FAKE_FZF_IN="$FIN" pk "" PATH="$FZPATH" FAKE_FZF_IN="$FIN" FAKE_FZF_PICK=zzz-nomatch); rc=$?
check "picker with fzf: it is fed exactly three entries, newest first (the nested one, beta, alpha), the nested one shown as 'inner  · beta'" \
  '[ "$(grep -c . "$FIN")" = 3 ] && [ "$(sed -n 1p "$FIN")" = "inner  · beta${CT}beta/inner" ] && [ "$(sed -n 2p "$FIN")" = "beta${CT}beta" ] && [ "$(sed -n 3p "$FIN")" = "alpha${CT}alpha" ]' "$(cat "$FIN")"
check "picker: Esc in fzf (no pick) starts claude in the home folder, group none" \
  '[ $rc -eq 0 ] && [ "$out" = "WOULD START claude in $H (group: none)" ]' "rc=$rc out=$out"

: > "$STUB_LOG"
out=$(pk "" PATH="$FZPATH" FAKE_FZF_IN="$FIN" FAKE_FZF_PICK=inner $CMUXENV); rc=$?
want="cmux${CT}workspace-action --workspace ws-test --action clear-name${CT}$H/Projects/beta/inner
cmux${CT}workspace-group list --json${CT}$H/Projects/beta/inner
cmux${CT}workspace-group add --group group:1 --workspace ws-test${CT}$H/Projects/beta/inner"
check "picker inside cmux: the nested folder is started with its group (Demo Group), printing WOULD START claude in .../beta/inner (group: Demo Group)" \
  '[ $rc -eq 0 ] && [ "$out" = "WOULD START claude in $H/Projects/beta/inner (group: Demo Group)" ]' "rc=$rc out=$out $(cat "$WORK/pk.err")"
check "picker inside cmux: the stub log holds, in order, clear-name, workspace-group list --json, workspace-group add --group group:1 (and nothing else)" \
  '[ "$(cut -f1,2,3 "$STUB_LOG")" = "$want" ]' "$(cat "$STUB_LOG")"

: > "$STUB_LOG"
out=$(pk "" PATH="$FZPATH" FAKE_FZF_IN="$FIN" FAKE_FZF_PICK=alpha $CMUXENV); rc=$?
check "picker with an unknown group (Missing Group): says no cmux group named, files nothing (no workspace-group add), still starts in the folder" \
  '[ $rc -eq 0 ] && grep -qF "palmface-pick: no cmux group named \"Missing Group\", so this row is not filed" "$WORK/pk.err" && ! grep -q "workspace-group add" "$STUB_LOG" &&
   grep -q "workspace-group list" "$STUB_LOG" && [ "$out" = "WOULD START claude in $H/Projects/alpha (group: Missing Group)" ]' "rc=$rc out=$out $(cat "$WORK/pk.err") $(cat "$STUB_LOG")"

: > "$STUB_LOG"
out=$(pk "" PATH="$FZPATH" FAKE_FZF_IN="$FIN" FAKE_FZF_PICK=inner); rc=$?
check "picker outside cmux (no CMUX_WORKSPACE_ID): starts in the folder and the stub log has no cmux call at all" \
  '[ $rc -eq 0 ] && [ "$out" = "WOULD START claude in $H/Projects/beta/inner (group: Demo Group)" ] && ! grep -q "^cmux" "$STUB_LOG"' "rc=$rc out=$out $(cat "$STUB_LOG")"

: > "$STUB_LOG"
out=$(pk "" PATH="$FZPATH" FAKE_FZF_IN="$FIN" FAKE_FZF_PICK=inner $CMUXENV TMUX=/tmp/tmux-test/default,1,0); rc=$?
check "picker inside tmux inside cmux (the workspace id there can be stale): says so, makes no cmux call, still starts in the folder" \
  '[ $rc -eq 0 ] && [ "$out" = "WOULD START claude in $H/Projects/beta/inner (group: Demo Group)" ] && ! grep -q "^cmux" "$STUB_LOG" &&
   grep -qF "palmface-pick: inside tmux, so the cmux row is not renamed or filed" "$WORK/pk.err"' "rc=$rc out=$out $(cat "$WORK/pk.err") $(cat "$STUB_LOG")"

# no fzf: numbered list on stderr
NOFZ="$STUB_DIR:/usr/bin:/bin"
out=$(pk "2
" PATH="$NOFZ"); rc=$?
err=$(cat "$WORK/pk.err")
check "picker without fzf: prints the 'fzf not found' line and a numbered list of three on stderr (1 inner, 2 beta, 3 alpha)" \
  'printf "%s\n" "$err" | grep -qF "palmface-pick: fzf not found, pick by number (Enter alone: home folder)" && [ "$(printf "%s\n" "$err" | grep -c -E "^ +[0-9]+\) ")" = 3 ] &&
   printf "%s\n" "$err" | grep -qF "  1) inner  · beta" && printf "%s\n" "$err" | grep -qF "  2) beta" && printf "%s\n" "$err" | grep -qF "  3) alpha"' "$err"
check "picker without fzf: the number 2 on stdin picks the second entry (beta, group Other Group)" \
  '[ $rc -eq 0 ] && [ "$out" = "WOULD START claude in $H/Projects/beta (group: Other Group)" ]' "rc=$rc out=$out"
for ans in "" "0" "x" "9"; do
  out=$(pk "$ans
" PATH="$NOFZ"); rc=$?
  check "picker without fzf: the answer '$ans' means the home folder" \
    '[ $rc -eq 0 ] && [ "$out" = "WOULD START claude in $H (group: none)" ]' "rc=$rc out=$out"
done

# no jq: PATH has only the stub dir and /bin
: > "$STUB_LOG"
out=$(pk "1
" PATH="$STUB_DIR:/bin" $CMUXENV); rc=$?
check "picker without jq (inside cmux, pick 1 by number): says jq not found and that the row is not filed into the group, and still starts there" \
  '[ $rc -eq 0 ] && grep -qF "palmface-pick: jq not found, so this row is not filed into group \"Demo Group\"" "$WORK/pk.err" &&
   [ "$out" = "WOULD START claude in $H/Projects/beta/inner (group: Demo Group)" ]' "rc=$rc out=$out $(cat "$WORK/pk.err")"
check "picker without jq: clear-name was logged, and no workspace-group call at all" \
  'grep -q "^cmux${CT}workspace-action --workspace ws-test --action clear-name" "$STUB_LOG" && ! grep -q "workspace-group" "$STUB_LOG"' "$(cat "$STUB_LOG")"

# no folders file
mv "$H/.config/palmface/cmux/folders.tsv" "$WORK/folders.tsv.away"
: > "$STUB_LOG"
out=$(pk "1
" PATH="$NOFZ" $CMUXENV); rc=$?
check "picker with no folders file (inside cmux): says so, makes no workspace-group call, still prints WOULD START (the plain list has two folders: beta, alpha)" \
  '[ $rc -eq 0 ] && grep -qF "palmface-pick: no folders file (" "$WORK/pk.err" && ! grep -q "workspace-group" "$STUB_LOG" && grep -q "^cmux${CT}workspace-action" "$STUB_LOG" &&
   [ "$out" = "WOULD START claude in $H/Projects/beta (group: none)" ] && [ "$(grep -c -E "^ +[0-9]+\) " "$WORK/pk.err")" = 2 ]' "rc=$rc out=$out $(cat "$WORK/pk.err")"
mv "$WORK/folders.tsv.away" "$H/.config/palmface/cmux/folders.tsv"

# Esc inside cmux, a huge number, edge-case folders (a space, a symlink, CRLF), Claude-history recency, no claude
: > "$STUB_LOG"
out=$(pk "" PATH="$FZPATH" FAKE_FZF_IN="$FIN" FAKE_FZF_PICK= $CMUXENV); rc=$?
check "picker: Esc inside cmux starts in the home folder and still releases the row's locked name (clear-name logged, nothing filed)" \
  '[ $rc -eq 0 ] && [ "$out" = "WOULD START claude in $H (group: none)" ] && grep -q "^cmux${CT}workspace-action --workspace ws-test --action clear-name" "$STUB_LOG" && ! grep -q "workspace-group" "$STUB_LOG"' "rc=$rc out=$out $(cat "$STUB_LOG")"
out=$(pk "99999999999999999999
" PATH="$NOFZ"); rc=$?
check "picker without fzf: a 20-digit answer means the home folder (no overflow into an entry)" \
  '[ $rc -eq 0 ] && [ "$out" = "WOULD START claude in $H (group: none)" ]' "rc=$rc out=$out $(cat "$WORK/pk.err")"
ER="$WORK/edge root"
mkdir -p "$ER/real dir" "$ER/old" "$ER/repo/sub" "$WORK/elsewhere/target"
ln -s "$WORK/elsewhere/target" "$ER/linked"
touch -t 202401010000 "$ER/real dir" "$ER/old" "$ER/repo" "$ER/repo/sub" "$WORK/elsewhere/target"
cp "$H/.config/palmface/cmux/folders.tsv" "$WORK/folders.keep"
printf 'repo/sub\tDemo Group \r\n' > "$H/.config/palmface/cmux/folders.tsv"
ENC=$(printf '%s' "$ER/old" | LC_ALL=C sed 's/[^A-Za-z0-9]/-/g')
mkdir -p "$H/.claude/projects/$ENC"
touch -t 202501010000 "$H/.claude/projects/$ENC"
: > "$STUB_LOG"
out=$(pk "" PATH="$FZPATH" FAKE_FZF_IN="$FIN" FAKE_FZF_PICK=sub $CMUXENV PALMFACE_PROJECTS="$ER"); rc=$?
check "picker edge cases: a folder with a space and a symlinked folder are listed, and the one with the newest Claude history comes first" \
  '[ "$(sed -n 1p "$FIN")" = "old${CT}old" ] && grep -qxF "real dir${CT}real dir" "$FIN" && grep -qxF "linked${CT}linked" "$FIN" && [ "$(grep -c . "$FIN")" = 5 ]' "$(cat "$FIN")"
check "picker edge cases: a folders.tsv saved with CRLF line ends still files the nested folder into its group (no stray CR, spaces trimmed)" \
  '[ $rc -eq 0 ] && [ "$out" = "WOULD START claude in $ER/repo/sub (group: Demo Group)" ] && grep -q "^cmux${CT}workspace-group add --group group:1 --workspace ws-test" "$STUB_LOG"' \
  "rc=$rc out=$out $(cat "$WORK/pk.err") $(cat "$STUB_LOG")"
cp "$WORK/folders.keep" "$H/.config/palmface/cmux/folders.tsv"
rm -rf "$H/.claude/projects"
out=$(printf '\n\n' | sealed_cmux "$H" PATH="$FZD:/bin" FAKE_FZF_IN="$FIN" FAKE_FZF_PICK=alpha PYTHONDONTWRITEBYTECODE=1 /bin/zsh -f "$IPK" 2>&1); rc=$?
check "picker with no claude on PATH: says so, waits for Enter and exits 127 (it never runs a claude found elsewhere)" \
  '[ $rc -eq 127 ] && printf "%s\n" "$out" | grep -qF "palmface-pick: claude is not on PATH"' "rc=$rc out=$out"

# roots
mkdir -p "$WORK/otherroot/gamma" "$WORK/otherroot/delta"
touch -t 202401010000 "$WORK/otherroot/gamma"
touch -t 202402010000 "$WORK/otherroot/delta"
out=$(pk "" PATH="$FZPATH" FAKE_FZF_IN="$FIN" FAKE_FZF_PICK=gamma PALMFACE_PROJECTS="$WORK/otherroot"); rc=$?
check "picker root: PALMFACE_PROJECTS pointing at another folder lists that folder's two folders (delta, gamma) and starts in the pick" \
  '[ $rc -eq 0 ] && [ "$(cut -f2 "$FIN" | tr "\n" " ")" = "delta gamma " ] && [ "$out" = "WOULD START claude in $WORK/otherroot/gamma (group: none)" ]' "rc=$rc out=$out $(cat "$FIN")"
H2=$(new_home) || exit 2
mkdir -p "$H2/code/one" "$H2/code/two"
out=$(printf '' | sealed_cmux "$H2" PATH="$FZPATH" FAKE_FZF_IN="$FIN" FAKE_FZF_PICK=two CLAUDE_PICK_DRY=1 /bin/zsh -f "$IPK" 2> /dev/null); rc=$?
check "picker root: a home with no Projects folder but a code folder lists code's folders and starts in the pick" \
  '[ $rc -eq 0 ] && [ "$(grep -c . "$FIN")" = 2 ] && [ "$out" = "WOULD START claude in $H2/code/two (group: none)" ]' "rc=$rc out=$out $(cat "$FIN")"
rm_home "$H2"
H2=$(new_home) || exit 2
out=$(printf 'x\n' | sealed_cmux "$H2" PATH="$NOFZ" CLAUDE_PICK_DRY=1 /bin/zsh -f "$IPK" 2> "$WORK/pk2.err"); rc=$?
check "picker root: a home with none of Projects, code, dev or src prints only the WOULD START line in the home folder, no list, no fzf-not-found line" \
  '[ $rc -eq 0 ] && [ "$out" = "WOULD START claude in $H2 (group: none)" ] && [ ! -s "$WORK/pk2.err" ]' "rc=$rc out=$out $(cat "$WORK/pk2.err")"
rm_home "$H2"

# starts claude by name
: > "$STUB_LOG"
out=$(printf '' | sealed_cmux "$H" PATH="$FZPATH" FAKE_FZF_IN="$FIN" FAKE_FZF_PICK=alpha /bin/zsh -f "$IPK" 2> "$WORK/pk.err"); rc=$?
check "picker without CLAUDE_PICK_DRY starts claude by name (the stub on PATH) in the picked folder, exit 0, and no other claude ran" \
  '[ $rc -eq 0 ] && [ "$(grep -c "^claude${CT}" "$STUB_LOG")" = 1 ] && [ "$(grep "^claude${CT}" "$STUB_LOG" | cut -f3)" = "$H/Projects/alpha" ] && [ -z "$out" ]' "rc=$rc out=$out $(cat "$STUB_LOG")"
check "the installed ~/.zshrc defines no claude function (whence -w claude says command, not function)" \
  '[ "$(with_stubs "$H" /bin/zsh -f -c "source ~/.zshrc; whence -w claude" 2>&1)" = "claude: command" ]' "$(with_stubs "$H" /bin/zsh -f -c "source ~/.zshrc; whence -w claude" 2>&1)"
check "running the picker (all the cases above) wrote nothing into the home" '[ "$(snapshot "$H")" = "$SNAP8" ]' "$(snap_diff "$SNAP8" "$(snapshot "$H")")"

echo "8b. doctor on the installed home (the picker's two lines and problems)"
cp "$STUB_LOG" "$STUB_LOG.pre8b"
IPR="$H/.config/palmface/cmux/bin/palmface-rows"
mkdir -p "$H/.config/cmux"
dr() { # PATH-extra-dir: palmface-rows doctor sealed, the stub's `settings path` naming the home's cmux.json
  sealed_cmux "$H" STUB_CMUX_SETTINGS="$H/$CJ" PALMFACE_SW_VERS="$WORK/sw15" PATH="$STUB_DIR:$1$JQD:$H/.config/palmface/cmux/bin:/usr/bin:/bin" "$IPR" doctor 2>&1
}
DOUT=$(dr "$FZD:"); DRC=$?
check "doctor with a fake fzf on PATH exits 0, prints 21 key lines and no problem line" \
  '[ $DRC -eq 0 ] && [ "$(printf "%s\n" "$DOUT" | grep -c -E "^[^:]+: ")" = 21 ] && [ "$(printf "%s\n" "$DOUT" | grep -v "^problem:" | grep -c .)" = 21 ] && ! printf "%s\n" "$DOUT" | grep -q "^problem:"' "$DOUT"
check "doctor names the picker: palmface actions are present and + runs palmface-new-session, and palmface-pick is the installed path" \
  'printf "%s\n" "$DOUT" | grep -qxF "palmface actions: new-session present, doctor present, + button runs palmface-new-session" &&
   printf "%s\n" "$DOUT" | grep -qxF "palmface-pick: $H/.config/palmface/cmux/bin/palmface-pick"' "$DOUT"
check "doctor counts the four Palmface actions in the installed cmux.json (new-session, doctor and the two sleep actions)" \
  'printf "%s\n" "$DOUT" | grep -qxF "cmux.json actions: 4"' "$DOUT"
DOUT=$(dr ""); DRC=$?
check "doctor without fzf on PATH prints exactly one problem line and it names fzf (the picker falls back to a numbered list)" \
  '[ $DRC -eq 0 ] && [ "$(printf "%s\n" "$DOUT" | grep -c "^problem:")" = 1 ] && printf "%s\n" "$DOUT" | grep "^problem:" | grep -q fzf' "$DOUT"
mv "$STUB_LOG.pre8b" "$STUB_LOG"
rm_home "$H"

echo "15. c15: the cmux.json refusals, a fresh cmux.json, the uninstall without Python, the post note"
# No Command Line Tools: install.sh and uninstall.sh put /usr/bin first on PATH, so a stub xcode-select on PATH is
# never reached. A failing xcode-select function, exported through the clean env the way bash 3.2 exports functions,
# is found before any PATH entry (the same idea as framework.sh's exported function).
NOCLT='BASH_FUNC_xcode-select%%=() {  return 1
}'

H=$(new_home) || exit 2
seed_home "$H"
mkdir -p "$H/.config/cmux"
printf '// only a comment\n// and another\n' > "$H/$CJ"
S0=$(snapshot "$H")
inst "$H" sw15 --cmux
check "P-1-1-2: a comments-only cmux.json: exit 1, the owner's one line, nothing written" \
  '[ $RC -eq 1 ] && printf "%s\n" "$OUT" | grep -qxF "palmface: error: ~/$CJ holds only comments, so Palmface cannot add settings. Put {} on its own line in it (or delete the file) and run the install again; nothing was changed." && [ "$(snapshot "$H")" = "$S0" ]' "$OUT"
printf '{\n  "a": 1,\n  "b" 2\n}\n' > "$H/$CJ"
S0=$(snapshot "$H")
inst "$H" sw15 --cmux
check "P-1-1-2: a cmux.json that is not valid for another reason: exit 1, says 'is not valid JSON once comments are removed (line 3)', nothing written" \
  '[ $RC -eq 1 ] && printf "%s\n" "$OUT" | grep -qF "palmface: error: ~/$CJ is not valid JSON once comments are removed (line 3)" && [ "$(snapshot "$H")" = "$S0" ]' "$OUT"
rm_home "$H"

FRESH="$KIT/tests/fixtures/cmux/fresh-cmux.jsonc"
H=$(new_home) || exit 2
seed_home "$H"
mkdir -p "$H/.config/cmux"
cp "$FRESH" "$H/$CJ"
S0=$(snapshot "$H")
inst "$H" sw15 --cmux
check "P-1-1-5: a fresh cmux.json (\$schema, schemaVersion, a commented-out template): install exits 0, takes the kit's keys, keeps the template text" \
  '[ $RC -eq 0 ] && [ "$(key "$H/$CJ" sidebar.compactAgentStatus)" = true ] && grep -qxF "  \"schemaVersion\": 1," "$H/$CJ" && grep -qF "//   \"exampleBinding\": \"cmd+k\"" "$H/$CJ"' "$OUT$(cat "$H/$CJ")"
S1=$(snapshot "$H")
inst "$H" sw15 --cmux
check "P-1-1-5: a second install of the fresh shape changes nothing" '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S1" ]' "$OUT$(snap_diff "$S1" "$(snapshot "$H")")"
uninst "$H"
check "P-1-1-5: uninstall gives the fresh shape back byte for byte" \
  '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S0" ] && cmp -s "$FRESH" "$H/$CJ"' "$OUT$(snap_diff "$S0" "$(snapshot "$H")")"
rm_home "$H"

H=$(new_home) || exit 2
seed_home "$H"
inst "$H" sw15 --cmux
printf '// edited after install\n' >> "$H/$CJ"
OUT=$(sealed_cmux "$H" "$NOCLT" /bin/bash "$KIT/uninstall.sh" 2>&1)
RC=$?
check "P-1-1-4: uninstall with no usable Python says so: 'left as is (no usable Python to clean it); its pre-install copy is' or 'it did not exist before Palmface'; exit 0" \
  '[ $RC -eq 0 ] && printf "%s\n" "$OUT" | grep -qE "left as is \(no usable Python to clean it\); (its pre-install copy is ~/.palmface-backup/|it did not exist before Palmface)"' "$OUT"
rm_home "$H"

H=$(new_home) || exit 2
seed_home "$H"
S0=$(snapshot "$H")
OUT=$(sealed_cmux "$H" PALMFACE_SW_VERS="$WORK/sw15" PALMFACE_APP_DIRS="$H/Applications" "$NOCLT" PALMFACE_PYTHON=/usr/bin/python3 /bin/bash "$KIT/install.sh" --cmux 2>&1)
RC=$?
check "P-2-1-2: PALMFACE_PYTHON=/usr/bin/python3 with no Command Line Tools: the warning says 'PALMFACE_PYTHON=/usr/bin/python3 works only once the Command Line Tools are there', the path once" \
  '[ $RC -eq 0 ] && printf "%s\n" "$OUT" | grep -qF "skipped ~/$CJ: PALMFACE_PYTHON=/usr/bin/python3 works only once the Command Line Tools are there" &&
   [ "$(printf "%s\n" "$OUT" | grep "skipped ~/$CJ" | grep -o "/usr/bin/python3" | wc -l | tr -d " ")" = 1 ]' "$OUT"
OUT=$(sealed_cmux "$H" PALMFACE_SW_VERS="$WORK/sw15" PALMFACE_APP_DIRS="$H/Applications" "$NOCLT" PALMFACE_PYTHON=python3 /bin/bash "$KIT/install.sh" --cmux 2>&1)
RC=$?
check "P-2-1-2: PALMFACE_PYTHON=python3 (a bare name) keeps 'is /usr/bin/python3, which works only once'" \
  'printf "%s\n" "$OUT" | grep -qF "PALMFACE_PYTHON=python3 is /usr/bin/python3, which works only once the Command Line Tools are there"' "$OUT"
rm_home "$H"

H=$(new_home) || exit 2
seed_home "$H"
inst "$H" sw15 --cmux
TEL="palmface: cmux sends anonymous usage data by default; to switch it off set sendAnonymousTelemetry to false in the \"app\" section of ~/.config/cmux/cmux.json. That is cmux's own setting; Palmface leaves it alone."
check "P-3-1-4: ONE palmface line on telemetry, the owner's text, once; the old 'turns ... on' wording is gone" \
  '[ "$(printf "%s\n" "$OUT" | grep -c "sendAnonymousTelemetry")" = 1 ] && printf "%s\n" "$OUT" | grep -qxF "$TEL" && ! printf "%s\n" "$OUT" | grep -q "turns sendAnonymousTelemetry"' "$OUT"
check "P-3-1-5: the post note names the Brewfile of this clone in full and no --file=Brewfile is left" \
  'printf "%s\n" "$OUT" | grep -qF "cmux: not installed yet. brew bundle --file=\"$KITP/Brewfile\" installs it" && ! printf "%s\n" "$OUT" | grep -qF -- "--file=Brewfile"' "$OUT"
NAMER="palmface: the session namer sends the first prompt of each new session (up to 1500 characters) to Anthropic, through your own Claude login, to name the row; PALMFACE_NAMER=off turns it off."
check "P-9-1-3: the post note carries the namer line once, and SECURITY.md says the same (1500 characters, PALMFACE_NAMER=off, at most 3 tries)" \
  '[ "$(printf "%s\n" "$OUT" | grep -cxF "$NAMER")" = 1 ] && grep -qF "at most 1500 characters" "$KIT/SECURITY.md" && grep -qF "PALMFACE_NAMER=off" "$KIT/SECURITY.md" && grep -qF "at most 3 tries" "$KIT/SECURITY.md"' "$OUT"
check "P-10-1-4: the doctor hint says to open a new terminal" \
  'printf "%s\n" "$OUT" | grep -qF "to check the whole setup later, open a new terminal and run: palmface-rows doctor"' "$OUT"
rm_home "$H"

H=$(new_home) || exit 2
seed_home "$H"
XENV=PALMFACE_NAMER=off
inst "$H" sw15 --cmux
XENV=""
check "P-9-1-3: with PALMFACE_NAMER=off at install there is no namer line" '! printf "%s\n" "$OUT" | grep -qF "the session namer sends"' "$OUT"
rm_home "$H"

H=$(new_home) || exit 2
seed_home "$H"
mkdir -p "$H/.config/cmux" "$H/dotfiles"
printf '{ "schemaVersion": 1 }\n' > "$H/dotfiles/cmux.json"
ln -s "$H/dotfiles/cmux.json" "$H/$CJ"
inst "$H" sw15 --cmux
check "P-3-2-1: a symlinked cmux.json: the note prints the two sidebar lines to add by hand and no longer says to run the install again" \
  'printf "%s\n" "$OUT" | grep -qF "to wire it by hand, add these lines to ~/$CJ:" && printf "%s\n" "$OUT" | grep -qxF "      \"compactAgentStatus\": true," &&
   printf "%s\n" "$OUT" | grep -qxF "      \"showPorts\": false" && ! printf "%s\n" "$OUT" | grep -qF "run the install again once that is sorted"' "$OUT"
rm_home "$H"
H=$(new_home) || exit 2
seed_home "$H"
XENV=PALMFACE_PYTHON=/nonexistent
inst "$H" sw15 --cmux
XENV=""
check "P-3-2-1: another skip reason (no Python) keeps 'run the install again once that is sorted' and prints no hand-wiring lines" \
  'printf "%s\n" "$OUT" | grep -qF "run the install again once that is sorted" && ! printf "%s\n" "$OUT" | grep -qF "to wire it by hand"' "$OUT"
rm_home "$H"

summary "smoke-cmux"
