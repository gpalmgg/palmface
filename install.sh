#!/bin/bash
# shellcheck disable=SC2088  # "~/..." in messages is display text for the user, not a path
# install.sh: install Palmface layers into your home directory, reversibly.
#
# Usage: ./install.sh <layers>... [--dry-run] [--no-post]
#   --terminal   terminal/                      --extras   extras/
#   --claude     claude/ statusline/ skills/    --cmux     cmux/
#   --all        every layer above
#   --rows       rows/: opt-in, never part of --all; needs the cmux layer (beside --cmux or --all, or alone once cmux is installed), and cmux.json must be writable (Python, no symlink)
#   --dry-run    print every action and write nothing (not even ~/.palmface-backup)
#   --no-post    skip layer post scripts (offline installs, tests)
#
# Your files are never replaced wholesale. Dotfiles get one marked block, settings.json is
# merged (your values win; a JSON file with comments is spliced as text, comments kept), and every original is backed up once, under ~/.palmface-backup/,
# before its first change. Undo with ./uninstall.sh (also copied to ~/.palmface-backup/).
# Contract: "Install contract" in docs/contracts.md.
set -euo pipefail
CALLER_PATH=${PATH:-} # PALMFACE_PYTHON as a bare name is looked up here, as your shell would run it
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH" # stock tools first, brew tools still found

ALL_LAYERS="terminal claude statusline skills extras cmux" # --all; the install order
OPT_LAYERS="rows" # opt-in: only their own flag selects them, --all never does
KIT_ROOTS=".config/palmface .claude/palmface" # wholly kit-owned; post scripts write only here
TAB=$(printf '\t')
DRY_RUN=0
NO_POST=0
CHANGED=0
UNCHANGED=0
SKIPPED=0
SKIPPED_ROWS="" # dest rels of the rows skipped in this run, one per line; post scripts see them as PALMFACE_SKIPPED
TMPFILE=""
WORK=""

say()  { printf '%s\n' "$*"; }
warn() { printf 'palmface: warning: %s\n' "$*" >&2; }
die()  { printf 'palmface: error: %s\n' "$*" >&2; exit 1; }
usage() { sed -n '5,16p' "$0" | sed 's/^# \{0,1\}//'; }

cleanup() {
  if [ -n "$TMPFILE" ]; then rm -f "$TMPFILE"; fi
  if [ -n "$WORK" ]; then rm -rf "$WORK"; fi
}

sha_of() { # sha256 of a regular file, "-" if absent
  if [ -f "$1" ]; then shasum -a 256 < "$1" | cut -d' ' -f1; else printf -- '-'; fi
}

no_trailing_newline() { # true if $1 is non-empty and does not end in a newline
  [ -s "$1" ] && [ "$(tail -c1 "$1" | wc -l | tr -d ' ')" = 0 ]
}

valid_rel() { # dest relative to $HOME: no leading / or ~, no . or .. parts, no empty parts
  case "$1" in '' | /* | '~'* | -) return 1 ;; esac
  case "/$1/" in */../* | */./* | *//*) return 1 ;; esac
  return 0
}

# --- manifest --------------------------------------------------------------------------

ensure_state() { # the state dir and its uninstaller exist from the first write on
  if [ ! -d "$STATE_DIR" ]; then mkdir -p "$STATE_DIR"; fi
  if [ ! -f "$STATE_DIR/uninstall.sh" ]; then install_uninstaller; fi
  if [ ! -f "$MANIFEST" ]; then printf 'note\tformat\t2\n' > "$MANIFEST"; fi # only a manifest install creates carries it
}
record() { ensure_state; printf '%s\n' "$1" >> "$MANIFEST"; }

touched() { # has this dest ever been recorded?
  [ -f "$MANIFEST" ] || return 1
  D="$1" awk -F'\t' '$1 == "touch" && $2 == ENVIRON["D"] { f = 1 } END { exit !f }' "$MANIFEST"
}

last_done() { # sha recorded after the most recent write to this dest ("" if none)
  [ -f "$MANIFEST" ] || return 0
  D="$1" awk -F'\t' '$1 == "done" && $2 == ENVIRON["D"] { s = $3 } END { print s }' "$MANIFEST"
}

has_note() { # does the manifest hold a "note KEY" line?
  [ -f "$MANIFEST" ] || return 1
  D="$1" awk -F'\t' '$1 == "note" && $2 == ENVIRON["D"] { f = 1 } END { exit !f }' "$MANIFEST"
}

add_note() { # a fact for uninstall's closing notes: once, and only into a manifest that has "note format"
  if has_note format && ! has_note "$1"; then record "note${TAB}$1${TAB}1"; fi
}

ensure_dir() { # create a dir relative to $HOME, recording each component install creates
  local rest=$1 part acc=""
  [ "$rest" = . ] && return 0
  while [ -n "$rest" ]; do
    part=${rest%%/*}
    if [ "$part" = "$rest" ]; then rest=""; else rest=${rest#*/}; fi
    acc=${acc:+$acc/}$part
    [ -d "$HOME/$acc" ] && continue
    [ -e "$HOME/$acc" ] && die "~/$acc exists and is not a directory"
    record "mkdir${TAB}${acc}"
    mkdir "$HOME/$acc"
  done
}

# --- plan ------------------------------------------------------------------------------

