#!/bin/bash
# shellcheck disable=SC2016,SC2034,SC2088  # check() conditions are eval'd later; descriptions name ~ paths
# rows-optin.sh: the rows layer is opt-in. --rows installs the static LaunchAgent plist
# (com.palmface.agent-rows), loads it through launchctl, and sets automation.socketControlMode;
# --all never does any of it; uninstall boots the agent out first and then puts every file back.
# A socketControlMode you already set is left alone and the exact line to change is printed.
# Never touches the real home (see tests/lib.sh), never runs the real launchctl or cmux (stubs
# first on PATH, a clean env, sandbox-exec where it works). install.sh puts the system folders first
# on PATH, so the post script reaches the stub only through PALMFACE_LAUNCHCTL, which every run here sets.
#
# Usage: tests/rows-optin.sh
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

# The jsonc row runs tools/jsonc.py on /usr/bin/python3 (only an installer stub without the Command Line Tools).
if ! xcode-select -p > /dev/null 2>&1 || [ ! -x /usr/bin/python3 ]; then
  lib_skip "rows-optin: the system python is not available (no Command Line Tools); the cmux.json row needs it, suite not run"
  summary "rows-optin"
  exit 0
fi

WORK=$(mktemp -d "$TMP_ROOT/palmface-rows-optin.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
make_stubs "$WORK/stubs"
: > "$STUB_LOG"
# launchctl wrapper: records, beside the stub's own log, whether the plist was still there at each call
mv "$STUB_DIR/launchctl" "$STUB_DIR/launchctl.real"
cat > "$STUB_DIR/launchctl" << WRAP
#!/bin/sh
if [ -f "\$HOME/Library/LaunchAgents/com.palmface.agent-rows.plist" ]; then p=present; else p=gone; fi
printf '%s plist=%s\n' "\$*" "\$p" >> "\$STUB_LOG.plist"
exec "$STUB_DIR/launchctl.real" "\$@"
WRAP
chmod 755 "$STUB_DIR/launchctl"
PLOG="$STUB_LOG.plist"
: > "$PLOG"
printf '#!/bin/sh\necho 15.2\n' > "$WORK/sw15"
chmod 755 "$WORK/sw15"

CT=$(printf '\t')
UIDN=$(id -u)
LABEL=com.palmface.agent-rows
PL=Library/LaunchAgents/$LABEL.plist
CJ=.config/cmux/cmux.json
RB=.config/palmface/cmux/bin/palmface-rows
UNDO=.palmface-backup/undo/rows
OUT="" RC=0
inst() { # kit dir, home, args...: install.sh sealed, stubs first, a clean env; sets OUT and RC
  local k=$1 h=$2
  shift 2
  OUT=$(sealed_cmux "$h" PALMFACE_LAUNCHCTL="$STUB_DIR/launchctl" PALMFACE_SW_VERS="$WORK/sw15" PALMFACE_APP_DIRS="$h/Applications" /bin/bash "$k/install.sh" "$@" 2>&1)
  RC=$?
}
uninst() { # script, home: an uninstall.sh the same way; sets OUT and RC
  OUT=$(sealed_cmux "$2" PALMFACE_LAUNCHCTL="$STUB_DIR/launchctl" /bin/bash "$1" 2>&1)
  RC=$?
}
plain() { /usr/bin/python3 -I -B "$KIT/tools/jsonc.py" strip "$1"; }
key() { plain "$1" | /usr/bin/plutil -extract "$2" raw -o - - 2> /dev/null; }
plkey() { /usr/bin/plutil -extract "$2" raw -o - "$1" 2> /dev/null; }
nlc() { grep -c "^launchctl${CT}$1" "$STUB_LOG"; } # how many launchctl calls start with $1
seed_rows() { # home: the cmux layer's palmface-rows is installed (--rows alone needs it)
  mkdir -p "$1/.config/palmface/cmux/bin"
  printf '#!/bin/sh\nexit 0\n' > "$1/$RB"
  chmod 755 "$1/$RB"
}
seed_cj() { # home, text: the user's own cmux.json
  mkdir -p "$1/.config/cmux"
  printf '%s\n' "$2" > "$1/$CJ"
}
USER_CJ='{
  // my cmux settings
  "fontSize": 13
}'
sealed_ready || true # once, in this shell: a sandbox that cannot run prints one counted skip here

echo "1. the layer's files"
check "rows/layer.tsv has exactly the three rows: the plist copy, the automation jsonc fragment, the post script" \
  '[ "$(grep -v "^#" "$KIT/rows/layer.tsv" | grep -c .)" = 3 ] &&
   grep -qx "copy${CT}com.palmface.agent-rows.plist${CT}$PL" "$KIT/rows/layer.tsv" &&
   grep -qx "jsonc${CT}cmux.automation.jsonc${CT}$CJ" "$KIT/rows/layer.tsv" &&
   grep -qx "post${CT}post/launchagent.sh${CT}-" "$KIT/rows/layer.tsv"' "$(cat "$KIT/rows/layer.tsv")"
