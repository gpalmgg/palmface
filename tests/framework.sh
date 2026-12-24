#!/bin/bash
# shellcheck disable=SC2016,SC2034  # check() conditions are single-quoted on purpose: eval'd later
# framework.sh: prove the install/uninstall mechanics against fixture layers, independent of
# what the real layers contain. Never touches the real home (see tests/lib.sh).
#
# Covers every mode (copy, tree, block, json, post), dry-run, re-install, a changed kit
# source, user edits after install, a crash mid-install, a lost "done" record, symlinked
# dotfiles, paths with spaces, bad layer lines, the drop-if and older-key options on a json line, and
# uninstall with no manifest.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

# --- fixture kit: the real scripts plus synthetic layers ---------------------------------
FIX=$(mktemp -d "$TMP_ROOT/palmface-kit.XXXXXX")
trap 'rm -rf "$FIX"' EXIT
cp "$KIT/install.sh" "$KIT/uninstall.sh" "$FIX/"
T="$FIX/terminal/files"
C="$FIX/claude/files"
mkdir -p "$T/tree/sub dir" "$C" "$FIX/extras"
printf 'echo vibes\n' > "$T/vibes.zsh"
printf '#!/bin/bash\necho hi\n' > "$T/tool.sh"
chmod 755 "$T/tool.sh"
printf 'a\n' > "$T/tree/a.txt"
printf 'b\n' > "$T/tree/sub dir/b c.txt"
printf 'source ~/.config/palmface/zsh/vibes.zsh\n' > "$T/zshrc.block"
printf 'source-file ~/.config/palmface/tmux/tmux.conf' > "$T/tmux.block" # no trailing newline
printf 'd="$PALMFACE_HOME/.config/palmface/tmux/plugins"; f="$d/post-made.txt"\nmkdir -p "$d"; [ -f "$f" ] || echo made > "$f"\n' > "$T/post.sh" # where the real post script writes: a cache
printf 'kit note\n' > "$T/note.txt"
printf 'kit rules\n' > "$C/CLAUDE.md"
printf '@~/.claude/palmface/CLAUDE.md\n' > "$C/claude.block"
printf 'kit helper\n' > "$C/helper.md"
printf '{"model":"opus","statusLine":{"type":"command","command":"x"},"permissions":{"allow":["Bash(ls:*)","Read"]}}\n' > "$C/settings.json"
{
  printf '# fixture terminal layer\n'
  printf 'post\tfiles/post.sh\t-\n' # listed first on purpose: posts still run after the files
  printf 'copy\tfiles/vibes.zsh\t.config/palmface/zsh/vibes.zsh\n'
  printf 'copy\tfiles/tool.sh\t.config/palmface/bin/tool.sh\n'
  printf 'tree\tfiles/tree\t.config/palmface/tree\n'
  printf 'block\tfiles/zshrc.block\t.zshrc\n'
  printf 'block\tfiles/tmux.block\t.tmux.conf\n'
  printf 'copy\tfiles/note.txt\tLibrary/Application Support/Some App/palmface.txt\n'
  printf 'copy\tfiles/note.txt\tlinked/note.txt\n' # a symlinked dir in the seeded home
} > "$FIX/terminal/layer.tsv"
{
  printf 'copy\tfiles/CLAUDE.md\t.claude/palmface/CLAUDE.md\n'
  printf 'block\tfiles/claude.block\t.claude/CLAUDE.md\n'
  printf 'json\tfiles/settings.json\t.claude/settings.json\n'
  printf 'copy\tfiles/helper.md\t.claude/agents/helper.md\n'
} > "$FIX/claude/layer.tsv"

inst()   { kit_run "$FIX" "$H" install.sh "$@" 2>&1; }
uninst() { kit_run "$FIX" "$H" uninstall.sh "$@" 2>&1; }
count()  { grep -cxF -- "$2" "$1" 2> /dev/null || true; } # exact-line count
MAN() { printf '%s' "$H/.palmface-backup/manifest.tsv"; }

echo "1. empty home"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
out=$(inst --all --dry-run); rc=$?
check "dry-run exits 0" '[ $rc -eq 0 ]' "$out"
check "dry-run lists actions" 'printf "%s" "$out" | grep -q "would copy  ~/.config/palmface/zsh/vibes.zsh"' "$out"
S=$(snapshot "$H")
check "dry-run writes nothing" '[ "$S" = "$S0" ]' "$(snap_diff "$S0" "$S")"
out=$(inst --all); rc=$?
check "install exits 0" '[ $rc -eq 0 ]' "$out"
check_manifest "$H"
check "block written with markers" '[ "$(cat "$H/.zshrc")" = "$(printf "# >>> palmface:terminal >>>\nsource ~/.config/palmface/zsh/vibes.zsh\n# <<< palmface:terminal <<<")" ]' "$(cat "$H/.zshrc")"
check "snippet without trailing newline still closes the block" '[ "$(tail -n1 "$H/.tmux.conf")" = "# <<< palmface:terminal <<<" ]'
check "markdown dests get comment markers" 'grep -qxF "<!-- >>> palmface:claude >>> -->" "$H/.claude/CLAUDE.md"'
check "json into an absent file = kit json" 'jq -e ".model == \"opus\" and .statusLine.command == \"x\"" "$H/.claude/settings.json" >/dev/null'
check "copy keeps the executable bit" '[ "$(stat -f %Lp "$H/.config/palmface/bin/tool.sh")" = 755 ]'
check "tree copies nested paths with spaces" '[ -f "$H/.config/palmface/tree/sub dir/b c.txt" ]'
last_file=$(printf '%s\n' "$out" | grep -n 'palmface.txt' | head -n1 | cut -d: -f1)
post_line=$(printf '%s\n' "$out" | grep -n 'run   terminal/files/post.sh' | head -n1 | cut -d: -f1)
check "post script ran, after the layer's files" '[ -f "$H/.config/palmface/tmux/plugins/post-made.txt" ] && [ "${post_line:-0}" -gt "${last_file:-99}" ]' "$out"
check "uninstaller copied into the state dir" '[ -x "$H/.palmface-backup/uninstall.sh" ]'
S1=$(snapshot "$H")
out=$(inst --all); rc=$?
S=$(snapshot "$H")
check "second install exits 0 and changes nothing" '[ $rc -eq 0 ] && [ "$S" = "$S1" ]' "$out$(snap_diff "$S1" "$S")"
out=$(uninst --dry-run)
S=$(snapshot "$H")
check "uninstall --dry-run changes nothing" '[ "$S" = "$S1" ]' "$out"
check "uninstall --dry-run on a plain install keeps nothing (lists no file install wrote)" '! printf "%s" "$out" | grep -q "would keep"' "$out"
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "uninstall restores the empty home exactly (state dir gone)" '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
rm_home "$H"

echo "1b. files made in the kit folders after install are kept, caches are not"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
inst --all > /dev/null
mkdir -p "$H/.claude/palmface/state/cost-tracker" "$H/.claude/palmface/state/statusline" "$H/.config/palmface/mine"
printf 'a ledger row\n' > "$H/.claude/palmface/state/cost-tracker/sessions.tsv"
printf 'my notes\n' > "$H/.config/palmface/mine/notes with space.txt"
printf '{}\n' > "$H/.claude/palmface/state/statusline/cache.json"
mkdir -p "$H/.claude/palmface/state/heavy-lock"
printf '1\tx\t-\ttrue\n' > "$H/.claude/palmface/state/heavy-lock/holder"
out=$(uninst --dry-run)
dry=$out
check "uninstall --dry-run lists the files it would keep, and not the caches" \
  'printf "%s" "$out" | grep -qF "would keep     ~/.claude/palmface/state/cost-tracker/sessions.tsv" && printf "%s" "$out" | grep -qF "would keep     ~/.config/palmface/mine/notes with space.txt" && ! printf "%s" "$out" | grep -q "cache.json"' "$out"
check "uninstall --dry-run lists only the 2 user-made files, no file install wrote" \
  '[ "$(printf "%s\n" "$out" | grep -c "would keep")" -eq 2 ] && ! printf "%s" "$out" | grep -F "would keep" | grep -qF "~/.config/palmface/zsh/vibes.zsh" && ! printf "%s" "$out" | grep -F "would keep" | grep -qF "~/.claude/palmface/CLAUDE.md"' "$out"
out=$(uninst); rc=$?
K=$(find "$H/.palmface-backup" -maxdepth 2 -type d -path '*/uninstall-*/kept' | head -n1)
check "uninstall moves them to ~/.palmface-backup/uninstall-<ts>/kept/ instead of deleting them" \
  '[ $rc -eq 0 ] && [ "$(cat "$K/.claude/palmface/state/cost-tracker/sessions.tsv")" = "a ledger row" ] && [ "$(cat "$K/.config/palmface/mine/notes with space.txt")" = "my notes" ] && printf "%s" "$out" | grep -q "kept      1 file(s) made in ~/.claude/palmface/"' "$out"
check "the caches and the kit folders are gone, and the backup stays (something was kept)" \
  '[ ! -e "$H/.claude/palmface" ] && [ ! -e "$H/.config/palmface" ] && [ ! -e "$K/.claude/palmface/state/statusline" ] && ls "$H/.palmface-backup"/manifest.uninstalled-*.tsv > /dev/null 2>&1' "$(find "$H/.palmface-backup" 2>&1 | head -40)"
check "a heavy lock left behind is a cache: not listed, not kept, gone" \
  '! printf "%s" "$dry" | grep -q heavy-lock && [ ! -e "$K/.claude/palmface/state/heavy-lock" ] && [ ! -e "$H/.claude/palmface/state/heavy-lock" ]' "$(printf "%s\n" "$dry" | grep heavy-lock) $(find "$K" -path '*heavy-lock*' 2>&1 | head -3)"
S=$(snapshot "$H")
check "everything else comes back exactly" '[ "$(printf "%s\n" "$S" | grep -v " \./\.palmface-backup")" = "$S0" ]' "$(snap_diff "$S0" "$(printf "%s\n" "$S" | grep -v " \./\.palmface-backup")")"
rm_home "$H"

