#!/bin/bash
# A stand-in for the claude CLI (copied to <stubdir>/claude by make_stubs). It never reads the
# network, never runs a real claude and never execs anything.
# Logs "claude<TAB>full argv<TAB>cwd" to $STUB_LOG. Called with -p (as the session namer does)
# it prints a fixed short name ($STUB_CLAUDE_REPLY when set, else stub-session-name); any other
# call prints nothing.
printf 'claude\t%s\t%s\n' "$*" "$PWD" >> "${STUB_LOG:-/dev/null}"
for a in "$@"; do
  if [ "$a" = "-p" ] || [ "$a" = "--print" ]; then
    printf '%s\n' "${STUB_CLAUDE_REPLY:-stub-session-name}"
    break
  fi
done
exit 0
