#!/bin/bash
# Fixture post script for the undo hook (tests/framework.sh). Install runs it: it stands in for a
# change outside the files (a LaunchAgent, say) by appending a line to $UNDO_DEMO_LOG, a file
# outside the home, and registers itself as its own undo script with a label. Uninstall runs the
# backup copy with --undo, which logs whether the layer's file was still there (undo runs first).
# UNDO_DEMO_REGISTER replaces the registered path (to test a path that is not in the kit).
set -u
log=${UNDO_DEMO_LOG:-/dev/null}
if [ "${1:-}" = --undo ]; then
  if [ -f "$PALMFACE_HOME/.config/undo-demo/file.txt" ]; then f=present; else f=gone; fi
  if IFS= read -r line; then in="open:$line"; else in=closed; fi # the test feeds uninstall a line
  printf 'undo PALMFACE_UNDO=%s file=%s stdin=%s\n' "${PALMFACE_UNDO:-}" "$f" "$in" >> "$log"
  exit 0
fi
printf 'post\n' >> "$log"
printf '%s\t%s\n' "${UNDO_DEMO_REGISTER:-${0#"$PALMFACE_KIT_DIR"/}}" com.example.undo-demo >> "$PALMFACE_UNDO_FILE"