echo "1b1. a kit file edited after install is listed once, as edited, not as made after install"
H=$(new_home) || exit 2
inst --all > /dev/null
printf 'my edit\n' >> "$H/.config/palmface/zsh/vibes.zsh"
out=$(uninst --dry-run)
check "uninstall --dry-run lists the edited kit file once, as edited" \
  '[ "$(printf "%s\n" "$out" | grep -F "would keep" | grep -c "~/.config/palmface/zsh/vibes.zsh")" -eq 1 ] && printf "%s" "$out" | grep -qF "would keep     ~/.config/palmface/zsh/vibes.zsh (edited after install)" && ! printf "%s" "$out" | grep -qF "vibes.zsh (made after install)"' "$out"
rm_home "$H"

echo "1b2. a symlinked ~/.config: the post script is skipped, nothing lands in the dotfiles repo"
H=$(new_home) || exit 2
mkdir -p "$H/dotfiles/config"
ln -s dotfiles/config "$H/.config"
out=$(inst --all --dry-run)
check "dry run: the post script is reported as skipped" 'printf "%s" "$out" | grep -q "skipped terminal/files/post.sh: ~/.config is a symlink"' "$out"
out=$(inst --all); rc=$?
check "install exits 0 and warns that it skipped the post script" \
  '[ $rc -eq 0 ] && printf "%s" "$out" | grep -q "skipped terminal/files/post.sh: ~/.config is a symlink" && ! printf "%s" "$out" | grep -q "run   terminal/files/post.sh"' "$out"
check "nothing was written into the dotfiles repo" '[ -z "$(ls -A "$H/dotfiles/config")" ]' "$(find "$H/dotfiles")"
rm_home "$H"

echo "1c. uninstall acts only on clean manifest paths inside the home"
H=$(new_home) || exit 2
inst --all > /dev/null
mkdir -p "$H/../palmface-outside.$$" && printf 'keep\n' > "$H/../palmface-outside.$$/victim.txt"
printf 'touch\t../palmface-outside.%s/victim.txt\tcopy\tabsent\t-\t-\tx\nmkdir\t../palmface-outside.%s\n' $$ $$ >> "$(MAN)"
printf 'touch\t/etc/hosts\tcopy\tabsent\t-\t-\tx\n' >> "$(MAN)"
out=$(uninst); rc=$?
check "a manifest path with .. or a leading / is refused with a warning, and nothing outside the home is touched" \
  '[ $rc -eq 1 ] && [ "$(cat "$H/../palmface-outside.$$/victim.txt")" = keep ] && [ "$(printf "%s" "$out" | grep -c "not a clean path inside your home")" = 3 ]' "$out"
rm -rf "$H/../palmface-outside.$$"
rm_home "$H"

echo "2. seeded home"
H=$(new_home) || exit 2
seed_home "$H"
mkdir -p "$H/dotfiles/linkdir"
ln -s dotfiles/linkdir "$H/linked" # a directory managed by a symlink
S0=$(snapshot "$H")
ZSHRC0=$(cat "$H/.zshrc")
out=$(inst --all); rc=$?
check "install exits 0" '[ $rc -eq 0 ]' "$out"
check_manifest "$H"
check "symlinked dotfile is left alone" '[ -L "$H/.tmux.conf" ] && [ "$(cat "$H/dotfiles/tmux.conf")" = "set -g mouse on" ]'
check "symlink skip prints the manual lines, markers on their own lines" 'printf "%s" "$out" | grep -q "skipped ~/.tmux.conf: ~/.tmux.conf is a symlink" && printf "%s\n" "$out" | grep -qx "    # <<< palmface:terminal <<<"' "$out"
check "nothing is written through a symlinked parent dir" '[ ! -e "$H/dotfiles/linkdir/note.txt" ] && printf "%s" "$out" | grep -q "skipped ~/linked/note.txt: ~/linked is a symlink"' "$out"
check "user zshrc kept, newline added, block appended once" '[ "$(head -n3 "$H/.zshrc")" = "$ZSHRC0" ] && [ "$(count "$H/.zshrc" "# >>> palmface:terminal >>>")" = 1 ]' "$(cat "$H/.zshrc")"
check "json merge: user scalar wins" 'jq -e ".model == \"sonnet\"" "$H/.claude/settings.json" >/dev/null'
check "json merge: kit key added" 'jq -e ".statusLine.type == \"command\"" "$H/.claude/settings.json" >/dev/null'
check "json merge: arrays unioned, no duplicates" 'jq -e ".permissions.allow == [\"Bash(ls:*)\", \"Read\"]" "$H/.claude/settings.json" >/dev/null' "$(cat "$H/.claude/settings.json")"
BK=$(awk -F'\t' '$1 == "touch" && $2 == ".claude/agents/helper.md" { print $5 }' "$(MAN)")
check "replaced user file backed up byte-exact" '[ -n "$BK" ] && [ "$(cat "$H/.palmface-backup/$BK")" = "my own helper" ]'
check "write into a dir with spaces" '[ -f "$H/Library/Application Support/Some App/palmface.txt" ]'
S1=$(snapshot "$H")
out=$(inst --all)
S=$(snapshot "$H")
check "second install changes nothing" '[ "$S" = "$S1" ]' "$(snap_diff "$S1" "$S")"
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "uninstall restores the seeded home exactly (modes too)" '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
rm_home "$H"

echo "3. kit source changes between installs"
H=$(new_home) || exit 2
seed_home "$H"
S0=$(snapshot "$H")
inst --all > /dev/null
cp "$T/vibes.zsh" "$FIX/vibes.orig"; cp "$T/zshrc.block" "$FIX/block.orig"
printf 'echo vibes v2\n' > "$T/vibes.zsh"
printf 'source ~/.config/palmface/zsh/vibes.zsh  # v2\n' > "$T/zshrc.block"
out=$(inst --all); rc=$?
check "re-install with new sources exits 0" '[ $rc -eq 0 ]' "$out"
check "kit file updated" '[ "$(cat "$H/.config/palmface/zsh/vibes.zsh")" = "echo vibes v2" ]'
check "block replaced in place, still once" '[ "$(count "$H/.zshrc" "# >>> palmface:terminal >>>")" = 1 ] && grep -q "# v2" "$H/.zshrc"' "$(cat "$H/.zshrc")"
check_manifest "$H"
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "uninstall still restores the originals exactly" '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
mv "$FIX/vibes.orig" "$T/vibes.zsh"; mv "$FIX/block.orig" "$T/zshrc.block"
rm_home "$H"

echo "4. user edits after install"
H=$(new_home) || exit 2
seed_home "$H"
inst --all > /dev/null
printf 'my tweak\n' >> "$H/.config/palmface/zsh/vibes.zsh"
out=$(inst --all)
check "re-install stashes an edited kit file first" 'f=$(ls "$H"/.palmface-backup/*/edited/.config/palmface/zsh/vibes.zsh 2>/dev/null) && grep -q "my tweak" "$f"' "$out"
check "re-install then restores the kit version" '[ "$(cat "$H/.config/palmface/zsh/vibes.zsh")" = "echo vibes" ]'
printf 'my tweak again\n' >> "$H/.config/palmface/zsh/vibes.zsh"
printf "alias gs='git status'\n" >> "$H/.zshrc"
jq '.theme = "dark"' "$H/.claude/settings.json" > "$H/s.tmp" && mv "$H/s.tmp" "$H/.claude/settings.json"
out=$(uninst); rc=$?
check "uninstall exits 0" '[ $rc -eq 0 ]' "$out"
check "dotfile keeps the user's later edit, loses the block" 'grep -qxF "alias gs='"'"'git status'"'"'" "$H/.zshrc" && ! grep -q "palmface:" "$H/.zshrc" && [ "$(head -n1 "$H/.zshrc")" = "# my zshrc" ]' "$(cat "$H/.zshrc")"
check "edited kit file saved under kept/ and removed" '[ ! -e "$H/.config/palmface" ] && grep -q "my tweak again" "$H"/.palmface-backup/uninstall-*/kept/.config/palmface/zsh/vibes.zsh'
check "edited settings.json loses only what Palmface added" 'jq -e ".theme == \"dark\" and .model == \"sonnet\" and (has(\"statusLine\") | not) and .permissions.allow == [\"Bash(ls:*)\"]" "$H/.claude/settings.json" >/dev/null' "$out$(cat "$H/.claude/settings.json")"
check "the settings.json it rewrote is kept first" 'jq -e ".statusLine" "$H"/.palmface-backup/uninstall-*/kept/.claude/settings.json >/dev/null'
check "state dir kept, manifest retired" '[ -d "$H/.palmface-backup" ] && [ ! -f "$(MAN)" ] && ls "$H"/.palmface-backup/manifest.uninstalled-*.tsv >/dev/null 2>&1'
out=$(uninst); rc=$?
check "a second uninstall has nothing to do" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -q "nothing to uninstall"' "$out"
rm_home "$H"

echo "5. crash mid-install"
H=$(new_home) || exit 2
seed_home "$H"
chmod 555 "$H/Library/Application Support/Some App" # the 7th terminal entry cannot be written
S0=$(snapshot "$H")
out=$(inst --all); rc=$?
check "install fails" '[ $rc -ne 0 ]' "$out"
check "some files were written before the failure" '[ -f "$H/.config/palmface/zsh/vibes.zsh" ]'
check "the uninstaller is in place even though install failed" '[ -x "$H/.palmface-backup/uninstall.sh" ]'
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "uninstall after a crash restores the pre-install home" '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
rm_home "$H"

echo "6. written but never recorded done (crash between write and record)"
H=$(new_home) || exit 2
seed_home "$H"
ZSHRC_SHA=$(shasum -a 256 < "$H/.zshrc")
inst --all > /dev/null
grep -v "^done$(printf '\t').zshrc$(printf '\t')" "$(MAN)" > "$H/m.tmp"; mv "$H/m.tmp" "$(MAN)"
out=$(uninst); rc=$?
check "the original comes back" '[ $rc -eq 0 ] && [ "$(shasum -a 256 < "$H/.zshrc")" = "$ZSHRC_SHA" ]' "$out"
check "the unrecorded version is kept, not lost" 'grep -q "palmface:terminal" "$H"/.palmface-backup/uninstall-*/kept/.zshrc'
rm_home "$H"

