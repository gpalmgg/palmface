#!/bin/bash
# shellcheck disable=SC1091,SC2016,SC2034  # check() conditions are eval'd later; KIT is used by the sourced helpers
# ci-hygiene.sh: prove a Windows checkout of the kit keeps LF line endings and ASCII-only
# PowerShell, and that the published tree leaves out docs/plans, REVIEW.md and .github.
# Checks .gitattributes (the eol contract), CR bytes in shipped text files, .ps1 encoding
# (ASCII, no byte-order mark), what git itself reports for tracked .sh files, and the
# published-tree filter in tests/integration.sh. Then runs negative controls so each scan is
# shown to fail on bad input. Reads files only; the only thing it writes is a temp dir under
# $TMPDIR, removed on exit.
#
# Usage: tests/ci-hygiene.sh [ROOT]
#   ROOT defaults to the kit. Point it at a temp copy to see a check fail. The negative
#   controls run only when no ROOT is given.
set -u

HERE=$(cd "$(dirname "$0")" && pwd -P)
# tests/lib.sh refuses to load where it cannot read the real home (Windows, until it is made
# portable). This suite only reads files and never needs a home, so it falls back to the same
# helpers, with the same output, when lib.sh does not load. Once lib.sh loads on Windows too,
# the fallback is never taken and can be removed.
if ( . "$HERE/lib.sh" ) > /dev/null 2>&1; then
  # shellcheck source=tests/lib.sh
  . "$HERE/lib.sh"
