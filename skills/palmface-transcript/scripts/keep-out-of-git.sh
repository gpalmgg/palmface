#!/bin/bash
# keep-out-of-git.sh: keep a project's transcripts/ folder out of git, on request only.
#   keep-out-of-git.sh --check|--add|--decline [DIR]
# DIR is the project folder and defaults to the current folder. Prints exactly one word:
#   no-repo | ignored | tracked | declined | not-ignored   (state, tested in this order)
#   added                                                   (after --add wrote the line)
# --check  prints the state and writes nothing.
# --add    for not-ignored or declined only: appends the line "transcripts/" to DIR/.gitignore
#          (created if missing; a newline is written first when the file lacks one), prints
#          "added". In every other state it prints the state word and changes nothing.
# --decline for not-ignored only: writes the marker DIR/transcripts/.gitignore-offered (and the
#          folder if needed), prints "declined". In every other state it prints the state
#          word and changes nothing.
# Writes nothing but DIR/.gitignore, DIR/transcripts/ and the marker; no temp files; never
# writes through a symlink. The caller's GIT_DIR, GIT_WORK_TREE and GIT_INDEX_FILE are ignored.
# Exit codes: 0 done (including "nothing to do"), 1 refused to write through a symlink,
# 2 usage error or git missing.
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

usage() {
  echo "usage:"
  echo "  keep-out-of-git.sh --check|--add|--decline [DIR]"
  echo "  keep-out-of-git.sh -h | --help"
  echo "DIR is the project folder (default: the current folder). Prints one word:"
  echo "  no-repo, ignored, tracked, declined, not-ignored, or added."
  echo "--add appends the line transcripts/ to DIR/.gitignore (not-ignored or declined only);"
  echo "--decline writes DIR/transcripts/.gitignore-offered (not-ignored only)."
  echo "exit: 0 ok, 1 would write through a symlink, 2 usage error"
}

die() { # exit code, message
  echo "keep-out-of-git: $2" >&2
  exit "$1"
}

nolink() { # path: refuse to write through a symlink
  if [ -L "$1" ]; then
    die 1 "$1 is a symlink (or not a file); not writing through it"
  fi
}

mode=""
dir=""
have_dir=0
for arg in "$@"; do
  case "$arg" in
    -h | --help)
      usage
      exit 0
      ;;
    --check | --add | --decline)
      [ -z "$mode" ] || die 2 "only one mode may be given (see --help)"
      mode=$arg
      ;;
    -*)
      die 2 "unknown option: $arg (see --help)"
      ;;
    *)
      [ "$have_dir" -eq 0 ] || die 2 "more than one DIR given (see --help)"
      dir=$arg
      have_dir=1
      ;;
  esac
done
[ -n "$mode" ] || die 2 "no mode given: use --check, --add or --decline (see --help)"
[ "$have_dir" -eq 1 ] || dir=.
[ -d "$dir" ] || die 2 "not a folder: $dir"
command -v git > /dev/null 2>&1 || die 2 "git was not found on PATH"

marker="$dir/transcripts/.gitignore-offered"

state() {
  local inside
  inside=$(git -C "$dir" rev-parse --is-inside-work-tree 2> /dev/null) || inside=""
  if [ "$inside" != true ]; then
    echo no-repo
  elif git -C "$dir" check-ignore -q transcripts/ > /dev/null 2>&1; then
    echo ignored
  elif [ -n "$(git -C "$dir" ls-files -- transcripts/ 2> /dev/null)" ]; then
    echo tracked
  elif [ -e "$marker" ] || [ -L "$marker" ]; then
    echo declined
  else
    echo not-ignored
  fi
}

st=$(state)

case "$mode" in
  --check)
    echo "$st"
    ;;
  --add)
    if [ "$st" != not-ignored ] && [ "$st" != declined ]; then
      echo "$st"
      exit 0
    fi
    gi="$dir/.gitignore"
    nolink "$gi"
    if [ -e "$gi" ] && [ ! -f "$gi" ]; then
      die 1 "$gi is a symlink (or not a file); not writing through it"
    fi
    if [ -s "$gi" ] && [ -n "$(tail -c 1 "$gi")" ]; then
      printf '\n' >> "$gi" || die 1 "cannot write $gi"
    fi
    printf 'transcripts/\n' >> "$gi" || die 1 "cannot write $gi"
    echo added
    ;;
  --decline)
    if [ "$st" != not-ignored ]; then
      echo "$st"
      exit 0
    fi
    nolink "$dir/transcripts"
    nolink "$marker"
    mkdir -p "$dir/transcripts" || die 1 "cannot create $dir/transcripts"
    printf '%s\n' "The transcript skill asked once to keep transcripts/ out of git; the answer was no. Delete this file to be asked again." > "$marker" || die 1 "cannot write $marker"
    echo declined
    ;;
esac
exit 0