echo "6b. a lost done is repaired by the next install"
H=$(new_home) || exit 2
seed_home "$H"
S0=$(snapshot "$H")
inst --all > /dev/null
grep -v "^done$(printf '\t').zshrc$(printf '\t')" "$(MAN)" > "$H/m.tmp"; mv "$H/m.tmp" "$(MAN)"
inst --all > /dev/null
n_done=$(awk -F'\t' '$1 == "done" && $2 == ".zshrc"' "$(MAN)" | wc -l | tr -d ' ')
check "the next install records it again" '[ "$n_done" = 1 ]'
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "and uninstall is exact again" '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
rm_home "$H"

echo "7. bad input"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
bad_line() { # description, layer.tsv line
  printf '%s\n' "$2" > "$FIX/extras/layer.tsv"
  out=$(inst --extras); rc=$?
  S=$(snapshot "$H")
  check "rejects $1, writes nothing" '[ $rc -ne 0 ] && [ "$S" = "$S0" ]' "$out"
}
printf 'x\n' > "$FIX/extras/x.txt"
bad_line "an absolute dest"     "$(printf 'copy\tx.txt\t/etc/x')"
bad_line "a ~ dest"             "$(printf 'copy\tx.txt\t~/x')"
bad_line "a .. dest"            "$(printf 'copy\tx.txt\t.config/../../x')"
bad_line "a .. src"             "$(printf 'copy\t../install.sh\t.x')"
bad_line "an unknown mode"      "$(printf 'link\tx.txt\t.x')"
bad_line "a missing src"        "$(printf 'copy\tnope.txt\t.x')"
bad_line "a two-field line"     "$(printf 'copy\tx.txt')"
bad_line "a block into JSON"    "$(printf 'block\tx.txt\t.claude/settings.json')"
bad_line "a non-object json"    "$(printf 'json\tx.txt\t.claude/settings.json')"
bad_line "a post with a dest"   "$(printf 'post\tx.txt\t.x')"
bad_line "two copies to one dest" "$(printf 'copy\tx.txt\t.x\ncopy\tx.txt\t.x')"
bad_line "two blocks from one layer into one file" "$(printf 'block\tx.txt\t.zshrc\nblock\tx.txt\t.zshrc')"
printf '# empty\n' > "$FIX/extras/layer.tsv"
out=$(inst --extras); rc=$?
check "an empty layer is a no-op" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -q "nothing to install"' "$out"
out=$(inst); rc=$?
check "no flags exits 2" '[ $rc -eq 2 ]'
out=$(inst --bogus); rc=$?
check "unknown flag exits 2" '[ $rc -eq 2 ]'
out=$(inst --dry-run); rc=$?
check "dry-run without a layer exits 2" '[ $rc -eq 2 ]'
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "uninstall with no manifest is a no-op" '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "$out"
rm_home "$H"

echo "9. user edits, then a kit update, then uninstall"
H=$(new_home) || exit 2
seed_home "$H"
inst --all > /dev/null
printf "alias gs='git status'\n" >> "$H/.zshrc"
jq '.theme = "dark"' "$H/.claude/settings.json" > "$H/s.tmp" && mv "$H/s.tmp" "$H/.claude/settings.json"
cp "$T/zshrc.block" "$FIX/block.orig"; cp "$C/settings.json" "$FIX/settings.orig"
printf 'source ~/.config/palmface/zsh/vibes.zsh  # v2\n' > "$T/zshrc.block"
jq -c '.env = {"PALMFACE": "1"}' "$FIX/settings.orig" > "$C/settings.json"
out=$(inst --all); rc=$?
check "re-install with new kit content exits 0" '[ $rc -eq 0 ]' "$out"
n_edit=$(awk -F'\t' '$1 == "edited" && ($2 == ".zshrc" || $2 == ".claude/settings.json")' "$(MAN)" | wc -l | tr -d ' ')
check "re-install records that the user edited both files" '[ "$n_edit" = 2 ]'
out=$(uninst); rc=$?
check "the dotfile edit survives a kit update + uninstall" '[ $rc -eq 0 ] && grep -qxF "alias gs='"'"'git status'"'"'" "$H/.zshrc" && ! grep -q "palmface:" "$H/.zshrc"' "$out$(cat "$H/.zshrc")"
check "the settings edit survives; old and new Palmface keys are gone" 'jq -e ".theme == \"dark\" and .model == \"sonnet\" and (has(\"statusLine\") | not) and (has(\"env\") | not) and .permissions.allow == [\"Bash(ls:*)\"]" "$H/.claude/settings.json" >/dev/null' "$out$(cat "$H/.claude/settings.json")"
mv "$FIX/block.orig" "$T/zshrc.block"; mv "$FIX/settings.orig" "$C/settings.json"
rm_home "$H"

echo "10. stashes survive an otherwise exact uninstall"
H=$(new_home) || exit 2
seed_home "$H"
S0=$(snapshot "$H" | grep -v '\./\.palmface-backup')
inst --all > /dev/null
printf 'my tweak\n' >> "$H/.config/palmface/zsh/vibes.zsh"
inst --all > /dev/null # stashes the tweak under edited/, puts the kit version back
out=$(uninst); rc=$?
S=$(snapshot "$H" | grep -v '\./\.palmface-backup')
check "everything outside the state dir is back exactly" '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
check "the edit install stashed is still there" 'grep -q "my tweak" "$H"/.palmface-backup/*/edited/.config/palmface/zsh/vibes.zsh' "$out"
inst --all > /dev/null
out=$(uninst); rc=$?
check "a later exact uninstall keeps the earlier stash and records" '[ $rc -eq 0 ] && grep -q "my tweak" "$H"/.palmface-backup/*/edited/.config/palmface/zsh/vibes.zsh && ls "$H"/.palmface-backup/manifest.uninstalled-*.tsv >/dev/null 2>&1' "$out"
rm_home "$H"

echo "11. damaged and CRLF blocks"
H=$(new_home) || exit 2
seed_home "$H"
inst --all > /dev/null
grep -v '^# <<< palmface:terminal <<<$' "$H/.zshrc" > "$H/z.tmp"; cat "$H/z.tmp" > "$H/.zshrc"; rm "$H/z.tmp"
Z=$(shasum -a 256 < "$H/.zshrc")
out=$(uninst); rc=$?
check "a block missing its close marker is left alone, with a warning" '[ "$(shasum -a 256 < "$H/.zshrc")" = "$Z" ] && printf "%s" "$out" | grep -q "unbalanced Palmface marker"' "$out"
rm_home "$H"
H=$(new_home) || exit 2
seed_home "$H"
inst --all > /dev/null
awk '{ printf "%s\r\n", $0 }' "$H/.zshrc" > "$H/z.tmp"; cat "$H/z.tmp" > "$H/.zshrc"; rm "$H/z.tmp"
out=$(inst --all); rc=$?
check "re-install finds a CRLF block instead of adding a second one" '[ $rc -eq 0 ] && [ "$(grep -c "palmface:terminal >>>" "$H/.zshrc")" = 1 ]' "$out$(cat -v "$H/.zshrc")"
out=$(uninst); rc=$?
check "uninstall strips CRLF blocks and keeps the rest" '[ $rc -eq 0 ] && ! grep -q "palmface:" "$H/.zshrc" && grep -q "alias ll" "$H/.zshrc"' "$out$(cat -v "$H/.zshrc")"
check "the pre-strip file is kept" 'ls "$H"/.palmface-backup/uninstall-*/kept/.zshrc >/dev/null 2>&1'
rm_home "$H"

echo "12. settings created by Palmface, then edited"
H=$(new_home) || exit 2
inst --claude > /dev/null
jq '.theme = "dark"' "$H/.claude/settings.json" > "$H/s.tmp" && mv "$H/s.tmp" "$H/.claude/settings.json"
out=$(uninst); rc=$?
check "only the user's own key is left" '[ $rc -eq 0 ] && jq -e ". == {\"theme\": \"dark\"}" "$H/.claude/settings.json" >/dev/null' "$out$(cat "$H/.claude/settings.json" 2>&1)"
rm_home "$H"

echo "13. drop-if: a json line that leaves keys out when a variable says so"
printf '{"keep":1,"dropA":true,"dropB":{"x":true}}\n' > "$FIX/extras/drop.json"
DROP_LINE=$(printf 'json\tdrop.json\t.config/drop.json\tdrop-if:FIXTURE_DROP=off:dropA,dropB')
printf '# fixture: drop-if\n%s\n' "$DROP_LINE" > "$FIX/extras/layer.tsv"
D() { printf '%s' "$H/.config/drop.json"; }
H=$(new_home) || exit 2
S0=$(snapshot "$H")
out=$(inst --extras); rc=$?
check "drop-if not applied when the variable is unset: every key merged" \
  '[ $rc -eq 0 ] && jq -e ". == {\"keep\": 1, \"dropA\": true, \"dropB\": {\"x\": true}}" "$(D)" >/dev/null' "$out$(cat "$(D)" 2>&1)"
uninst > /dev/null
out=$(FIXTURE_DROP=on inst --extras); rc=$?
check "drop-if not applied when the variable differs: every key merged" \
  '[ $rc -eq 0 ] && jq -e "has(\"dropA\") and has(\"dropB\")" "$(D)" >/dev/null' "$out$(cat "$(D)" 2>&1)"
uninst > /dev/null
S=$(snapshot "$H")
check "drop-if: uninstall after an install with nothing dropped is exact" '[ "$S" = "$S0" ]' "$(snap_diff "$S0" "$S")"
out=$(FIXTURE_DROP=off inst --extras --dry-run); rc=$?
S=$(snapshot "$H")
check "drop-if applied in a dry run: writes nothing" '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
out=$(FIXTURE_DROP=off inst --extras); rc=$?
check "drop-if applied when the variable matches: those keys left out, the rest merged" \
  '[ $rc -eq 0 ] && jq -e ". == {\"keep\": 1}" "$(D)" >/dev/null' "$out$(cat "$(D)" 2>&1)"
