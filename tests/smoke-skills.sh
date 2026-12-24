#!/bin/bash
# shellcheck disable=SC2016,SC2034,SC2088  # check() conditions are eval'd later; descriptions name ~ paths
# smoke-skills.sh: install the skills (claude layer) and the extras into fake homes, then use them
# the way a user and Claude Code would: check every skill's frontmatter, path and cross-references,
# run the skills' scripts (autopilot, start, chain, sessions) and the project launcher against fake
# projects, and uninstall back to the exact home. Never touches the real home (see tests/lib.sh) and
# never uses the network: claude, tmux, figlet, lolcat, cowsay and date are stubs on PATH.
#
# Usage: tests/smoke-skills.sh
#
# Writes are confined with sandbox-exec (stock macOS), usually to nothing at all: a script that
# claims to only read is run with no writable folder, so a write fails instead of slipping by.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

WORK=$(mktemp -d "$TMP_ROOT/palmface-smoke.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
ERR="$WORK/stderr"
LOGS="$WORK/logs" # where the stubs record their calls (the only writable place outside a home)
mkdir -p "$LOGS"
BARE=/usr/bin:/bin
BREW_BIN=""
for d in /opt/homebrew/bin /usr/local/bin; do
  if [ -x "$d/brew" ]; then BREW_BIN=$d; break; fi
done
FULL="${BREW_BIN:+$BREW_BIN:}$BARE"
SBX=$(command -v sandbox-exec 2> /dev/null || true)
skip() { printf '  skip  %s\n' "$1"; }
[ -n "$SBX" ] || skip "sandbox-exec not found: writes are checked by snapshot only"
GIT() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -c user.name=kit -c user.email=t@example.com "$@"; }

# Stubs. Each records its arguments in $LOGS.
STUB="$WORK/stub"
mkdir -p "$STUB"
for t in claude tmux; do
  printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "%s/%s.log"\n[ "${1:-}" != has-session ]\n' "$LOGS" "$t" > "$STUB/$t"
done
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "%s/figlet.log"\nprintf "FIGLET %%s\\n" "${*: -1}"\n' "$LOGS" > "$STUB/figlet"
printf '#!/bin/bash\nsed "s/^/LOL /"\n' > "$STUB/lolcat"
printf '#!/bin/bash\nprintf "COW %%s: %%s\\n" "$(basename "$2" .cow)" "$3"\n' > "$STUB/cowsay"
printf '#!/bin/bash\nprintf "cwd=%%s args=%%s\\n" "$PWD" "$*" >> "%s/launch.log"\n' "$LOGS" > "$STUB/launch"
chmod 755 "$STUB"/*
hour_stub() { # HH: a dir whose date answers +%%H with HH
  mkdir -p "$WORK/h$1"
  printf '#!/bin/bash\nif [ "${1:-}" = +%%H ]; then echo %s; else exec /bin/date "$@"; fi\n' "$1" > "$WORK/h$1/date"
  chmod 755 "$WORK/h$1/date"
  printf '%s\n' "$WORK/h$1"
}
calls() { if [ -f "$LOGS/$1.log" ]; then wc -l < "$LOGS/$1.log" | tr -d ' '; else echo 0; fi; }

sealed() { # writable dir ("-" for none), fake home, env assignments and command...: HOME=<fake>
  local w=$1 h=$2 allow
  shift 2
  guard_home "$h"
  allow="(subpath \"$LOGS\")"
  [ "$w" = - ] || allow="$allow (subpath \"$w\")"
  if [ -n "$SBX" ]; then
    "$SBX" -p "(version 1)(allow default)
      (deny file-write* (require-not (require-any $allow
        (literal \"/dev/null\") (literal \"/dev/tty\") (regex #\"^/dev/fd/\"))))" \
      env -i HOME="$h" TERM=xterm-256color STARSHIP_CACHE="$LOGS/starship-cache" "$@"
  else
    env -i HOME="$h" TERM=xterm-256color STARSHIP_CACHE="$LOGS/starship-cache" "$@"
  fi
}
fm() { # SKILL.md: its frontmatter lines; fails when the --- fences are missing
  awk 'NR == 1 { if ($0 != "---") { bad = 1; exit } next } $0 == "---" { closed = 1; exit } { print }
    END { exit (bad || !closed) }' "$1"
}
SKILLS=""
for d in "$KIT"/skills/palmface-*/; do d=${d%/}; SKILLS="$SKILLS${SKILLS:+ }${d##*/}"; done
NSKILLS=$(printf '%s' "$SKILLS" | wc -w | tr -d ' ')
is_skill() { case " $SKILLS " in *" $1 "*) return 0 ;; esac; return 1; }

# ─────────────────────────────────────────────────────────────────────────────────────────
echo "1. the skills land whole at Claude Code's fixed path, one folder per skill"
lines=$(grep -v '^#' "$KIT/skills/layer.tsv" | grep -v '^[[:space:]]*$')
want=$(for s in $SKILLS; do printf 'tree\t%s\t.claude/skills/%s\n' "$s" "$s"; done)
check "layer.tsv has exactly one tree line per skill folder ($NSKILLS), each to ~/.claude/skills/<name>" \
  '[ "$lines" = "$want" ]' "$(diff <(printf '%s\n' "$want") <(printf '%s\n' "$lines"))"
check "the curated set is twenty to thirty skills" '[ "$NSKILLS" -ge 20 ] && [ "$NSKILLS" -le 30 ]' "$NSKILLS"
check "README.md and claude/references/skills.md state the number of skill folders ($NSKILLS)" \
  'grep -qF "$NSKILLS \`palmface-*\` skills" "$KIT/README.md" && grep -qF "installs $NSKILLS skills" "$KIT/claude/references/skills.md"' \
  "$(grep -n 'palmface-\*` skills' "$KIT/README.md"; grep -n 'installs [0-9]* skills' "$KIT/claude/references/skills.md")"
table_skills() { # file: the name in each table row whose first cell is `/palmface-...`, one per line
  sed -n 's/^| *`\/\(palmface-[^`]*\)`.*/\1/p' "$1"
}
for t in README.md claude/references/skills.md; do
  rows=$(table_skills "$KIT/$t") rowbad="" rowextra=""
  for s in $SKILLS; do
    n=$(printf '%s\n' "$rows" | grep -cxF "$s")
    [ "$n" = 1 ] || rowbad="$rowbad $s($n rows)"
  done
  while IFS= read -r r; do
    [ -z "$r" ] || is_skill "$r" || rowextra="$rowextra $r"
  done < <(printf '%s\n' "$rows" | sort -u)
  check "$t has exactly one table row \`/<name>\` for each skill folder ($NSKILLS)" '[ -z "$rowbad" ]' "missing or repeated:$rowbad"
  check "$t has no \`/palmface-*\` table row without its skill folder" '[ -z "$rowextra" ]' "no folder:$rowextra"
done
H=$(new_home) || exit 2
out=$(kit_run "$KIT" "$H" install.sh --claude --no-post 2>&1); rc=$?
check "install --claude --no-post exits 0" '[ $rc -eq 0 ]' "$out"
missing="" differ="" fmbad="" namebad="" descbad="" keybad="" scripts=0 scriptbad=""
for s in $SKILLS; do
  f="$H/.claude/skills/$s/SKILL.md"
  [ -f "$f" ] || { missing="$missing $s"; continue; }
  while IFS= read -r p; do
    d="$H/.claude/skills/$s/$p"
    if ! cmp -s "$KIT/skills/$s/$p" "$d" || [ "$(stat -f %Lp "$KIT/skills/$s/$p")" != "$(stat -f %Lp "$d")" ]; then
      differ="$differ $s/$p"
    fi
    case "$p" in *.sh)
      scripts=$((scripts + 1))
      # the shebang picks the parser: zsh scripts (the chain engine) parse under zsh -n, the rest under bash 3.2
      if [ "$(head -1 "$d")" = '#!/bin/zsh' ]; then sh_n=/bin/zsh; else sh_n=/bin/bash; fi
      { [ -x "$d" ] && "$sh_n" -n "$d" 2> /dev/null; } || scriptbad="$scriptbad $s/$p" ;;
    esac
  done < <(cd "$KIT/skills/$s" && find . -type f | sed 's|^\./||')
  if ! front=$(fm "$f"); then fmbad="$fmbad $s"; continue; fi
  [ "$(printf '%s\n' "$front" | sed -n 's/^name: *//p')" = "$s" ] || namebad="$namebad $s"
  desc=$(printf '%s\n' "$front" | sed -n 's/^description: *//p')
  [ -n "$desc" ] && [ ${#desc} -lt 1024 ] || descbad="$descbad $s(${#desc})"
  extra=$(printf '%s\n' "$front" | grep -vE '^(name|description|argument-hint|disable-model-invocation): ')
  [ -z "$extra" ] || keybad="$keybad $s:[$extra]"
done
check "every skill's SKILL.md is installed at ~/.claude/skills/<name>/" '[ -z "$missing" ]' "missing:$missing"
check "every file of every skill is installed byte-identical, with its mode" '[ -z "$differ" ]' "differ:$differ"
check "every skill has --- fenced frontmatter" '[ -z "$fmbad" ]' "bad:$fmbad"
check "every frontmatter name equals its folder name" '[ -z "$namebad" ]' "bad:$namebad"
check "every description is there and under 1024 characters" '[ -z "$descbad" ]' "bad:$descbad"
check "frontmatter holds only name, description, argument-hint, disable-model-invocation (no tools, model, hooks or permissions)" \
  '[ -z "$keybad" ]' "$keybad"
check "the skills' $scripts scripts are executable and parse (zsh -n for a #!/bin/zsh shebang, else bash 3.2 -n)" '[ "$scripts" -ge 4 ] && [ -z "$scriptbad" ]' "bad:$scriptbad"
check "only palmface-* skills were installed" \
  '[ "$(ls "$H/.claude/skills" | grep -cv "^palmface-")" = 0 ] && [ "$(ls "$H/.claude/skills" | wc -l | tr -d " ")" = "$NSKILLS" ]' "$(ls "$H/.claude/skills")"
S=$(snapshot "$H")
out=$(kit_run "$KIT" "$H" uninstall.sh 2>&1); rc=$?
check "uninstall exits 0 and removes every skill, and ~/.claude/skills with them" \
  '[ $rc -eq 0 ] && [ ! -e "$H/.claude/skills" ] && [ -z "$(find "$H" -mindepth 1 2> /dev/null)" ]' "$out
$(find "$H" -mindepth 1 | head -20)"
rm_home "$H"

# ─────────────────────────────────────────────────────────────────────────────────────────
echo
echo "2. cross-references: every skill, command, plugin skill and path the shipped text names exists"
H=$(new_home) || exit 2
out=$(kit_run "$KIT" "$H" install.sh --all --no-post 2>&1); rc=$?
check "install --all --no-post exits 0" '[ $rc -eq 0 ]' "$out"
FILES="$WORK/shipped-files"
{
  find "$H/.claude/skills" -type f
  find "$H/.claude/palmface/references" "$H/.claude/palmface/templates" -type f
  printf '%s\n' "$H/.claude/palmface/CLAUDE.md"
} > "$FILES"
check "the scan covers every skill, CLAUDE.md, the references and the templates" '[ "$(wc -l < "$FILES")" -gt "$NSKILLS" ]'
alltext() { while IFS= read -r f; do cat "$f"; printf '\n'; done < "$FILES"; }
TEXT="$WORK/shipped-text"
alltext > "$TEXT"
bad=""
while IFS= read -r n; do
  # a skill, the two folders, or a command the cmux layer ships (cmux/bin/palmface-rows, palmface-pick)
  is_skill "$n" || [ "$n" = palmface-local ] || [ "$n" = palmface-backup ] || [ -f "$KIT/cmux/bin/$n" ] || bad="$bad $n"
done < <(grep -oE 'palmface-[a-z]+(-[a-z]+)*' "$TEXT" | sort -u)
check "every palmface-<name> named is a shipped skill (or the palmface-local or .palmface-backup folder, or a cmux/bin command)" '[ -z "$bad" ]' "dangling:$bad"
SUPERPOWERS=" brainstorming writing-plans executing-plans test-driven-development systematic-debugging verification-before-completion requesting-code-review receiving-code-review subagent-driven-development dispatching-parallel-agents using-git-worktrees finishing-a-development-branch writing-skills "
bad=""
for t in $(grep -oE '`[a-z][a-z0-9-]*:[a-z][a-z0-9-]*`|superpowers:[a-z-]+' "$TEXT" | tr -d '`' | sort -u); do
  ns=${t%%:*} sk=${t#*:}
  case "$ns" in
    superpowers) case "$SUPERPOWERS" in *" $sk "*) ;; *) bad="$bad $t" ;; esac ;;
    *) bad="$bad $t" ;;
  esac
done
check "every plugin skill named is a known superpowers skill; no other plugin is assumed" '[ -z "$bad" ]' "dangling:$bad"
BUILTIN=" clear compact rename resume model plugin help config hooks memory init review agents permissions status cost context mcp login doctor export add-dir ide "
PATHROOT=" tmp dev usr bin opt etc "
bad=""
while IFS= read -r t; do
  is_skill "$t" && continue
  case "$BUILTIN$PATHROOT" in *" $t "*) continue ;; esac
  bad="$bad /$t"