# A json or jsonc line may carry options in a 4th column, separated by spaces, in this fixed order:
#   drop-if:VAR=VAL:key,key   when the environment variable VAR is VAL, those top-level keys
#                             are left out of what is merged
#   older-key:OLD:NEW         when the dest as it was before Palmface first touched it has OLD
#                             and no usable NEW, NEW is left out of what is merged
# Both work on the current JSON_SRC: each points it at its own trimmed copy when it trims, so the
# fragment kept for uninstall is what was merged. build_plan sets JSON_SRC to the kit file first.
# On a jsonc line they work on a plain-JSON copy of the fragment (jq cannot read comments).
drop_if() { # where, layer, line no, abs json src, option -> JSON_SRC: itself, or a trimmed copy of it
  local where=$1 layer=$2 n=$3 src=$4 opt=${5#drop-if:} var val keys rest missing trimmed
  case "$opt" in *=*:*) ;; *) die "$where: want drop-if:VAR=VAL:key,key" ;; esac
  var=${opt%%=*} rest=${opt#*=}
  val=${rest%%:*} keys=${rest#*:}
  case "$var" in '' | [0-9]* | *[!A-Za-z0-9_]*) die "$where: drop-if: '$var' is not a variable name" ;; esac
  [ -n "$val" ] || die "$where: drop-if: no value for $var"
  case ",$keys," in ,, | *,,*) die "$where: drop-if: want one or more keys, comma-separated" ;; esac
  missing=$(jq -r --arg ks "$keys" '. as $o | [($ks | split(","))[] | select(. as $k | $o | has($k) | not)] | join(",")' "$src")
  [ -z "$missing" ] || die "$where: drop-if names keys $(src_name "$layer" "$src") does not have: $missing"
  if [ "$(printenv "$var" || true)" = "$val" ]; then
    trimmed="$WORK/frag-$layer-$n-$(basename "$src" .json).json"
    jq --arg ks "$keys" 'reduce ($ks | split(",")[]) as $k (.; del(.[$k]))' "$JSON_SRC" > "$trimmed"; JSON_SRC=$trimmed
  fi
}
older_key() { # where, layer, line no, original kit file, option, dest rel -> JSON_SRC: itself, or a copy without NEW
  local where=$1 layer=$2 ln=$3 src=$4 opt=${5#older-key:} dest=$6 old new orig trimmed
  case "$opt" in ?*:?*) ;; *) die "$where: want older-key:OLD:NEW" ;; esac
  old=${opt%%:*} new=${opt#*:}
  jq -e --arg k "$new" 'has($k)' "$src" > /dev/null || die "$where: older-key names a key $(src_name "$layer" "$src") does not have: $new"
  orig=$(original_of "$dest")   # a file path, or "" when there was nothing before install
  [ -n "$orig" ] || return 0
  if [ "$PLAN_JSONC" -eq 1 ]; then   # the user's own file may hold comments: read it as plain JSON
    jsonc_py "$orig" strip > "$WORK/orig-plain-$layer-$ln.json" 2> /dev/null || return 0
    orig="$WORK/orig-plain-$layer-$ln.json"
  fi
  if jq -e --arg o "$old" --arg n "$new" --slurpfile kit "$src" 'type == "object" and has($o) and ((.[$n] | type) != "object" or ((($kit[0][$n] | objects | keys) // []) - (.[$n] | keys) | length > 0))' "$orig" > /dev/null 2>&1; then   # NEW counts as absent when it is not an object, or lacks any key the kit would add
    trimmed="$WORK/frag-$layer-$ln-older-$(basename "$src" .json).json"
    jq --arg k "$new" 'del(.[$k])' "$JSON_SRC" > "$trimmed"; JSON_SRC=$trimmed
  fi
}
src_name() { # layer, abs src -> layer/path of the kit file, also for its plain-JSON copy under $WORK/plain
  local rest=${2#"$KIT_DIR/$1/"}
  rest=${rest#"$WORK/plain/$1/"}
  printf '%s/%s' "$1" "$rest"
}
original_of() { # dest rel -> the dest as it was before palmface first touched it (path), or nothing
  local rel=$1 line pre backup
  line=$(D="$rel" awk -F'\t' '$1 == "touch" && $2 == ENVIRON["D"] { print $4 "\t" $5; exit }' "$MANIFEST" 2> /dev/null || true)
  if [ -z "$line" ]; then
    if [ -s "$HOME/$rel" ]; then printf '%s\n' "$HOME/$rel"; fi   # never touched: the live file is the original
    return 0
  fi
  pre=${line%%"$TAB"*} backup=${line#*"$TAB"}
  if [ "$pre" = file ] && [ -f "$STATE_DIR/$backup" ]; then printf '%s\n' "$STATE_DIR/$backup"; fi
  return 0
}

# --- jsonc: the helper tools/jsonc.py runs on Python 3 --------------------------------------
# PALMFACE_PYTHON picks the interpreter. The default, /usr/bin/python3, is only a stub that pops
# the Command Line Tools installer dialog until those tools are there: ask xcode-select first.
JPY=""
JPY_STATE="" # "" = not looked yet, ok, or no
JPY_WHY=""   # why a PALMFACE_PYTHON was refused: clt (it is the stub and the tools are missing), or ""
JPY_TOKEN=palmface-python-ok
jpy_ok() { # true when the helper can run; sets JPY
  if [ -z "$JPY_STATE" ]; then
    JPY_STATE=no
    local py=${PALMFACE_PYTHON:-}
    if [ -z "$py" ]; then
      py=/usr/bin/python3
    else # a bare name is found on the PATH install was started with, as your shell would run it
      py=$(PATH=$CALLER_PATH type -P -- "$py" 2> /dev/null) || py=""
    fi
    if [ "$py" = /usr/bin/python3 ]; then xcode-select -p > /dev/null 2>&1 || { py=""; JPY_WHY=clt; }; fi # never run the stub
    # The probe must print our token: a program that only exits 0 (true, echo) is not Python.
    if [ -n "$py" ] && [ -x "$py" ] && [ -f "$KIT_DIR/tools/jsonc.py" ] \
      && [ "$("$py" -I -B -c 'import json, sys; sys.stdout.write(sys.argv[1] if sys.version_info >= (3, 6) else "old")' "$JPY_TOKEN" < /dev/null 2> /dev/null)" = "$JPY_TOKEN" ]; then
      JPY=$py JPY_STATE=ok
    fi
  fi
  [ "$JPY_STATE" = ok ]
}
jsonc_py() { # file, command: run the helper's command on a file ("$JPY" is set)
  "$JPY" -I -B "$KIT_DIR/tools/jsonc.py" "$2" "$1"
}
clt_why() { # the "needs the Command Line Tools" text; the path is printed once when PALMFACE_PYTHON already is that path
  if [ "${PALMFACE_PYTHON:-}" = /usr/bin/python3 ]; then
    printf 'PALMFACE_PYTHON=/usr/bin/python3 works only once the Command Line Tools are there (run: xcode-select --install, or give the path of another python3)'
  else
    printf 'PALMFACE_PYTHON=%s is /usr/bin/python3, which works only once the Command Line Tools are there (run: xcode-select --install, or give the path of another python3)' "$PALMFACE_PYTHON"
  fi
}
skip_jsonc() { # dest rel: no usable Python, so this row is skipped (like a post script that cannot run)
  SKIPPED=$((SKIPPED + 1))
  SKIPPED_ROWS="$SKIPPED_ROWS$1"$'\n'
  if [ -n "${PALMFACE_PYTHON:-}" ] && [ "$JPY_WHY" = clt ]; then
    warn "skipped ~/$1: $(clt_why); the rest is installed"
  elif [ -n "${PALMFACE_PYTHON:-}" ]; then
    warn "skipped ~/$1: the jsonc helper needs Python 3.6 or later, and PALMFACE_PYTHON=$PALMFACE_PYTHON is not one (give the path of a working python3, or unset PALMFACE_PYTHON); the rest is installed"
  else
    warn "skipped ~/$1: the jsonc helper needs Python 3 (set PALMFACE_PYTHON, or run: xcode-select --install); the rest is installed"
  fi
}
jsonc_fragment() { # where, abs src, name: die unless the fragment is a JSONC object inside the kit's vocabulary
  local where=$1 src=$2 name=$3 rc=0 err
  : > "$WORK/blank"
  err=$("$JPY" -I -B "$KIT_DIR/tools/jsonc.py" splice "$WORK/blank" "$src" 2>&1 > /dev/null) || rc=$?
  case "$rc" in
    0) ;;
    3) die "$where: $name is not a JSONC object" ;;
    4) die "$where: $name sets keys the jsonc mode does not allow (${err#jsonc: })" ;;
    *) die "$where: could not check $name (${err#jsonc: })" ;;
  esac
}

