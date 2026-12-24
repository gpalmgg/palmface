# shellcheck shell=bash disable=SC2016,SC2034  # check() evals its condition later; KIT is used by the sourcing script
# Shared helpers for the fake-home tests. Sourced, not run.
#
# Safety: every home these tests write to is a fresh mktemp dir under $TMPDIR named
# palmface-home.*, checked against the real home read from the directory service (not $HOME,
# which a caller could have changed). Child processes get HOME=<fake> and no XDG/ZDOTDIR
# variables, so nothing can resolve back to the real home through them.

export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
KIT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
ORIG_HOME=${HOME:-}
REAL_HOME=$(dscl . -read "/Users/$(id -un)" NFSHomeDirectory 2> /dev/null | awk '{ print $2 }')
TMP_ROOT=$(cd "${TMPDIR:-/tmp}" && pwd -P)
PASS=0
FAIL=0

die() { printf 'test: %s\n' "$*" >&2; exit 2; }
ok()  { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
bad() {
  FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"
  if [ -n "${2:-}" ]; then printf '%s\n' "$2" | sed 's/^/        /'; fi
}
check() { if eval "$2"; then ok "$1"; else bad "$1" "${3:-}"; fi; } # desc, condition, detail
summary() { echo; echo "$1: $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]; }

[ -n "$REAL_HOME" ] || die "cannot read the real home from the directory service; refusing to run"

guard_home() { # abort unless $1 is a fresh palmface-home.* dir under $TMPDIR and not a real home
  local h=$1
  case "$h" in "$REAL_HOME" | "$REAL_HOME"/*) die "refusing: $h is the real home or inside it" ;; esac
  if [ -n "$ORIG_HOME" ]; then
    case "$h" in "$ORIG_HOME" | "$ORIG_HOME"/*) die "refusing: $h is \$HOME or inside it" ;; esac
  fi
  case "$h" in "$TMP_ROOT"/palmface-home.*) ;; *) die "refusing: $h is not a fresh palmface-home dir under \$TMPDIR" ;; esac
  case "$h" in */../* | */..) die "refusing: $h has .. in it" ;; esac
}

new_home() { # create, resolve and guard a fake home; print its path
  local h
  h=$(mktemp -d "$TMP_ROOT/palmface-home.XXXXXX") || die "mktemp failed"
  h=$(cd "$h" && pwd -P)
  guard_home "$h"
  printf '%s\n' "$h"
}

rm_home() { guard_home "$1"; chmod -R u+w "$1" 2> /dev/null; rm -rf "$1"; }

kit_run() { # kit dir, fake home, script, args...: run a kit script against a fake home only
  local kit=$1 home=$2 script=$3
  shift 3
  guard_home "$home"
  env -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME -u XDG_CACHE_HOME -u ZDOTDIR \
    HOME="$home" /bin/bash "$kit/$script" "$@"
}

snapshot() { # every path under a home: type, mode, sha256 / symlink target
  (
    cd "$1" || exit 1
    find . -mindepth 1 | LC_ALL=C sort | while IFS= read -r p; do
      if [ -L "$p" ]; then
        printf 'L %s -> %s\n' "$p" "$(readlink "$p")"
      elif [ -d "$p" ]; then
        printf 'D %s %s\n' "$(stat -f %Lp "$p")" "$p"
      else
        printf 'F %s %s %s\n' "$(stat -f %Lp "$p")" "$(shasum -a 256 < "$p" | cut -d' ' -f1)" "$p"
      fi
    done
  )
}

snap_diff() { # two snapshot strings -> unified diff
  local a b
  a=$(mktemp) b=$(mktemp)
  printf '%s\n' "$1" > "$a"
  printf '%s\n' "$2" > "$b"
  diff -u "$a" "$b" | tail -n +3
  rm -f "$a" "$b"
}

seed_home() { # a stranger's typical dotfiles, including the awkward cases
  local h=$1
  mkdir -p "$h/.claude/agents" "$h/.config/ghostty" "$h/dotfiles" "$h/Library/Application Support/Some App"
  printf 'eval "$(/opt/homebrew/bin/brew shellenv)"\n' > "$h/.zprofile"
  printf '# my zshrc\nexport EDITOR=vim\nalias ll="ls -l"' > "$h/.zshrc" # no trailing newline
  chmod 600 "$h/.zshrc"
  printf 'set -g mouse on\n' > "$h/dotfiles/tmux.conf"
  ln -s dotfiles/tmux.conf "$h/.tmux.conf" # dotfile managed by a symlink
  printf '[user]\n\tname = Someone\n' > "$h/.gitconfig"
  printf '{\n  "model": "sonnet",\n  "permissions": { "allow": ["Bash(ls:*)"] }\n}\n' > "$h/.claude/settings.json"
  printf '# my rules\n\nBe brief.\n' > "$h/.claude/CLAUDE.md"
  printf 'my own helper\n' > "$h/.claude/agents/helper.md"
  printf 'font-size = 14\n' > "$h/.config/ghostty/config"
  printf 'keep me\n' > "$h/Library/Application Support/Some App/prefs.txt"
}

check_manifest() { # every dest in the manifest exists with its last recorded sha; one touch each
  local h=$1 m="$1/.palmface-backup/manifest.tsv" rel want got dups
  if [ ! -f "$m" ]; then ok "no manifest (nothing was written)"; return 0; fi
  local missing=""
  while IFS="$(printf '\t')" read -r rel want; do
    got=$(if [ -f "$h/$rel" ]; then shasum -a 256 < "$h/$rel" | cut -d' ' -f1; else echo -; fi)
    [ "$got" = "$want" ] || missing="$missing ~/$rel"
  done < <(awk -F'\t' '$1 == "done" { s[$2] = $3; if (!($2 in o)) { o[$2] = ++n; k[n] = $2 } }
    END { for (i = 1; i <= n; i++) printf "%s\t%s\n", k[i], s[k[i]] }' "$m")
  check "every manifest dest exists with its recorded sha" '[ -z "$missing" ]' "mismatch:$missing"
  dups=$(awk -F'\t' '$1 == "touch" { c[$2]++ } END { for (d in c) if (c[d] > 1) print d }' "$m")
  check "each dest was backed up at most once" '[ -z "$dups" ]' "$dups"
}

# ---- stubs, sealed environment, sandbox deny (see tests/fixtures/stubs/README.md) ----
SKIPPED=0
SB_STATE=""   # "", "ok", or the reason sandbox-exec cannot be used (set by sealed_ready)

lib_skip() { SKIPPED=$((SKIPPED + 1)); printf '  skip  %s\n' "$1"; } # counted, never a pass

make_stubs() { # dir: copy the cmux, launchctl and claude stubs (and the cmux surface file) into it
  local d=$1 s="$KIT/tests/fixtures/stubs"
  mkdir -p "$d" || die "make_stubs: cannot create $d"
  d=$(cd "$d" && pwd -P)
  if ! { cp "$s/cmux.stub.py" "$d/cmux" && cp "$s/launchctl.stub.sh" "$d/launchctl" && cp "$s/claude.stub.sh" "$d/claude" \
    && cp "$KIT/tests/fixtures/cmux-0.65.x-surface.tsv" "$d/cmux-surface.tsv"; }; then die "make_stubs: copy failed"; fi
  chmod 755 "$d/cmux" "$d/launchctl" "$d/claude"
  STUB_DIR=$d
  [ -n "${STUB_LOG:-}" ] || STUB_LOG="$d/stub.log"
}

clean_env() { # [VAR=val ...] cmd...: env -i with an allow-list; leading VAR=val args are the only extras
  local kv=()
  while [ $# -gt 0 ]; do
    case "$1" in
      [A-Za-z_]*=*) kv[${#kv[@]}]=$1; shift ;;
      *) break ;;
    esac
  done
  local path="${STUB_DIR:+$STUB_DIR:}/usr/bin:/bin:/usr/sbin:/sbin"
  ${_CLEAN_WRAP[@]+"${_CLEAN_WRAP[@]}"} /usr/bin/env -i \
    HOME="${HOME:-}" PATH="$path" TMPDIR="${TMPDIR:-/tmp}" LANG="${LANG:-en_US.UTF-8}" TERM="${TERM:-dumb}" \
    ${STUB_LOG:+STUB_LOG="$STUB_LOG"} ${kv[@]+"${kv[@]}"} "$@"
}

_stubs_for() { # make a stub dir under $TMPDIR when STUB_DIR is unset
  if [ -z "${STUB_DIR:-}" ]; then
    STUB_DIR=$(mktemp -d "$TMP_ROOT/palmface-stubs.XXXXXX") || die "mktemp failed"
    make_stubs "$STUB_DIR"
  fi
}

with_stubs() { # home cmd...: run in a subshell, cwd = home, clean_env HOME=home, stubs first on PATH
  local home=$1
  shift
  guard_home "$home"
  _stubs_for
  ( cd "$home" && clean_env HOME="$home" "$@" )
}

sealed_ready() { # probe sandbox-exec once; print ONE counted skip line when it cannot run. Returns 0 when usable.
  if [ -z "$SB_STATE" ]; then
    local sb="$KIT/tests/fixtures/stubs/deny-real.sb" probe
    if [ ! -x /usr/bin/sandbox-exec ]; then
      SB_STATE="sandbox-exec not found"
    elif ! /usr/bin/sandbox-exec -p '(version 1)(allow default)' /usr/bin/true > /dev/null 2>&1; then
      SB_STATE="sandbox-exec cannot run here (nested sandbox?)"
    else
      probe=$(mktemp "$TMP_ROOT/palmface-probe.XXXXXX") || die "mktemp failed"
      printf '(version 1)(allow default)(deny process-exec (literal "/usr/bin/true"))\n' > "$probe"
      if /usr/bin/sandbox-exec -f "$probe" /usr/bin/true > /dev/null 2>&1; then
        SB_STATE="sandbox-exec does not enforce process-exec denial here"
      elif ! /usr/bin/sandbox-exec -f "$sb" -D "HOME_REAL=$REAL_HOME" -D "STUB_DIR=$TMP_ROOT" /usr/bin/true > /dev/null 2>&1; then
        SB_STATE="deny-real.sb does not load"
      else
        SB_STATE=ok
      fi
      rm -f "$probe"
    fi
    [ "$SB_STATE" = ok ] || lib_skip "sealed_cmux: $SB_STATE; running with stubs and a clean env only (no process-exec deny)"
  fi
  [ "$SB_STATE" = ok ]
}

sealed_cmux() { # home cmd...: like with_stubs, under sandbox-exec -f deny-real.sb (denies the real cmux, launchctl, osascript, claude)
  local home=$1
  shift
  guard_home "$home"
  _stubs_for
  if ! sealed_ready; then with_stubs "$home" "$@"; return; fi
  (
    cd "$home" || exit 1
    _CLEAN_WRAP=(/usr/bin/sandbox-exec -f "$KIT/tests/fixtures/stubs/deny-real.sb" -D "HOME_REAL=$REAL_HOME" -D "STUB_DIR=$STUB_DIR")
    clean_env HOME="$home" "$@"
  )
}