check "the plist passes plutil -lint and holds no home path" '/usr/bin/plutil -lint "$KIT/rows/$LABEL.plist" > /dev/null && ! grep -q "/Users/" "$KIT/rows/$LABEL.plist"' \
  "$(/usr/bin/plutil -lint "$KIT/rows/$LABEL.plist" 2>&1)"
P="$KIT/rows/$LABEL.plist"
check "the plist is static: Label, KeepAlive, RunAtLoad, ProcessType Background, StandardOutPath /dev/null" \
  '[ "$(plkey "$P" Label)" = "$LABEL" ] && [ "$(plkey "$P" KeepAlive)" = true ] && [ "$(plkey "$P" RunAtLoad)" = true ] &&
   [ "$(plkey "$P" ProcessType)" = Background ] && [ "$(plkey "$P" StandardOutPath)" = /dev/null ]' "$(cat "$P")"
BREW_PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
check "the plist sets EnvironmentVariables.PATH to brew's two bin dirs then launchd's standard PATH, and no other variable (launchd's own PATH has no brew dir)" \
  '[ "$(plkey "$P" EnvironmentVariables.PATH)" = "$BREW_PATH" ] &&
   [ "$(/usr/bin/plutil -convert json -o - "$P" | /usr/bin/python3 -c "import json,sys; print(\",\".join(sorted(json.load(sys.stdin)[\"EnvironmentVariables\"])))")" = PATH ] &&
   [ "$(/usr/bin/plutil -convert json -o - "$P" | /usr/bin/python3 -c "import json,sys; print(\",\".join(sorted(json.load(sys.stdin))))")" = EnvironmentVariables,KeepAlive,Label,ProcessType,ProgramArguments,RunAtLoad,StandardOutPath ]' "$(cat "$P")"
check "the plist runs palmface-rows chains through /bin/sh -c with \$HOME (launchd gives the agent HOME), nothing else" \
  '[ "$(plkey "$P" ProgramArguments.0)" = /bin/sh ] && [ "$(plkey "$P" ProgramArguments.1)" = -c ] &&
   [ "$(plkey "$P" ProgramArguments.2)" = "exec \"\$HOME/.config/palmface/cmux/bin/palmface-rows\" chains" ] && [ -z "$(plkey "$P" ProgramArguments.3)" ]' "$(cat "$P")"
check "the fragment sets automation.socketControlMode to automation and no other key" \
  '[ "$(key "$KIT/rows/cmux.automation.jsonc" automation.socketControlMode)" = automation ] &&
   [ "$(plain "$KIT/rows/cmux.automation.jsonc")" = "{\"automation\": {\"socketControlMode\": \"automation\"}}" ]' "$(plain "$KIT/rows/cmux.automation.jsonc" 2>&1)"
check "the post script is executable-clean bash: bash -n passes, bootstraps through \${PALMFACE_LAUNCHCTL:-launchctl}, registers via \$PALMFACE_UNDO_FILE" \
  '/bin/bash -n "$KIT/rows/post/launchagent.sh" && grep -q "PALMFACE_LAUNCHCTL:-launchctl" "$KIT/rows/post/launchagent.sh" && grep -q "PALMFACE_UNDO_FILE" "$KIT/rows/post/launchagent.sh" && grep -q "bootstrap" "$KIT/rows/post/launchagent.sh"' \
  "$(/bin/bash -n "$KIT/rows/post/launchagent.sh" 2>&1)"

echo "2. --all never installs the agent"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
: > "$STUB_LOG"
inst "$KIT" "$H" --all --dry-run
check "--all --dry-run exits 0, writes nothing, prints no plist or LaunchAgents line and no rows line" \
  '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S0" ] && ! printf "%s\n" "$OUT" | grep -q -E "LaunchAgents|agent-rows|(^|[^_[:alnum:]])rows/"' "$OUT"
check "--all --dry-run made no launchctl call" '[ "$(nlc "")" = 0 ] && ! grep -q launchctl "$STUB_LOG"' "$(cat "$STUB_LOG")"
inst "$KIT" "$H" --all --no-post
check "--all (a real run) exits 0 and leaves no Library/LaunchAgents file" '[ $RC -eq 0 ] && [ -z "$(find "$H/Library/LaunchAgents" -type f 2> /dev/null)" ] && [ ! -e "$H/$PL" ]' "$OUT"
check "--all (a real run; --no-post, as every suite runs --all, so this covers the file side: the dry run above shows no rows post planned) left the launchctl stub log empty and loaded nothing" '[ ! -s "$STUB_LOG" ] && [ ! -s "$STUB_LOG.launchctl" ]' "$(cat "$STUB_LOG")"
check "--all (a real run) wrote no rows undo folder and no automation key into cmux.json" \
  '[ ! -e "$H/$UNDO" ] && [ -z "$(key "$H/$CJ" automation.socketControlMode)" ]' "$(plain "$H/$CJ" 2>&1)"
uninst "$H/.palmface-backup/uninstall.sh" "$H"
rm_home "$H"

echo "3. --rows: dry run, install, uninstall"
H=$(new_home) || exit 2
seed_cj "$H" "$USER_CJ"
seed_rows "$H"
S0=$(snapshot "$H")
: > "$STUB_LOG"; : > "$PLOG"
inst "$KIT" "$H" --rows --dry-run
check "--rows --dry-run exits 0 and creates nothing" '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S0" ]' "$OUT$(snap_diff "$S0" "$(snapshot "$H")")"
check "--rows --dry-run prints the would-lines: the plist copy, the cmux.json splice, the post script" \
  'printf "%s\n" "$OUT" | grep -qxF "would copy  ~/$PL" && printf "%s\n" "$OUT" | grep -qxF "would jsonc  ~/$CJ" && printf "%s\n" "$OUT" | grep -qxF "would run  rows/post/launchagent.sh"' "$OUT"
check "--rows --dry-run made no launchctl call" '! grep -q launchctl "$STUB_LOG"' "$(cat "$STUB_LOG")"

inst "$KIT" "$H" --rows
check "--rows exits 0 and installs the plist, byte for byte" '[ $RC -eq 0 ] && cmp -s "$KIT/rows/$LABEL.plist" "$H/$PL"' "$OUT"
check "--rows logged launchctl bootstrap gui/<uid> with the installed plist" \
  '[ "$(nlc "bootstrap gui/$UIDN $H/$PL${CT}")" = 1 ]' "$(cat "$STUB_LOG")"
check "--rows loaded the label (the stub's print says so)" 'grep -qx "$LABEL" "$STUB_LOG.launchctl"' "$(cat "$STUB_LOG.launchctl" 2> /dev/null)"
check "--rows put automation.socketControlMode = automation into cmux.json and kept your comment and key" \
  '[ "$(key "$H/$CJ" automation.socketControlMode)" = automation ] && [ "$(key "$H/$CJ" fontSize)" = 13 ] && grep -q "// my cmux settings" "$H/$CJ"' "$(cat "$H/$CJ")"
check "--rows prints no pre-set-mode warning when the key was not set" '! printf "%s\n" "$OUT" | grep -q "already sets socketControlMode"' "$OUT"
check "--rows wrote the undo script copy under ~/$UNDO/ (executable)" '[ -x "$H/$UNDO/launchagent.sh" ]' "$(ls -l "$H/.palmface-backup/undo" 2> /dev/null)"
check "--rows is idempotent: a second run exits 0 and changes no file" \
  'S1=$(snapshot "$H"); inst "$KIT" "$H" --rows; [ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S1" ]' "$OUT"

: > "$STUB_LOG"; : > "$PLOG"
uninst "$H/.palmface-backup/uninstall.sh" "$H"
check "uninstall exits 0, boots the agent out (launchctl bootout gui/<uid>/label) and unloads it" \
  '[ $RC -eq 0 ] && [ "$(nlc "bootout gui/$UIDN/$LABEL${CT}")" = 1 ] && [ ! -s "$STUB_LOG.launchctl" ]' "$OUT$(cat "$STUB_LOG")"
check "uninstall booted out while the plist was still in place (bootout first, then the file goes)" \
  'grep -qx "bootout gui/$UIDN/$LABEL plist=present" "$PLOG" && ! grep -q "plist=gone" "$PLOG"' "$(cat "$PLOG")"
check "uninstall removed the plist and the undo folder, restored cmux.json, and the home equals its snapshot" \
  '[ ! -e "$H/$PL" ] && [ ! -e "$H/$UNDO" ] && [ "$(snapshot "$H")" = "$S0" ]' "$OUT$(snap_diff "$S0" "$(snapshot "$H")")"
check "snap_diff after uninstall is empty" '[ -z "$(snap_diff "$S0" "$(snapshot "$H")")" ]' "$(snap_diff "$S0" "$(snapshot "$H")")"
rm_home "$H"

echo "4. a socketControlMode you already set"
H=$(new_home) || exit 2
seed_cj "$H" '{
  "automation": { "socketControlMode": "cmuxOnly" } // my choice
}'
seed_rows "$H"
S0=$(snapshot "$H")
CJ0=$(cat "$H/$CJ")
: > "$STUB_LOG"; : > "$PLOG"
inst "$KIT" "$H" --rows
check "--rows with a pre-set mode exits 0 and leaves cmux.json byte for byte as it was" '[ $RC -eq 0 ] && [ "$(cat "$H/$CJ")" = "$CJ0" ] && [ "$(key "$H/$CJ" automation.socketControlMode)" = cmuxOnly ]' "$OUT$(cat "$H/$CJ")"
check "--rows prints your line and the exact line to change by hand" \
  'printf "%s\n" "$OUT" | grep -qF "rows:   \"socketControlMode\": \"cmuxOnly\"" && printf "%s\n" "$OUT" | grep -qF "change that line by hand" && printf "%s\n" "$OUT" | grep -qF "\"socketControlMode\": \"automation\""' "$OUT"
check "the plist is still installed and loaded with a pre-set mode" '[ -f "$H/$PL" ] && [ "$(nlc "bootstrap gui/$UIDN ")" = 1 ]' "$OUT$(cat "$STUB_LOG")"
DOUT=$(sealed_cmux "$H" STUB_CMUX_SETTINGS="$H/$CJ" PALMFACE_LAUNCHCTL="$STUB_DIR/launchctl" /usr/bin/python3 -I -B -c "
import sys
sys.path.insert(0, '$KIT/cmux/lib')
from agent_rows import doctor
print('\n'.join(doctor.problems({'chains launchagent': 'loaded', 'cmux socket mode': doctor.socket_mode(open('$H/$CJ').read())})))" 2>&1)
check "doctor's problem lines name the socket-mode mismatch while the agent is on" 'printf "%s\n" "$DOUT" | grep -qF "\"socketControlMode\": \"automation\""' "$DOUT"
uninst "$H/.palmface-backup/uninstall.sh" "$H"
check "uninstall with a pre-set mode gives the snapshot back (your cmux.json untouched)" '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S0" ]' "$OUT$(snap_diff "$S0" "$(snapshot "$H")")"
rm_home "$H"
# a mode named only inside a /* */ comment is not a setting: the key lands and no note is printed
H=$(new_home) || exit 2
seed_cj "$H" '{
  /* "socketControlMode": "cmuxOnly" was here */
  "sidebar": { "showPorts": true }
}'
seed_rows "$H"
: > "$STUB_LOG"; : > "$PLOG"
inst "$KIT" "$H" --rows
check "a mode only inside a /* */ comment: --rows sets automation and prints no pre-set note" \
  '[ $RC -eq 0 ] && [ "$(key "$H/$CJ" automation.socketControlMode)" = automation ] && ! printf "%s\n" "$OUT" | grep -q "already sets socketControlMode"' "$OUT$(cat "$H/$CJ")"
rm_home "$H"
# a mode named only in a // comment after code on the same line is not a setting either
H=$(new_home) || exit 2
seed_cj "$H" '{
  "fontSize": 13, // was: "socketControlMode": "cmuxOnly"
  "sidebar": { "showPorts": true }
}'
seed_rows "$H"
: > "$STUB_LOG"; : > "$PLOG"
inst "$KIT" "$H" --rows
check "a mode only in a trailing // comment after code: --rows sets automation and prints no pre-set note" \
  '[ $RC -eq 0 ] && [ "$(key "$H/$CJ" automation.socketControlMode)" = automation ] && ! printf "%s\n" "$OUT" | grep -q "already sets socketControlMode"' "$OUT$(cat "$H/$CJ")"