check "drop-if: the kit json itself is untouched" 'jq -e "has(\"dropA\") and has(\"dropB\")" "$FIX/extras/drop.json" >/dev/null'
FR=$(awk -F'\t' '$1 == "kit" && $2 == ".config/drop.json" { print $3 }' "$(MAN)")
check "drop-if: the fragment kept for uninstall is what was merged" \
  '[ -n "$FR" ] && jq -e ". == {\"keep\": 1}" "$H/.palmface-backup/$FR" >/dev/null' "$FR"
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "drop-if: uninstall after a drop is exact" '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
rm_home "$H"
H=$(new_home) || exit 2
mkdir -p "$H/.config"
printf '{"mine":1}\n' > "$(D)"
FIXTURE_DROP=off inst --extras > /dev/null
jq '.dropA = true' "$(D)" > "$H/d.tmp" && mv "$H/d.tmp" "$(D)"
out=$(uninst); rc=$?
check "drop-if: a dropped key the user sets after install is theirs, and uninstall keeps it" \
  '[ $rc -eq 0 ] && jq -e ". == {\"mine\": 1, \"dropA\": true}" "$(D)" >/dev/null' "$out$(cat "$(D)" 2>&1)"
rm_home "$H"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
printf '# fixture: an unknown option\n%s\n' "$(printf 'json\tdrop.json\t.config/drop.json\tbogus:x')" > "$FIX/extras/layer.tsv"
out=$(inst --extras); rc=$?
S=$(snapshot "$H")
check "an unknown option in the 4th column dies, naming the layer and the line" \
  '[ $rc -ne 0 ] && printf "%s" "$out" | grep -qF "extras/layer.tsv:2: unknown option '"'"'bogus:x'"'"'" && [ "$S" = "$S0" ]' "$out"
bad_opt() { # description, layer.tsv line, the error it must give after "extras/layer.tsv:1: "
  printf '%s\n' "$2" > "$FIX/extras/layer.tsv"
  want="extras/layer.tsv:1: $3"
  out=$(inst --extras); rc=$?
  S=$(snapshot "$H")
  check "rejects $1 at its layer and line, writes nothing" \
    '[ $rc -ne 0 ] && [ "$S" = "$S0" ] && printf "%s" "$out" | grep -qF "$want"' "want: $want"$'\n'"got:  $out"
}
bad_opt "a drop-if on a copy line"           "$(printf 'copy\tdrop.json\t.x\tdrop-if:FIXTURE_DROP=off:dropA')" "drop-if works on json lines only"
bad_opt "a drop-if without a value"          "$(printf 'json\tdrop.json\t.x.json\tdrop-if:FIXTURE_DROP:dropA')" "want drop-if:VAR=VAL:key,key"
bad_opt "a drop-if with an empty value"      "$(printf 'json\tdrop.json\t.x.json\tdrop-if:FIXTURE_DROP=:dropA')" "drop-if: no value for FIXTURE_DROP"
bad_opt "a drop-if with a bad variable name" "$(printf 'json\tdrop.json\t.x.json\tdrop-if:FIX-DROP=off:dropA')" "drop-if: 'FIX-DROP' is not a variable name"
bad_opt "a drop-if with an empty key"        "$(printf 'json\tdrop.json\t.x.json\tdrop-if:FIXTURE_DROP=off:dropA,')" "drop-if: want one or more keys"
bad_opt "a drop-if naming keys the json lacks" "$(printf 'json\tdrop.json\t.x.json\tdrop-if:FIXTURE_DROP=off:nope,dropA,gone')" "drop-if names keys extras/drop.json does not have: nope,gone"
bad_opt "a TAB in the options column"         "$(printf 'json\tdrop.json\t.x.json\tdrop-if:FIXTURE_DROP=off:dropA\tmore')" "want mode<TAB>src<TAB>dest, then the options in one column, separated by spaces"
printf '# empty\n' > "$FIX/extras/layer.tsv"
rm_home "$H"

echo "13b. older-key: a json line that leaves NEW out when the user's own file has OLD and lacks NEW"
printf '{"keep":1,"old":true,"new":{"enabled":true}}\n' > "$FIX/extras/ok.json"
OK_JSON_SAME='{"keep":1,"old":true,"new":{"enabled":true}}'
ok_line() { printf '# fixture: older-key\n%s\n' "$(printf 'json\tok.json\t.config/ok.json\t%s' "$1")" > "$FIX/extras/layer.tsv"; }
O() { printf '%s' "$H/.config/ok.json"; }
# the fragments the manifest's kit lines store for the dest from the extras layer, one path per line
ok_frags() { awk -F'\t' '$1 == "kit" && $2 == ".config/ok.json" && $3 ~ /\/kit\/extras\// { print $3 }' "$(MAN)"; }
ok_lack() { local f n=0; for f in $(ok_frags); do n=$((n + 1)); jq -e --arg k "$1" 'has($k) | not' "$H/.palmface-backup/$f" > /dev/null || return 1; done; [ "$n" -ge 1 ]; }
ok_shas() { awk -F'\t' '$1 == "kit" && $2 == ".config/ok.json" && $3 ~ /\/kit\/extras\// { print $4 }' "$(MAN)" | sort -u | wc -l | tr -d ' '; }
# (the recorded shas too: two installs in one second share a fragment path, so cmp alone could compare a file with itself)
ok_same() { [ "$(ok_shas)" = 1 ] || return 1; local f first="" n=0; for f in $(ok_frags); do n=$((n + 1)); if [ -z "$first" ]; then first=$f; else cmp -s "$H/.palmface-backup/$first" "$H/.palmface-backup/$f" || return 1; fi; done; [ "$n" -ge 1 ]; }
rest_of() { grep -Ev ' \./\.palmface-backup(/|$)| \./\.config/ok\.json$'; }
ok_user() { H=$(new_home) || exit 2; mkdir -p "$H/.config"; printf '%s\n' "$1" > "$(O)"; S0=$(snapshot "$H"); } # a home whose ok.json is $1

ok_line "older-key:old:new"
ok_user '{"old":false}'
out=$(inst --extras); rc=$?
check "older-key: a file with OLD and no NEW gets no NEW, keeps its OLD, gains the rest" \
  '[ $rc -eq 0 ] && jq -e ". == {\"old\": false, \"keep\": 1}" "$(O)" >/dev/null' "$out$(cat "$(O)" 2>&1)"
check "older-key: the fragment kept for uninstall lacks NEW" 'ok_lack new' "$(ok_frags)"
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "older-key: uninstall after a trim is exact" '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
rm_home "$H"
ok_user '{"other":1}'
out=$(inst --extras); rc=$?
check "older-key: a file with neither key gets both keys" \
  '[ $rc -eq 0 ] && jq -e ".old == true and .new == {\"enabled\": true} and .other == 1 and .keep == 1" "$(O)" >/dev/null' "$out$(cat "$(O)" 2>&1)"
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "older-key: uninstall after a file with neither key is exact" '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
rm_home "$H"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
out=$(inst --extras); rc=$?
check "older-key: no file at all gets both keys" \
  '[ $rc -eq 0 ] && jq -e ". == {\"keep\": 1, \"old\": true, \"new\": {\"enabled\": true}}" "$(O)" >/dev/null' "$out$(cat "$(O)" 2>&1)"
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "older-key: uninstall after no file at all is exact" '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
rm_home "$H"

# the two options together, in the one canonical order
ok_line "drop-if:FIXTURE_DROP=off:keep older-key:old:new"
ok_user '{"old":false}'
out=$(FIXTURE_DROP=off inst --extras); rc=$?
check "drop-if then older-key applies both: the merged file has neither keep nor new" \
  '[ $rc -eq 0 ] && jq -e ". == {\"old\": false}" "$(O)" >/dev/null' "$out$(cat "$(O)" 2>&1)"
check "drop-if then older-key applies both: the stored fragment lacks keep and new" \
  'ok_lack keep && ok_lack new && jq -e ". == {\"old\": true}" "$H/.palmface-backup/$(ok_frags | head -1)" >/dev/null' "$(ok_frags)"
check "drop-if then older-key: the kit's own json is untouched" '[ "$(jq -c . "$FIX/extras/ok.json")" = "$OK_JSON_SAME" ]' "$(cat "$FIX/extras/ok.json")"
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "drop-if then older-key: uninstall exact" '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
rm_home "$H"
ok_line "drop-if:FIXTURE_DROP=off:new older-key:old:new"
H=$(new_home) || exit 2
out=$(FIXTURE_DROP=off inst --extras); rc=$?
check "drop-if dropping the same key older-key names: older-key checks the original kit file, so install does not die" \
  '[ $rc -eq 0 ] && jq -e ". == {\"keep\": 1, \"old\": true}" "$(O)" >/dev/null' "$out$(cat "$(O)" 2>&1)"
rm_home "$H"

# the grammar (stress-test B3): one canonical order, each option at most once
ok_line "older-key:old:new"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
bad_opt "older-key before drop-if"           "$(printf 'json\tok.json\t.x.json\tolder-key:old:new drop-if:FIXTURE_DROP=off:keep')" "drop-if must come before older-key"
bad_opt "drop-if given twice"                "$(printf 'json\tok.json\t.x.json\tdrop-if:FIXTURE_DROP=off:keep drop-if:FIXTURE_DROP=off:new')" "drop-if given twice"
bad_opt "older-key given twice"              "$(printf 'json\tok.json\t.x.json\tolder-key:old:new older-key:old:new')" "older-key given twice"
bad_opt "an older-key on a copy line"        "$(printf 'copy\tok.json\t.x\tolder-key:old:new')" "older-key works on json lines only"
bad_opt "an older-key with one name"         "$(printf 'json\tok.json\t.x.json\tolder-key:onlyone')" "want older-key:OLD:NEW"
bad_opt "an older-key naming a key the json lacks" "$(printf 'json\tok.json\t.x.json\tolder-key:old:nope')" "older-key names a key extras/ok.json does not have: nope"
bad_opt "an unknown option, and its message names both options in order" "$(printf 'json\tok.json\t.x.json\tbogus:x')" "unknown option 'bogus:x' (the options are drop-if:VAR=VAL:key,key, then older-key:OLD:NEW)"
printf '# empty\n' > "$FIX/extras/layer.tsv"
rm_home "$H"