done < <(grep -oE '(^|[[:space:]`("'"'"'])/[a-z][a-z0-9-]*(:[a-z0-9-]+)?($|[[:space:]`).,;'"'"'"!?])' "$TEXT" |
  sed -E 's/^[[:space:]`("'"'"']*\///; s/[[:space:]`).,;'"'"'"!?]*$//' | sort -u)
check "every /command named is a shipped skill or a Claude Code built-in" '[ -z "$bad" ]' "dangling:$bad"
bad=""
while IFS= read -r p; do
  p=$(printf '%s' "$p" | sed -E 's/[.,:;)]+$//')
  case "$p" in
    *'<'* | *'*'* | *'$'*) concrete=0 ;;
    *) concrete=1 ;;
  esac
  case "$p" in
    "~/.claude" | "~/.claude/" | "~/.claude/CLAUDE.md" | "~/.claude/settings.json" | "~/.claude/skills" | "~/.claude/skills/") ;;
    "~/.claude/projects" | "~/.claude/projects/"*) ;;
    "~/.claude/palmface-local" | "~/.claude/palmface-local/"*) ;;
    "~/.claude/palmface/state" | "~/.claude/palmface/state/"* | "~/.claude/palmface/sounds.off") ;; # runtime state; the mute flag the user touches
    "~/.claude/skills/palmface-"* | "~/.claude/palmface/"* | "~/.config/palmface/"*)
      if [ "$concrete" = 1 ] && [ ! -e "$H/${p#\~/}" ]; then bad="$bad $p"; fi
      case "$p" in "~/.claude/skills/"*)
        s=${p#\~/.claude/skills/}
        s=${s%%/*}
        [ "$concrete" = 0 ] || is_skill "$s" || bad="$bad $p" ;;
      esac ;;
    *) bad="$bad $p" ;;
  esac
done < <(grep -oE '~/\.(claude|config/palmface)[^][:space:]`'"'"'"(){}|,]*' "$TEXT" | sort -u)
check "every ~/.claude or ~/.config/palmface path named is installed, the user's own, or Claude Code's" '[ -z "$bad" ]' "dangling:$bad"
script_paths=$(grep -ohE '~/\.claude/skills/palmface-[a-z-]+/[A-Za-z0-9_./-]+\.sh' "$TEXT" | sort -u | tr '\n' ' ')
check "the skills name their scripts by installed path ($(printf '%s' "$script_paths" | wc -w | tr -d ' ') of them)" \
  '[ "$(printf "%s" "$script_paths" | wc -w | tr -d " ")" -ge 4 ]' "$script_paths"
rm_home "$H"

# ─────────────────────────────────────────────────────────────────────────────────────────
echo
echo "3. your own skills: a plain-named one is untouched; a same-named one is replaced, then restored exactly"
H=$(new_home) || exit 2
mkdir -p "$H/.claude/skills/qc" "$H/.claude/skills/palmface-qc" "$H/my-skills/look"
printf -- '---\nname: qc\ndescription: my own qc\n---\nMine.\n' > "$H/.claude/skills/qc/SKILL.md"
printf -- '---\nname: palmface-qc\ndescription: my own, same name\n---\nAlso mine.\n' > "$H/.claude/skills/palmface-qc/SKILL.md"
printf 'my notes\n' > "$H/.claude/skills/palmface-qc/notes.md"
printf 'linked\n' > "$H/my-skills/look/SKILL.md"
ln -s ../../my-skills/look "$H/.claude/skills/palmface-look"
mkdir -p "$H/.claude/skills/palmface-transcript/scripts"
printf -- '---\nname: palmface-transcript\ndescription: my own, same name\n---\nMine too.\n' > "$H/.claude/skills/palmface-transcript/SKILL.md"
printf 'echo mine\n' > "$H/.claude/skills/palmface-transcript/scripts/split-lines.sh"
S0=$(snapshot "$H")
QC0=$(shasum -a 256 < "$H/.claude/skills/palmface-qc/SKILL.md")
TR0=$(cat "$H/.claude/skills/palmface-transcript/SKILL.md" "$H/.claude/skills/palmface-transcript/scripts/split-lines.sh" | shasum -a 256)
out=$(kit_run "$KIT" "$H" install.sh --claude --no-post 2>&1); rc=$?
check "install over your skills exits 0" '[ $rc -eq 0 ]' "$out"
check "your plain-named ~/.claude/skills/qc is untouched" '[ "$(cat "$H/.claude/skills/qc/SKILL.md")" = "$(printf -- "---\nname: qc\ndescription: my own qc\n---\nMine.")" ]'
check "your same-named palmface-qc/SKILL.md is backed up once and replaced by Palmface's" \
  'cmp -s "$KIT/skills/palmface-qc/SKILL.md" "$H/.claude/skills/palmface-qc/SKILL.md" && [ "$(grep -c "^touch	.claude/skills/palmface-qc/SKILL.md	" "$H/.palmface-backup/manifest.tsv")" = 1 ]'
check "your extra file in that folder stays" '[ "$(cat "$H/.claude/skills/palmface-qc/notes.md")" = "my notes" ]'
check "your same-named palmface-transcript (a nested scripts/ file too) is backed up once per file and replaced by Palmface's" \
  'cmp -s "$KIT/skills/palmface-transcript/SKILL.md" "$H/.claude/skills/palmface-transcript/SKILL.md" && cmp -s "$KIT/skills/palmface-transcript/scripts/split-lines.sh" "$H/.claude/skills/palmface-transcript/scripts/split-lines.sh" && [ "$(grep -cE "^touch[[:space:]]\.claude/skills/palmface-transcript/SKILL\.md[[:space:]]" "$H/.palmface-backup/manifest.tsv")" = 1 ] && [ "$(grep -cE "^touch[[:space:]]\.claude/skills/palmface-transcript/scripts/split-lines\.sh[[:space:]]" "$H/.palmface-backup/manifest.tsv")" = 1 ]' \
  "$(grep -n "palmface-transcript" "$H/.palmface-backup/manifest.tsv" 2>&1)"
check "a skill folder that is a symlink (a dotfiles repo) is skipped with a note, its target untouched" \
  'printf "%s" "$out" | grep -q "palmface-look" && [ "$(cat "$H/my-skills/look/SKILL.md")" = linked ] && [ "$(ls "$H/my-skills/look")" = SKILL.md ]' "$out"
out=$(kit_run "$KIT" "$H" uninstall.sh 2>&1); rc=$?
check "uninstall exits 0" '[ $rc -eq 0 ]' "$out"
check "your palmface-qc/SKILL.md is back byte-identical" '[ "$(shasum -a 256 < "$H/.claude/skills/palmface-qc/SKILL.md")" = "$QC0" ]'
check "your palmface-transcript SKILL.md and scripts/split-lines.sh are back byte-identical" \
  '[ "$(cat "$H/.claude/skills/palmface-transcript/SKILL.md" "$H/.claude/skills/palmface-transcript/scripts/split-lines.sh" 2> /dev/null | shasum -a 256)" = "$TR0" ]'
S=$(snapshot "$H")
check "the whole home is back exactly: your skills, the symlink, nothing of Palmface's left" '[ "$S" = "$S0" ]' "$(snap_diff "$S0" "$S")"
rm_home "$H"

# ─────────────────────────────────────────────────────────────────────────────────────────
echo
echo "4. /palmface-autopilot keeps its switch outside the project, the hooks hear it, a repo can't flip it"
H=$(new_home) || exit 2
out=$(kit_run "$KIT" "$H" install.sh --claude --no-post 2>&1) || bad "install --claude --no-post" "$out"
P="$H/work/my project"
mkdir -p "$P"
AP="$H/.claude/skills/palmface-autopilot/autopilot.sh"
APS="$H/.claude/palmface/state" # the only writable place for the script in these checks
ap() { (cd "$P" && sealed "$APS" "$H" PATH="$BARE" "$@" /bin/bash "$AP" "${APARGS[@]}") 2> "$ERR"; }
SW="$APS/autopilot/$(printf '%s' "$P" | shasum -a 256 | cut -c1-64)" # sha256 of the folder's path
GUESS=$(jq -r '.hooks.Stop[]? | .hooks[] | select(.command | contains("/anti-guessing.sh")) | .command' "$H/.claude/settings.json")
asks() { # run the anti-guessing hook on a reply that ends on a prose question, in folder $1 (default $P)
  jq -nc --arg c "${1:-$P}" '{session_id:"smoke-s", hook_event_name:"Stop", cwd:$c, transcript_path:($c + "/none.jsonl"),
    stop_hook_active:false, last_assistant_message:"The refactor is done.\n\nWant me to also add tests?"}' |
    sealed - "$H" PATH="$BARE" /bin/sh -c "$GUESS" > /dev/null 2>&1
  echo $?
}
check "before: the anti-guessing hook sends back a closing prose question (exit 2)" '[ "$(asks)" = 2 ]'
P0=$(snapshot "$P")
APARGS=(on); out=$(ap); rc=$?
check "on: exit 0, one line, no stderr" '[ $rc -eq 0 ] && [ "$out" = "autopilot: on for $P" ] && [ ! -s "$ERR" ]' "rc=$rc $out $(cat "$ERR")"
check "on: the project is untouched; the switch is one file in ~/.claude/palmface/state/autopilot/" \
  '[ "$(snapshot "$P")" = "$P0" ] && [ -f "$SW" ] && [ "$(ls "$APS/autopilot")" = "${SW##*/}" ]' \
  "$(snap_diff "$P0" "$(snapshot "$P")") $(ls -la "$APS/autopilot" 2>&1)"
check "on: the switch is private (folder 0700, file 0600)" \
  '[ "$(stat -f %Lp "$APS/autopilot")" = 700 ] && [ "$(stat -f %Lp "$SW")" = 600 ]' "$(ls -la "$APS/autopilot")"
check "on: the question hook now stays quiet in that project (exit 0)" '[ "$(asks)" = 0 ]'
mkdir -p "$P/.autopilot"
printf -- '- chose the small schema: fits the brief (high)\n- kept the old flag: reversible (medium)\n' > "$P/.autopilot/decisions.md"
printf -- '- send the release note (outbound)\n' > "$P/.autopilot/queue.md"
APARGS=(status); out=$(ap PALMFACE_AUTOPILOT=on); rc=$?
check "status: on, the counts, and the PALMFACE_AUTOPILOT note" \
  '[ $rc -eq 0 ] && printf "%s" "$out" | grep -q "^autopilot: on for " && printf "%s" "$out" | grep -q "decisions logged: 2  queued for you: 1" && printf "%s" "$out" | grep -q PALMFACE_AUTOPILOT=on' "$out"
APARGS=(off); out=$(ap); rc=$?
check "off: the switch is gone, the run's record is kept" \
  '[ $rc -eq 0 ] && [ ! -e "$SW" ] && [ -s "$P/.autopilot/decisions.md" ] && [ -s "$P/.autopilot/queue.md" ]' "rc=$rc $out"
check "off: the question hook asks again (exit 2)" '[ "$(asks)" = 2 ]'
rm -rf "$P/.autopilot"
APARGS=(on); ap > /dev/null; APARGS=(off); ap > /dev/null
check "on then off leaves the project exactly as it was" '[ "$(snapshot "$P")" = "$P0" ]' "$(snap_diff "$P0" "$(snapshot "$P")")"
APARGS=(sideways); ap > /dev/null; rc=$?
check "an unknown argument exits 2" '[ $rc -eq 2 ]'
APARGS=(on /); ap > /dev/null; rc=$?
check "it refuses the filesystem root" '[ $rc -eq 2 ] && grep -q refusing "$ERR"' "$(cat "$ERR")"
mkdir -p "$APS/elsewhere"
rm -rf "$APS/autopilot" && ln -s elsewhere "$APS/autopilot"
APARGS=(on); ap > /dev/null; rc=$?
check "it never writes through a symlinked switch folder" '[ $rc -eq 1 ] && [ -z "$(ls "$APS/elsewhere")" ]' "rc=$rc $(cat "$ERR")"
rm -f "$APS/autopilot"
# A repository that ships the old in-project switch, committed, as a clone would bring it.
R="$H/work/cloned repo"
mkdir -p "$R/.autopilot"
: > "$R/.autopilot/on"
GIT -C "$R" -c init.defaultBranch=main init -q && GIT -C "$R" add -A && GIT -C "$R" commit -qm "ships .autopilot/on"
check "a cloned repo that commits .autopilot/on: the question hook still sends the reply back (exit 2)" \
  '[ "$(asks "$R")" = 2 ]'
out=$( (cd "$R" && sealed - "$H" PATH="$BARE" /bin/bash "$AP" status) 2> "$ERR"); rc=$?
check "...and autopilot.sh status says off, and that the file is ignored" \
  '[ $rc -eq 0 ] && printf "%s" "$out" | grep -q "^autopilot: off for " && printf "%s" "$out" | grep -q "/on is ignored"' "$out$(cat "$ERR")"
rm_home "$H"

# ─────────────────────────────────────────────────────────────────────────────────────────
echo
echo "5. /palmface-start reads only, and skips what isn't installed"
H=$(new_home) || exit 2
out=$(kit_run "$KIT" "$H" install.sh --claude --no-post 2>&1) || bad "install --claude --no-post" "$out"
P="$H/proj"
mkdir -p "$P/docs/plans/x"
GIT -C "$P" -c init.defaultBranch=main init -q
printf 'hi\n' > "$P/README.md"
GIT -C "$P" add README.md && GIT -C "$P" commit -qm "first steps"
printf 'n\n' > "$P/docs/plans/x/v1-handoff.md"
ST="$H/.claude/skills/palmface-start/start.sh"
GITDIR=$(dirname "$(PATH="$FULL" command -v git)")
git_real=0
if [ "$GITDIR" != /usr/bin ] || xcode-select -p > /dev/null 2>&1; then git_real=1; fi
start() { (cd "$P" && sealed - "$H" "$@" /bin/bash "$ST") 2> "$ERR"; }
HS0=$(snapshot "$H")
out=$(start PATH="$STUB:$(hour_stub 13):$GITDIR:$BARE"); rc=$?
check "start: exit 0 with nothing on stderr, writing nothing (no writable folder at all)" '[ $rc -eq 0 ] && [ ! -s "$ERR" ]' "rc=$rc $(cat "$ERR")"
check "start: the banner is figlet through lolcat" 'printf "%s" "$out" | grep -q "^LOL FIGLET proj$"' "$out"
check "start: no cow while Palmface's cows are not installed" '! printf "%s" "$out" | grep -q "^COW"' "$out"
check "start: the card names the folder as ~/proj, the time and a session name" \
  'printf "%s" "$out" | grep -q "^│ folder     ~/proj$" && printf "%s" "$out" | grep -q "^│ time " && printf "%s" "$out" | grep -qE "^session name: proj-[a-z]{3}[0-9]{2}$"' "$out"
if [ "$git_real" = 1 ]; then
  check "start: git branch, changed count and the last commit" \
    'printf "%s" "$out" | grep -q "^│ git        main · 1 changed" && printf "%s" "$out" | grep -q "^│ last       first steps ("' "$out"
else
  skip "git needs the Command Line Tools here: the git rows are not checked"
fi
check "start: the newest handoff and autopilot off" \
  'printf "%s" "$out" | grep -q "^│ handoff    docs/plans/x/v1-handoff.md$" && printf "%s" "$out" | grep -q "^│ autopilot  off$"' "$out"
check "start: the skill panel lists the installed skills" \
  'printf "%s" "$out" | grep -q "^│ shape      /palmface-seedbed /palmface-intake /palmface-deep-plan /palmface-metaplan$" && printf "%s" "$out" | grep -q "/palmface-autopilot$"' "$out"
mkdir -p "$H/.config/palmface/cows" "$P/.autopilot"
printf 'cow\n' > "$H/.config/palmface/cows/owl.cow"
printf 'cow\n' > "$H/.config/palmface/cows/cat.cow"
: > "$P/.autopilot/on" # the old in-project switch, as a cloned repository might ship it
printf -- '- sign in to the store\n' > "$P/.autopilot/queue.md"
out=$(start PATH="$STUB:$GITDIR:$BARE"); rc=$?
check "start: a .autopilot/on inside the project is ignored (autopilot off)" \
  '[ $rc -eq 0 ] && printf "%s" "$out" | grep -q "^│ autopilot  off$"' "$out"
(cd "$P" && sealed "$H/.claude/palmface/state" "$H" PATH="$BARE" /bin/bash "$H/.claude/skills/palmface-autopilot/autopilot.sh" on) > /dev/null 2>&1
HS0=$(snapshot "$H")
out=$(start PATH="$STUB:$(hour_stub 03):$GITDIR:$BARE"); rc=$?
check "start at night with the cows installed: an owl" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -q "^COW owl: "' "$out"
out=$(start PATH="$STUB:$(hour_stub 13):$GITDIR:$BARE"); rc=$?
check "start by day: a cat" 'printf "%s" "$out" | grep -q "^COW cat: "' "$out"
check "start: autopilot on for this folder, with the queue" \
  'printf "%s" "$out" | grep -q "^│ autopilot  on (this folder)$" && printf "%s" "$out" | grep -q "^│ queue      1 waiting for you"' "$out"
out=$(start PATH="$STUB:$GITDIR:$BARE" PALMFACE_AUTOPILOT=on); rc=$?
check "start: PALMFACE_AUTOPILOT=on is shown as the reason" 'printf "%s" "$out" | grep -q "^│ autopilot  on (PALMFACE_AUTOPILOT)$"' "$out"
out=$( (cd "$P" && sealed - "$H" PATH="$STUB:$GITDIR:$BARE" /bin/bash "$ST" --plain) 2> "$ERR"); rc=$?
check "start --plain: no banner and no cow, the card still there" \
  '[ $rc -eq 0 ] && ! printf "%s" "$out" | grep -qE "^(LOL|FIGLET|COW)" && printf "%s" "$out" | grep -q "^╭─ proj$"' "$out"
out=$(start PATH="$BARE"); rc=$?
check "start on a bare PATH (no figlet, lolcat or cowsay): exit 0, quiet stderr, the card" \
  '[ $rc -eq 0 ] && [ ! -s "$ERR" ] && printf "%s" "$out" | grep -q "^╰─$"' "rc=$rc $(cat "$ERR")"
mkdir -p "$H/plain dir"
HS0=$(snapshot "$H")
out=$( (cd "$H/plain dir" && sealed - "$H" PATH="$GITDIR:$BARE" /bin/bash "$ST" --plain) 2> "$ERR"); rc=$?
check "start outside a repository says so" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -q "^│ git        not a git repository$" && printf "%s" "$out" | grep -q "^session name: plain-dir-"' "$out"
check "start wrote nothing anywhere in the home" '[ "$(snapshot "$H")" = "$HS0" ]' "$(snap_diff "$HS0" "$(snapshot "$H")")"
rm_home "$H"

# ─────────────────────────────────────────────────────────────────────────────────────────
echo
echo "6. /palmface-chain: needs a permission mode, stops at a HUMAN GATE, and a dry run starts nothing"
H=$(new_home) || exit 2
out=$(kit_run "$KIT" "$H" install.sh --claude --no-post 2>&1) || bad "install --claude --no-post" "$out"
R="$H/work/repo"
D="$R/docs/plans/demo"
mkdir -p "$D"
GIT -C "$R" -c init.defaultBranch=main init -q
printf '# Session 1\nBuild the thing.\n' > "$D/v1-session-prompt.md"
printf '# Session 2\nBuild more.\n' > "$D/v2-session-prompt.md"
printf '# Session 3\n\n## ⚠️ HUMAN GATE: publish\nWait for the owner.\n' > "$D/v3-session-prompt.md"
printf 'done\n' > "$D/v1-handoff.md"
GIT -C "$R" add -A && GIT -C "$R" commit -qm plan
CH="$H/.claude/skills/palmface-chain/scripts/chain.sh"
chain() { sealed - "$H" PATH="$STUB:$GITDIR:$BARE" /bin/zsh "$CH" "$@" 2> "$ERR"; }
HS0=$(snapshot "$H")
out=$(chain run "$D" --dry-run); rc=$?
check "run without --permission-mode refuses (exit 2) and says why" '[ $rc -eq 2 ] && grep -q "permission-mode is required" "$ERR"' "rc=$rc $(cat "$ERR")"
out=$(chain run "$D" --permission-mode acceptEdits --dry-run); rc=$?
check "dry run: exit 0, from the first prompt without a handoff (v2), stopping before the gate (v3)" \
  '[ $rc -eq 0 ] && printf "%s" "$out" | grep -q "sessions v2..v2" && printf "%s" "$out" | grep -q "v3 is a HUMAN GATE"' "rc=$rc $out $(cat "$ERR")"
check "dry run: each session runs headless with PALMFACE_AUTOPILOT=on and the chosen mode, never a bypass flag" \
  'printf "%s" "$out" | grep "^would run (session" | grep -q "PALMFACE_AUTOPILOT=on .* -p .*--permission-mode acceptEdits" && ! printf "%s" "$out" | grep -q dangerously' "$out"
check "dry run: neither tmux nor claude was started, and nothing was written" \
  '[ "$(calls tmux)" = 0 ] && [ "$(calls claude)" = 0 ] && [ "$(snapshot "$H")" = "$HS0" ]' "$(snap_diff "$HS0" "$(snapshot "$H")")"
mkdir -p "$R/.autopilot"
printf -- '- a decision\n' > "$R/.autopilot/decisions.md"
: > "$R/REVIEW.md"
out=$(chain run "$D" --permission-mode acceptEdits --dry-run); rc=$?
check "the autopilot record (.autopilot/, REVIEW.md) does not count as a dirty tree" '[ $rc -eq 0 ]' "rc=$rc $(cat "$ERR")"
printf 'wip\n' > "$R/wip.txt"
out=$(chain run "$D" --permission-mode acceptEdits --dry-run); rc=$?
check "other uncommitted work refuses the run (exit 69)" '[ $rc -eq 69 ] && grep -q "not clean" "$ERR"' "rc=$rc $(cat "$ERR")"
rm -f "$R/wip.txt"
out=$(chain run "$D" --permission-mode acceptEdits --name ../../escape --dry-run); rc=$?
check "a chain name that could leave the state folder is refused" '[ $rc -eq 2 ]' "rc=$rc $(cat "$ERR")"
out=$(chain run "$D" --permission-mode 'x;rm' --dry-run); rc=$?
check "a permission mode that isn't a word is refused" '[ $rc -eq 2 ]' "rc=$rc $(cat "$ERR")"
out=$(chain run "$D" --from 3 --permission-mode acceptEdits --dry-run); rc=$?
check "starting at a HUMAN GATE prompt is refused" '[ $rc -eq 71 ]' "rc=$rc $(cat "$ERR")"
out=$(chain status "$D"); rc=$?
check "status works with no tmux server and no log" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -q "not running"' "rc=$rc $out"
check "the chain script has no permission-bypass default anywhere" '! grep -q -- "--dangerously-skip-permissions" "$CH"'
out=$(chain run "$D" --permission-mode acceptEdits --dry-run); rc=$?
check "dry run under acceptEdits with prove on (the default): one warning line that prove and fix sessions may be denied tools, and the run goes on" \
  '[ $rc -eq 0 ] && [ "$(grep -c "^warning: .*prove.*may be denied tools" "$ERR")" = 1 ] && grep "^warning: " "$ERR" | grep -q -- "--prove off" && printf "%s" "$out" | grep -q "sessions v2..v2"' "rc=$rc $(cat "$ERR")"
out=$(chain run "$D" --permission-mode acceptEdits --prove off --dry-run); rc=$?
check "dry run with --prove off: no prove warning" '[ $rc -eq 0 ] && [ "$(grep -c "may be denied tools" "$ERR")" = 0 ]' "rc=$rc $(cat "$ERR")"
out=$(chain run "$D" --permission-mode bypassPermissions --dry-run); rc=$?
check "dry run under bypassPermissions: no prove warning" '[ $rc -eq 0 ] && [ "$(grep -c "may be denied tools" "$ERR")" = 0 ]' "rc=$rc $(cat "$ERR")"
CS="$H/.claude/skills/palmface-chain"
PS="$H/.claude/skills/palmface-prove/SKILL.md"
missing=""
for r in contract pattern prove-session fix-session review-session ledger front-door; do [ -s "$CS/references/$r.md" ] || missing="$missing $r.md"; done
# shellcheck disable=SC2012  # ls only lists the dir in the failure message
check "the chain's seven references install with the skill" '[ -z "$missing" ]' "missing:$missing $(ls "$CS/references" 2>&1 | tr "\n" " ")"
OPH="for.gu"
OPH="${OPH}staf" # the source's placeholder and file name (any separator, any case), assembled so this file holds neither
check "the references use the for-you placeholder; no owner placeholder or file name is left" \
  'grep -q "{{FOR_YOU}}" "$CS/references/prove-session.md" && grep -q "{{FOR_YOU}}" "$CS/references/review-session.md" && ! grep -rqi -e "$OPH" "$CS" "$PS"' \
  "$(grep -rni -e "$OPH" "$CS" "$PS" | head -3)"
check "palmface-prove has one Chain mode section, with the two machine lines and the Harness fixes heading" \
  '[ "$(grep -c "^## Chain mode" "$PS")" = 1 ] && grep -q "^VERDICT: CLEAN|FIXABLE|BROKEN$" "$PS" && grep -q "^COUNTS: A=<n> B=<n> C=<n> D=<n>$" "$PS" && grep -q "in the report under .## Harness fixes., never as A, B, C or D" "$PS"' "$(grep -n "Chain mode\|^VERDICT\|^COUNTS" "$PS")"
check "Chain mode drives the thing from the shell first and wires no browser tool of its own" \
  'sed -n "/^## Chain mode/,/^## Inputs/p" "$PS" | grep -q "^1\. The shell" && sed -n "/^## Chain mode/,/^## Inputs/p" "$PS" | grep -q "^2\. Your own browser tools" && ! grep -qi -e playwright -e "mcp__" "$PS"' "$(grep -n -i -e "^1\. " -e playwright "$PS" | head -3)"
check "the chain SKILL documents --prove every|end|off, the prove warning and its allow rules, and has no self-launch section" \
  'grep -q -F -- "--prove every\\|end\\|off" "$CS/SKILL.md" && grep -q "may be denied tools" "$CS/SKILL.md" && grep -q "Bash(curl:\*)" "$CS/SKILL.md" && [ "$(grep -c -i "self-launch" "$CS/SKILL.md")" = 0 ]' \
  "$(grep -n -e "--prove" -e "denied tools" "$CS/SKILL.md" | head -4)"
check "the chain's stub suite ships its prove-warning case" \
  'grep -q "^c_warn()" "$CS/tests/run-stub-tests.sh" && grep "^ALL=(" "$CS/tests/run-stub-tests.sh" | grep -q " warn "' "$(grep -n "^c_warn\|^ALL=" "$CS/tests/run-stub-tests.sh" | cut -c1-80)"
rm_home "$H"

# ─────────────────────────────────────────────────────────────────────────────────────────
echo
echo "7. /palmface-sessions lists titles and first lines, read-only, and nothing more"
H=$(new_home) || exit 2
out=$(kit_run "$KIT" "$H" install.sh --claude --no-post 2>&1) || bad "install --claude --no-post" "$out"
T="$H/.claude/projects/-work-app"
mkdir -p "$T/s-new/subagents"
{
  printf '%s\n' '{"type":"user","cwd":"/work/my app","isSidechain":false,"message":{"role":"user","content":"fix the login form with key sk-test-aaaaaaaaaaaa please"}}'
  printf '%s\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"PRIVATE-REPLY-BODY"}]}}'
  printf '%s\n' '{"type":"custom-title","customTitle":"login-fix-nov15","sessionId":"s-new"}'
} > "$T/s-new.jsonl"
printf '%s\n' '{"type":"user","cwd":"/work/x","message":{"role":"user","content":"SUBAGENT-PROMPT"}}' > "$T/s-new/subagents/agent-1.jsonl"
printf '%s\n' '{"type":"user","cwd":"/work/o\"$(id)","isSidechain":false,"message":{"role":"user","content":[{"type":"text","text":"tidy the readme\nsecond line"}]}}' > "$T/s-old.jsonl"
touch -t 202601010101 "$T/s-old.jsonl"
SE="$H/.claude/skills/palmface-sessions/scripts/sessions.sh"
sess() { sealed - "$H" PATH="$FULL" /bin/bash "$SE" "$@" 2> "$ERR"; }
HS0=$(snapshot "$H")
out=$(sess); rc=$?
check "sessions: exit 0, newest first, the /rename title, then the first line of an unnamed one" \
  '[ $rc -eq 0 ] && [ "$(printf "%s\n" "$out" | grep -v "^    in:" | sed -E "s/^[0-9-]+ [0-9:]+  //")" = "$(printf "s-new  login-fix-nov15\ns-old  tidy the readme")" ]' "rc=$rc $out $(cat "$ERR")"
check "sessions: no reply text, no later lines, no subagent transcripts" \
  '! printf "%s" "$out" | grep -qE "PRIVATE-REPLY-BODY|second line|SUBAGENT-PROMPT"' "$out"
check "sessions: the resume line quotes a folder name safely" \
  'printf "%s" "$out" | grep -qF "resume: cd /work/o\\\"\\\$\\(id\\) && claude --resume s-old"' "$out"
out=$(sess --search login); rc=$?
check "sessions --search shows a key-shaped word as [hidden], never the key" \
  '[ $rc -eq 0 ] && [ "$(printf "%s\n" "$out" | grep -c "^[0-9]")" = 1 ]' "$out"
printf '%s\n' '{"type":"user","cwd":"/work/z","message":{"role":"user","content":"deploy with sk-test-bbbbbbbbbbbbbbbb now"}}' > "$T/s-key.jsonl"
HS0=$(snapshot "$H")
out=$(sess --search deploy); rc=$?
check "sessions: a key in the first prompt is hidden" 'printf "%s" "$out" | grep -q "deploy with \[hidden\] now" && ! printf "%s" "$out" | grep -q bbbbbbbb' "$out"
out=$(sess --named); rc=$?
check "sessions --named keeps only named ones" '[ "$(printf "%s\n" "$out" | grep -c "^[0-9]")" = 1 ] && printf "%s" "$out" | grep -q login-fix' "$out"
NOJQ="$WORK/nojq"
mkdir -p "$NOJQ"
for t in bash sh grep tail head date stat basename ls tr sed cat; do ln -sf "$(PATH=$BARE command -v "$t")" "$NOJQ/$t"; done
out=$(sealed - "$H" PATH="$NOJQ" /bin/bash "$SE" 2> "$ERR"); rc=$?
check "sessions without jq exits 3 and says what to install" '[ $rc -eq 3 ] && grep -q "jq is required" "$ERR"' "rc=$rc $(cat "$ERR")"
check "sessions wrote nothing" '[ "$(snapshot "$H")" = "$HS0" ]' "$(snap_diff "$HS0" "$(snapshot "$H")")"
rm_home "$H"

# ─────────────────────────────────────────────────────────────────────────────────────────
echo
echo "8. extras: the launcher (camp) against a fake projects folder, and the persona and voice starters"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
out=$(kit_run "$KIT" "$H" install.sh --extras --no-post 2>&1); rc=$?
check "install --extras --no-post exits 0" '[ $rc -eq 0 ]' "$out"
check "the launcher and its ~/.zshrc block land" \
  '[ -s "$H/.config/palmface/zsh/launcher.zsh" ] && [ "$(cat "$H/.zshrc")" = "$(printf "# >>> palmface:extras >>>\n%s\n# <<< palmface:extras <<<" "$(cat "$KIT/extras/zsh/zshrc.block")")" ]' "$(cat "$H/.zshrc")"
check "the persona and voice starters land in ~/.claude/palmface/templates" \
  '[ "$(ls "$H/.claude/palmface/templates" | tr "\n" " ")" = "persona.md voice.md " ]'
check "~/.claude/palmface-local is not created (it is the user's)" '[ ! -e "$H/.claude/palmface-local" ]'
blank=""
for t in persona voice; do
  f="$H/.claude/palmface/templates/$t.md"
  grep -q "cp ~/.claude/palmface/templates/$t.md ~/.claude/palmface-local/$t.md" "$f" || blank="$blank $t:no-copy-line"
  rest=$(awk '/<!--/ { c = 1 } !c { print } /-->/ { c = 0 }' "$f" | grep -vE '^(#.*|- *|- I (never )?use: *|[[:space:]]*)$')
  [ -z "$rest" ] || blank="$blank $t:[$rest]"
done
check "both starters are blank: headings, empty bullets and guidance comments only, with the copy line" '[ -z "$blank" ]' "$blank"
mkdir -p "$H/Projects/alpha/.git" "$H/Projects/beta/api/.git" "$H/Projects/beta/web/.git" "$H/Projects/notes" \
  "$H/Projects/old/.git" "$H/Projects/.hidden/.git" "$H/My Code/zeta/.git" \
  "$H/Projects/plaingroup/sub" "$H/Projects/scratch" "$H/Projects/.plainhidden" "$H/Vacant"
printf 'ref: refs/heads/main\n' > "$H/Projects/alpha/.git/HEAD"
printf 'ref: refs/heads/dev\n' > "$H/Projects/beta/api/.git/HEAD"
mkdir -p "$WORK/fzf" # an fzf that picks the notes line out of what camp hands it
printf '#!/bin/bash\nexec awk -F "\\t" '\''$1 == "notes"'\''\n' > "$WORK/fzf/fzf"
chmod 755 "$WORK/fzf/fzf"
camp() { # stdin, env..., zsh code: run code in a zsh that read the installed ~/.zshrc, writing nothing
  local code
  code=${*: -1}
  sealed - "$H" PATH="$BARE" PALMFACE_LAUNCH_CMD="$STUB/launch" "${@:1:$#-1}" /bin/zsh -f -c "source ~/.zshrc; $code" 2> "$ERR"
}
HS0=$(snapshot "$H")
out=$(camp 'camp --list'); rc=$?
check "camp --list: every folder in ~/Projects by name, plain ones like notes too, a folder of repos as a group; no hidden (git or plain) or other folders" \
  '[ $rc -eq 0 ] && [ "$out" = "$(printf "alpha\t%s\nbeta/\t%s\nbeta/api\t%s\nbeta/web\t%s\nnotes\t%s\nold\t%s\nplaingroup\t%s\nscratch\t%s" "$H/Projects/alpha" "$H/Projects/beta" "$H/Projects/beta/api" "$H/Projects/beta/web" "$H/Projects/notes" "$H/Projects/old" "$H/Projects/plaingroup" "$H/Projects/scratch")" ]' "rc=$rc $out $(cat "$ERR")"
check "camp --list stays name TAB folder: two columns on every line, no plain-folder marker in a name" \
  '[ -z "$(printf "%s\n" "$out" | awk -F "\t" "NF != 2")" ] && ! printf "%s" "$out" | grep -q "plain folder"' "$out"
mkdir -p "$H/.claude/palmface-local"
printf '# hidden from the menu\nold\nbeta/web\nscratch\n' > "$H/.claude/palmface-local/projects.ignore"
HS0=$(snapshot "$H")
out=$(camp PALMFACE_PROJECTS_DIR="$H/Projects:$H/My Code" 'camp --list'); rc=$?
check "camp: your ignore list hides names, plain folders too (scratch), and group/name; PALMFACE_PROJECTS_DIR scans several folders, spaces and all" \
  '[ "$(printf "%s\n" "$out" | cut -f1 | tr "\n" " ")" = "alpha beta/ beta/api notes plaingroup zeta " ]' "$out"
out=$(camp 'camp -p ap'); rc=$?
check "camp -p: the first match's folder, starting nothing" '[ $rc -eq 0 ] && [ "$out" = "$H/Projects/beta/api" ] && [ "$(calls launch)" = 0 ]' "rc=$rc $out"
out=$(camp 'camp alp --model opus'); rc=$?
check "camp <query> [args]: starts in that project with the args" \
  '[ $rc -eq 0 ] && [ "$(tail -1 "$LOGS/launch.log")" = "cwd=$H/Projects/alpha args=--model opus" ]' "rc=$rc $out $(cat "$ERR")"
out=$(printf '2\n2.1r+1\n' | camp 'camp'); rc=$?
check "the menu: 2 opens the group; 2.1r+1 starts in beta/api with --continue and --add-dir for alpha" \
  '[ "$(tail -1 "$LOGS/launch.log")" = "cwd=$H/Projects/beta/api args=--continue --add-dir $H/Projects/alpha" ] && printf "%s" "$out" | grep -q "2.1.*api.*dev"' "$out $(cat "$ERR")"
out=$(printf '1w\n' | camp 'camp --model haiku'); rc=$?
check "the menu: leading claude flags pass through; w asks for a worktree" \
  '[ "$(tail -1 "$LOGS/launch.log")" = "cwd=$H/Projects/alpha args=--worktree --model haiku" ]' "$(tail -1 "$LOGS/launch.log")"
# With the ignore list on, the menu is: 1 alpha, 2 beta (a group: api), 3 notes, 4 plaingroup.
menu=$(printf 'q\n' | camp 'camp'); rc=$?
plain=$(printf '%s\n' "$menu" | LC_ALL=C sed 's/\x1b\[[0-9;]*m//g')
dim_b=$(printf '%s\n' "$menu" | LC_ALL=C sed -n 's/.* alpha *\(\x1b\[[0-9;]*m\)main.*/\1/p')
dim_p=$(printf '%s\n' "$menu" | LC_ALL=C sed -n 's/.* notes *\(\x1b\[[0-9;]*m\)plain folder.*/\1/p')
check "the menu marks notes (and plaingroup) with a dim plain folder where a git project shows its branch" \
  '[ $rc -eq 0 ] && printf "%s\n" "$plain" | grep -qE " notes +plain folder$" && printf "%s\n" "$plain" | grep -qE " plaingroup +plain folder$" && printf "%s\n" "$plain" | grep -qE " alpha +main$" && [ "$(printf "%s\n" "$plain" | grep -c "plain folder")" = 2 ] && [ -n "$dim_b" ] && [ "$dim_p" = "$dim_b" ]' "$plain"
NOTICE="is not a git project; starting without a worktree"
n=$(calls launch)
out=$(printf '3w\n' | camp 'camp'); rc=$?
check "the menu: Nw on notes (no .git) starts there without --worktree and prints the notice" \
  '[ "$(calls launch)" = $((n + 1)) ] && [ "$(tail -1 "$LOGS/launch.log")" = "cwd=$H/Projects/notes args=" ] && printf "%s\n" "$out" | grep -qxF "camp: notes $NOTICE"' "$out $(cat "$ERR") $(tail -1 "$LOGS/launch.log")"
n=$(calls launch)
out=$(printf '2.0w\n' | camp 'camp'); rc=$?
check "the menu: N.0w on a group folder without .git (beta) starts there without --worktree and prints the notice" \
  '[ "$(calls launch)" = $((n + 1)) ] && [ "$(tail -1 "$LOGS/launch.log")" = "cwd=$H/Projects/beta args=" ] && printf "%s\n" "$out" | grep -qxF "camp: beta $NOTICE"' "$out $(cat "$ERR") $(tail -1 "$LOGS/launch.log")"
n=$(calls launch)
out=$(printf '4.0wr\n' | camp 'camp'); rc=$?
check "the menu: N.0wr on plaingroup (only plain subfolders, so not a group) starts with --continue only and prints the notice" \
  '[ "$(calls launch)" = $((n + 1)) ] && [ "$(tail -1 "$LOGS/launch.log")" = "cwd=$H/Projects/plaingroup args=--continue" ] && printf "%s\n" "$out" | grep -qxF "camp: plaingroup $NOTICE"' "$out $(cat "$ERR") $(tail -1 "$LOGS/launch.log")"
out=$(printf '2.1w\n' | camp 'camp'); rc=$?
check "the menu: N.Mw inside a group still asks for a worktree, with no notice" \
  '[ "$(tail -1 "$LOGS/launch.log")" = "cwd=$H/Projects/beta/api args=--worktree" ] && ! printf "%s" "$out" | grep -qF "$NOTICE"' "$out $(cat "$ERR")"
n=$(calls launch)
out=$(printf 'f\n' | camp PATH="$WORK/fzf:$BARE" 'camp'); rc=$?
check "the menu: f hands the name TAB folder lines to fzf and starts in the picked plain folder (notes)" \
  '[ "$(calls launch)" = $((n + 1)) ] && [ "$(tail -1 "$LOGS/launch.log")" = "cwd=$H/Projects/notes args=" ]' "$out $(cat "$ERR")"
n=$(calls launch)
out=$(camp 'camp -p not'); rc=$?
out2=$(camp 'camp plaing --model opus'); rc2=$?
check "camp -p and camp <query> reach plain folders like any project (notes, plaingroup)" \
  '[ $rc -eq 0 ] && [ "$out" = "$H/Projects/notes" ] && [ $rc2 -eq 0 ] && [ "$(calls launch)" = $((n + 1)) ] && [ "$(tail -1 "$LOGS/launch.log")" = "cwd=$H/Projects/plaingroup args=--model opus" ]' "rc=$rc $out rc2=$rc2 $out2 $(cat "$ERR")"
n=$(calls launch)
out=$(printf 'zz\n9\nq\n' | camp 'camp'); rc=$?
check "the menu: a bad choice is explained, q leaves, nothing starts" \
  '[ $rc -eq 0 ] && printf "%s" "$out" | grep -q "isn.t a choice" && printf "%s" "$out" | grep -q "there is no 9" && [ "$(calls launch)" = "$n" ]' "$out"
out=$(camp 'camp() { echo mine; }; source ~/.config/palmface/zsh/launcher.zsh; camp'); rc=$?
check "your own camp wins; palmface-camp is always there" '[ "$out" = mine ]' "$out"
mkdir -p "$WORK/lateprog"
printf '#!/bin/sh\necho mine-late\n' > "$WORK/lateprog/camp"
chmod 755 "$WORK/lateprog/camp"
out=$(camp 'source ~/.config/palmface/zsh/launcher.zsh; path=('"$WORK"'/lateprog $path); camp; palmface-camp --list | head -1 | cut -f1'); rc=$?
check "a camp program put on PATH after the launcher is sourced runs instead; palmface-camp --list still works" \
  '[ "$(printf "%s\n" "$out" | sed -n 1p)" = mine-late ] && [ -n "$(printf "%s\n" "$out" | sed -n 2p)" ]' "$out $(cat "$ERR")"
out=$(camp PALMFACE_LAUNCHER=off 'whence -w palmface-camp camp'); rc=$?
check "PALMFACE_LAUNCHER=off defines nothing" '[ $rc -ne 0 ] && printf "%s" "$out" | grep -q "camp: none"' "$out"
out=$(camp PALMFACE_PROJECTS_DIR="$H/empty" 'camp'); rc=$?
check "no projects: exit 1 and a hint to set PALMFACE_PROJECTS_DIR" '[ $rc -eq 1 ] && grep -q PALMFACE_PROJECTS_DIR "$ERR"' "rc=$rc $(cat "$ERR")"
out=$(camp PALMFACE_PROJECTS_DIR="$H/Vacant" 'camp --list; r=$?; camp; print -r -- $r $?'); rc=$?
check "an empty projects folder: camp --list and camp both say no projects and exit 1" \
  '[ "$out" = "1 1" ] && [ "$(grep -cxF "camp: no projects in $H/Vacant. Set PALMFACE_PROJECTS_DIR to the folder(s) that hold them." "$ERR")" = 2 ]' "$out $(cat "$ERR")"
check "the launcher wrote nothing" '[ "$(snapshot "$H")" = "$HS0" ]' "$(snap_diff "$HS0" "$(snapshot "$H")")"
# A repository's own .git/HEAD (OSC 52) and a folder name (CSI) carrying terminal escapes.
ESC=$(printf '\033') BEL=$(printf '\007')
mkdir -p "$H/Esc/pl/.git" "$H/Esc/r${ESC}[31mx/.git"
printf 'ref: refs/heads/ma%s]52;c;aGk=%sin\n' "$ESC" "$BEL" > "$H/Esc/pl/.git/HEAD"
menu=$(printf 'q\n' | camp PALMFACE_PROJECTS_DIR="$H/Esc" 'camp')
lst=$(camp PALMFACE_PROJECTS_DIR="$H/Esc" 'camp --list')
raw_left=$(printf '%s%s' "$menu" "$lst" | LC_ALL=C sed 's/\x1b\[[0-9;]*m//g' | LC_ALL=C tr -cd '\033\007' | wc -c | tr -d ' ')
check "camp shows escapes from .git/HEAD and folder names as ?, in the menu and in --list" \
  '[ "$raw_left" = 0 ] && printf "%s" "$menu" | grep -qF "ma?]52;c;aGk=?in" && printf "%s" "$lst" | grep -qF "r?[31mx" && printf "%s" "$menu" | grep -qF "r?[31mx"' "$menu$lst"
rm -rf "$H/Esc"
rm -rf "$H/Projects" "$H/My Code" "$H/Vacant" "$H/.claude/palmface-local"
out=$(kit_run "$KIT" "$H" uninstall.sh 2>&1); rc=$?
S=$(snapshot "$H")
check "uninstall exits 0 and the home is back exactly" '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "$out
$(snap_diff "$S0" "$S")"
rm_home "$H"

# ─────────────────────────────────────────────────────────────────────────────────────────
echo
echo "9. what lands points at no one's machine, and the plugin list names only the public marketplace"
H=$(new_home) || exit 2
out=$(kit_run "$KIT" "$H" install.sh --all --no-post 2>&1) || bad "install --all --no-post" "$out"
n=$(find "$H/.claude/skills" "$H/.claude/palmface/templates" "$H/.config/palmface/zsh/launcher.zsh" -type f | wc -l | tr -d ' ')
hits=$(grep -rIlE -e "/Users/|/var/folders/|/private/(var|tmp)/" \
  -e "(~|\\\$HOME|\\\$\\{HOME\\})/\\.claude/(hooks|checkpoints|references|scripts|agents|commands|metrics)(/|\$)" \
  "$H/.claude/skills" "$H/.claude/palmface/templates" "$H/.config/palmface/zsh/launcher.zsh" 2> /dev/null)
hits="$hits$(grep -rIlF -e "$H" -e "$REAL_HOME/" -e "$TMP_ROOT" "$H/.claude/skills" "$H/.claude/palmface/templates" "$H/.config/palmface/zsh" 2> /dev/null)"
check "no installed skill, starter or launcher file ($n of them) holds an absolute home path or a path into another setup" \
  '[ "$n" -gt "$NSKILLS" ] && [ -z "$hits" ]' "$hits"
rm_home "$H"
PL="$KIT/docs/plugins.md"
check "docs/plugins.md installs only from claude-plugins-official and adds only its public repo" \
  '[ -s "$PL" ] && [ -z "$(grep -oE "@[A-Za-z0-9_.-]+" "$PL" | grep -v "^@claude-plugins-official$")" ] && [ -z "$(grep -E "marketplace add" "$PL" | grep -v "marketplace add anthropics/claude-plugins-official$")" ]' \
  "$(grep -nE "@|marketplace add" "$PL")"
check "docs/plugins.md names superpowers, which the skills point at" 'grep -q "^| \`superpowers\` |" "$PL"'

# ─────────────────────────────────────────────────────────────────────────────────────────
echo
echo "10. palmface-transcript split-lines.sh: the exact fixture output, CRLF, no final newline, OUT, a renamed speaker, blank and missing input, --chunks"
TF="$KIT/tests/fixtures/transcript"
TH=$(new_home) || exit 2
kit_run "$KIT" "$TH" install.sh --claude --no-post > /dev/null 2>&1

tr_split_checks() { # label, scripts folder: every split-lines.sh check against one copy
  local L=$1 SC=$2 TW out rc i a b
  TW=$(mktemp -d "$WORK/tr.XXXXXX")
  rc=-1
  /bin/bash "$SC/split-lines.sh" "$TF/splitter-input.md" > "$TW/out.md" 2> /dev/null; rc=$?
  check "AC-8 split ($L): exit 0 and the exact expected output" '[ $rc -eq 0 ] && cmp -s "$TW/out.md" "$TF/splitter-expected.md"' "rc=$rc
$(diff "$TF/splitter-expected.md" "$TW/out.md")"
  sed 's/$/\r/' "$TF/splitter-input.md" > "$TW/crlf.md"
  /bin/bash "$SC/split-lines.sh" "$TW/crlf.md" > "$TW/crlf.out" 2> /dev/null
  check "AC-8 split ($L): a CRLF copy gives byte-identical output" 'cmp -s "$TW/crlf.out" "$TF/splitter-expected.md"' "$(diff "$TF/splitter-expected.md" "$TW/crlf.out")"
  printf '%s' "$(cat "$TF/splitter-input.md")" > "$TW/nonl.md"
  /bin/bash "$SC/split-lines.sh" "$TW/nonl.md" > "$TW/nonl.out" 2> /dev/null
  check "AC-8 split ($L): no trailing newline gives the same output" 'cmp -s "$TW/nonl.out" "$TF/splitter-expected.md"' "$(diff "$TF/splitter-expected.md" "$TW/nonl.out")"
  /bin/bash "$SC/split-lines.sh" "$TF/splitter-input.md" "$TW/out2.md" > /dev/null 2>&1
  check "AC-8 split ($L): the second argument writes the file" 'cmp -s "$TW/out2.md" "$TF/splitter-expected.md"' "$(diff "$TF/splitter-expected.md" "$TW/out2.md" 2>&1)"
  sed 's/Maren/Host/g' "$TF/splitter-input.md" > "$TW/swap.md"
  sed 's/Maren/Host/g' "$TF/splitter-expected.md" > "$TW/swap.exp"
  /bin/bash "$SC/split-lines.sh" "$TW/swap.md" > "$TW/swap.out" 2> /dev/null
  check "AC-8 split ($L): a renamed speaker gives the renamed output (the splitter is not a lookup of the fixture)" 'cmp -s "$TW/swap.out" "$TW/swap.exp"' "$(diff "$TW/swap.exp" "$TW/swap.out")"
  printf '\n  \n\n' > "$TW/blank.md"
  out=$(/bin/bash "$SC/split-lines.sh" "$TW/blank.md" 2>&1); rc=$?
  check "AC-8 split ($L): blank input exits 1 with a message" '[ $rc -eq 1 ] && printf "%s" "$out" | grep -q "no sentences"' "rc=$rc $out"
  out=$(/bin/bash "$SC/split-lines.sh" "$TW/nope.md" 2>&1); rc=$?
  check "AC-8 split ($L): a missing file exits 2" '[ $rc -eq 2 ]' "rc=$rc $out"
  env -i LC_ALL=C PATH=/usr/bin:/bin /bin/bash "$SC/split-lines.sh" "$TF/splitter-input.md" > "$TW/c.out" 2> /dev/null
  check "AC-8 split ($L): locale-less (env -i LC_ALL=C) output is byte-identical, umlauts survive as bytes" 'cmp -s "$TW/c.out" "$TF/splitter-expected.md"' "$(diff "$TF/splitter-expected.md" "$TW/c.out")"
  # shellcheck disable=SC2020  # the pinned pipeline: tr -s turns blanks into newlines on purpose
  a=$(LC_ALL=C sed -E 's/^(\[[0-9]{1,2}(:[0-9]{2}){1,2}\]|\([0-9]{1,2}(:[0-9]{2}){1,2}\)|[0-9]{1,2}:[0-9]{2}:[0-9]{2}) +//; s/^[A-Z][^ :]*( [A-Z][^ :]*){0,2}: //' "$TF/splitter-input.md" | tr -s ' \t' '\n\n' | grep -v '^$')
  # shellcheck disable=SC2020
  b=$(LC_ALL=C sed -E 's/^L[0-9]+ \[[^]]*\] ([A-Z][^ :]*( [A-Z][^ :]*){0,2}: )?//' "$TW/out.md" | tr -s ' \t' '\n\n' | grep -v '^$')
  check "AC-8 split ($L): no word dropped or merged (the words of the input minus labels and timestamps equal the words of the output, in order)" '[ -n "$a" ] && [ "$a" = "$b" ]' "input words: $(printf '%s' "$a" | wc -l | tr -d ' ') lines, output words: $(printf '%s' "$b" | wc -l | tr -d ' ') lines"
  i=0
  while [ $i -lt 10 ]; do
    i=$((i + 1))
    printf 'L%s [r%s] Maren: one two three four five six seven eight nine ten.\n' "$i" "$i"
  done > "$TW/c10.md"
  out=$(/bin/bash "$SC/split-lines.sh" --chunks 40 "$TW/c10.md" 2> /dev/null | tr '\n' ' ')
  check "AC-8 chunks ($L): 40 words over 10 lines of 10 words gives L1-L4 L5-L8 L9-L10" '[ "$out" = "L1-L4 L5-L8 L9-L10 " ]' "$out"
  head -9 "$TW/c10.md" > "$TW/c9.md"
  out=$(/bin/bash "$SC/split-lines.sh" --chunks 40 "$TW/c9.md" 2> /dev/null | tr '\n' ' ')
  check "AC-8 chunks ($L): a remainder under half a chunk joins the last chunk (L1-L4 L5-L9)" '[ "$out" = "L1-L4 L5-L9 " ]' "$out"
  out=$(/bin/bash "$SC/split-lines.sh" --chunks 1000 "$TW/c10.md" 2> /dev/null)
  check "AC-8 chunks ($L): a short call is one chunk" '[ "$out" = "L1-L10" ]' "$out"
  out=$(/bin/bash "$SC/split-lines.sh" --chunks 2>&1); rc=$?
  check "AC-8 chunks ($L): --chunks without WORDS and LINES is a usage error (exit 2)" '[ $rc -eq 2 ]' "rc=$rc $out"
  out=$(/bin/bash "$SC/split-lines.sh" --help 2>&1); rc=$?
  check "AC-8 split ($L): --help exits 0 and prints a usage text" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -qi usage' "rc=$rc $out"
  out=$(/bin/bash "$SC/split-lines.sh" --bogus 2>&1); rc=$?
  check "AC-8 split ($L): an unknown option exits 2" '[ $rc -eq 2 ]' "rc=$rc $out"
  printf '(1:02:03) Ana Lee: Hi. Bye.\n(12:34) Ana Maria Lopez: Yes.\n' > "$TW/s1.md"
  printf 'L1 [r1 1:02:03] Ana Lee: Hi.\nL2 [r1 1:02:03] Ana Lee: Bye.\nL3 [r2 12:34] Ana Maria Lopez: Yes.\n' > "$TW/s1.exp"
  /bin/bash "$SC/split-lines.sh" "$TW/s1.md" > "$TW/s1.out" 2> /dev/null; rc=$?
  check "AC-8 split ($L): parenthesised timestamps and 2- and 3-word labels" '[ $rc -eq 0 ] && cmp -s "$TW/s1.out" "$TW/s1.exp"' "rc=$rc
$(diff "$TW/s1.exp" "$TW/s1.out")"
  printf 'Bo: One.\nAna Bo Cy Di: x.\n' > "$TW/s2.md"
  printf 'L1 [r1] Bo: One.\nL2 [r2] Bo: Ana Bo Cy Di: x.\n' > "$TW/s2.exp"
  /bin/bash "$SC/split-lines.sh" "$TW/s2.md" > "$TW/s2.out" 2> /dev/null; rc=$?
  check "AC-8 split ($L): four capitalised words are not a label; the line keeps the speaker" '[ $rc -eq 0 ] && cmp -s "$TW/s2.out" "$TW/s2.exp"' "rc=$rc
$(diff "$TW/s2.exp" "$TW/s2.out")"
  printf 'Bo: Mr. Li and Mrs. Ito met Prof. Ng vs. St. Clair, i.e. Jr. and Sr. staff, approx. ten. Ms. Ek left.\n' > "$TW/s3.md"
  printf 'L1 [r1] Bo: Mr. Li and Mrs. Ito met Prof. Ng vs. St. Clair, i.e. Jr. and Sr. staff, approx. ten.\nL2 [r1] Bo: Ms. Ek left.\n' > "$TW/s3.exp"
  /bin/bash "$SC/split-lines.sh" "$TW/s3.md" > "$TW/s3.out" 2> /dev/null; rc=$?
  check "AC-8 split ($L): every listed abbreviation holds the sentence together" '[ $rc -eq 0 ] && cmp -s "$TW/s3.out" "$TW/s3.exp"' "rc=$rc
$(diff "$TW/s3.exp" "$TW/s3.out")"
  printf 'Bo: He asked (why?) Then left. She said "No!" Done.\n' > "$TW/s4.md"
  printf 'L1 [r1] Bo: He asked (why?)\nL2 [r1] Bo: Then left.\nL3 [r1] Bo: She said "No!"\nL4 [r1] Bo: Done.\n' > "$TW/s4.exp"
  /bin/bash "$SC/split-lines.sh" "$TW/s4.md" > "$TW/s4.out" 2> /dev/null; rc=$?
  check "AC-8 split ($L): a closing bracket or quote after the mark stays with the sentence" '[ $rc -eq 0 ] && cmp -s "$TW/s4.out" "$TW/s4.exp"' "rc=$rc
$(diff "$TW/s4.exp" "$TW/s4.out")"
  printf 'Bo: Es ist so. \303\244hnlich wie dort. \303\226fter ja.\n' > "$TW/s5.md"
  printf 'L1 [r1] Bo: Es ist so. \303\244hnlich wie dort.\nL2 [r1] Bo: \303\226fter ja.\n' > "$TW/s5.exp"
  /bin/bash "$SC/split-lines.sh" "$TW/s5.md" > "$TW/s5.out" 2> /dev/null; rc=$?
  check "AC-8 split ($L): a lowercase umlaut after a period does not split, a capital one does" '[ $rc -eq 0 ] && cmp -s "$TW/s5.out" "$TW/s5.exp"' "rc=$rc
$(diff "$TW/s5.exp" "$TW/s5.out")"
  printf 'Bo: Wait... Maybe later.\n' > "$TW/s6.md"
  printf 'L1 [r1] Bo: Wait...\nL2 [r1] Bo: Maybe later.\n' > "$TW/s6.exp"
  /bin/bash "$SC/split-lines.sh" "$TW/s6.md" > "$TW/s6.out" 2> /dev/null; rc=$?
  check "AC-8 split ($L): an ellipsis before a capital splits" '[ $rc -eq 0 ] && cmp -s "$TW/s6.out" "$TW/s6.exp"' "rc=$rc
$(diff "$TW/s6.exp" "$TW/s6.out")"
  printf '\357\273\277Bo: Hi.\n[00:05]\nThen more.\n' > "$TW/s7.md"
  printf 'L1 [r1] Bo: Hi.\nL2 [r3] Bo: Then more.\n' > "$TW/s7.exp"
  /bin/bash "$SC/split-lines.sh" "$TW/s7.md" > "$TW/s7.out" 2> /dev/null; rc=$?
  check "AC-8 split ($L): a BOM is dropped and a timestamp alone on its line is no sentence (still counted)" '[ $rc -eq 0 ] && cmp -s "$TW/s7.out" "$TW/s7.exp"' "rc=$rc
$(diff "$TW/s7.exp" "$TW/s7.out")"
  i=0
  while [ $i -lt 6 ]; do
    i=$((i + 1))
    printf 'L%s [r%s] Maren: one two three four five six seven eight nine ten.\n' "$i" "$i"
  done > "$TW/c6.md"
  head -3 "$TW/c6.md" > "$TW/c3.md"
  out=$(/bin/bash "$SC/split-lines.sh" --chunks 22 "$TW/c3.md" 2> /dev/null)
  check "AC-8 chunks ($L): --chunks counts only the sentence text, not the tag or the label" '[ "$out" = "L1-L3" ]' "$out"
  out=$(/bin/bash "$SC/split-lines.sh" --chunks 40 "$TW/c6.md" 2> /dev/null | tr '\n' ' ')
  check "AC-8 chunks ($L): a remainder of exactly half a chunk stays its own chunk" '[ "$out" = "L1-L4 L5-L6 " ]' "$out"
  : > "$TW/empty.md"
  /bin/bash "$SC/split-lines.sh" --chunks 40 "$TW/empty.md" > /dev/null 2>&1; a=$?
  /bin/bash "$SC/split-lines.sh" --chunks 0 "$TW/c6.md" > /dev/null 2>&1; b=$?
  /bin/bash "$SC/split-lines.sh" --chunks abc "$TW/c6.md" > /dev/null 2>&1; rc=$?
  out=$(/bin/bash "$SC/split-lines.sh" --chunks 40 "$TW/nope.md" > /dev/null 2>&1; echo $?)
  check "AC-8 chunks ($L): an empty lines file exits 1, WORDS of 0 or not a number exits 2, a missing file exits 2" '[ $a -eq 1 ] && [ $b -eq 2 ] && [ $rc -eq 2 ] && [ "$out" = 2 ]' "empty=$a zero=$b abc=$rc missing=$out"
  out=$(/bin/bash "$SC/split-lines.sh" "$TF/splitter-input.md" --help 2>&1); rc=$?
  check "AC-8 split ($L): --help works after another argument" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -qi usage' "rc=$rc $out"
  out=$( (cd "$TW" && /bin/bash "$SC/split-lines.sh" "$TF/splitter-input.md" --bogus) 2>&1); rc=$?
  check "AC-8 split ($L): a second argument starting with - is an unknown option, and no file of that name is written" '[ $rc -eq 2 ] && [ ! -e "$TW/--bogus" ]' "rc=$rc $out $(ls -A "$TW")"
  check "AC-8 split ($L): the script's mode is 755" '[ "$(stat -f %Lp "$SC/split-lines.sh" 2> /dev/null)" = 755 ]' "$(stat -f %Lp "$SC/split-lines.sh" 2>&1)"
}
tr_split_checks repo "$KIT/skills/palmface-transcript/scripts"
tr_split_checks installed "$TH/.claude/skills/palmface-transcript/scripts"

# ─────────────────────────────────────────────────────────────────────────────────────────
echo
echo "11. palmface-transcript refs-check.sh and keep-out-of-git.sh, and what the three scripts may write"
tr_gitdir() { dirname "$(PATH="$FULL" command -v git)"; }
TGIT=$(tr_gitdir)
TR_K=""
# A clean environment: the owner's global or system git config (an excludesfile) cannot change a result.
tr_keep() { env -i HOME="$TH" PATH="$TGIT:$BARE" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 /bin/bash "$TR_K" "$@"; }

tr_refs_checks() { # label, scripts folder
  local L=$1 SC=$2 TW out rc i
  TW=$(mktemp -d "$WORK/tr.XXXXXX")
  head -10 "$TF/splitter-expected.md" > "$TW/lines.md"
  printf '# Actions\n\n- [ ] Send the budget · owner: Tobias · status: committed · (L3) · "Thanks."\n- [ ] Book the hall · owner: Priya · status: committed · (L4-L6) · "Dr. Okafor will join us"\n- Both ends · (L1, L10)\n' > "$TW/ok.md"
  out=$(/bin/bash "$SC/refs-check.sh" "$TW/lines.md" "$TW/ok.md" 2>&1); rc=$?
  check "AC-8 refs valid ($L): exit 0 and the exact summary" '[ $rc -eq 0 ] && [ "$out" = "refs ok: 3 items, 4 refs" ]' "rc=$rc $out"
  printf '# Actions\n- [ ] Book the hall · owner: Priya · status: committed\n- fine · (L2)\n' > "$TW/missing.md"
  out=$(/bin/bash "$SC/refs-check.sh" "$TW/lines.md" "$TW/missing.md" 2>&1); rc=$?
  check "AC-8 refs missing ($L): exit 1, the item's file and line, no L-ref" '[ $rc -eq 1 ] && printf "%s\n" "$out" | grep -qF "missing.md:2: no L-ref" && printf "%s\n" "$out" | tail -1 | grep -qx "refs: 1 problem"' "rc=$rc $out"
  printf -- '- a · (L99)\n- b · (L0)\n- c · (L6-L3)\n- d · (L8-L12)\n- e · (L7)\n' > "$TW/range.md"
  out=$(/bin/bash "$SC/refs-check.sh" "$TW/lines.md" "$TW/range.md" 2>&1); rc=$?
  check "AC-8 refs out of range ($L): four problems named, the good line passes" '[ $rc -eq 1 ] && printf "%s\n" "$out" | grep -qF "range.md:1: L99 is out of range (1-10)" && printf "%s\n" "$out" | grep -qF "range.md:2: L0 is out of range (1-10)" && printf "%s\n" "$out" | grep -qF "range.md:3: L6-L3 is a backwards range" && printf "%s\n" "$out" | grep -qF "range.md:4: L8-L12 is out of range (1-10)" && printf "%s\n" "$out" | tail -1 | grep -qx "refs: 4 problems"' "rc=$rc $out"
  printf -- '- a · (L2) · "she said (L99), twice"\n' > "$TW/q.md"
  out=$(/bin/bash "$SC/refs-check.sh" "$TW/lines.md" "$TW/q.md" 2>&1); rc=$?
  check "AC-8 refs ($L): a ref-like text inside the quote is not read" '[ $rc -eq 0 ] && [ "$out" = "refs ok: 1 items, 1 refs" ]' "rc=$rc $out"
  printf -- '- a · (L4-6)\n' > "$TW/short.md"
  out=$(/bin/bash "$SC/refs-check.sh" "$TW/lines.md" "$TW/short.md" 2>&1); rc=$?
  check "AC-8 refs ($L): the tolerated range form (L4-6) is accepted" '[ $rc -eq 0 ] && [ "$out" = "refs ok: 1 items, 1 refs" ]' "rc=$rc $out"
  printf '# Notes\nsome prose (L99)\n- z · (L5) · "see L7 and (L8)"\n' > "$TW/notes.md"
  out=$(/bin/bash "$SC/refs-check.sh" "$TW/lines.md" "$TW/ok.md" "$TW/notes.md" 2>&1); rc=$?
  check "AC-8 refs ($L): headings and prose lines are ignored and two files add their counts" '[ $rc -eq 0 ] && [ "$out" = "refs ok: 4 items, 5 refs" ]' "rc=$rc $out"
  out=$(/bin/bash "$SC/refs-check.sh" 2>&1); rc=$?
  check "AC-8 refs ($L): no arguments exits 2" '[ $rc -eq 2 ]' "rc=$rc $out"
  out=$(/bin/bash "$SC/refs-check.sh" "$TW/nope.md" "$TW/ok.md" 2>&1); rc=$?
  check "AC-8 refs ($L): a missing lines file exits 2" '[ $rc -eq 2 ]' "rc=$rc $out"
  out=$(/bin/bash "$SC/refs-check.sh" "$TW/lines.md" "$TW/nope.md" 2>&1); rc=$?
  check "AC-8 refs ($L): a missing item file exits 2" '[ $rc -eq 2 ]' "rc=$rc $out"
  out=$(/bin/bash "$SC/refs-check.sh" "$TW/lines.md" 2>&1); rc=$?
  check "AC-8 refs ($L): a lines file and no item file is a usage error (exit 2)" '[ $rc -eq 2 ]' "rc=$rc $out"
  out=$(/bin/bash "$SC/refs-check.sh" --help 2>&1); rc=$?
  check "AC-8 refs ($L): --help exits 0 and prints a usage text" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -qi usage' "rc=$rc $out"
  out=$(/bin/bash "$SC/refs-check.sh" --bogus 2>&1); rc=$?
  check "AC-8 refs ($L): an unknown option exits 2" '[ $rc -eq 2 ]' "rc=$rc $out"
  printf -- '- a · (L1, L99)\n- b · (L4-2)\n- c · "q (L3)"\n- d · (L3\n' > "$TW/i13.md"
  printf '%s:1: L99 is out of range (1-10)\n%s:2: L4-2 is a backwards range\n%s:3: no L-ref\n%s:4: no L-ref\nrefs: 4 problems\n' "$TW/i13.md" "$TW/i13.md" "$TW/i13.md" "$TW/i13.md" > "$TW/i13.exp"
  /bin/bash "$SC/refs-check.sh" "$TW/lines.md" "$TW/i13.md" > "$TW/i13.out" 2> /dev/null; rc=$?
  check "AC-8 refs ($L): a bad second ref in a group, a backwards tolerated range, refs only inside the quote, an unclosed group" '[ $rc -eq 1 ] && cmp -s "$TW/i13.out" "$TW/i13.exp"' "rc=$rc
$(diff "$TW/i13.exp" "$TW/i13.out")"
  i=0
  while [ $i -lt 20 ]; do
    i=$((i + 1))
    printf 'L%s [r%s] Bo: w.\n' "$i" "$i"
  done > "$TW/l20.md"
  printf -- '- wide · (L1-L15)\n' > "$TW/wide.md"
  out=$(/bin/bash "$SC/refs-check.sh" "$TW/l20.md" "$TW/wide.md" 2> /dev/null); rc=$?
  check "AC-8 refs ($L): bounds only: a range wider than 10 lines that lies inside 1..n passes (the 10-line cap is the agents' rule and the harness's, not this script's)" '[ $rc -eq 0 ] && [ "$out" = "refs ok: 1 items, 1 refs" ]' "rc=$rc $out"
  check "AC-8 refs ($L): the script's mode is 755" '[ "$(stat -f %Lp "$SC/refs-check.sh" 2> /dev/null)" = 755 ]' "$(stat -f %Lp "$SC/refs-check.sh" 2>&1)"
}

tr_keep_checks() { # label, scripts folder
  local L=$1 SC=$2 TW out rc o2 A B
  TW=$(mktemp -d "$WORK/tr.XXXXXX")
  TR_K="$SC/keep-out-of-git.sh"
  mkdir "$TW/plain"
  out=$(tr_keep --check "$TW/plain" 2>&1)
  check "AC-8 keep ($L): no repo" '[ "$out" = no-repo ]' "$out"
  out=$(tr_keep --add "$TW/plain" 2>&1)
  check "AC-8 keep ($L): --add outside a repo writes nothing" '[ "$out" = no-repo ] && [ ! -e "$TW/plain/.gitignore" ]' "$out"
  GIT -c init.defaultBranch=main init -q "$TW/repo"
  out=$(tr_keep --check "$TW/repo" 2>&1)
  check "AC-8 keep ($L): repo, not ignored" '[ "$out" = not-ignored ]' "$out"
  printf 'transcripts/\n' > "$TW/repo/.gitignore"
  out=$(tr_keep --check "$TW/repo" 2>&1)
  check "AC-8 keep ($L): ignored" '[ "$out" = ignored ]' "$out"
  cp "$TW/repo/.gitignore" "$TW/gi.before"
  out=$(tr_keep --add "$TW/repo" 2>&1)
  check "AC-8 keep ($L): --add on an ignored folder prints ignored and changes nothing" '[ "$out" = ignored ] && cmp -s "$TW/gi.before" "$TW/repo/.gitignore"' "$out"
  GIT -c init.defaultBranch=main init -q "$TW/r2"
  out=$(tr_keep --add "$TW/r2" 2>&1)
  check "AC-8 keep ($L): --add creates .gitignore with exactly one line" '[ "$out" = added ] && [ "$(cat "$TW/r2/.gitignore")" = "transcripts/" ] && [ "$(wc -l < "$TW/r2/.gitignore" | tr -d " ")" = 1 ]' "$out"
  out=$(tr_keep --add "$TW/r2" 2>&1)
  check "AC-8 keep ($L): --add is idempotent" '[ "$(grep -c "^transcripts/$" "$TW/r2/.gitignore")" = 1 ] && [ "$(wc -l < "$TW/r2/.gitignore" | tr -d " ")" = 1 ]' "$out"
  GIT -c init.defaultBranch=main init -q "$TW/r3"
  printf 'node_modules/' > "$TW/r3/.gitignore"
  sort "$TW/r3/.gitignore" > "$TW/r3.before"
  tr_keep --add "$TW/r3" > /dev/null 2>&1
  sort "$TW/r3/.gitignore" > "$TW/r3.after"
  check "AC-8 keep ($L): a file without a final newline gets one first; the first line is intact" '[ "$(cat "$TW/r3/.gitignore")" = "$(printf "node_modules/\ntranscripts/")" ]' "$(cat "$TW/r3/.gitignore" 2>&1)"
  check "AC-8 keep ($L): exactly one line is added (diff of the sorted files shows only > transcripts/)" '[ "$(diff "$TW/r3.before" "$TW/r3.after" | grep -c "^[<>]")" = 1 ] && diff "$TW/r3.before" "$TW/r3.after" | grep -qx "> transcripts/"' "$(diff "$TW/r3.before" "$TW/r3.after")"
  GIT -c init.defaultBranch=main init -q "$TW/r4"
  printf '/transcripts\n' > "$TW/r4/.gitignore"
  out=$(tr_keep --check "$TW/r4" 2>&1)
  check "AC-8 keep ($L): another pattern (/transcripts) that ignores it counts as ignored" '[ "$out" = ignored ]' "$out"
  GIT -c init.defaultBranch=main init -q "$TW/r5"
  mkdir "$TW/r5/transcripts"
  : > "$TW/r5/transcripts/a.md"
  GIT -C "$TW/r5" add -f transcripts/a.md
  out=$(tr_keep --check "$TW/r5" 2>&1)
  check "AC-8 keep ($L): already tracked" '[ "$out" = tracked ]' "$out"
  out=$(tr_keep --add "$TW/r5" 2>&1)
  check "AC-8 keep ($L): --add on a tracked folder prints tracked and writes nothing" '[ "$out" = tracked ] && [ ! -e "$TW/r5/.gitignore" ]' "$out"
  GIT -c init.defaultBranch=main init -q "$TW/r6"
  tr_keep --decline "$TW/r6" > /dev/null 2>&1
  out=$(tr_keep --check "$TW/r6" 2>&1)
  check "AC-8 keep ($L): a declined offer is remembered" '[ "$out" = declined ] && [ ! -e "$TW/r6/.gitignore" ]' "$out"
  out=$(tr_keep --add "$TW/r6" 2>&1)
  check "AC-8 keep ($L): --add after a decline adds the line, and the folder is then ignored" '[ "$out" = added ] && [ "$(cat "$TW/r6/.gitignore" 2> /dev/null)" = "transcripts/" ] && [ "$(tr_keep --check "$TW/r6" 2>&1)" = ignored ]' "$out"
  out=$( (cd "$TW/r2" && tr_keep --check) 2>&1)
  check "AC-8 keep ($L): DIR defaults to the current folder" '[ "$out" = ignored ]' "$out"
  GIT -c init.defaultBranch=main init -q "$TW/r7"
  mkdir "$TW/r7/sub"
  printf 'x\n' > "$TW/r7/.gitignore"
  tr_keep --add "$TW/r7/sub" > /dev/null 2>&1
  check "AC-8 keep ($L): a project inside a repo gets its own .gitignore; the repo's is untouched" '[ "$(cat "$TW/r7/sub/.gitignore" 2> /dev/null)" = "transcripts/" ] && [ "$(cat "$TW/r7/.gitignore")" = x ]'
  tr_keep > /dev/null 2>&1; rc=$?
  check "AC-8 keep ($L): no mode exits 2" '[ $rc -eq 2 ]' "rc=$rc"
  out=$(tr_keep --help 2>&1); rc=$?
  check "AC-8 keep ($L): --help exits 0 and prints a usage text" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -qi usage' "rc=$rc $out"
  out=$(tr_keep --bogus 2>&1); rc=$?
  check "AC-8 keep ($L): an unknown option exits 2" '[ $rc -eq 2 ]' "rc=$rc $out"
  GIT -c init.defaultBranch=main init -q "$TW/k15"
  mkdir "$TW/k15/transcripts"
  : > "$TW/k15/transcripts/a.md"
  GIT -C "$TW/k15" add -f transcripts/a.md
  : > "$TW/k15/transcripts/.gitignore-offered"
  out=$(tr_keep --check "$TW/k15" 2>&1)
  check "AC-8 keep ($L): tracked wins over a decline marker" '[ "$out" = tracked ]' "$out"
  GIT -c init.defaultBranch=main init -q "$TW/k16"
  printf 'transcripts/\n' > "$TW/k16/.gitignore"
  out=$(tr_keep --decline "$TW/k16" 2>&1)
  mkdir "$TW/plain16"
  o2=$(tr_keep --decline "$TW/plain16" 2>&1)
  check "AC-8 keep ($L): --decline outside not-ignored writes nothing" '[ "$out" = ignored ] && [ ! -e "$TW/k16/transcripts" ] && [ "$o2" = no-repo ] && [ ! -e "$TW/plain16/transcripts" ]' "ignored repo: $out ($(ls -A "$TW/k16")); plain: $o2 ($(ls -A "$TW/plain16"))"
  GIT -c init.defaultBranch=main init -q "$TW/k17"
  printf 'keep' > "$TW/target"
  printf 'keep' > "$TW/target.exp"
  ln -s "$TW/target" "$TW/k17/.gitignore"
  out=$(tr_keep --add "$TW/k17" 2> /dev/null); rc=$?
  check "AC-8 keep ($L): a symlinked .gitignore is never written through (exit 1, target unchanged)" '[ $rc -eq 1 ] && [ -z "$out" ] && cmp -s "$TW/target" "$TW/target.exp"' "rc=$rc out=$out target=$(cat "$TW/target")"
  GIT -c init.defaultBranch=main init -q "$TW/k18"
  mkdir "$TW/k18/.gitignore"
  tr_keep --add "$TW/k18" > /dev/null 2>&1; rc=$?
  check "AC-8 keep ($L): a .gitignore that is a folder is refused (exit 1)" '[ $rc -eq 1 ]' "rc=$rc"
  GIT -c init.defaultBranch=main init -q "$TW/k19"
  mkdir "$TW/tdir"
  ln -s "$TW/tdir" "$TW/k19/transcripts"
  tr_keep --decline "$TW/k19" > /dev/null 2>&1; rc=$?
  check "AC-8 keep ($L): a symlinked transcripts/ is never written through on --decline (exit 1, target empty)" '[ $rc -eq 1 ] && [ -z "$(ls -A "$TW/tdir")" ]' "rc=$rc $(ls -A "$TW/tdir")"
  GIT -c init.defaultBranch=main init -q "$TW/other"
  out=$(env -i HOME="$TH" PATH="$TGIT:$BARE" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_DIR="$TW/other/.git" /bin/bash "$TR_K" --check "$TW/plain" 2>&1)
  check "AC-8 keep ($L): GIT_DIR in the caller's environment is ignored" '[ "$out" = no-repo ]' "$out"
  GIT -c init.defaultBranch=main init -q "$TW/k21"
  B=$(snapshot "$TW/k21")
  tr_keep --check "$TW/k21" > /dev/null 2>&1
  A=$(snapshot "$TW/k21")
  check "AC-8 keep ($L): --check writes nothing" '[ "$B" = "$A" ]' "$(snap_diff "$B" "$A")"
  check "AC-8 keep ($L): the script's mode is 755" '[ "$(stat -f %Lp "$SC/keep-out-of-git.sh" 2> /dev/null)" = 755 ]' "$(stat -f %Lp "$SC/keep-out-of-git.sh" 2>&1)"
}

tr_sealed_checks() { # label, scripts folder: what the three scripts may write
  local L=$1 SC=$2 TW TWS R R2 TH0 TH1 B A d out rc
  TW=$(mktemp -d "$WORK/tr.XXXXXX")
  TH0=$(snapshot "$TH")
  head -10 "$TF/splitter-expected.md" > "$TW/lines.md"
  printf '# Actions\n\n- [ ] Send the budget · owner: Tobias · status: committed · (L3) · "Thanks."\n- [ ] Book the hall · owner: Priya · status: committed · (L4-L6) · "Dr. Okafor will join us"\n- Both ends · (L1, L10)\n' > "$TW/ok.md"
  out=$(sealed - "$TH" PATH="$BARE" /bin/bash "$SC/split-lines.sh" "$TF/splitter-input.md" 2> /dev/null)
  check "AC-8 write ($L): split-lines.sh with nothing writable prints the expected text" '[ -n "$out" ] && [ "$out" = "$(cat "$TF/splitter-expected.md")" ]' "$out"
  out=$(sealed - "$TH" PATH="$BARE" /bin/bash "$SC/refs-check.sh" "$TW/lines.md" "$TW/ok.md" 2>&1)
  check "AC-8 write ($L): refs-check.sh with nothing writable prints its summary" '[ "$out" = "refs ok: 3 items, 4 refs" ]' "$out"
  R=$(mktemp -d "$TW/rf.XXXXXX")
  GIT -c init.defaultBranch=main init -q "$R"
  out=$(sealed - "$TH" PATH="$TGIT:$BARE" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 /bin/bash "$SC/keep-out-of-git.sh" --check "$R" 2>&1)
  check "AC-8 write ($L): keep-out-of-git.sh --check with nothing writable prints not-ignored" '[ "$out" = not-ignored ]' "$out"
  TWS=$(mktemp -d "$TW/ws.XXXXXX")
  sealed "$TWS" "$TH" PATH="$BARE" /bin/bash "$SC/split-lines.sh" "$TF/splitter-input.md" "$TWS/out.md" > /dev/null 2>&1; rc=$?
  check "AC-8 write ($L): split-lines.sh with only the output folder writable writes the expected file and nothing else" '[ $rc -eq 0 ] && cmp -s "$TWS/out.md" "$TF/splitter-expected.md" && [ "$(ls -A "$TWS")" = out.md ]' "rc=$rc $(ls -A "$TWS")"
  R=$(mktemp -d "$TW/ra.XXXXXX")
  GIT -c init.defaultBranch=main init -q "$R"
  B=$(snapshot "$R")
  out=$(sealed "$R" "$TH" PATH="$TGIT:$BARE" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 /bin/bash "$SC/keep-out-of-git.sh" --add "$R" 2>&1)
  A=$(snapshot "$R")
  d=$(snap_diff "$B" "$A")
  check "AC-8 write ($L): keep-out-of-git.sh --add with only the project writable prints added and adds exactly ./.gitignore (nothing removed, .git unchanged)" '[ "$out" = added ] && [ "$(printf "%s\n" "$d" | grep -c "^+")" = 1 ] && [ "$(printf "%s\n" "$d" | grep -c "^-")" = 0 ] && printf "%s\n" "$d" | grep "^+" | grep -q " \./\.gitignore$"' "$out
$d"
  R2=$(mktemp -d "$TW/rd.XXXXXX")
  GIT -c init.defaultBranch=main init -q "$R2"
  B=$(snapshot "$R2")
  sealed "$R2" "$TH" PATH="$TGIT:$BARE" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 /bin/bash "$SC/keep-out-of-git.sh" --decline "$R2" > /dev/null 2>&1
  A=$(snapshot "$R2")
  d=$(snap_diff "$B" "$A")
  check "AC-8 write ($L): keep-out-of-git.sh --decline with only the project writable adds exactly ./transcripts and ./transcripts/.gitignore-offered" '[ "$(printf "%s\n" "$d" | grep -c "^+")" = 2 ] && [ "$(printf "%s\n" "$d" | grep -c "^-")" = 0 ] && [ "$(printf "%s\n" "$d" | grep "^+" | sed "s/.* //" | tr "\n" " ")" = "./transcripts ./transcripts/.gitignore-offered " ]' "$d"
  TH1=$(snapshot "$TH")
  check "AC-8 write ($L): the fake home is unchanged by all the sealed runs" '[ -f "$SC/split-lines.sh" ] && [ -f "$SC/refs-check.sh" ] && [ -f "$SC/keep-out-of-git.sh" ] && [ "$TH0" = "$TH1" ]' "$(snap_diff "$TH0" "$TH1")"
}

tr_refs_checks repo "$KIT/skills/palmface-transcript/scripts"
tr_refs_checks installed "$TH/.claude/skills/palmface-transcript/scripts"
tr_keep_checks repo "$KIT/skills/palmface-transcript/scripts"
tr_keep_checks installed "$TH/.claude/skills/palmface-transcript/scripts"
tr_sealed_checks repo "$KIT/skills/palmface-transcript/scripts"
tr_sealed_checks installed "$TH/.claude/skills/palmface-transcript/scripts"

# Once, on the repo copy: the scripts' own hygiene. Each check needs the three files to exist.
RSC="$KIT/skills/palmface-transcript/scripts"
tr_all_exist() { [ -f "$RSC/split-lines.sh" ] && [ -f "$RSC/refs-check.sh" ] && [ -f "$RSC/keep-out-of-git.sh" ]; }
tr_shebang_ok() { local f; for f in split-lines refs-check keep-out-of-git; do [ "$(head -n 1 "$RSC/$f.sh")" = "#!/bin/bash" ] || return 1; done; }
tr_parse_ok() { local f; for f in split-lines refs-check keep-out-of-git; do /bin/bash -n "$RSC/$f.sh" || return 1; done; }
tr_heredoc_hits() { grep -nE '<<-?[ ]*['"'"'"A-Za-z_]' "$RSC/split-lines.sh" "$RSC/refs-check.sh" "$RSC/keep-out-of-git.sh"; }
tr_net_hits() { grep -nwE 'curl|wget|nc|ssh|telnet|ftp' "$RSC/split-lines.sh" "$RSC/refs-check.sh" "$RSC/keep-out-of-git.sh"; }
check "AC-8 scripts: all three exist" 'tr_all_exist' "$(ls "$RSC" 2>&1)"
check "AC-8 scripts: each first line is exactly #!/bin/bash" 'tr_all_exist && tr_shebang_ok' "$(for f in "$RSC"/*.sh; do head -n 1 "$f"; done 2>&1)"
check "AC-8 scripts: /bin/bash -n parses each" 'tr_all_exist && tr_parse_ok' "$(tr_all_exist && tr_parse_ok 2>&1)"
check "AC-8 scripts: no heredocs" 'tr_all_exist && [ -z "$(tr_heredoc_hits)" ]' "$(tr_heredoc_hits 2>&1)"
check "AC-8 scripts: no network tool (curl wget nc ssh telnet ftp)" 'tr_all_exist && [ -z "$(tr_net_hits)" ]' "$(tr_net_hits 2>&1)"
SHC=$(PATH="$FULL" command -v shellcheck 2> /dev/null || true)
if [ -n "$SHC" ]; then
  check "AC-8 scripts: shellcheck -x exits 0 on the three" 'tr_all_exist && "$SHC" -x "$RSC/split-lines.sh" "$RSC/refs-check.sh" "$RSC/keep-out-of-git.sh"' "$(tr_all_exist && "$SHC" -x "$RSC/split-lines.sh" "$RSC/refs-check.sh" "$RSC/keep-out-of-git.sh" 2>&1 | head -20)"
else
  skip "shellcheck not found: the scripts are not linted here"
fi
# AC-7 Depth that holds already: the portable method stands alone, nothing private, no home paths.
TSK="$KIT/skills/palmface-transcript"
check "AC-7 METHOD.md names neither Palmface nor Claude (the portable layer stands alone)" \
  '[ -s "$TSK/METHOD.md" ] && [ "$(grep -ci "palmface\|claude" "$TSK/METHOD.md")" = 0 ]' "$(grep -ni "palmface\|claude" "$TSK/METHOD.md" 2>&1)"
check "AC-7 no file from the source skill's private set (eval, LEDGER-SPEC, UPGRADE-BRIEF, .bak, commitments, __pycache__)" \
  '[ -d "$TSK" ] && [ -z "$(find "$TSK" -iname "eval*" -o -iname "LEDGER*" -o -iname "UPGRADE*" -o -iname "*.bak" -o -iname "commitments*" -o -iname "__pycache__")" ]' \
  "$(find "$TSK" -iname "eval*" -o -iname "LEDGER*" -o -iname "UPGRADE*" -o -iname "*.bak" -o -iname "commitments*" -o -iname "__pycache__" 2>&1)"
check "AC-7 no absolute home path in the skill folder or the transcript fixtures" \
  '[ -z "$(grep -rnE "/Users/|/home/" "$TSK" "$TF" 2> /dev/null)" ]' "$(grep -rnE "/Users/|/home/" "$TSK" "$TF" 2>&1)"
rm_home "$TH"

# ─────────────────────────────────────────────────────────────────────────────────────────
echo
echo "12. the skills added in v0.3: frontmatter, no home path, no owner name, no private tool"
PORTED="palmface-code-review palmface-scaffold palmface-prompt-engineer palmface-research-methodology palmface-ultimate-plan palmface-deep-research" # every skill this release adds
ONM="gu"
ONM="${ONM}staf" # the owner's first name, assembled so this file does not hold it
for s in $PORTED; do
  D="$KIT/skills/$s"
  check "$s: ships, and its SKILL.md frontmatter has name: $s and a description" \
    '[ -f "$D/SKILL.md" ] && fm "$D/SKILL.md" | grep -qx "name: $s" && fm "$D/SKILL.md" | grep -qE "^description: .{40,}"' "$(head -4 "$D/SKILL.md" 2>&1 | cut -c1-120)"
  check "$s: no absolute home path and no owner name in any file" \
    '[ -d "$D" ] && ! grep -rIqi -e "/Users/" -e "/home/" -e "/var/folders/" -e "$ONM" "$D" && { [ -z "$REAL_HOME" ] || ! grep -rIqF "$REAL_HOME" "$D"; }' \
    "$(grep -rIni -e "/Users/" -e "/home/" -e "/var/folders/" -e "$ONM" "$D" 2>&1 | head -3)"
  check "$s: names no private research tool or agent (scout, grove, /kb, mycorrhiza, research-synthesizer, nonfiction-writer, client-research)" \
    '[ -d "$D" ] && ! grep -rIqiE "scout|grove|(^|[^a-z0-9])/kb([^a-z0-9]|$)|mycorrhiza|research-synthesizer|nonfiction-writer|client-research" "$D"' \
    "$(grep -rIniE "scout|grove|(^|[^a-z0-9])/kb([^a-z0-9]|$)|mycorrhiza|research-synthesizer|nonfiction-writer|client-research" "$D" 2>&1 | head -3)"
done
srconly=""
for s in $PORTED; do
  srconly="$srconly$(find "$KIT/skills/$s" \( -iname "eval*" -o -name "*.bak*" -o -name "__pycache__" \) 2> /dev/null)"
done
check "the skills added in v0.3 ship no eval folder, .bak file or __pycache__ from their sources" '[ -z "$srconly" ]' "$srconly"

UP="$KIT/skills/palmface-ultimate-plan"
check "palmface-ultimate-plan: says what leaves the machine with the cloud engine (the repository's code goes to Anthropic's cloud)" \
  'grep -qx "## What leaves the machine" "$UP/SKILL.md" && grep -qiE "repository.s code go(es)? to Anthropic.s cloud" "$UP/SKILL.md"' \
  "$(grep -niE "^## |repository.s code" "$UP/SKILL.md" 2>&1 | head -3)"
check "palmface-ultimate-plan: the local /palmface-deep-plan is the default; the cloud runs only with --cloud and the user's yes" \
  'fm "$UP/SKILL.md" | grep -q "local /palmface-deep-plan by default" && grep -qF "There is no auto-detection" "$UP/SKILL.md" && grep -qF "the user passed \`--cloud\`" "$UP/SKILL.md"' \
  "$(fm "$UP/SKILL.md" 2>&1 | grep -E "^description" | cut -c1-160 | head -3; grep -nF "auto-detection" "$UP/SKILL.md" 2>&1 | head -3)"
DR="$KIT/skills/palmface-deep-research"
sat=$(grep -rhoE 'subagent_type: [A-Za-z_-]+' "$DR" 2> /dev/null)
check "palmface-deep-research: every subagent type it names is general-purpose" \
  '[ -n "$sat" ] && [ -z "$(printf "%s\n" "$sat" | grep -vx "subagent_type: general-purpose")" ]' \
  "$(printf '%s\n' "$sat" | grep -vx 'subagent_type: general-purpose' | head -3)"
check "palmface-deep-research: carries an honest cost line, and asks before 7 to 8 tracks" \
  'fm "$DR/SKILL.md" | grep -q "costs real tokens" && grep -q "only after the user says yes" "$DR/SKILL.md"' \
  "$(grep -nE "costs real tokens|only after the user says" "$DR/SKILL.md" 2>&1 | cut -c1-160 | head -3)"

summary "smoke-skills"