rm_home "$H"
# a real pre-set key on a line that also holds a string with // in it: the string is not a comment, the note still prints
H=$(new_home) || exit 2
seed_cj "$H" '{
  "url": "https://example.invalid/x", "automation": { "socketControlMode": "cmuxOnly" }
}'
seed_rows "$H"
CJ0=$(cat "$H/$CJ")
: > "$STUB_LOG"; : > "$PLOG"
inst "$KIT" "$H" --rows
check "a pre-set mode on a line with a // inside a string: cmux.json untouched and the note names the value" \
  '[ $RC -eq 0 ] && [ "$(cat "$H/$CJ")" = "$CJ0" ] && printf "%s\n" "$OUT" | grep -qF "rows:   \"socketControlMode\": \"cmuxOnly\""' "$OUT$(cat "$H/$CJ")"
rm_home "$H"

echo "5. the clone moved away before uninstall"
H=$(new_home) || exit 2
seed_cj "$H" "$USER_CJ"
seed_rows "$H"
S0=$(snapshot "$H")
COPY="$WORK/clone"
mkdir -p "$COPY"
tar -C "$KIT" --exclude=.git --exclude=.handoff -cf - . | tar -C "$COPY" -xf -
: > "$STUB_LOG"; : > "$PLOG"
inst "$COPY" "$H" --rows
check "installing --rows from a copy of the kit exits 0, loads the agent and registers the undo copy" \
  '[ $RC -eq 0 ] && [ "$(nlc "bootstrap gui/$UIDN ")" = 1 ] && [ -x "$H/$UNDO/launchagent.sh" ]' "$OUT"