build_plan() { # expand every selected layer.tsv into $PLAN: layer, mode, abs src, dest
  local layer dir tsv lineno line mode src dest extra where posts f seen_drop seen_older opt plain
  posts="$WORK/posts.tsv"
  PLAN_JSONC=0
  : > "$PLAN"
  for layer in $LAYERS; do
    dir="$KIT_DIR/$layer"
    tsv="$dir/layer.tsv"
    [ -f "$tsv" ] || continue
    : > "$posts"
    lineno=0
    while IFS= read -r line <&3 || [ -n "$line" ]; do
      lineno=$((lineno + 1))
      case "$line" in '' | '#'*) continue ;; esac
      where="$layer/layer.tsv:$lineno"
      mode="" src="" dest="" extra=""
      IFS="$TAB" read -r mode src dest extra <<< "$line"
      if [ -z "$mode" ] || [ -z "$src" ] || [ -z "$dest" ]; then
        die "$where: want mode<TAB>src<TAB>dest"
      fi
      case "$extra" in *"$TAB"*) die "$where: want mode<TAB>src<TAB>dest, then the options in one column, separated by spaces" ;; esac
      for opt in $extra; do
        case "$opt" in
          drop-if:*) [ "$mode" = json ] || [ "$mode" = jsonc ] || die "$where: drop-if works on json lines only (jsonc lines too)" ;;
          older-key:*) [ "$mode" = json ] || [ "$mode" = jsonc ] || die "$where: older-key works on json lines only (jsonc lines too)" ;;
          *) die "$where: unknown option '$opt' (the options are drop-if:VAR=VAL:key,key, then older-key:OLD:NEW)" ;;
        esac
      done
      case "$mode" in copy | tree | block | json | jsonc | post) ;; *) die "$where: unknown mode '$mode'" ;; esac
      valid_rel "$src" || die "$where: src must be a clean path relative to $layer/"
      if [ "$mode" = post ]; then
        [ "$dest" = - ] || die "$where: post takes '-' as its dest"
        [ -f "$dir/$src" ] || die "$where: no such file: $layer/$src"
        printf '%s\tpost\t%s\t-\n' "$layer" "$dir/$src" >> "$posts"
        continue
      fi
      valid_rel "$dest" || die "$where: dest must be relative to \$HOME, without ~, . or .. parts or a leading /"
      case "$mode" in
        tree)
          [ -d "$dir/$src" ] || die "$where: no such directory: $layer/$src"
          find "$dir/$src" -type f ! -name .DS_Store | LC_ALL=C sort | while IFS= read -r f; do
            printf '%s\tcopy\t%s\t%s\n' "$layer" "$f" "$dest/${f#"$dir/$src"/}"
          done >> "$PLAN"
          ;;
        block)
          [ -f "$dir/$src" ] || die "$where: no such file: $layer/$src"
          case "$dest" in *.json) die "$where: a block cannot go into JSON; use a json line" ;; esac
          printf '%s\tblock\t%s\t%s\n' "$layer" "$dir/$src" "$dest" >> "$PLAN"
          ;;
        json)
          [ -f "$dir/$src" ] || die "$where: no such file: $layer/$src"
          command -v jq > /dev/null || die "jq is needed for $where (brew install jq; the Brewfile has it, and macOS 26 also ships /usr/bin/jq)"
          jq -e 'type == "object"' "$dir/$src" > /dev/null 2>&1 || die "$where: $layer/$src is not a JSON object"
          JSON_SRC="$dir/$src"; seen_drop=0; seen_older=0
          for opt in $extra; do   # a TAB in the column was already rejected above
            case "$opt" in
              drop-if:*) [ "$seen_older" -eq 0 ] || die "$where: drop-if must come before older-key"
                [ "$seen_drop" -eq 0 ] || die "$where: drop-if given twice"
                seen_drop=1; drop_if "$where" "$layer" "$lineno" "$dir/$src" "$opt" ;;
              older-key:*) [ "$seen_older" -eq 0 ] || die "$where: older-key given twice"
                seen_older=1; older_key "$where" "$layer" "$lineno" "$dir/$src" "$opt" "$dest" ;;
              *) die "$where: unknown option '$opt' (the options are drop-if:VAR=VAL:key,key, then older-key:OLD:NEW)" ;;
            esac
          done
          printf '%s\tjson\t%s\t%s\n' "$layer" "$JSON_SRC" "$dest" >> "$PLAN"
          ;;
        jsonc)
          [ -f "$dir/$src" ] || die "$where: no such file: $layer/$src"
          if ! jpy_ok; then   # no Python: the row is skipped when it comes up, nothing here can be checked
            printf '%s\tjsonc\t%s\t%s\n' "$layer" "$dir/$src" "$dest" >> "$PLAN"
            continue
          fi
          jsonc_fragment "$where" "$dir/$src" "$layer/$src"
          plain="$WORK/plain/$layer/$src.json"
          mkdir -p "$(dirname "$plain")"
          jsonc_py "$dir/$src" strip > "$plain" || die "$where: $layer/$src is not a JSONC object"
          if [ -n "$extra" ]; then
            command -v jq > /dev/null || die "jq is needed for $where (brew install jq; the Brewfile has it, and macOS 26 also ships /usr/bin/jq)"
          fi
          JSON_SRC=$plain; seen_drop=0; seen_older=0; PLAN_JSONC=1
          for opt in $extra; do
            case "$opt" in
              drop-if:*) [ "$seen_older" -eq 0 ] || die "$where: drop-if must come before older-key"
                [ "$seen_drop" -eq 0 ] || die "$where: drop-if given twice"
                seen_drop=1; drop_if "$where" "$layer" "$lineno" "$plain" "$opt" ;;
              older-key:*) [ "$seen_older" -eq 0 ] || die "$where: older-key given twice"
                seen_older=1; older_key "$where" "$layer" "$lineno" "$plain" "$opt" "$dest" ;;
              *) die "$where: unknown option '$opt' (the options are drop-if:VAR=VAL:key,key, then older-key:OLD:NEW)" ;;
            esac
          done
          PLAN_JSONC=0
          if [ "$JSON_SRC" = "$plain" ]; then JSON_SRC="$dir/$src"; fi # nothing left out: keep the fragment, comments and all
          # a dest the helper refuses stops the install here, before apply writes any other row:
          # try the splice as apply will (skipped rows, a missing file and a non-file are apply's business)
          if [ ! -L "$HOME/$dest" ] && [ -z "$(symlinked_ancestor "$dest")" ] && [ -f "$HOME/$dest" ]; then
            render_jsonc "$JSON_SRC" "$HOME/$dest" "$dest" > /dev/null
          fi
          printf '%s\tjsonc\t%s\t%s\n' "$layer" "$JSON_SRC" "$dest" >> "$PLAN"
          ;;
        copy)
          [ -f "$dir/$src" ] || die "$where: no such file: $layer/$src"
          printf '%s\tcopy\t%s\t%s\n' "$layer" "$dir/$src" "$dest" >> "$PLAN"
          ;;
      esac
    done 3< "$tsv"
    cat "$posts" >> "$PLAN" # a layer's post scripts run after its files
  done
  local dup
  dup=$(awk -F'\t' '$2 != "post" { n[$4]++; if ($2 == "copy") c[$4]++ }
    END { for (d in n) if (c[d] > 0 && n[d] > 1) { print d; exit } }' "$PLAN")
  [ -z "$dup" ] || die "two entries write ~/$dup (only block, json and jsonc entries may share a dest)"
  dup=$(awk -F'\t' '$2 == "json" { j[$4] = 1 } $2 == "jsonc" { k[$4] = 1 } $2 == "block" { b[$4] = 1 }
    END { for (d in k) if (j[d]) { print "a json and a jsonc entry both write ~/" d " (jq cannot read comments: use jsonc for both)"; exit }
          for (d in k) if (b[d]) { print "a block and a jsonc entry both write ~/" d " (a marked block cannot go into a JSON file)"; exit } }' "$PLAN")
  [ -z "$dup" ] || die "$dup"
  dup=$(awk -F'\t' '$2 == "block" { k = $1 "\t" $4; if (k in b) { print "the " $1 " layer has two blocks for ~/" $4; exit } b[k] = 1 }' "$PLAN")
  [ -z "$dup" ] || die "$dup (one block per layer per file: merge the snippets)"
}

# --- renderers: compute the new content of a dest -------------------------------------

markers() { # $1 layer, $2 dest -> OPEN, CLOSE
  case "$2" in
    *.md | *.MD) OPEN="<!-- >>> palmface:$1 >>> -->"; CLOSE="<!-- <<< palmface:$1 <<< -->" ;;
    *) OPEN="# >>> palmface:$1 >>>"; CLOSE="# <<< palmface:$1 <<<" ;;
  esac
}