else
  KIT=$(cd "$HERE/.." && pwd -P); PASS=0; FAIL=0
  ok()  { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
  bad() {
    FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"
    if [ -n "${2:-}" ]; then printf '%s\n' "$2" | sed 's/^/        /'; fi
  }
  check() { if eval "$2"; then ok "$1"; else bad "$1" "${3:-}"; fi; } # desc, condition, detail
  summary() { echo; echo "$1: $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]; }
fi
skip() { printf '  skip  %s\n' "$1"; }

# The contract: extensions that must be LF (each needs "*.<ext> text eol=lf" in .gitattributes).
EXTS="sh tsv json md lua toml cow bash js ps1 block txt yml py zsh plist jsonc"
EXT_RE='\.(sh|tsv|json|md|lua|toml|cow|bash|js|ps1|block|txt|yml|py|zsh|plist|jsonc)$'

if [ $# -eq 0 ]; then ROOT=$KIT; CONTROLS=1; else ROOT=$(cd "$1" && pwd -P) || exit 2; CONTROLS=0; fi

cap() { head -n 20; }

is_git() { # ROOT is the top of a git work tree
  [ "$(git -C "$1" rev-parse --is-inside-work-tree 2> /dev/null)" = true ] &&
    [ -z "$(git -C "$1" rev-parse --show-prefix 2> /dev/null)" ]
}

shipped_files() { # ROOT: the files a stranger's clone would hold, one path per line
  local root=$1
  {
    if is_git "$root"; then
      git -C "$root" -c core.quotepath=off ls-files -co --exclude-standard
    else
      (cd "$root" && find . -type f -not -path './.git/*' | sed 's|^\./||')
    fi
  } | grep -vE '^(docs/plans/|REVIEW\.md$)' |
    while IFS= read -r f; do
      if [ -f "$root/$f" ] && [ ! -L "$root/$f" ]; then printf '%s\n' "$f"; fi
    done
}

cr_scan() { # ROOT: shipped LF-contract files that contain a CR byte
  # Bytes are counted with tr, never grep: on the Windows runner "xargs grep -l <CR>" named no
  # file even when one held a CR (Git for Windows' grep drops CRs before matching text).
  # One cat over every file first; per-file counts only when that finds a CR somewhere.
  local root=$1 f n
  set --
  while IFS= read -r f; do
    if [ -n "$f" ]; then set -- "$@" "$f"; fi
  done <<EOF
$(shipped_files "$root" | grep -E "$EXT_RE")
EOF
  [ "$#" -gt 0 ] || return 0
  n=$(cd "$root" && cat -- "$@" | LC_ALL=C tr -cd '\r' | wc -c | tr -d ' ')
  [ "$n" = 0 ] && return 0
  for f in "$@"; do
    n=$(LC_ALL=C tr -cd '\r' < "$root/$f" | wc -c | tr -d ' ')
    if [ "$n" != 0 ]; then printf '%s\n' "$f"; fi
  done
}

ps1_files() { shipped_files "$1" | grep -E '\.ps1$'; }

ascii_scan() { # ROOT: shipped .ps1 files with a byte >= 0x80
  local f n
  ps1_files "$1" | while IFS= read -r f; do
    n=$(LC_ALL=C tr -d '\000-\177' < "$1/$f" | wc -c | tr -d ' ')
    if [ "$n" != 0 ]; then printf '%s\n' "$f"; fi
  done
}

bom_scan() { # ROOT: shipped .ps1 files that start with a UTF-8 or UTF-16 byte-order mark
  local f h
  ps1_files "$1" | while IFS= read -r f; do
    h=$(head -c 3 "$1/$f" | od -An -tx1 | tr -d ' \n')
    case "$h" in efbbbf* | fffe* | feff*) printf '%s\n' "$f" ;; esac
  done
}

text_auto_scan() { # ROOT: .gitattributes lines that contain text=auto
  if [ -f "$1/.gitattributes" ]; then grep -n 'text=auto' "$1/.gitattributes"; fi
}

missing_globs() { # ROOT: contract globs without a "text eol=lf" line in .gitattributes
  local e
  for e in $EXTS; do
    grep -Eq "^\\*\\.${e}[[:space:]]+text[[:space:]]+eol=lf[[:space:]]*\$" "$1/.gitattributes" 2> /dev/null ||
      printf '*.%s\n' "$e"
  done
}

bin_eol_scan() { # ROOT (a git work tree): tracked files under cmux/bin/ (extensionless) without eol=lf
  git -C "$1" ls-files -- 'cmux/bin/*' | while IFS= read -r f; do
    if [ -n "$f" ] && ! git -C "$1" check-attr eol -- "$f" | grep -Eq ': eol: lf$'; then printf '%s\n' "$f"; fi
  done
}

eol_scan() { # ROOT (a git work tree): tracked .sh files git does not report as LF everywhere
  git -C "$1" ls-files --eol -- '*.sh' | grep -vE "$(printf '\t')docs/plans/" |
    while IFS= read -r line; do
      info=${line%%"$(printf '\t')"*}
      if ! printf '%s\n' "$info" | grep -Eq '^i/lf +w/lf +attr/text eol=lf *$'; then printf '%s\n' "$line"; fi
    done
}

echo "ci-hygiene: $ROOT"

echo "1. .gitattributes"
check ".gitattributes exists" '[ -f "$ROOT/.gitattributes" ]' "no $ROOT/.gitattributes"
TA=$(text_auto_scan "$ROOT" | cap)
check ".gitattributes never uses text=auto" '[ -z "$TA" ]' "$TA"
MG=$(missing_globs "$ROOT" | cap)
check "every LF glob has a 'text eol=lf' line (17 globs, .ttf aside)" '[ -z "$MG" ]' "missing: $MG"
check ".gitattributes marks *.ttf binary" 'grep -Eq "^\*\.ttf[[:space:]]+binary[[:space:]]*\$" "$ROOT/.gitattributes" 2> /dev/null' "no '*.ttf binary' line"

echo "2. no CR in shipped text files"
NFILES=$(shipped_files "$ROOT" | grep -cE "$EXT_RE")
CRS=$(cr_scan "$ROOT" | cap)
check "no shipped LF-contract file ($NFILES read) contains a CR byte" '[ -z "$CRS" ]' "$CRS"

echo "3. PowerShell files"
NPS=$(ps1_files "$ROOT" | grep -c .)
NONASCII=$(ascii_scan "$ROOT" | cap)
check "every shipped .ps1 file is ASCII only ($NPS read)" '[ -z "$NONASCII" ]' "$NONASCII"
BOMS=$(bom_scan "$ROOT" | cap)
check "no shipped .ps1 file starts with a byte-order mark ($NPS read)" '[ -z "$BOMS" ]' "$BOMS"

echo "4. what git reports"
if is_git "$ROOT"; then
  NSH=$(git -C "$ROOT" ls-files -- '*.sh' | grep -vc '^docs/plans/')
  EOLS=$(eol_scan "$ROOT" | cap)
  check "every tracked .sh file ($NSH) is i/lf, w/lf and attr/text eol=lf" '[ "$NSH" -gt 0 ] && [ -z "$EOLS" ]' "${EOLS:-no tracked .sh files found}"
  NBIN=$(git -C "$ROOT" ls-files -- 'cmux/bin/*' | grep -c .)
  BINS=$(bin_eol_scan "$ROOT" | cap)
  check "every tracked file under cmux/bin/ ($NBIN) has an eol=lf attribute" '[ -z "$BINS" ]' "no eol=lf: $BINS"
else
  skip "git ls-files --eol: $ROOT is not a git work tree"
  skip "cmux/bin eol attributes: $ROOT is not a git work tree"
fi

echo "5. the published tree"
check "tests/integration.sh leaves docs/plans, REVIEW.md and .github out of the published list" \
  'grep -Fq -- '"'"'^(docs/plans/|REVIEW\.md$|\.github/)'"'"' "$ROOT/tests/integration.sh" 2> /dev/null' \
  "tests/integration.sh does not use the exclusion pattern ^(docs/plans/|REVIEW\\.md\$|\\.github/)"

echo "6. the checks can fail"
if [ "$CONTROLS" -eq 1 ]; then
  C=$(mktemp -d "${TMPDIR:-/tmp}/palmface-hygiene.XXXXXX") || exit 2
  trap 'rm -rf "$C"' EXIT
  printf 'echo hi\r\n' > "$C/cr.sh"
  printf 'print("hi")\r\n' > "$C/cr.py"
  printf 'Write-Host caf\303\251\n' > "$C/bad.ps1"
  printf '\357\273\277Write-Host hi\n' > "$C/bom.ps1"
  printf '* text=auto\n' > "$C/.gitattributes"
  C_CR=$(cr_scan "$C"); C_ASCII=$(ascii_scan "$C"); C_BOM=$(bom_scan "$C"); C_TA=$(text_auto_scan "$C")
  check "the CR scan names a file with a CR" 'printf "%s\n" "$C_CR" | grep -qx "cr.sh"' "got: $C_CR"
  check "the CR scan names a .py file with a CR" 'printf "%s\n" "$C_CR" | grep -qx "cr.py"' "got: $C_CR"
  check "the ASCII scan names a .ps1 file with a non-ASCII byte" 'printf "%s\n" "$C_ASCII" | grep -qx "bad.ps1"' "got: $C_ASCII"
  check "the BOM scan names a .ps1 file with a BOM and not a plain one" \
    'printf "%s\n" "$C_BOM" | grep -qx "bom.ps1" && ! printf "%s\n" "$C_BOM" | grep -qx "bad.ps1"' "got: $C_BOM"
  check "the text=auto check flags a .gitattributes with text=auto" '[ -n "$C_TA" ]' "nothing flagged"
  mkdir -p "$C/g/cmux/bin"
  printf 'echo hi\n' > "$C/g/cmux/bin/tool"
  C_BIN=$( (cd "$C/g" && git init -q . && git add cmux/bin/tool) > /dev/null 2>&1 && bin_eol_scan "$C/g")
  check "the cmux/bin check names a tracked file with no eol=lf attribute" 'printf "%s\n" "$C_BIN" | grep -qx "cmux/bin/tool"' "got: $C_BIN"
else
  skip "negative controls run only against the kit itself (no ROOT argument)"
fi

summary "ci-hygiene"