check "~/$UNDO/ exists after install" '[ -d "$H/$UNDO" ]' "$(ls -la "$H/.palmface-backup" 2> /dev/null)"
mv "$COPY" "$WORK/clone-gone"
: > "$STUB_LOG"; : > "$PLOG"
uninst "$H/.palmface-backup/uninstall.sh" "$H"
check "with the clone gone, uninstall exits 0 and the stub log still shows bootout, made while the plist was there" \
  '[ $RC -eq 0 ] && [ "$(nlc "bootout gui/$UIDN/$LABEL${CT}")" = 1 ] && grep -qx "bootout gui/$UIDN/$LABEL plist=present" "$PLOG"' "$OUT$(cat "$STUB_LOG")"
check "with the clone gone, snap_diff is empty (plist removed, cmux.json restored)" '[ -z "$(snap_diff "$S0" "$(snapshot "$H")")" ]' "$(snap_diff "$S0" "$(snapshot "$H")")"
check "~/$UNDO/ is gone after uninstall" '[ ! -e "$H/$UNDO" ] && [ ! -e "$H/.palmface-backup/undo" ]' "$(ls -la "$H/.palmface-backup" 2> /dev/null)"
rm_home "$H"

echo "6. --rows without the cmux layer: the rows layer is skipped as a whole"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
: > "$STUB_LOG"; : > "$PLOG"
inst "$KIT" "$H" --rows --dry-run
check "--rows --dry-run alone (no cmux layer): exit 0, the warning names --cmux --rows, no rows line planned, nothing written" \
  '[ $RC -eq 0 ] && printf "%s\n" "$OUT" | grep -F "skipped the rows layer" | grep -qF -- "--cmux --rows" && ! printf "%s\n" "$OUT" | grep -q -E "^would " && [ "$(snapshot "$H")" = "$S0" ]' "$OUT"