# B4 (stress-test): the rule reads the pre-install original, never the live file.
# B4: the file has OLD only; install; the user adds NEW; re-install; uninstall.
ok_line "older-key:old:new"
ok_user '{"old":false}'
inst --extras > /dev/null
jq '.new={"enabled":true}' "$(O)" > "$H/o.tmp" && mv "$H/o.tmp" "$(O)"
inst --extras > /dev/null
check "B4 every extras-layer fragment stored for the dest lacks NEW" 'ok_lack new' "$(ok_frags)"
check "B4 the stored fragments are byte-identical (cmp)" 'ok_same' "$(ok_frags)"
out=$(uninst); rc=$?
check "B4 uninstall exits 0" '[ $rc -eq 0 ]' "$out"
check "B4 the dest is the original plus the user's NEW, nothing else" \
  'jq -e ". == {\"old\": false, \"new\": {\"enabled\": true}}" "$(O)" >/dev/null' "$(cat "$(O)" 2>&1)"
check "B4 every other path in the home equals the pre-install snapshot (ignoring .palmface-backup and the dest)" \
  '[ "$(snapshot "$H" | rest_of)" = "$(printf "%s\n" "$S0" | rest_of)" ]' "$(snap_diff "$(printf "%s\n" "$S0" | rest_of)" "$(snapshot "$H" | rest_of)")"
rm_home "$H"

# B4, the re-install writes: the user also removes one key Palmface merged (keep), so the re-install
# must write and store a fragment computed by the rule (it fails if older-key reads the live file).
ok_user '{"old":false}'
inst --extras > /dev/null
jq '.new={"enabled":true} | del(.keep)' "$(O)" > "$H/o.tmp" && mv "$H/o.tmp" "$(O)"
inst --extras > /dev/null
check "B4, the re-install writes: the removed key came back (so the re-install did write)" 'jq -e ".keep == 1" "$(O)" >/dev/null' "$(cat "$(O)" 2>&1)"
check "B4, the re-install writes: every extras-layer fragment stored for the dest lacks NEW" 'ok_lack new' "$(ok_frags)"
check "B4, the re-install writes: the stored fragments are byte-identical (cmp)" 'ok_same' "$(ok_frags)"
out=$(uninst); rc=$?
check "B4, the re-install writes: uninstall exits 0" '[ $rc -eq 0 ]' "$out"
check "B4, the re-install writes: the dest is the original plus the user's NEW, nothing else" \
  'jq -e ". == {\"old\": false, \"new\": {\"enabled\": true}}" "$(O)" >/dev/null' "$(cat "$(O)" 2>&1)"
check "B4, the re-install writes: every other path in the home equals the pre-install snapshot (ignoring .palmface-backup and the dest)" \
  '[ "$(snapshot "$H" | rest_of)" = "$(printf "%s\n" "$S0" | rest_of)" ]' "$(snap_diff "$(printf "%s\n" "$S0" | rest_of)" "$(snapshot "$H" | rest_of)")"
rm_home "$H"
printf '# empty\n' > "$FIX/extras/layer.tsv"

echo "8. the guard"
( guard_home "$REAL_HOME" ) 2> /dev/null; rc=$?
check "refuses the real home" '[ $rc -ne 0 ]'
( guard_home "$REAL_HOME/Projects" ) 2> /dev/null; rc=$?
check "refuses a dir inside the real home" '[ $rc -ne 0 ]'
( guard_home "/tmp/elsewhere" ) 2> /dev/null; rc=$?
check "refuses a dir outside \$TMPDIR" '[ $rc -ne 0 ]'
( guard_home "$TMP_ROOT/not-a-palmface-home" ) 2> /dev/null; rc=$?
check "refuses a \$TMPDIR dir it did not create" '[ $rc -ne 0 ]'

echo "14. note lines in the manifest: every reader ignores them, uninstall stays exact"
printf '# fixture: copy\ncopy\tx.txt\t.config/x.txt\n' > "$FIX/extras/layer.tsv"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
out=$(inst --extras); rc=$?
printf 'note\tformat\t2\nnote\tpath-block\t1\nnote\tfuture-key\tx\n' >> "$(MAN)"
check_manifest "$H"
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "note lines (known and unknown) in the manifest: uninstall exits 0 and the home equals the pre-install snapshot" \
  '[ $rc -eq 0 ] && [ "$S" = "$S0" ]' "rc=$rc $out
$(snap_diff "$S0" "$S")"
rm_home "$H"