render_block() { # layer, snippet, dest path, dest rel -> stdout
  local layer=$1 src=$2 dest=$3 rel=$4
  markers "$layer" "$rel"
  # Marker lines are compared without a trailing CR, so a file an editor turned CRLF still matches.
  if [ -f "$dest" ] && O="$OPEN" awk '{ sub(/\r$/, "") } $0 == ENVIRON["O"] { f = 1; exit } END { exit !f }' "$dest"; then
    O="$OPEN" C="$CLOSE" S="$src" awk '
      { l = $0; sub(/\r$/, "", l) }
      l == ENVIRON["O"] { print; while ((getline s < ENVIRON["S"]) > 0) print s; close(ENVIRON["S"]); inblk = 1; next }
      inblk && l == ENVIRON["C"] { print; inblk = 0; next }
      !inblk { print }
      END { if (inblk) exit 3 }' "$dest" || die "~/$rel has '$OPEN' without '$CLOSE'; fix the file and re-run"
  else
    if [ -f "$dest" ]; then
      cat "$dest"
      if no_trailing_newline "$dest"; then printf '\n'; fi
    fi
    printf '%s\n' "$OPEN"
    cat "$src"
    if no_trailing_newline "$src"; then printf '\n'; fi
    printf '%s\n' "$CLOSE"
  fi
}

