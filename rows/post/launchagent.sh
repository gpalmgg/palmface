#!/bin/bash
# Palmface post script for the rows layer (--rows only): load the chain rows' LaunchAgent, and be
# its own undo script. The plist is already in ~/Library/LaunchAgents (a copy row ran before this).
#  install:  register this script for undo ($PALMFACE_UNDO_FILE), then launchctl bootstrap.
#  --undo:   launchctl bootout first (uninstall runs it before any file goes), then nothing else:
#            the plist and cmux.json are put back by uninstall itself.
# Also says, once, when your cmux.json already sets socketControlMode to something else.
# PALMFACE_LAUNCHCTL is the test seam (a launchctl stand-in); leave it unset. Never fails the install.
set -u
home=${PALMFACE_HOME:-$HOME}
label=com.palmface.agent-rows
plist="$home/Library/LaunchAgents/$label.plist"
lc=${PALMFACE_LAUNCHCTL:-launchctl}
note() { printf 'palmface: %s\n' "$*" >&2; }
uid=$(id -u)

if [ "${1:-}" = --undo ]; then
  # bootout first; a label that is not loaded is fine
  "$lc" bootout "gui/$uid/$label" > /dev/null 2>&1 || true
  exit 0
fi

# register for undo before anything can fail: uninstall then boots the agent out
if [ -n "${PALMFACE_UNDO_FILE:-}" ]; then
  printf '%s\t%s\n' "${0#"${PALMFACE_KIT_DIR:-}"/}" "$label" >> "$PALMFACE_UNDO_FILE"
fi

# a pre-set socket mode stays yours; say the exact line to change
cj="$home/.config/cmux/cmux.json"
have=""
if [ -f "$cj" ]; then
  # comments out first, as tools/jsonc.py strip_jsonc does: /* */ blocks and // to the end of the line, wherever they
  # start, but never inside a "string" (perl is stock macOS)
  have=$(/usr/bin/perl -0pe 's{("(?:\\.|[^"\\])*")|/\*.*?\*/|//[^\n]*}{defined $1 ? $1 : ""}gse' "$cj" 2> /dev/null \
    | grep -o '"socketControlMode"[[:space:]]*:[[:space:]]*"[^"]*"' | head -n 1)
  case "$have" in
    '' | *'"automation"') ;;
    *)
      note "rows: your ~/.config/cmux/cmux.json already sets socketControlMode, so Palmface left it as it is:"
      note "rows:   $have"
      note "rows: the chain rows need it to read: \"socketControlMode\": \"automation\"   (change that line by hand, then run: cmux reload-config)"
      ;;
  esac
fi
key_set=0
say_key=0
case "$have" in *'"automation"') key_set=1 ;; esac
case $'\n'"${PALMFACE_SKIPPED:-}"$'\n' in
  *$'\n'.config/cmux/cmux.json$'\n'*)
    # a cmux.json behind a symlink whose file already sets the key is fine: the agent reads it and nothing is written
    # through the link. Anything else (no Python, or the key missing) leaves the agent without a way to reach cmux.
    if [ "$key_set" -eq 0 ]; then
      note "rows: ~/.config/cmux/cmux.json was not written (see the skipped line above), so the chain rows would not reach cmux and the LaunchAgent was not loaded: they need \"socketControlMode\": \"automation\" there; install again once that is sorted."
      exit 0
    fi ;;
  *)
    # the install itself put the key there (a pre-set other value is left alone and said above)
    # said once, just before the load, so an early stop below still prints one line
    if [ -z "$have" ] || [ "$key_set" -eq 1 ]; then say_key=1; fi ;;
esac
case $'\n'"${PALMFACE_SKIPPED:-}"$'\n' in
  *$'\n'Library/LaunchAgents/$label.plist$'\n'*) note "rows: the LaunchAgent plist was not written (see the skipped line above), so it was not loaded."; exit 0 ;;
esac

if [ ! -f "$plist" ]; then
  note "rows: $plist is not there; nothing to load."
  exit 0
fi
# the plist runs palmface-rows, which only the cmux layer installs: without it the agent could only fail and restart
rows_bin="$home/.config/palmface/cmux/bin/palmface-rows"
if [ ! -f "$rows_bin" ] || [ ! -x "$rows_bin" ]; then
  note "rows: palmface-rows (the cmux layer) is not installed, so the LaunchAgent was not loaded: run ./install.sh --cmux --rows"
  exit 0
fi
if [ "$say_key" -eq 1 ]; then
  note "--rows sets cmux's socketControlMode to \"automation\": any program you run can drive cmux. uninstall.sh puts it back."
fi
# a re-install: boot out an older copy first (not loaded is fine), then load this one
"$lc" bootout "gui/$uid/$label" > /dev/null 2>&1 || true
if "$lc" bootstrap "gui/$uid" "$plist" > /dev/null 2>&1; then
  note "rows: LaunchAgent $label loaded; it starts again at login."
else
  note "rows: launchctl could not load $label now (no login session?). It loads at your next login."
fi
exit 0