echo "14b. layer selection: --cmux is in --all, the opt-in --rows (OPT_LAYERS) never is"
mkdir -p "$FIX/rows" "$FIX/cmux"
cp "$KIT"/tests/fixtures/layers/undo-demo/* "$FIX/rows/"
printf 'cmux demo\n' > "$FIX/cmux/demo.txt"
printf '# fixture cmux layer\ncopy\tdemo.txt\t.config/cmux-demo/demo.txt\n' > "$FIX/cmux/layer.tsv"
H=$(new_home) || exit 2
out=$(inst --all --dry-run); rc=$?
check "OPT_LAYERS: --all --dry-run plans no line from the opt-in rows layer" '[ $rc -eq 0 ] && ! printf "%s" "$out" | grep -qF "undo-demo" && ! printf "%s" "$out" | grep -qF "rows/post.sh"' "$out"
check "--all plans the cmux layer, after the other layers' files" '[ "$(printf "%s\n" "$out" | grep "^would copy" | tail -n 1)" = "would copy  ~/.config/cmux-demo/demo.txt" ]' "$out"
mkdir -p "$H/.config/palmface/cmux/bin"; : > "$H/.config/palmface/cmux/bin/palmface-rows"; chmod 755 "$H/.config/palmface/cmux/bin/palmface-rows" # the cmux layer is installed
out=$(inst --rows --dry-run); rc=$?
check "OPT_LAYERS: --rows alone plans only the rows layer" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -qF "would copy  ~/.config/undo-demo/file.txt" && printf "%s" "$out" | grep -qF "would run  rows/post.sh" && ! printf "%s" "$out" | grep -qF -e "vibes.zsh" -e "cmux-demo" -e "CLAUDE.md"' "$out"
out=$(inst --all --rows --dry-run); rc=$?
check "OPT_LAYERS: --rows beside --all plans both" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -qF "undo-demo/file.txt" && printf "%s" "$out" | grep -qF "vibes.zsh" && printf "%s" "$out" | grep -qF "cmux-demo"' "$out"
out=$(inst --cmux --dry-run); rc=$?
check "--cmux alone plans only the cmux layer" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -qF "cmux-demo/demo.txt" && ! printf "%s" "$out" | grep -qF -e "vibes.zsh" -e "undo-demo" -e "CLAUDE.md"' "$out"
out=$(inst --claude --dry-run); rc=$?
check "--claude still plans its own layers only (not cmux, not rows)" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -qF "CLAUDE.md" && ! printf "%s" "$out" | grep -qF -e "vibes.zsh" -e "cmux-demo" -e "undo-demo"' "$out"
out=$(kit_run "$FIX" "$H" install.sh --help 2>&1)
check "the usage text names --cmux, and --rows as opt-in (OPT_LAYERS)" 'printf "%s" "$out" | grep -qF -- "--cmux" && printf "%s" "$out" | grep -F -- "--rows" | grep -qF "opt-in"' "$out"
rm_home "$H"

echo "14c. the undo hook: a post script registers an undo script; uninstall runs its backup copy first"
UNDO_DEMO_LOG=$(mktemp "$TMP_ROOT/palmface-undo-log.XXXXXX") || exit 2
export UNDO_DEMO_LOG
UCOPY=".palmface-backup/undo/rows/post.sh"
hooks() { awk -F'\t' '$1 == "hook"' "$(MAN)"; }
H=$(new_home) || exit 2
S0=$(snapshot "$H")
: > "$UNDO_DEMO_LOG"
out=$(inst --cmux --rows); rc=$?
check "undo hook: install records 'hook undo' with the backup copy's path and the label" '[ $rc -eq 0 ] && [ "$(cat "$UNDO_DEMO_LOG")" = post ] && [ "$(hooks)" = "$(printf "hook\tundo\t%s\tcom.example.undo-demo" "$UCOPY")" ]' "$out
$(cat "$(MAN)" 2>&1)"
check "undo hook: the script is copied to ~/.palmface-backup/undo/<layer>/, mode 755" '[ -f "$H/$UCOPY" ] && cmp -s "$H/$UCOPY" "$FIX/rows/post.sh" && [ "$(stat -f %Lp "$H/$UCOPY")" = 755 ]' "$(ls -lR "$H/.palmface-backup" 2>&1)"
out=$(inst --cmux --rows); rc=$?
check "undo hook: a second install records the hook once" '[ $rc -eq 0 ] && [ "$(hooks | wc -l | tr -d " ")" = 1 ]' "$(hooks)"
S1=$(snapshot "$H")
: > "$UNDO_DEMO_LOG"
out=$(uninst --dry-run); rc=$?
S=$(snapshot "$H")
check "undo hook: uninstall --dry-run prints 'would run <copy> --undo' and runs and writes nothing" '[ $rc -eq 0 ] && printf "%s" "$out" | grep "would run" | grep -qF "$UCOPY --undo" && [ ! -s "$UNDO_DEMO_LOG" ] && [ "$S" = "$S1" ]' "$out$(cat "$UNDO_DEMO_LOG")"
: > "$UNDO_DEMO_LOG"
out=$(printf 'a line on stdin\n' | uninst); rc=$?
S=$(snapshot "$H")
check "undo hook: uninstall runs the undo before the files are removed, with PALMFACE_UNDO=1 and stdin closed" '[ $rc -eq 0 ] && [ "$(cat "$UNDO_DEMO_LOG")" = "undo PALMFACE_UNDO=1 file=present stdin=closed" ]' "$out
$(cat "$UNDO_DEMO_LOG")"
check "undo hook: after uninstall the home equals the pre-install snapshot (undo/ removed too)" '[ "$S" = "$S0" ]' "$out
$(snap_diff "$S0" "$S")"
rm_home "$H"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
inst --cmux --rows > /dev/null
: > "$UNDO_DEMO_LOG"
mv "$FIX" "$FIX.away"
out=$(kit_run "$H/.palmface-backup" "$H" uninstall.sh 2>&1); rc=$?
mv "$FIX.away" "$FIX"
S=$(snapshot "$H")
check "undo hook: with the clone moved away, uninstall from ~/.palmface-backup still runs the registered undo" '[ $rc -eq 0 ] && [ "$(cat "$UNDO_DEMO_LOG")" = "undo PALMFACE_UNDO=1 file=present stdin=closed" ] && [ "$S" = "$S0" ]' "$out
$(cat "$UNDO_DEMO_LOG")
$(snap_diff "$S0" "$S")"
rm_home "$H"
H=$(new_home) || exit 2
inst --cmux --rows > /dev/null
rm -f "$H/$UCOPY"
: > "$UNDO_DEMO_LOG"
out=$(uninst); rc=$?
check "undo hook: a missing undo script warns (naming it and the label) and the rest of uninstall completes" '[ $rc -eq 0 ] && printf "%s" "$out" | grep "warning" | grep -qF "$UCOPY" && printf "%s" "$out" | grep "warning" | grep -qF "com.example.undo-demo" && [ ! -e "$H/.config/undo-demo/file.txt" ] && [ ! -s "$UNDO_DEMO_LOG" ]' "$out"
rm_home "$H"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
inst --cmux --rows > /dev/null
awk -F'\t' '$1 != "hook"' "$(MAN)" > "$H/m.tmp" && mv "$H/m.tmp" "$(MAN)"
: > "$UNDO_DEMO_LOG"
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "undo hook: an old-format manifest without hook rows still uninstalls exactly, no undo runs" '[ $rc -eq 0 ] && [ ! -s "$UNDO_DEMO_LOG" ] && [ "$S" = "$S0" ]' "$out
$(snap_diff "$S0" "$S")"
rm_home "$H"
H=$(new_home) || exit 2
inst --cmux --rows > /dev/null
printf '#!/bin/bash\necho planted >> "$UNDO_DEMO_LOG"\n' > "$H/planted.sh"
rm -f "$H/$UCOPY"; ln -s "$H/planted.sh" "$H/$UCOPY"
: > "$UNDO_DEMO_LOG"
out=$(uninst); rc=$?
check "undo hook: an undo copy that is a symlink is never run, with a warning" '[ ! -s "$UNDO_DEMO_LOG" ] && printf "%s" "$out" | grep "warning" | grep -qF "symlink" && [ ! -e "$H/.config/undo-demo/file.txt" ]' "$out
$(cat "$UNDO_DEMO_LOG")"
rm_home "$H"
H=$(new_home) || exit 2
out=$(UNDO_DEMO_REGISTER=rows/no-such-undo.sh inst --cmux --rows); rc=$?
check "undo hook: a registered path that is not a file in the kit warns and records nothing" '[ $rc -eq 0 ] && printf "%s" "$out" | grep "warning" | grep -qF "rows/no-such-undo.sh" && [ -z "$(hooks)" ] && [ ! -e "$H/.palmface-backup/undo" ]' "$out
$(hooks)"
rm_home "$H"
rm -f "$UNDO_DEMO_LOG"; unset UNDO_DEMO_LOG
rm -rf "$FIX/rows" "$FIX/cmux"

echo "15. jsonc: a fragment with comments spliced into a user's JSONC file, text-preserving, reversible"
# The checks below read results through the helper too. /usr/bin/python3 is only an installer
# stub until the Command Line Tools are there: never call it then (the installs skip the row).
TPY=${PALMFACE_PYTHON:-/usr/bin/python3}
if [ -z "${PALMFACE_PYTHON:-}" ] && ! xcode-select -p > /dev/null 2>&1; then
  printf '  skip  jsonc: no Python 3 (the Command Line Tools are missing), section 15 not run\n'
  summary "framework"; exit $?
fi
mkdir -p "$FIX/tools" "$FIX/statusline"
cp "$KIT/tools/jsonc.py" "$FIX/tools/"
cp "$KIT/tests/fixtures/layers/jsonc-demo/cmux.fragment.jsonc" "$FIX/extras/"
SAMPLE="$KIT/tests/fixtures/cmux/cmux.sample.jsonc"
D() { printf '%s' "$H/.config/demo/cmux.json"; }
jlay() { printf '# fixture: jsonc\n%s\n' "$1" > "$FIX/extras/layer.tsv"; } # the layer.tsv body (TABs as \t in printf)
JROW=$(printf 'jsonc\tcmux.fragment.jsonc\t.config/demo/cmux.json')
jv() { "$TPY" -I -B "$KIT/tools/jsonc.py" strip "$1" | jq -e "$2" > /dev/null; } # file, jq test on its comment-free JSON
add_user_key() { awk '{ print } /^\{$/ && !d { print "  \"myKey\": 7,"; d = 1 }' "$(D)" > "$H/j.tmp" && mv "$H/j.tmp" "$(D)"; }
jlay "$JROW"

echo "15a. jsonc into the user's file: comments kept, the user's scalar wins, a second install is a no-op"
H=$(new_home) || exit 2
mkdir -p "$H/.config/demo"; cp "$SAMPLE" "$(D)"
S0=$(snapshot "$H")
out=$(inst --extras --dry-run); rc=$?
S=$(snapshot "$H")
check "jsonc --dry-run prints 'would jsonc' and writes nothing" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -qF "would jsonc  ~/.config/demo/cmux.json" && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
out=$(inst --extras); rc=$?
check "jsonc install exits 0 and reports a jsonc write" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -qF "jsonc  ~/.config/demo/cmux.json"' "$out"
check "jsonc install keeps the user's // and /* */ comments" 'grep -qF "demo.hello" "$(D)" && grep -qF "// I set this myself" "$(D)" && grep -qF "/* one action of my own */" "$(D)" && grep -qF "// my demo settings" "$(D)"' "$(cat "$(D)")"
check "jsonc install: the user's scalar wins over the fragment's" 'jv "$(D)" ".sidebar.width == 300 and .sidebar.showBadge == true"' "$(cat "$(D)")"
check "jsonc install adds the kit action and key, and keeps the user's action" 'jv "$(D)" ".actions[\"demo.hello\"].command == \"echo hello\" and .actions[\"user.mine\"].command == \"echo mine\" and .sidebar.showBadge == true"' "$(cat "$(D)")"
check "jsonc install: the result is valid JSONC (the helper validates it)" 'grep -qF "demo.hello" "$(D)" && "$TPY" -I -B "$KIT/tools/jsonc.py" validate "$(D)"'
check_manifest "$H"
S1=$(snapshot "$H")
out=$(inst --extras); rc=$?
S=$(snapshot "$H")
check "jsonc second install changes nothing (sha idempotent) and says already up to date" '[ $rc -eq 0 ] && [ "$S" = "$S1" ] && printf "%s" "$out" | grep -qF "already up to date" && printf "%s" "$out" | grep -qF "0 written"' "$out$(snap_diff "$S1" "$S")"
check "jsonc install copies the helper next to the uninstaller" '[ -f "$H/.palmface-backup/jsonc.py" ] && cmp -s "$H/.palmface-backup/jsonc.py" "$KIT/tools/jsonc.py"'
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "jsonc untouched file is restored byte for byte, and snap_diff of the home is empty (no exclusions)" '[ $rc -eq 0 ] && [ "$S1" != "$S0" ] && cmp -s "$(D)" "$SAMPLE" && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
rm_home "$H"

echo "15b. jsonc into an absent file: the fragment as is"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
out=$(inst --extras); rc=$?
S1=$(snapshot "$H")
check "jsonc into an absent dest writes the fragment verbatim, with its \$schema and its comment" '[ $rc -eq 0 ] && cmp -s "$(D)" "$FIX/extras/cmux.fragment.jsonc" && grep -qF "\"\$schema\"" "$(D)" && grep -qF "// demo fragment" "$(D)"' "$out$(cat "$(D)" 2>&1)"
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "jsonc created by the kit and untouched: uninstall leaves the home exactly as it was" '[ $rc -eq 0 ] && [ "$S1" != "$S0" ] && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
rm_home "$H"

echo "15c. jsonc edited after install: the user's edit stays, only the kit's keys go"
H=$(new_home) || exit 2
mkdir -p "$H/.config/demo"; cp "$SAMPLE" "$(D)"
inst --extras > /dev/null
add_user_key
HAD=n; [ -f "$(MAN)" ] && HAD=y
out=$(uninst); rc=$?
check "jsonc edited after install: uninstall exits 0, keeps the user's new key, action, scalar and comments" '[ "$HAD" = y ] && [ $rc -eq 0 ] && printf "%s" "$out" | grep -qF "cleaned" && jv "$(D)" ".myKey == 7 and .sidebar.width == 300 and (.actions | has(\"user.mine\"))" && grep -qF "// I set this myself" "$(D)"' "$out$(cat "$(D)" 2>&1)"
check "jsonc edited after install: the kit's keys are gone from the file" 'grep -qF "myKey" "$(D)" && [ "$HAD" = y ] && ! grep -qF "demo.hello" "$(D)" && ! grep -qF "showBadge" "$(D)" && "$TPY" -I -B "$KIT/tools/jsonc.py" validate "$(D)"' "$(cat "$(D)")"
rm_home "$H"
H=$(new_home) || exit 2
inst --extras > /dev/null
add_user_key
HAD=n; [ -f "$(MAN)" ] && HAD=y
out=$(uninst); rc=$?
check "jsonc created by the kit then edited: the user's key survives, the kit's keys do not" '[ "$HAD" = y ] && [ $rc -eq 0 ] && jv "$(D)" ".myKey == 7 and (has(\"actions\") | not) and (has(\"sidebar\") | not)"' "$out$(cat "$(D)" 2>&1)"
rm_home "$H"