# Deep merge: objects recurse, the user's existing scalars win, arrays union (user's first).
# shellcheck disable=SC2016  # a jq program, not shell
JQ_MERGE='
def m($k; $u):
  if ($k | type) == "object" and ($u | type) == "object" then
    reduce ($k | keys_unsorted[]) as $key ($u;
      .[$key] = (if ($u | has($key)) then m($k[$key]; $u[$key]) else $k[$key] end))
  elif ($k | type) == "array" and ($u | type) == "array" then
    $u + [ $k[] | select(. as $x | ($u | any(.[]; . == $x)) | not) ]
  else $u end;
m($kit[0]; .)'

render_json() { # kit json, dest path, dest rel -> stdout
  local src=$1 dest=$2 rel=$3
  if [ -s "$dest" ]; then
    jq -e 'type == "object"' "$dest" > /dev/null 2>&1 || die "~/$rel is not a JSON object; fix it and re-run"
    jq --slurpfile kit "$src" "$JQ_MERGE" "$dest"
  else
    printf '{}' | jq --slurpfile kit "$src" "$JQ_MERGE"
  fi
}

render_jsonc() { # kit jsonc fragment, dest path, dest rel -> stdout (the helper splices; the user's scalar wins)
  local src=$1 dest=$2 rel=$3 rc=0 err
  err=$("$JPY" -I -B "$KIT_DIR/tools/jsonc.py" splice "$dest" "$src" 2>&1 > "$WORK/jsonc.out") || rc=$?
  case "$rc" in
    0) cat "$WORK/jsonc.out" ;;
    3)
      case "$err" in
        *"holds only comments"*)
          die "~/$rel holds only comments, so Palmface cannot add settings. Put {} on its own line in it (or delete the file) and run the install again; nothing was changed." ;;
        *"(line "[0-9]*")"*)
          die "~/$rel is not valid JSON once comments are removed (line $(printf '%s' "$err" | sed -n 's/.*(line \([0-9][0-9]*\)).*/\1/p' | head -n 1)); fix it and run the install again; nothing was changed." ;;
        *) die "~/$rel is not valid JSONC, or the result would not be (${err#jsonc: }); fix it and re-run" ;;
      esac ;;
    *) die "the jsonc helper failed on ~/$rel (${err#jsonc: })" ;;
  esac
}

# --- writers ---------------------------------------------------------------------------

write_atomic() { # new content, dest, mode, kit src: temp file in the dest dir, then rename
  local new=$1 dest=$2 mode=$3 src=$4 perm
  TMPFILE="$dest.palmface-tmp.$$"
  if [ "$mode" = copy ]; then
    cp -p "$src" "$TMPFILE" # keeps the kit file's mode (scripts stay executable)
  else
    cp "$new" "$TMPFILE"
    if [ -f "$dest" ]; then perm=$(stat -f %Lp "$dest"); else perm=644; fi
    chmod "$perm" "$TMPFILE"
  fi
  mv -f "$TMPFILE" "$dest"
  TMPFILE=""
}

symlinked_ancestor() { # print the first existing dir between $HOME and dest $1 that is a symlink
  local rest acc="" part
  rest=$(dirname "$1")
  [ "$rest" = . ] && return 0
  while [ -n "$rest" ]; do
    part=${rest%%/*}
    if [ "$part" = "$rest" ]; then rest=""; else rest=${rest#*/}; fi
    acc=${acc:+$acc/}$part
    if [ -L "$HOME/$acc" ]; then printf '%s' "$acc"; return 0; fi
    [ -e "$HOME/$acc" ] || return 0
  done
}

skip_symlink() { # layer, mode, src, dest rel, the symlinked path
  SKIPPED=$((SKIPPED + 1))
  SKIPPED_ROWS="$SKIPPED_ROWS$4"$'\n'
  warn "skipped ~/$4: ~/$5 is a symlink, and Palmface never writes through symlinks (dotfile repos stay yours)."
  if [ "$2" = block ]; then
    markers "$1" "$4"
    warn "to wire it by hand, add these lines to ~/$4:"
    {
      printf '%s\n' "$OPEN"
      cat "$3"
      if no_trailing_newline "$3"; then printf '\n'; fi
      printf '%s\n' "$CLOSE"
    } | sed 's/^/    /' >&2
  fi
}

store_fragment() { # layer, kit json, dest rel: keep what Palmface merged, so uninstall can take it out
  local layer=$1 src=$2 rel=$3 sha path
  sha=$(sha_of "$src")
  if [ -f "$MANIFEST" ] && D="$rel" S="$sha" awk -F'\t' '$1 == "kit" && $2 == ENVIRON["D"] && $4 == ENVIRON["S"] { f = 1 } END { exit !f }' "$MANIFEST"; then
    return 0
  fi
  path="$TS/kit/$layer/$rel"
  ensure_state
  mkdir -p "$(dirname "$STATE_DIR/$path")"
  cp "$src" "$STATE_DIR/$path"
  record "kit${TAB}${rel}${TAB}${path}${TAB}${sha}"
}