inst "$KIT" "$H" --rows
check "--rows alone (no cmux layer): exit 0 and the warning names --cmux --rows" \
  '[ $RC -eq 0 ] && printf "%s\n" "$OUT" | grep -F "warning: skipped the rows layer" | grep -qF -- "--cmux --rows"' "$OUT"
check "--rows alone wrote nothing of the rows layer: no plist, no automation key, no rows undo, no launchctl call" \
  '[ ! -e "$H/$PL" ] && [ ! -e "$H/$CJ" ] && [ ! -e "$H/$UNDO" ] && [ ! -s "$STUB_LOG" ] && [ ! -s "$PLOG" ]' "$OUT$(cat "$STUB_LOG")$(snap_diff "$S0" "$(snapshot "$H")")"
check "--rows alone leaves the home as the pre-install snapshot (nothing to install writes nothing)" '[ "$(snapshot "$H")" = "$S0" ]' "$(snap_diff "$S0" "$(snapshot "$H")")"
rm_home "$H"
H=$(new_home) || exit 2
: > "$STUB_LOG"; : > "$PLOG"
inst "$KIT" "$H" --cmux --rows --no-post
check "--cmux --rows is not skipped: the plist lands and no skip warning is printed" '[ $RC -eq 0 ] && cmp -s "$KIT/rows/$LABEL.plist" "$H/$PL" && ! printf "%s\n" "$OUT" | grep -q "skipped the rows layer"' "$OUT"
rm_home "$H"
H=$(new_home) || exit 2
seed_rows "$H"
: > "$STUB_LOG"; : > "$PLOG"
inst "$KIT" "$H" --rows
check "--rows alone with the cmux layer already installed: plist lands and launchctl bootstrap is logged, no skip warning" \
  '[ $RC -eq 0 ] && cmp -s "$KIT/rows/$LABEL.plist" "$H/$PL" && [ "$(nlc "bootstrap gui/$UIDN ")" = 1 ] && ! printf "%s\n" "$OUT" | grep -q "skipped the rows layer"' "$OUT$(cat "$STUB_LOG")"
rm_home "$H"
H=$(new_home) || exit 2
mkdir -p "$H/Library/LaunchAgents"
cp "$KIT/rows/$LABEL.plist" "$H/$PL"
: > "$STUB_LOG"; : > "$PLOG"
OUT=$(sealed_cmux "$H" PALMFACE_HOME="$H" PALMFACE_LAUNCHCTL="$STUB_DIR/launchctl" /bin/bash "$KIT/rows/post/launchagent.sh" 2>&1)
RC=$?
check "the post script with palmface-rows missing: exit 0, one plain line naming --cmux --rows, no bootstrap or bootout" \
  '[ $RC -eq 0 ] && [ "$(printf "%s\n" "$OUT" | grep -c .)" = 1 ] && printf "%s\n" "$OUT" | grep -qF "palmface-rows (the cmux layer) is not installed, so the LaunchAgent was not loaded: run ./install.sh --cmux --rows" && [ ! -s "$STUB_LOG" ]' "$OUT$(cat "$STUB_LOG")"
rm_home "$H"

# P-13-2-1: when the automation key cannot be written (no usable Python, or a symlink in the way) the whole rows layer is
# skipped: no plist (launchd would load it at the next login), no launchctl call; the cmux layer still installs
rows_skipped() { # label: the checks both causes share (OUT, RC and H are set)
  check "$1: exit 0, the rows layer is skipped with one warning that names the automation key" \
    '[ $RC -eq 0 ] && [ "$(printf "%s\n" "$OUT" | grep -c "warning: skipped the rows layer")" = 1 ] && printf "%s\n" "$OUT" | grep "warning: skipped the rows layer" | grep -qF "socketControlMode"' "$OUT"
  check "$1: no plist in LaunchAgents, no rows undo, no launchctl call, the cmux layer still installed" \
    '[ ! -e "$H/$PL" ] && [ ! -e "$H/$UNDO" ] && [ ! -s "$STUB_LOG" ] && [ ! -s "$PLOG" ] && [ -x "$H/$RB" ]' "$OUT$(cat "$STUB_LOG")"
}
H=$(new_home) || exit 2
S0=$(snapshot "$H")
: > "$STUB_LOG"; : > "$PLOG"
OUT=$(sealed_cmux "$H" PALMFACE_PYTHON=/nonexistent PALMFACE_LAUNCHCTL="$STUB_DIR/launchctl" PALMFACE_SW_VERS="$WORK/sw15" PALMFACE_APP_DIRS="$H/Applications" /bin/bash "$KIT/install.sh" --cmux --rows 2>&1)
RC=$?
rows_skipped "--cmux --rows with no usable Python"
check "...and the cmux layer's own cmux.json skip is still reported, no cmux.json written" \
  'printf "%s\n" "$OUT" | grep -q "warning: skipped ~/.config/cmux/cmux.json" && [ ! -e "$H/$CJ" ]' "$OUT"