H=$(new_home) || exit 2
mkdir -p "$H/.config/demo"; cp "$SAMPLE" "$(D)"
inst --extras > /dev/null
add_user_key
S1=$(snapshot "$H")
out=$(uninst --dry-run); rc=$?
S=$(snapshot "$H")
check "jsonc uninstall --dry-run says 'would clean' and changes nothing" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -qF "would clean    ~/.config/demo/cmux.json" && [ "$S" = "$S1" ]' "$out$(snap_diff "$S1" "$S")"
cp "$(D)" "$H/edited.txt"
out=$(PALMFACE_PYTHON=/nonexistent uninst); rc=$?
check "jsonc uninstall without Python leaves the edited file as is and names its pre-install copy" '[ $rc -eq 0 ] && cmp -s "$(D)" "$H/edited.txt" && printf "%s" "$out" | grep -qF "could not be cleaned" && printf "%s" "$out" | grep -qF "its pre-install copy is ~/.palmface-backup/"' "$out"
rm_home "$H"
H=$(new_home) || exit 2
mkdir -p "$H/.config/demo"; cp "$SAMPLE" "$(D)"
inst --extras > /dev/null
add_user_key
cp "$(D)" "$H/edited.txt"
rm -f "$H/.palmface-backup/jsonc.py"
out=$(uninst); rc=$?
check "jsonc uninstall with the helper copy missing leaves the edited file as is and warns" '[ $rc -eq 0 ] && cmp -s "$(D)" "$H/edited.txt" && printf "%s" "$out" | grep -qF "could not be cleaned"' "$out"
rm_home "$H"

echo "15d. jsonc refusals: a key outside the allow-list, a dest that is not JSONC, a symlinked dest"
H=$(new_home) || exit 2
mkdir -p "$H/.config/demo"; cp "$SAMPLE" "$(D)"
S0=$(snapshot "$H")
printf '{ "sidebar": { "width": 1 }, "bogus": { "x": 1 } }\n' > "$FIX/extras/bad.jsonc"
jlay "$(printf 'jsonc\tbad.jsonc\t.config/demo/cmux.json')"
out=$(inst --extras); rc=$?
S=$(snapshot "$H")
check "jsonc fragment key outside the allow-list is refused, the key is named, nothing is written" '[ $rc -ne 0 ] && printf "%s" "$out" | grep -qF "bogus" && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
jlay "$JROW"
rm_home "$H"
H=$(new_home) || exit 2
mkdir -p "$H/.config/demo"; printf '{ "actions": { "a": 1 ' > "$(D)"
cp "$(D)" "$H/orig.txt"
S0=$(snapshot "$H")
out=$(inst --extras); rc=$?
S=$(snapshot "$H")
check "jsonc dest that is not valid JSONC is refused, naming ~/.config/demo/cmux.json" '[ $rc -ne 0 ] && printf "%s" "$out" | grep -qF "~/.config/demo/cmux.json"' "$out"
check "jsonc dest that is not valid JSONC stays byte-identical and nothing else is written" '[ $rc -ne 0 ] && printf "%s" "$out" | grep -qF "valid" && cmp -s "$(D)" "$H/orig.txt" && [ "$S" = "$S0" ]' "$(snap_diff "$S0" "$S")"
rm_home "$H"
H=$(new_home) || exit 2
mkdir -p "$H/.config/demo"; cp "$SAMPLE" "$H/real.jsonc"; ln -s ../../real.jsonc "$(D)"
S0=$(snapshot "$H")
out=$(inst --extras); rc=$?
S=$(snapshot "$H")
check "jsonc symlinked dest is refused with a warning, never written through, and counted skipped" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -qF "symlink" && [ -L "$(D)" ] && cmp -s "$H/real.jsonc" "$SAMPLE" && printf "%s" "$out" | grep -qF "1 skipped" && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
rm_home "$H"

echo "15e. jsonc without Python: the row is skipped with one warning, everything else installs"
printf 'plain\n' > "$FIX/extras/plain.txt"
jlay "$(printf 'copy\tplain.txt\t.config/demo/plain.txt\n%s' "$JROW")"
H=$(new_home) || exit 2
out=$(PALMFACE_PYTHON=/nonexistent inst --extras); rc=$?
check "jsonc with PALMFACE_PYTHON=/nonexistent: exit 0 and the other row installs" '[ $rc -eq 0 ] && [ -f "$H/.config/demo/plain.txt" ] && [ ! -e "$(D)" ]' "$out"
check "jsonc without Python prints exactly one warning, about the jsonc row" '[ "$(printf "%s\n" "$out" | grep -c "warning")" -eq 1 ] && printf "%s\n" "$out" | grep "warning" | grep -qF "cmux.json"' "$out"
check "jsonc without Python is counted in the summary as skipped" 'printf "%s" "$out" | grep -qF "1 written, 0 already up to date, 1 skipped"' "$out"
check "jsonc without Python records nothing for the row" 'grep -qF "plain.txt" "$(MAN)" && ! grep -qF "cmux.json" "$(MAN)" && ! grep -q "^kit" "$(MAN)"' "$(cat "$(MAN)" 2>&1)"
out=$(inst --extras); rc=$?
check "jsonc installs on the next run once Python is back" '[ $rc -eq 0 ] && [ -f "$(D)" ]' "$out"
rm_home "$H"
jlay "$JROW"

echo "15e2. PALMFACE_PYTHON as a bare name: found on PATH like the shell would run it; a refused value is named"
BARE=palmface-test-python3
PYBIN=$(mktemp -d "${TMPDIR:-/tmp}/palmface-pybin.XXXXXX") || exit 2
printf '#!/bin/sh\nexec "%s" "$@"\n' "$TPY" > "$PYBIN/$BARE"; chmod +x "$PYBIN/$BARE"
H=$(new_home) || exit 2
mkdir -p "$H/.config/demo"; cp "$SAMPLE" "$(D)"
out=$(PATH="$PYBIN:$PATH" PALMFACE_PYTHON=$BARE inst --extras); rc=$?
check "jsonc with PALMFACE_PYTHON as a bare name on PATH: installs, no skip warning" '[ $rc -eq 0 ] && ! printf "%s" "$out" | grep -qF "warning" && jv "$(D)" ".actions[\"demo.hello\"].command == \"echo hello\""' "$out"
add_user_key
out=$(PATH="$PYBIN:$PATH" PALMFACE_PYTHON=$BARE uninst); rc=$?
check "jsonc uninstall with the same bare name cleans the edited file, no 'could not be cleaned'" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -qF "cleaned" && ! printf "%s" "$out" | grep -qF "could not be cleaned" && jv "$(D)" ".myKey == 7" && ! grep -qF "demo.hello" "$(D)"' "$out$(cat "$(D)" 2>&1)"
rm_home "$H"
rm -rf "$PYBIN"
printf 'plain\n' > "$FIX/extras/plain.txt"
jlay "$(printf 'copy\tplain.txt\t.config/demo/plain.txt\n%s' "$JROW")"
H=$(new_home) || exit 2
out=$(PALMFACE_PYTHON=no-such-python-palmface inst --extras); rc=$?
check "jsonc with a bare PALMFACE_PYTHON that does not exist: exit 0, the other row installs, the jsonc row does not" '[ $rc -eq 0 ] && [ -f "$H/.config/demo/plain.txt" ] && [ ! -e "$(D)" ]' "$out"
check "jsonc with a missing bare PALMFACE_PYTHON: one warning that names the refused value" '[ "$(printf "%s\n" "$out" | grep -c "warning")" -eq 1 ] && printf "%s\n" "$out" | grep "warning" | grep -qF "PALMFACE_PYTHON=no-such-python-palmface" && printf "%s" "$out" | grep -qF "1 skipped"' "$out"
rm_home "$H"
H=$(new_home) || exit 2
out=$(PALMFACE_PYTHON=/nonexistent inst --extras); rc=$?
check "jsonc with PALMFACE_PYTHON=/nonexistent: the warning names the refused value" '[ $rc -eq 0 ] && printf "%s\n" "$out" | grep "warning" | grep -qF "PALMFACE_PYTHON=/nonexistent"' "$out"
rm_home "$H"
jlay "$JROW"

echo "15e3. PALMFACE_PYTHON: a bare name is looked up on the PATH install was started with; a value that is not Python is refused"
# The user's own python3 (a wrapper that logs each call) first on the caller's PATH. No Command
# Line Tools is simulated with an exported xcode-select function, inside a subshell only.
PYBIN=$(mktemp -d "${TMPDIR:-/tmp}/palmface-pybin.XXXXXX") || exit 2
PYLOG="$PYBIN/calls.log"
printf '#!/bin/sh\necho call >> "%s"\nexec "%s" "$@"\n' "$PYLOG" "$TPY" > "$PYBIN/python3"; chmod +x "$PYBIN/python3"
H=$(new_home) || exit 2
mkdir -p "$H/.config/demo"; cp "$SAMPLE" "$(D)"
out=$(PATH="$PYBIN:$PATH" PALMFACE_PYTHON=python3 inst --extras); rc=$?
check "jsonc with PALMFACE_PYTHON=python3: the python3 first on the caller's PATH runs, not /usr/bin/python3" '[ $rc -eq 0 ] && [ -s "$PYLOG" ] && jv "$(D)" ".actions[\"demo.hello\"].command == \"echo hello\""' "$out"
rm_home "$H"; rm -f "$PYLOG"
H=$(new_home) || exit 2
mkdir -p "$H/.config/demo"; cp "$SAMPLE" "$(D)"
# shellcheck disable=SC2329  # the exported xcode-select function is called by install.sh
out=$(xcode-select() { return 1; }; export -f xcode-select; PATH="$PYBIN:$PATH" PALMFACE_PYTHON=python3 inst --extras); rc=$?
check "jsonc with no Command Line Tools and PALMFACE_PYTHON=python3 naming the user's own python3: installs, no warning" '[ $rc -eq 0 ] && ! printf "%s" "$out" | grep -qF "warning" && [ -s "$PYLOG" ] && jv "$(D)" ".actions[\"demo.hello\"].command == \"echo hello\""' "$out"
rm_home "$H"; rm -f "$PYLOG"
H=$(new_home) || exit 2
mkdir -p "$H/.config/demo"; cp "$SAMPLE" "$(D)"
# shellcheck disable=SC2329  # the exported xcode-select function is called by install.sh
out=$(xcode-select() { return 1; }; export -f xcode-select; PATH="/usr/bin:$PATH" PALMFACE_PYTHON=python3 inst --extras); rc=$?
check "jsonc with no Command Line Tools and python3 resolving to /usr/bin/python3: skipped, the warning names that path and the missing Command Line Tools" '[ $rc -eq 0 ] && cmp -s "$(D)" "$SAMPLE" && printf "%s\n" "$out" | grep "warning" | grep -qF "/usr/bin/python3" && printf "%s\n" "$out" | grep "warning" | grep -qF "Command Line Tools"' "$out"
rm_home "$H"
for v in true echo; do
  H=$(new_home) || exit 2
  mkdir -p "$H/.config/demo"; cp "$SAMPLE" "$(D)"
  out=$(PALMFACE_PYTHON=$v inst --extras); rc=$?
  check "jsonc with PALMFACE_PYTHON=$v (exits 0 but is not Python): refused with the warning, the user's file is unchanged" '[ $rc -eq 0 ] && cmp -s "$(D)" "$SAMPLE" && printf "%s" "$out" | grep -qF "1 skipped" && printf "%s\n" "$out" | grep "warning" | grep -qF "PALMFACE_PYTHON=$v"' "$out$(cat "$(D)" 2>&1)"
  rm_home "$H"