apply() { # layer, mode, abs src, dest rel
  local layer=$1 mode=$2 src=$3 rel=$4 dest new cur new_sha pre backup bsha last link
  dest="$HOME/$rel"
  if [ -L "$dest" ]; then skip_symlink "$layer" "$mode" "$src" "$rel" "$rel"; return 0; fi
  link=$(symlinked_ancestor "$rel")
  if [ -n "$link" ]; then skip_symlink "$layer" "$mode" "$src" "$rel" "$link"; return 0; fi
  if [ -e "$dest" ] && [ ! -f "$dest" ]; then die "~/$rel exists and is not a regular file"; fi

  new="$WORK/new"
  case "$mode" in
    copy) cp "$src" "$new" ;;
    block) render_block "$layer" "$src" "$dest" "$rel" > "$new" ;;
    json) render_json "$src" "$dest" "$rel" > "$new" ;;
    jsonc) render_jsonc "$src" "$dest" "$rel" > "$new" ;;
  esac
  cur=$(sha_of "$dest")
  new_sha=$(sha_of "$new")
  if [ "$cur" = "$new_sha" ]; then
    UNCHANGED=$((UNCHANGED + 1))
    # A crash between write and record leaves a touched dest with no "done": repair it. Only then:
    # a recorded "done" that differs from the file means the user edited it, and must stay so.
    if [ "$DRY_RUN" -eq 0 ] && touched "$rel" && [ -z "$(last_done "$rel")" ]; then
      record "done${TAB}${rel}${TAB}${cur}"
    fi
    return 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    say "would $mode  ~/$rel"
    CHANGED=$((CHANGED + 1))
    return 0
  fi

  if ! touched "$rel"; then # first sight: back up the original once, then record (write-ahead)
    if [ -f "$dest" ]; then
      pre="file"
      backup="$TS/files/$rel"
      ensure_state
      mkdir -p "$(dirname "$STATE_DIR/$backup")"
      cp -p "$dest" "$STATE_DIR/$backup"
      bsha=$(sha_of "$STATE_DIR/$backup")
    else
      pre=absent backup=- bsha=-
    fi
    record "touch${TAB}${rel}${TAB}${mode}${TAB}${pre}${TAB}${backup}${TAB}${bsha}${TAB}${TS}"
  else
    last=$(last_done "$rel")
    if [ -n "$last" ] && [ "$cur" != "$last" ] && [ "$cur" != - ]; then
      # Edited by the user since Palmface last wrote it. block/json carry the edit into the new
      # content; "edited" tells uninstall not to restore the original over it.
      record "edited${TAB}${rel}"
      if [ "$mode" = copy ]; then
        mkdir -p "$(dirname "$STATE_DIR/$TS/edited/$rel")"
        cp -p "$dest" "$STATE_DIR/$TS/edited/$rel"
        warn "~/$rel was edited after install; your version is saved at ~/.palmface-backup/$TS/edited/$rel"
      fi
    fi
  fi
  if [ "$mode" = json ] || [ "$mode" = jsonc ]; then store_fragment "$layer" "$src" "$rel"; fi

  ensure_dir "$(dirname "$rel")"
  write_atomic "$new" "$dest" "$mode" "$src"
  record "done${TAB}${rel}${TAB}${new_sha}"
  say "$mode  ~/$rel"
  CHANGED=$((CHANGED + 1))
}

run_post() { # layer, abs script
  local layer=$1 script=$2 name r link
  name=${script#"$KIT_DIR"/}
  if [ "$NO_POST" -eq 1 ]; then say "skip  $name (--no-post)"; return 0; fi
  # Post scripts write under the kit roots. Like every file, they never go through a symlink: a
  # linked ~/.config (a dotfiles repo, say) would put plugin clones into that repo.
  for r in $KIT_ROOTS; do
    link=$(symlinked_ancestor "$r/.")
    if [ -n "$link" ]; then
      SKIPPED=$((SKIPPED + 1))
      warn "skipped $name: ~/$link is a symlink, and Palmface never writes through symlinks (dotfile repos stay yours)."
      return 0
    fi
  done
  if [ "$DRY_RUN" -eq 1 ]; then say "would run  $name"; return 0; fi
  for r in $KIT_ROOTS; do ensure_dir "$r"; done
  say "run   $name"
  : > "$WORK/undo.txt"
  PALMFACE_HOME="$HOME" PALMFACE_KIT_DIR="$KIT_DIR" PALMFACE_LAYER_DIR="$KIT_DIR/$layer" PALMFACE_UNDO_FILE="$WORK/undo.txt" \
    PALMFACE_SKIPPED="$SKIPPED_ROWS" /bin/bash "$script" < /dev/null || die "post script failed: $name"
  register_undo "$layer" "$WORK/undo.txt"
}

# --- undo hook -------------------------------------------------------------------------
# A post script that changes something outside the files (a LaunchAgent, say) registers the
# script that undoes it: one line "<path in the kit>[<TAB><label>]" appended to the file named in
# $PALMFACE_UNDO_FILE. The script is copied to ~/.palmface-backup/undo/<layer>/ (it must not need
# files that live only in the clone) and the manifest records that copy, so uninstall runs it
# with --undo before it removes any file, even after the clone is moved or deleted. The label
# (a launchctl label, say) is recorded beside it, so it is known even if the copy goes missing.

hook_recorded() { # copy rel, label: is this exact hook line already in the manifest?
  [ -f "$MANIFEST" ] || return 1
  P="$1" L="$2" awk -F'\t' '$1 == "hook" && $2 == "undo" && $3 == ENVIRON["P"] && $4 == ENVIRON["L"] { f = 1 } END { exit !f }' "$MANIFEST"
}

register_undo() { # layer, undo file written by its post script
  local layer=$1 file=$2 path label name rel
  [ -s "$file" ] || return 0
  while IFS="$TAB" read -r path label <&3 || [ -n "$path" ]; do
    [ -n "$path" ] || continue
    if ! valid_rel "$path" || [ ! -f "$KIT_DIR/$path" ] || [ -L "$KIT_DIR/$path" ]; then
      warn "$layer: a post script registered an undo script that is not a file in the kit ($path); it was not recorded"
      continue
    fi
    case "${label:--}" in *[!A-Za-z0-9._-]*) warn "$layer: undo label '$label' is not a plain label; recorded as -"; label=- ;; esac
    name=${path##*/}
    rel=".palmface-backup/undo/$layer/$name"
    if [ -L "$STATE_DIR" ] || [ -L "$STATE_DIR/undo" ] || [ -L "$STATE_DIR/undo/$layer" ] || [ -L "$HOME/$rel" ]; then
      warn "$layer: ~/$rel is a symlink or sits under one, and Palmface never writes through symlinks; the undo script was not recorded"
      continue
    fi
    ensure_state
    mkdir -p "$STATE_DIR/undo/$layer"
    if ! cmp -s "$KIT_DIR/$path" "$HOME/$rel"; then cp "$KIT_DIR/$path" "$HOME/$rel"; fi
    chmod 755 "$HOME/$rel"
    if ! hook_recorded "$rel" "${label:--}"; then record "hook${TAB}undo${TAB}$rel${TAB}${label:--}"; fi
  done 3< "$file"
}

run_plan() {
  local layer mode src rel
  while IFS="$TAB" read -r layer mode src rel <&3; do
    if [ "$mode" = post ]; then run_post "$layer" "$src"
    elif [ "$mode" = jsonc ] && ! jpy_ok; then skip_jsonc "$rel"
    else apply "$layer" "$mode" "$src" "$rel"; fi
    # the terminal .zprofile block is written or already recorded (a symlinked one has no done): note it
    if [ "$DRY_RUN" -eq 0 ] && [ "$layer" = terminal ] && [ "$mode" = block ] && [ "$rel" = .zprofile ] && [ -n "$(last_done .zprofile)" ]; then add_note path-block; fi
  done 3< "$PLAN"
}

install_uninstaller() { # so uninstall works after the clone is deleted
  if ! cmp -s "$KIT_DIR/uninstall.sh" "$STATE_DIR/uninstall.sh"; then
    cp "$KIT_DIR/uninstall.sh" "$STATE_DIR/uninstall.sh"
    chmod 755 "$STATE_DIR/uninstall.sh"
  fi
  # the jsonc undo needs the helper after the clone is gone; only a kit that has one copies it
  if [ -f "$KIT_DIR/tools/jsonc.py" ] && ! cmp -s "$KIT_DIR/tools/jsonc.py" "$STATE_DIR/jsonc.py"; then
    cp "$KIT_DIR/tools/jsonc.py" "$STATE_DIR/jsonc.py"
    chmod 644 "$STATE_DIR/jsonc.py"
  fi
}

# --- login shell -----------------------------------------------------------------------
# The terminal layer's shell parts are zsh. Install stays shell-agnostic: it warns up front,
# and at the end offers chsh to a bash account only. PALMFACE_REAL_HOME, PALMFACE_USER_SHELL
# and PALMFACE_CHSH_CMD are test seams (a fake home, a fake account shell, a chsh stub).

has_layer() { case " $LAYERS " in *" $1 "*) return 0 ;; esac; return 1; }

