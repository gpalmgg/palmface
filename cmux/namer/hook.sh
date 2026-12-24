#!/bin/bash
# Palmface session namer, the shell front of the naming hook (UserPromptSubmit, registered async,
# so it never slows a reply). It names a new interactive Claude Code session from its first
# prompt: hook.py sends at most 1500 characters of that prompt to a small model (claude -p
# --model haiku, through your own Claude login, or the ANTHROPIC_BASE_URL gateway you set) and
# gets back a short name. This is the one Palmface hook that uses the network; usually one call
# per session, at most 6 (3 tries of 2 calls).
#
# It ends quietly, before any Python runs, when:
#   - PALMFACE_HOOKS=off or PALMFACE_NAMER=off is in Claude Code's environment;
#   - the run is headless or unattended: AUTONOMOUS, FORGE_SESSION or SESSION_NAMER_CHILD is set
#     (any value), PALMFACE_AUTOPILOT is set to anything but "off" (the chain sets it to "on"),
#     or CLAUDE_CODE_SESSION_ATTENDED is "0";
#   - the Command Line Tools' python3 is missing. It never runs /usr/bin/python3, which on a Mac
#     without the Command Line Tools is a stub that opens an installer dialog.
# hook.py repeats the skip rules and adds its own (a titled session, a `claude -p` parent, a
# prompt shorter than 3 words). Prints nothing and always exits 0.
#
# Env: SESSION_NAMER_PYTHON (a test seam: the python3 to run; default the Command Line Tools'
# one). hook.py and namer.py read SESSION_NAMER_STATE_DIR, SESSION_NAMER_LOG,
# SESSION_NAMER_CLAUDE_BIN and SESSION_NAMER_TIMEOUT.
[ "${PALMFACE_HOOKS:-on}" = off ] && exit 0
[ "${PALMFACE_NAMER:-on}" = off ] && exit 0
[ -n "${AUTONOMOUS+x}${FORGE_SESSION+x}${SESSION_NAMER_CHILD+x}" ] && exit 0
[ -n "${PALMFACE_AUTOPILOT+x}" ] && [ "$PALMFACE_AUTOPILOT" != off ] && exit 0
[ "${CLAUDE_CODE_SESSION_ATTENDED-}" = 0 ] && exit 0

py=${SESSION_NAMER_PYTHON:-/Library/Developer/CommandLineTools/usr/bin/python3}
[ -f "$py" ] && [ -x "$py" ] || exit 0
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" 2> /dev/null && pwd -P) || exit 0
[ -f "$here/hook.py" ] || exit 0
umask 077 # the state dir holds session names: yours alone
exec "$py" -I -B "$here/hook.py" 2> /dev/null