uninst "$H/.palmface-backup/uninstall.sh" "$H"
check "uninstall after the skipped rows layer gives the snapshot back exactly" '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S0" ]' "$OUT$(snap_diff "$S0" "$(snapshot "$H")")"
rm_home "$H"

H=$(new_home) || exit 2
seed_rows "$H"
: > "$STUB_LOG"; : > "$PLOG"
OUT=$(sealed_cmux "$H" PALMFACE_PYTHON=/nonexistent PALMFACE_LAUNCHCTL="$STUB_DIR/launchctl" PALMFACE_SW_VERS="$WORK/sw15" PALMFACE_APP_DIRS="$H/Applications" /bin/bash "$KIT/install.sh" --rows 2>&1)
RC=$?
check "--rows alone (cmux installed) with no usable Python: exit 0, 'nothing to install: the rows layer was skipped', nothing written" \
  '[ $RC -eq 0 ] && printf "%s\n" "$OUT" | grep -qF "nothing to install: the rows layer was skipped" && [ ! -e "$H/$PL" ] && [ ! -s "$STUB_LOG" ]' "$OUT"
OUT=$(sealed_cmux "$H" PALMFACE_PYTHON=/nonexistent PALMFACE_LAUNCHCTL="$STUB_DIR/launchctl" PALMFACE_SW_VERS="$WORK/sw15" PALMFACE_APP_DIRS="$H/Applications" /bin/bash "$KIT/install.sh" --rows --dry-run 2>&1)
RC=$?
check "--rows --dry-run with no usable Python plans no rows line" '[ $RC -eq 0 ] && ! printf "%s\n" "$OUT" | grep -q -E "^would .*(LaunchAgents|agent-rows)"' "$OUT"
rm_home "$H"

for kind in dir file; do
  H=$(new_home) || exit 2
  S0=$(snapshot "$H")
  mkdir -p "$H/elsewhere"
  if [ "$kind" = dir ]; then
    ln -s "$H/elsewhere" "$H/.config/cmux" 2> /dev/null || { mkdir -p "$H/.config" && ln -s "$H/elsewhere" "$H/.config/cmux"; }
  else
    mkdir -p "$H/.config/cmux" && printf '{}\n' > "$H/elsewhere/real.json" && ln -s "$H/elsewhere/real.json" "$H/$CJ"
  fi
  S1=$(snapshot "$H")
  : > "$STUB_LOG"; : > "$PLOG"
  inst "$KIT" "$H" --cmux --rows
  rows_skipped "--cmux --rows with a symlinked cmux.json ($kind)"
  check "...and the warning blames the symlink, not Python" 'printf "%s\n" "$OUT" | grep "warning: skipped the rows layer" | grep -qF "symlink" && ! printf "%s\n" "$OUT" | grep "warning: skipped the rows layer" | grep -q "Python"' "$OUT"
  uninst "$H/.palmface-backup/uninstall.sh" "$H"
  check "uninstall after the symlink skip gives the snapshot back exactly ($kind)" '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S1" ]' "$OUT$(snap_diff "$S1" "$(snapshot "$H")")"
  rm_home "$H"
done