account_shell() { # the login shell in the account record (not $SHELL, which lags a switch)
  if [ -n "${PALMFACE_USER_SHELL:-}" ]; then printf '%s\n' "$PALMFACE_USER_SHELL"; return 0; fi
  dscl . -read "/Users/$(id -un)" UserShell 2> /dev/null | awk '{ print $2 }' || true
}

shell_warning() { # once, before anything is written; post/shell-check.sh then skips this part
  local shell
  shell=$(account_shell)                     # the account record first: $SHELL lags a chsh
  if [ -z "$shell" ]; then shell=${SHELL:-}; fi
  case "${shell##*/}" in
    zsh) ;;
    *)
      printf 'palmface: your login shell is %s, not zsh. The zsh parts (aliases, greeting, prompt) load only in zsh;\n' "${shell:-unknown}" >&2
      printf 'palmface: Ghostty, tmux and git delta work either way. To switch: chsh -s /bin/zsh\n' >&2
      ;;
  esac
}

OFFER_INT=0 # set by the INT trap while offer_zsh waits
offer_zsh() { # after the closing lines: offer chsh -s /bin/zsh when every condition holds; always returns 0
  local real ans rc=0
  [ "$DRY_RUN" -eq 0 ] || return 0
  has_layer terminal || return 0
  [ -t 0 ] || return 0 # someone is there to answer
  real=${PALMFACE_REAL_HOME:-$(dscl . -read "/Users/$(id -un)" NFSHomeDirectory 2> /dev/null | awk '{ print $2 }' || true)}
  if [ -z "$real" ] || [ "${HOME%/}" != "${real%/}" ]; then return 0; fi # the account's own home only
  case "$(account_shell)" in */bash) ;; *) return 0 ;; esac            # bash only (fish etc. are a choice)
  grep -qx /bin/zsh /etc/shells 2> /dev/null || return 0
  OFFER_INT=0; trap 'OFFER_INT=1' INT # a flag, not a return inside the trap: same on bash 3.2
  # The read runs in a substitution: bash 3.2 resumes a plain read after a trapped SIGINT, but a
  # substitution resets the trap, so Ctrl-C ends the reader and the trap here sets the flag. The
  # prompt is printed from inside (fd 3 = real stdout) so a Ctrl-C sent the instant it shows cannot
  # land before the reader exists. y/e sentinel: "y<line>" = a line (Return = empty), "e" = EOF.
  if { ans=$(printf 'palmface: switch your login shell to zsh now? Your Mac password is needed. [Y/n] ' >&3
    if IFS= read -r a; then printf 'y%s' "$a"; else printf e; fi); } 3>&1; then :; else :; fi # 130 on Ctrl-C: not fatal
  if [ "$OFFER_INT" -eq 1 ]; then :
  elif [ "$ans" = e ]; then printf '\n'; ans=n # EOF = no (and end the prompt line)
  else ans=${ans#y}; fi
  if [ "$OFFER_INT" -eq 0 ]; then
    case $ans in
      '' | [Yy]*)
        if "${PALMFACE_CHSH_CMD:-chsh}" -s /bin/zsh; then rc=0; else rc=$?; fi ;;
      *) say "kept your shell; to switch later: chsh -s /bin/zsh"; trap - INT; return 0 ;;
    esac
  fi
  trap - INT
  if [ "$OFFER_INT" -eq 1 ]; then printf '\n'; say "shell not switched; to switch later: chsh -s /bin/zsh" # 1 interrupted (before rc: Ctrl-C also fails chsh)
  elif [ "$rc" -eq 0 ]; then
    add_note shell-switched
    say "shell switched: quit and reopen your terminal" # 2 success
  else say "chsh did not run; later: chsh -s /bin/zsh"; fi # 3 failed
  return 0
}