done
H=$(new_home) || exit 2
mkdir -p "$H/.config/demo"; cp "$SAMPLE" "$(D)"
inst --extras > /dev/null
add_user_key
cp "$(D)" "$PYBIN/before.json"
out=$(PALMFACE_PYTHON=true uninst); rc=$?
check "jsonc uninstall with PALMFACE_PYTHON=true after an edit: the file is left as it was (never emptied) and the line says so" 'cmp -s "$(D)" "$PYBIN/before.json" && printf "%s" "$out" | grep -qF "could not be cleaned"' "$out$(cat "$(D)" 2>&1)"
rm_home "$H"
rm -rf "$PYBIN"

echo "15f. jsonc: two layers writing one dest, then the clone goes away"
printf 'jsonc\tsecond.jsonc\t.config/demo/cmux.json\n' > "$FIX/statusline/layer.tsv"
printf '{ "actions": { "demo.second": { "type": "command", "command": "echo two" } } }\n' > "$FIX/statusline/second.jsonc"
cp "$FIX/terminal/layer.tsv" "$FIX/terminal.tsv.keep"; cp "$FIX/claude/layer.tsv" "$FIX/claude.tsv.keep"
: > "$FIX/terminal/layer.tsv"; : > "$FIX/claude/layer.tsv"
H=$(new_home) || exit 2
mkdir -p "$H/.config/demo"; cp "$SAMPLE" "$(D)"
out=$(inst --all); rc=$?
check "jsonc two layers on one dest: both fragments are spliced" '[ $rc -eq 0 ] && jv "$(D)" ".actions | has(\"demo.hello\") and has(\"demo.second\") and has(\"user.mine\")" && grep -qF "// I set this myself" "$(D)"' "$out$(cat "$(D)" 2>&1)"
check "jsonc two layers on one dest: the manifest keeps both fragments" '[ "$(awk -F"\t" "\$1 == \"kit\" && \$2 == \".config/demo/cmux.json\"" "$(MAN)" | wc -l | tr -d " ")" -eq 2 ]' "$(cat "$(MAN)")"
add_user_key
mv "$FIX" "$FIX.away"
out=$(kit_run "$H/.palmface-backup" "$H" uninstall.sh 2>&1); rc=$?
mv "$FIX.away" "$FIX"
check "jsonc uninstall from ~/.palmface-backup with the kit folder moved away: both fragments removed, the edit stays" '[ $rc -eq 0 ] && jv "$(D)" ".myKey == 7 and (.actions | has(\"user.mine\") and (has(\"demo.hello\") | not) and (has(\"demo.second\") | not)) and .sidebar.width == 300 and (.sidebar | has(\"showBadge\") | not)" && "$TPY" -I -B "$KIT/tools/jsonc.py" validate "$(D)"' "$out$(cat "$(D)" 2>&1)"
rm_home "$H"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
inst --all > /dev/null
S1=$(snapshot "$H")
out=$(uninst); rc=$?
S=$(snapshot "$H")
check "jsonc two layers into an absent dest, untouched: uninstall restores the home exactly" '[ $rc -eq 0 ] && [ "$S1" != "$S0" ] && [ "$S" = "$S0" ]' "$out$(snap_diff "$S0" "$S")"
rm_home "$H"
cp "$FIX/terminal.tsv.keep" "$FIX/terminal/layer.tsv"; cp "$FIX/claude.tsv.keep" "$FIX/claude/layer.tsv"
rm -f "$FIX/terminal.tsv.keep" "$FIX/claude.tsv.keep" "$FIX/statusline/layer.tsv" "$FIX/statusline/second.jsonc"

echo "15g. jsonc with drop-if and older-key (a fragment with comments is read as plain JSON first)"
jlay "$(printf 'jsonc\tcmux.fragment.jsonc\t.config/demo/cmux.json\tdrop-if:FIXTURE_DROP=off:sidebar')"
H=$(new_home) || exit 2
out=$(FIXTURE_DROP=off inst --extras); rc=$?
check "jsonc drop-if applied when the variable matches: the key is left out, the rest merged" '[ $rc -eq 0 ] && jv "$(D)" "has(\"sidebar\") | not" && jv "$(D)" ".actions | has(\"demo.hello\")"' "$out$(cat "$(D)" 2>&1)"
FR=$(awk -F'\t' '$1 == "kit" && $2 == ".config/demo/cmux.json" { print $3 }' "$(MAN)")
check "jsonc drop-if: the fragment kept for uninstall is what was merged" '[ -n "$FR" ] && jv "$H/.palmface-backup/$FR" "has(\"sidebar\") | not"' "$FR"
uninst > /dev/null
rm_home "$H"
H=$(new_home) || exit 2
out=$(inst --extras); rc=$?
check "jsonc drop-if not applied when the variable is unset: every key merged" '[ $rc -eq 0 ] && jv "$(D)" ".sidebar.width == 240"' "$out$(cat "$(D)" 2>&1)"
rm_home "$H"
jlay "$(printf 'jsonc\tcmux.fragment.jsonc\t.config/demo/cmux.json\tolder-key:actions:sidebar')"
H=$(new_home) || exit 2
mkdir -p "$H/.config/demo"; cp "$SAMPLE" "$(D)"
out=$(inst --extras); rc=$?
check "jsonc older-key reads the user's JSONC original: NEW (sidebar) is left out when OLD (actions) is there and NEW lacks a kit key" '[ $rc -eq 0 ] && jv "$(D)" ".sidebar | has(\"showBadge\") | not" && jv "$(D)" ".actions | has(\"demo.hello\")"' "$out$(cat "$(D)" 2>&1)"
rm_home "$H"
H=$(new_home) || exit 2
out=$(inst --extras); rc=$?
check "jsonc older-key not applied when the file had no OLD: every key merged" '[ $rc -eq 0 ] && jv "$(D)" ".sidebar.showBadge == true"' "$out$(cat "$(D)" 2>&1)"
rm_home "$H"

echo "15h. jsonc and json on one dest, and bad jsonc lines"
H=$(new_home) || exit 2
S0=$(snapshot "$H")
printf '{"sidebar":{"width":1}}\n' > "$FIX/extras/plain.json"
jlay "$(printf 'jsonc\tcmux.fragment.jsonc\t.config/demo/cmux.json\njson\tplain.json\t.config/demo/cmux.json')"
out=$(inst --extras); rc=$?
S=$(snapshot "$H")
check "jsonc and json rows on one dest are refused (jq cannot read comments), nothing is written" '[ $rc -ne 0 ] && printf "%s" "$out" | grep -qF "cmux.json" && printf "%s" "$out" | grep -qiF "jsonc" && [ "$S" = "$S0" ]' "$out"
jlay "$(printf 'jsonc\tcmux.fragment.jsonc\t.config/demo/cmux.json\ncopy\tplain.txt\t.config/demo/cmux.json')"
out=$(inst --extras); rc=$?
S=$(snapshot "$H")
check "jsonc and copy rows on one dest are refused, nothing is written" '[ $rc -ne 0 ] && printf "%s" "$out" | grep -qF "two entries write" && [ "$S" = "$S0" ]' "$out"
printf '// only a comment\n' > "$FIX/extras/empty.jsonc"
jlay "$(printf 'jsonc\tempty.jsonc\t.config/demo/cmux.json')"
out=$(inst --extras); rc=$?
S=$(snapshot "$H")
check "jsonc fragment that is not an object is refused at plan time, nothing is written" '[ $rc -ne 0 ] && printf "%s" "$out" | grep -qF "extras/layer.tsv:2" && printf "%s" "$out" | grep -qiF "object" && [ "$S" = "$S0" ]' "$out"
rm_home "$H"
printf '# empty\n' > "$FIX/extras/layer.tsv"

echo "16. closing line: the file count is singular for exactly one"
printf 'one\n' > "$FIX/extras/one.txt"; printf 'two\n' > "$FIX/extras/two.txt"
printf '# fixture: one file\ncopy\tone.txt\t.config/one/one.txt\n' > "$FIX/extras/layer.tsv"
H=$(new_home) || exit 2
inst --extras > /dev/null
out=$(uninst); rc=$?
check "uninstall of one file says '1 file put back; your home is as it was' (not '1 files')" '[ $rc -eq 0 ] && printf "%s\n" "$out" | grep -qxF "uninstalled: 1 file put back; your home is as it was before Palmface"' "$out"
rm_home "$H"
H=$(new_home) || exit 2
inst --extras > /dev/null
out=$(uninst --keep-backups); rc=$?
check "uninstall of one file with backups kept says '1 file put back. Backups'" '[ $rc -eq 0 ] && printf "%s\n" "$out" | grep -qxF "uninstalled: 1 file put back. Backups and anything kept are in ~/.palmface-backup/"' "$out"
rm_home "$H"
printf '# fixture: two files\ncopy\tone.txt\t.config/one/one.txt\ncopy\ttwo.txt\t.config/one/two.txt\n' > "$FIX/extras/layer.tsv"
H=$(new_home) || exit 2
inst --extras > /dev/null
out=$(uninst); rc=$?
check "uninstall of two files still says '2 files put back'" '[ $rc -eq 0 ] && printf "%s\n" "$out" | grep -qxF "uninstalled: 2 files put back; your home is as it was before Palmface"' "$out"
rm_home "$H"
printf '# empty\n' > "$FIX/extras/layer.tsv"

summary "framework"