# the second guard on its own: the post script, called directly with cmux.json in the skipped list, loads nothing
H=$(new_home) || exit 2
mkdir -p "$H/Library/LaunchAgents"
cp "$KIT/rows/$LABEL.plist" "$H/$PL"
seed_rows "$H"
: > "$STUB_LOG"; : > "$PLOG"
OUT=$(sealed_cmux "$H" PALMFACE_HOME="$H" PALMFACE_SKIPPED=".config/cmux/cmux.json
" PALMFACE_LAUNCHCTL="$STUB_DIR/launchctl" /bin/bash "$KIT/rows/post/launchagent.sh" 2>&1)
RC=$?
check "the post script with cmux.json in PALMFACE_SKIPPED: exit 0, one plain line naming the automation key, no bootstrap or bootout" \
  '[ $RC -eq 0 ] && [ "$(printf "%s\n" "$OUT" | grep -c .)" = 1 ] && printf "%s\n" "$OUT" | grep -qF "socketControlMode" && printf "%s\n" "$OUT" | grep -qF "install again once that is sorted" && [ ! -s "$STUB_LOG" ]' "$OUT$(cat "$STUB_LOG")"
rm_home "$H"

echo "7. the agent, started as launchd starts it, reaches a tmux in a brew dir"
# Same setup as the prove probe p10: a fake tmux (it starts no server) in a dir that stands in for /opt/homebrew/bin, an empty dir
# for /usr/local/bin, tests/py/stub_cmux.py as cmux, one live chain, the plist's own ProgramArguments (plus --once), a fake home, sealed.
W7="$WORK/agent7"
mkdir -p "$W7/brew/bin" "$W7/usrlocal/bin" "$W7/chains/x" "$W7/proj-x/prompts"
H=$(new_home) || exit 2
sealed_cmux "$H" PALMFACE_SW_VERS=/usr/bin/true PALMFACE_APP_DIRS="$H/Applications" /bin/bash "$KIT/install.sh" --cmux --no-post < /dev/null > /dev/null 2>&1
cat > "$W7/brew/bin/tmux" << 'FT'
#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_TMUX_LOG"
case " $* " in *" list-sessions "*) cat "$FAKE_TMUX_SESSIONS"; exit 0 ;; esac
exit 1
FT
chmod 755 "$W7/brew/bin/tmux"
printf 'N=2 PHASE=build ROUND=1 BEFORE=x UPDATED=2026-12-14T10:00:00\n' > "$W7/chains/x/state"
printf '111 since 2026-12-14 10:00:00 c1..c5\n' > "$W7/chains/x/running"
printf '2026-12-14 10:00:00 c2: build starts\n' > "$W7/chains/x/chain.log"
printf '%s\n' "$W7/proj-x/prompts" > "$W7/chains/x/prompt-dir"
printf 'chain-x\t%s\n' "$W7/proj-x" > "$W7/sessions"
AGENT_CMD="$(plkey "$P" ProgramArguments.2) --once"
agent_once() { # PATH: run the plist's command line once; sets AOUT, ACALLS (fake tmux calls), AROWS (row titles made)
  : > "$W7/tmux.log"; : > "$W7/cmux.jsonl"; rm -f "$W7/cmux-state.json"
  AOUT=$(sealed_cmux "$H" PATH="$1" AGENT_ROW_CMUX="$KIT/tests/py/stub_cmux.py" STUB_CMUX_STATE="$W7/cmux-state.json" STUB_CMUX_LOG="$W7/cmux.jsonl" \
    CHAIN_STATE_ROOT="$W7/chains" FAKE_TMUX_LOG="$W7/tmux.log" FAKE_TMUX_SESSIONS="$W7/sessions" \
    "$(plkey "$P" ProgramArguments.0)" "$(plkey "$P" ProgramArguments.1)" "$AGENT_CMD" < /dev/null 2>&1)
  ACALLS=$(wc -l < "$W7/tmux.log" | tr -d ' ')
  AROWS=$(/usr/bin/python3 -c 'import json,sys
try: print(",".join(w["title"] for w in json.load(open(sys.argv[1]))["workspaces"]))
except Exception: pass' "$W7/cmux-state.json")
}
PLIST_PATH=$(plkey "$P" EnvironmentVariables.PATH)
LAUNCHD_PATH="${PLIST_PATH//\/opt\/homebrew\/bin/$W7/brew/bin}"
LAUNCHD_PATH="${LAUNCHD_PATH//\/usr\/local\/bin/$W7/usrlocal/bin}"
agent_once "$LAUNCHD_PATH"
check "the plist's PATH, with the brew dirs swapped for temp dirs (a fake tmux in the first): the agent's command line calls tmux and makes the row" \
  '[ "$ACALLS" -ge 1 ] && printf "%s\n" "$AROWS" | grep -qF "x"' "calls=$ACALLS rows=$AROWS out=$AOUT"
agent_once "/usr/bin:/bin:/usr/sbin:/sbin"
check "contrast: on launchd's bare standard PATH (no brew dir) the same command line makes no tmux call and no row (the bug's shape)" \
  '[ "$ACALLS" = 0 ] && [ -z "$AROWS" ]' "calls=$ACALLS rows=$AROWS out=$AOUT"
rm_home "$H"

echo "16. c15: the --rows line, a failing undo, a symlinked cmux.json that already has the key"
RL='palmface: --rows sets cmux'"'"'s socketControlMode to "automation": any program you run can drive cmux. uninstall.sh puts it back.'
H=$(new_home) || exit 2
seed_cj "$H" "$USER_CJ"
seed_rows "$H"
S0=$(snapshot "$H")
: > "$STUB_LOG"; : > "$PLOG"
inst "$KIT" "$H" --rows
check "P-13-1-6: --rows prints the socketControlMode line once, the owner's text" '[ $RC -eq 0 ] && [ "$(printf "%s\n" "$OUT" | grep -cxF "$RL")" = 1 ]' "$OUT"
# P-2-1-1: the agent's undo script fails: uninstall still exits 0, and its last line says how many steps failed
printf '#!/bin/bash\nexit 1\n' > "$H/$UNDO/launchagent.sh"
uninst "$H/.palmface-backup/uninstall.sh" "$H"
CL='palmface: not fully undone: 1 step(s) failed (see the warning above); run the command it names to finish.'
check "P-2-1-1: a failing undo script: uninstall exits 0 and ends with the one closing line" \
  '[ $RC -eq 0 ] && [ "$(printf "%s\n" "$OUT" | tail -n 1)" = "$CL" ] && [ "$(printf "%s\n" "$OUT" | grep -c "not fully undone")" = 1 ]' "$OUT"
check "P-2-1-1: the warning above it names the command to run" \
  'printf "%s\n" "$OUT" | grep "warning:" | grep -qF "/bin/bash ~/.palmface-backup/undo/rows/launchagent.sh --undo"' "$OUT"
rm_home "$H"
H=$(new_home) || exit 2
seed_cj "$H" "$USER_CJ"
seed_rows "$H"
inst "$KIT" "$H" --rows
uninst "$H/.palmface-backup/uninstall.sh" "$H"
check "P-2-1-1: a clean uninstall prints no 'not fully undone' line" '[ $RC -eq 0 ] && ! printf "%s\n" "$OUT" | grep -q "not fully undone"' "$OUT"
rm_home "$H"
H=$(new_home) || exit 2
seed_rows "$H"
inst "$KIT" "$H" --cmux
check "P-13-1-6: without --rows (--cmux) the line is absent" '! printf "%s\n" "$OUT" | grep -qF "socketControlMode to \"automation\""' "$OUT"
rm_home "$H"

# P-13-3-1: cmux.json behind a symlink whose linked file already sets the key: the rows layer loads (nothing is written through the link)
for kind in file dir; do
  H=$(new_home) || exit 2
  mkdir -p "$H/elsewhere"
  LINK_TXT='{
  // kept in a dotfiles folder
  "fontSize": 13,
  "automation": { "socketControlMode": "automation" }
}'
  if [ "$kind" = dir ]; then
    mkdir -p "$H/.config" && printf '%s\n' "$LINK_TXT" > "$H/elsewhere/cmux.json" && ln -s "$H/elsewhere" "$H/.config/cmux"
    LINKED="$H/elsewhere/cmux.json"
  else
    mkdir -p "$H/.config/cmux" && printf '%s\n' "$LINK_TXT" > "$H/elsewhere/real.json" && ln -s "$H/elsewhere/real.json" "$H/$CJ"
    LINKED="$H/elsewhere/real.json"
  fi
  S1=$(snapshot "$H")
  T0=$(cat "$LINKED")
  : > "$STUB_LOG"; : > "$PLOG"
  inst "$KIT" "$H" --cmux --rows
  check "P-13-3-1: symlinked cmux.json ($kind) that already sets the key: exit 0, the rows layer is not skipped, the plist is installed and loaded" \
    '[ $RC -eq 0 ] && ! printf "%s\n" "$OUT" | grep -q "skipped the rows layer" && [ -f "$H/$PL" ] && [ "$(nlc "bootstrap gui/$UIDN $H/$PL${CT}")" = 1 ] && grep -qx "$LABEL" "$STUB_LOG.launchctl"' "$OUT$(cat "$STUB_LOG")"
  check "P-13-3-1: nothing was written through the symlink ($kind), and no 'not written' warning from the rows post script" \
    '[ "$(cat "$LINKED")" = "$T0" ] && { [ -L "$H/$CJ" ] || [ -L "$H/.config/cmux" ]; } && ! printf "%s\n" "$OUT" | grep -q "rows: ~/.config/cmux/cmux.json was not written"' "$OUT"
  uninst "$H/.palmface-backup/uninstall.sh" "$H"
  check "P-13-3-1: uninstall ($kind) boots the agent out and gives the snapshot back exactly" \
    '[ $RC -eq 0 ] && [ "$(snapshot "$H")" = "$S1" ] && [ "$(nlc "bootout gui/$UIDN/$LABEL${CT}")" -ge 1 ]' "$OUT$(snap_diff "$S1" "$(snapshot "$H")")"
  rm_home "$H"