main() {
  local want="" arg l
  if [ $# -eq 0 ]; then usage; exit 2; fi
  for arg in "$@"; do
    case "$arg" in
      --terminal) want="$want terminal" ;;
      --claude) want="$want claude statusline skills" ;;
      --extras) want="$want extras" ;;
      --cmux) want="$want cmux" ;;
      --rows) want="$want rows" ;;
      --all) want="$want $ALL_LAYERS" ;;
      --dry-run) DRY_RUN=1 ;;
      --no-post) NO_POST=1 ;;
      -h | --help) usage; exit 0 ;;
      *) printf 'palmface: unknown option: %s\n\n' "$arg" >&2; usage >&2; exit 2 ;;
    esac
  done
  if [ -z "$want" ]; then printf 'palmface: pick at least one layer\n\n' >&2; usage >&2; exit 2; fi
  LAYERS=""
  for l in $ALL_LAYERS $OPT_LAYERS; do # an unselected layer is never planned
    case " $want " in *" $l "*) LAYERS="$LAYERS $l" ;; esac
  done

  [ "$(uname -s)" = Darwin ] || die "Palmface is macOS-only"
  [ "$(id -u)" -ne 0 ] || die "do not run as root (sudo): run it as yourself, so your files stay yours"
  if [ -z "${HOME:-}" ] || [ "$HOME" = / ] || [ ! -d "$HOME" ]; then die "HOME is not a usable directory"; fi
  # the rows layer runs palmface-rows, which only the cmux layer installs: without it the agent could only fail
  # and launchd would restart it at every login, so the whole layer is skipped (the rest still installs)
  if has_layer rows && ! has_layer cmux && ! { [ -f "$HOME/.config/palmface/cmux/bin/palmface-rows" ] && [ -x "$HOME/.config/palmface/cmux/bin/palmface-rows" ]; }; then
    LAYERS=${LAYERS/ rows/}
    SKIPPED=$((SKIPPED + 1))
    warn "skipped the rows layer: the chain rows need the cmux layer (palmface-rows), which is not installed; run: ./install.sh --cmux --rows (or --all --rows)"
  fi
  KIT_DIR=$(cd "$(dirname "$0")" && pwd -P)
  # the agent needs "socketControlMode": "automation" in cmux.json (the rows layer's jsonc row). When that row would be
  # skipped (no usable Python, or a symlink in the way), a plist alone would still load at the next login and restart
  # for good, so the whole layer is skipped
  # (only when the layer has that jsonc row: a layer without it never needs the key)
  if has_layer rows && awk -F'\t' '$1 == "jsonc" && $3 == ".config/cmux/cmux.json" { f = 1 } END { exit !f }' "$KIT_DIR/rows/layer.tsv" 2> /dev/null; then
    rows_why=""
    if ! jpy_ok; then
      if [ -n "${PALMFACE_PYTHON:-}" ] && [ "$JPY_WHY" = clt ]; then
        rows_why=$(clt_why)
      elif [ -n "${PALMFACE_PYTHON:-}" ]; then
        rows_why="the jsonc helper needs Python 3.6 or later, and PALMFACE_PYTHON=$PALMFACE_PYTHON is not one (give the path of a working python3, or unset PALMFACE_PYTHON)"
      else
        rows_why="the jsonc helper needs Python 3 (set PALMFACE_PYTHON, or run: xcode-select --install)"
      fi
    elif { [ -L "$HOME/.config/cmux/cmux.json" ] || [ -n "$(symlinked_ancestor .config/cmux/cmux.json)" ]; } \
      && [ "$(jsonc_py "$HOME/.config/cmux/cmux.json" strip 2> /dev/null | /usr/bin/plutil -extract automation.socketControlMode raw -o - - 2> /dev/null)" != automation ]; then
      # (a linked file that already sets the key is fine: nothing is written through the link, and the agent can read it)
      rows_why="~/.config/cmux/cmux.json is behind a symlink, and Palmface never writes through symlinks (set the key by hand, or make it a plain file)"
    fi
    if [ -n "$rows_why" ]; then
      LAYERS=${LAYERS/ rows/}
      SKIPPED=$((SKIPPED + 1))
      warn "skipped the rows layer: the chain rows need \"socketControlMode\": \"automation\" in ~/.config/cmux/cmux.json, which cannot be written: $rows_why; then run: ./install.sh --cmux --rows"
    fi
  fi
  STATE_DIR="$HOME/.palmface-backup"
  MANIFEST="$STATE_DIR/manifest.tsv"
  TS=$(date +%Y%m%d-%H%M%S)
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/palmface.XXXXXX")
  PLAN="$WORK/plan.tsv"
  trap cleanup EXIT
  if has_layer terminal; then
    shell_warning
    export PALMFACE_SHELL_CHECKED=1 # post/shell-check.sh: the login-shell part is done
  fi

  build_plan
  if [ -z "${LAYERS# }" ]; then
    say "nothing to install: the rows layer was skipped"
    exit 0
  fi
  if [ ! -s "$PLAN" ]; then
    say "nothing to install: the selected layers (${LAYERS# }) are empty"
    exit 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then say "dry run: nothing will be written"; fi
  run_plan
  if [ "$DRY_RUN" -eq 0 ] && [ -d "$STATE_DIR" ]; then install_uninstaller; fi

  if [ "$DRY_RUN" -eq 1 ]; then
    say "dry run: $CHANGED to write, $UNCHANGED already up to date, $SKIPPED skipped"
  else
    say "done: $CHANGED written, $UNCHANGED already up to date, $SKIPPED skipped"
    if [ -d "$STATE_DIR" ]; then say "undo any time: ~/.palmface-backup/uninstall.sh"; fi
  fi
  if [ -f "$KIT_DIR/Brewfile" ]; then say "dependencies: brew bundle --file=\"$KIT_DIR/Brewfile\""; fi
  offer_zsh # last: the closing lines are already out, so a Ctrl-C here cannot hide them
}

main "$@"
