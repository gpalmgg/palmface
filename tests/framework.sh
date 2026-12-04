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
out=$(uninst --dry-run)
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

summary "framework"