done
# ... and when the linked file does not set it: skipped, and setting it by hand (the advice) then works, so the advice does not loop
H=$(new_home) || exit 2
mkdir -p "$H/elsewhere" "$H/.config/cmux"
printf '{}\n' > "$H/elsewhere/real.json"
ln -s "$H/elsewhere/real.json" "$H/$CJ"
: > "$STUB_LOG"; : > "$PLOG"
inst "$KIT" "$H" --cmux --rows
check "P-13-3-1: the linked file without the key: the rows layer is still skipped, and the warning says to set the key by hand" \
  '[ $RC -eq 0 ] && [ ! -e "$H/$PL" ] && printf "%s\n" "$OUT" | grep "warning: skipped the rows layer" | grep -qF "set the key by hand"' "$OUT"
printf '{ "automation": { "socketControlMode": "automation" } }\n' > "$H/elsewhere/real.json"
: > "$STUB_LOG"; : > "$PLOG"
inst "$KIT" "$H" --cmux --rows
check "P-13-3-1: after setting the key by hand, ./install.sh --cmux --rows loads the rows layer (the advice does not loop)" \
  '[ $RC -eq 0 ] && [ -f "$H/$PL" ] && ! printf "%s\n" "$OUT" | grep -q "skipped the rows layer" && [ "$(nlc "bootstrap gui/$UIDN $H/$PL${CT}")" = 1 ]' "$OUT$(cat "$STUB_LOG")"
rm_home "$H"

summary "rows-optin"
