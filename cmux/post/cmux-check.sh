#!/bin/bash
# Palmface post script for the cmux layer: say what cmux will make of the install.
# Reads only; never runs cmux; writes nothing; always exits 0.
#  - macOS 13 or older: cmux needs macOS 14, so Ghostty stays your terminal (the rest still lands).
#  - cmux.app in /Applications or ~/Applications: its version, read from its Info.plist.
#  - after install: reload cmux's settings; where cmux's own telemetry switch is; the doctor.
# PALMFACE_SW_VERS and PALMFACE_APP_DIRS are test seams (a sw_vers stand-in, and the folders
# searched for cmux.app, ':'-separated); leave them unset.
home=${PALMFACE_HOME:-$HOME}
note() { printf 'palmface: %s\n' "$*" >&2; }
tested=0.65.2
kit=${PALMFACE_KIT_DIR:-$(cd "$(dirname "$0")/../.." 2> /dev/null && pwd -P)}
namer_note() { # the session namer is on unless PALMFACE_NAMER=off was given to the install
  [ "${PALMFACE_NAMER:-}" = off ] && return 0
  [ -f "$home/.claude/palmface/hooks/session-namer/hook.sh" ] || return 0
  note "the session namer sends the first prompt of each new session (up to 1500 characters) to Anthropic, through your own Claude login, to name the row; PALMFACE_NAMER=off turns it off."
}

ver=$("${PALMFACE_SW_VERS:-sw_vers}" -productVersion 2> /dev/null | head -n 1)
ver=${ver//[[:space:]]/}
major=${ver%%.*}
case "$major" in
  '' | *[!0-9]*) note "cmux: could not read the macOS version; cmux needs macOS 14 or later." ;;
  *)
    if [ "$major" -lt 14 ]; then
      note "cmux needs macOS 14; Palmface keeps Ghostty here (this Mac runs macOS $ver; brew bundle may report the cmux cask as failed, which is fine)."
      namer_note
      exit 0
    fi
    ;;
esac

app=""
dirs=${PALMFACE_APP_DIRS-/Applications:$home/Applications}
while [ -n "$dirs" ]; do
  d=${dirs%%:*}
  case "$dirs" in *:*) dirs=${dirs#*:} ;; *) dirs="" ;; esac
  if [ -n "$d" ] && [ -d "$d/cmux.app" ]; then app="$d/cmux.app"; break; fi
done

# PALMFACE_SKIPPED: the rows install skipped in this run, one per line (unset when run by hand).
not_written=0
case $'\n'"${PALMFACE_SKIPPED:-}"$'\n' in *$'\n.config/cmux/cmux.json\n'*) not_written=1 ;; esac

if [ -z "$app" ]; then
  if [ "$not_written" -eq 1 ]; then
    note "cmux: not installed yet. brew bundle --file=\"$kit/Brewfile\" installs it (cask \"cmux\")."
  else
    note "cmux: not installed yet. brew bundle --file=\"$kit/Brewfile\" installs it (cask \"cmux\"); the settings are ready for it."
  fi
else
  v=$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist" 2> /dev/null)
  where=${app%/cmux.app}
  case "$where" in "$home"/*) where="~${where#"$home"}" ;; esac
  case "$v" in
    0.65.*) note "cmux: $v found in $where." ;;
    '') note "cmux: found in $where, but its version could not be read; tested with $tested." ;;
    *) note "cmux: $v found in $where; tested with $tested; cmux updates itself, so newer versions may differ." ;;
  esac
  if [ "$not_written" -eq 0 ]; then
    note "cmux: run 'cmux reload-config' (or restart cmux) to load Palmface's settings."
  fi
fi
if [ "$not_written" -eq 1 ]; then
  linked=0
  if [ -L "$home/.config/cmux/cmux.json" ] || [ -L "$home/.config/cmux" ] || [ -L "$home/.config" ]; then linked=1; fi
  if [ "$linked" -eq 1 ]; then
    note "cmux: Palmface's settings were not written to ~/.config/cmux/cmux.json (see the skipped line above); to wire it by hand, add these lines to ~/.config/cmux/cmux.json:"
    {
      printf '    "sidebar": {\n'
      printf '      "compactAgentStatus": true,\n'
      printf '      "showPorts": false\n'
      printf '    }\n'
    } >&2
  else
    note "cmux: Palmface's settings were not written to ~/.config/cmux/cmux.json (see the skipped line above); run the install again once that is sorted."
  fi
fi
note "cmux sends anonymous usage data by default; to switch it off set sendAnonymousTelemetry to false in the \"app\" section of ~/.config/cmux/cmux.json. That is cmux's own setting; Palmface leaves it alone."
namer_note
if [ -x "$home/.config/palmface/cmux/bin/palmface-rows" ]; then
  note "cmux: to check the whole setup later, open a new terminal and run: palmface-rows doctor"
fi
exit 0
