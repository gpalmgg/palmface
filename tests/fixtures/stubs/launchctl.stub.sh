#!/bin/bash
# A stand-in for launchctl (copied to <stubdir>/launchctl by make_stubs). Never runs a real one.
# Logs "launchctl<TAB>argv<TAB>cwd" to $STUB_LOG and keeps the loaded labels in $STUB_LOG.launchctl
#   bootstrap <domain> <plist>   exit 0, the plist's Label (else its file name) becomes loaded
#   bootout <domain>/<label>     exit 0, the label is no longer loaded
#   bootout <domain> <plist>     the same, for the plist's Label (else its file name)
#   print <domain>/<label>       exit 0 when loaded, else 113 (launchctl's "could not find service")
#   enable, kickstart, anything else: exit 0
log=${STUB_LOG:-/dev/null}
state="$log.launchctl"
[ "$log" != /dev/null ] || state=/dev/null
printf 'launchctl\t%s\t%s\n' "$*" "$PWD" >> "$log"
cmd=${1:-}
label_of() { # the Label of a plist, else its file name without .plist
  local l
  l=$(/usr/bin/tr -d '\n' < "$1" 2> /dev/null | /usr/bin/sed -n 's/.*<key>Label<\/key>[[:space:]]*<string>\([^<]*\)<\/string>.*/\1/p')
  if [ -n "$l" ]; then printf '%s\n' "$l"; else /usr/bin/basename "$1" .plist; fi
}
case "$cmd" in
  bootstrap)
    [ -n "${3:-}" ] || exit 0
    label_of "$3" >> "$state"
    ;;
  bootout)
    [ -n "${2:-}" ] || exit 0
    if [ -n "${3:-}" ]; then label=$(label_of "$3"); else label=${2##*/}; fi
    if [ -f "$state" ]; then
      /usr/bin/grep -v -x -F -e "$label" "$state" > "$state.new"
      /bin/mv "$state.new" "$state"
    fi
    ;;
  print)
    label=${2##*/}
    [ -f "$state" ] && /usr/bin/grep -q -x -F -e "$label" "$state" || exit 113
    ;;
esac
exit 0
