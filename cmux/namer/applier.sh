#!/bin/bash
# Palmface session namer, the applier (UserPromptSubmit and SessionStart, sync). hook.sh (async)
# leaves a new session's name in <state>/<sid>.name; this hands it to Claude Code as
# hookSpecificOutput.sessionTitle, so Claude Code shows it, keeps it after every turn and keeps
# it through --resume. No network.
#
# Prints {"hookSpecificOutput":{"hookEventName":"<event>","sessionTitle":"<name>"}} when
# <state>/<sid>.name exists AND the session_title on stdin is
#   - absent or empty, or
#   - a title /clear carried over: equal to the name in ANOTHER session's .name file or
#     marker ("name" field).
# Prints nothing otherwise: never over a title with no marker anywhere (your own /rename or a
# chain title), never when the title is already ours.
# Exits 0 silently with the same switches and skips as hook.sh (PALMFACE_HOOKS=off,
# PALMFACE_NAMER=off, AUTONOMOUS, FORGE_SESSION, SESSION_NAMER_CHILD, PALMFACE_AUTOPILOT not
# "off", CLAUDE_CODE_SESSION_ATTENDED=0), and on any error.
# Stock macOS only: bash or sh, /usr/bin/plutil reads the JSON. No jq and no python, so it works
# when Claude Code starts from the Dock with a bare PATH. It writes nothing except the optional
# log line.
#
# Env: SESSION_NAMER_STATE_DIR (default ~/.claude/palmface/state/session-names),
#      SESSION_NAMER_LOG (optional JSON lines: ts, sid, event, decision, session_title,
#      elapsed_ms, who).
[ "${PALMFACE_HOOKS:-on}" = off ] && exit 0
[ "${PALMFACE_NAMER:-on}" = off ] && exit 0
[ -n "${AUTONOMOUS+x}${FORGE_SESSION+x}${SESSION_NAMER_CHILD+x}" ] && exit 0
[ -n "${PALMFACE_AUTOPILOT+x}" ] && [ "$PALMFACE_AUTOPILOT" != off ] && exit 0
[ "${CLAUDE_CODE_SESSION_ATTENDED-}" = 0 ] && exit 0

LC_ALL=C
export LC_ALL
nl='
'
if [ -n "${SESSION_NAMER_STATE_DIR:-}" ]; then
  state=$SESSION_NAMER_STATE_DIR
elif [ -n "${HOME:-}" ]; then
  state=$HOME/.claude/palmface/state/session-names
else
  exit 0
fi
[ -t 0 ] && exit 0
input=$(/bin/cat) || exit 0
case "$input" in *[!"$nl"' 	']*) ;; *) exit 0 ;; esac
t0=''
[ -n "${SESSION_NAMER_LOG:-}" ] && t0=$(/bin/date +%s 2> /dev/null)

field() { # key: a top-level text field of the hook JSON, "" when absent (plutil adds one newline)
  printf '%s' "$input" | /usr/bin/plutil -extract "$1" raw -o - - 2> /dev/null
  printf x
}
jstr() { # text -> a JSON string body: backslash, quote, tab, CR and newline escaped, other controls dropped
  printf '%s' "$1" | /usr/bin/tr -d '\000-\010\013\014\016-\037' | /usr/bin/sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' \
    -e 's/	/\\t/g' -e "s/$(printf '\r')/\\\\r/g" | /usr/bin/awk 'NR > 1 { printf "\\n" } { printf "%s", $0 }'
}

sid=$(field session_id)
sid=${sid%x}
sid=${sid%"$nl"}
ev=$(field hook_event_name)
ev=${ev%x}
ev=${ev%"$nl"}
title=$(field session_title)
title=${title%x}
title=${title%"$nl"}

name='' decision='' out=0
case "$sid" in
  '' | *[!0-9A-Za-z_-]*) decision=bad-input ;;
esac
if [ -z "$decision" ]; then
  if [ -f "$state/$sid.name" ]; then
    name=$(/bin/cat "$state/$sid.name" 2> /dev/null)
  fi
  if [ -z "$name" ]; then
    decision=no-name
  elif [ -z "$title" ]; then
    decision=apply
    out=1
  elif [ "$title" = "$name" ]; then
    decision=adopted
  else
    case "$title" in
      *"$nl"*) decision=foreign-title ;;
      *)
        if /usr/bin/grep -qxF -- "$title" "$state"/*.name 2> /dev/null \
          || /usr/bin/grep -qF -- "\"name\":\"$(jstr "$title")\"" "$state"/*.json 2> /dev/null; then
          decision=apply-carried
          out=1
        else
          decision=foreign-title
        fi
        ;;
    esac
  fi
fi

if [ "$out" = 1 ]; then
  printf '{"hookSpecificOutput":{"hookEventName":"%s","sessionTitle":"%s"}}\n' "$(jstr "$ev")" "$(jstr "$name")"
fi
if [ -n "${SESSION_NAMER_LOG:-}" ]; then
  t1=$(/bin/date +%s 2> /dev/null)
  ms=0
  case "$t0$t1" in *[!0-9]* | '') ;; *) ms=$(((t1 - t0) * 1000)) ;; esac
  if [ -z "$title" ]; then st=null; else st="\"$(jstr "$title")\""; fi
  printf '{"ts":%s,"sid":"%s","event":"%s","decision":"%s","session_title":%s,"elapsed_ms":%s,"who":"applier"}\n' \
    "${t1:-0}" "$(jstr "$sid")" "$(jstr "$ev")" "$decision" "$st" "$ms" >> "$SESSION_NAMER_LOG" 2> /dev/null
fi
exit 0
