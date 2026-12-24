# Contracts

The two specs the scripts implement. Layers add lines to their `layer.tsv`; they never change
the installer's logic. The tests (`tests/framework.sh`, `tests/fresh-home.sh`) prove both.

## Install contract
- `install.sh` / `uninstall.sh` at the repo root: `#!/bin/bash`, bash 3.2-clean (no `declare -A`, `mapfile`, `${x,,}`), shellcheck-clean, macOS-only guard. They write only under `$HOME` (the one exception, the login shell, is below). Every write goes through one code path that `--dry-run` turns into a printed line; dry-run creates nothing, not even the state dir.
- Flags: `--terminal` → `terminal/` · `--claude` → `claude/ statusline/ skills/` · `--extras` → `extras/` · `--cmux` → `cmux/` · `--all` → those six · `--rows` → `rows/` (opt-in) · `--dry-run` · `--no-post` (skip post scripts, e.g. offline tests). Layers always run in the order terminal, claude, statusline, skills, extras, cmux, then rows. No layer flag → usage, exit 2.
  - **Opt-in layers (`OPT_LAYERS`).** `install.sh` keeps two lists: `ALL_LAYERS` (terminal, claude, statusline, skills, extras, cmux), which `--all` selects, and `OPT_LAYERS` (rows), which only a layer's own flag selects, alone or beside `--all`. The rows layer also needs the cmux layer (`palmface-rows`): when `--rows` comes without `--cmux` or `--all` and `~/.config/palmface/cmux/bin/palmface-rows` is not installed, `install.sh` warns, counts one skipped, writes nothing of the rows layer and installs the rest; its post script likewise does not load the agent when `palmface-rows` is missing. The layer is also skipped whole, with one warning, when its `automation.socketControlMode` row cannot be written (no usable Python, or `~/.config/cmux/cmux.json` behind a symlink), because a plist alone would load at the next login and never reach cmux; its post script holds the same guard when `.config/cmux/cmux.json` is in the skipped list. `--all` never plans a line from an opt-in layer, so nothing in one (a LaunchAgent, say) is ever installed without its flag. A layer that is not selected is never read; an empty `layer.tsv` plans nothing.
- **Layer contract.** A layer dir holds `layer.tsv`; install.sh only reads these files: adding to a layer means adding lines, never installer logic. Line = `mode<TAB>src<TAB>dest`, `#` comments allowed. `src` is relative to the layer dir. `dest` is relative to `$HOME` (no leading `/` or `~`, no `..`). Modes:
  - `copy`: a kit-owned file, copied (never symlinked, so the clone can be deleted). A different pre-existing file is backed up once, then replaced.
  - `tree`: `src` is a directory, expanded into one `copy` per file under it.
  - `block`: the `src` snippet is placed between `# >>> palmface:<layer> >>>` and `# <<< palmface:<layer> <<<` (`<!-- … -->` markers for `.md` dests), appended to `dest` (created if absent). Re-install replaces the block in place. Markers match even if an editor turned the file CRLF. Each layer gets at most one block per file; several layers may each have one.
  - `json`: `src` is deep-merged into `dest` with jq. Objects merge recursively, the user's existing scalars win, arrays are unioned with the user's items first. jq is required only when a json line is present. A json line may carry options in a 4th column, separated by spaces, in this fixed order. `drop-if:VAR=VAL:k1,k2`: when the environment variable `VAR` equals `VAL`, the top-level keys `k1`, `k2` are left out of what is merged (and out of what uninstall later removes). Then `older-key:OLD:NEW`: when the dest as it was before Palmface first touched it (the backup, or the file before the first install) is an object that has `OLD` and no usable `NEW` (`NEW` is missing, is not an object, or lacks a key the kit's `NEW` has), `NEW` is left out of what is merged, and so out of what uninstall removes. The decision reads that original, never the live file, so every re-install stores the same fragment. Any other option, a TAB in the column, `older-key` before `drop-if`, an option given twice, `drop-if` or `older-key` on a non-json line, or an option naming a key the source lacks stops the install with `<layer>/layer.tsv:<line>`.
  - `jsonc`: for a JSON file that may hold comments and trailing commas (cmux's `cmux.json`). Same columns and the same two options as `json`. The helper `tools/jsonc.py` splices `src` into `dest` as text, never parse-and-dump, so the user's comments, layout and newline style stay byte for byte outside what is inserted. The merge rules are json's: a missing key is inserted, objects recurse, arrays get the kit's missing items appended, and the user's existing scalar wins. A missing or empty `dest` gets the fragment as it is. The fragment may only set keys from a closed list: `$schema`, `schemaVersion`, `actions.<id>`, `ui.newWorkspace.action`, `ui.surfaceTabBar.buttons`, `sidebar.*`, `automation.socketControlMode`; any other key stops the install with `<layer>/layer.tsv:<line>` and the key named. A `dest` that is not valid JSONC, or a result that would not parse back, is refused and left as it was. A json line and a jsonc line never share a dest. The helper runs on `PALMFACE_PYTHON`, else `/usr/bin/python3` once `xcode-select -p` says the Command Line Tools are there (the stub that opens their installer is never called). With no usable Python the row is skipped with one warning, counted as skipped, and the rest installs. Every install copies the helper to `~/.palmface-backup/jsonc.py` next to `uninstall.sh`, so uninstall can take the fragment back out after the clone is gone.
  - `post`: `src` is a script run after the layer's files, with `dest` set to `-`. It may write only under the kit-owned roots `~/.config/palmface/` and `~/.claude/palmface/`. It must be idempotent: a re-run changes nothing. When it needs the network and the network is down, it warns and exits 0, so the install continues. It is skipped under `--no-post` and only printed under `--dry-run`. It is also skipped, with a warning, when a kit root or any directory between `$HOME` and it is a symlink. Code it fetches is pinned: the terminal layer's plugin script fetches each tmux plugin at the 40-character commit in `terminal/tmux/plugins.list`, checks `git rev-parse HEAD` against it, and refuses the plugin on a mismatch. The cmux layer's post note reads two test seams: `PALMFACE_SW_VERS` stands in for `sw_vers`, and `PALMFACE_APP_DIRS` for the `:`-separated folders searched for `cmux.app` (default `/Applications` and `~/Applications`). Besides `PALMFACE_HOME`, `PALMFACE_KIT_DIR`, `PALMFACE_LAYER_DIR` and `PALMFACE_UNDO_FILE`, install sets `PALMFACE_SKIPPED` for a post script: the `dest` rows it skipped so far in this run (a symlink in the way, no usable Python), one per line, relative to `$HOME`, empty when none; a post script run by hand sees it unset. The cmux note reads it to avoid saying its settings landed when `.config/cmux/cmux.json` was skipped.
  - **Undo hook.** A post script that changes something outside the files (it loads a LaunchAgent, say) registers the script that undoes it: it appends one line, the script's path relative to the kit folder, optionally a TAB and a label (a `launchctl` label, say), to the file named in `$PALMFACE_UNDO_FILE`. After the post script exits 0, install copies that script to `~/.palmface-backup/undo/<layer>/<name>` (mode 755) and records `hook<TAB>undo<TAB>.palmface-backup/undo/<layer>/<name><TAB><label or ->` in the manifest, once; a path that is not a file in the kit is refused with a warning. The undo script must not need files that live only in the clone. Uninstall runs every recorded hook first, newest first, before it removes any file: `/bin/bash <copy> --undo` with `PALMFACE_UNDO=1`, `PALMFACE_HOME` and stdin closed; under `--dry-run` it prints `would run <copy> --undo` and runs nothing. A missing copy, or one that fails, is a warning that names it and its label, never a stop; the rest of uninstall completes. The `undo/` folder is removed last (a copy that failed stays, so it can be run again). Uninstallers that predate the hook ignore its lines; the manifest's `note format 2` is unchanged.
- **Per-target policy.** User files are never replaced wholesale; they only get `block` or `json` lines. All kit content lives in kit-owned files under `~/.config/palmface/` or `~/.claude/palmface/` (or at Claude Code's fixed paths such as `~/.claude/skills/<name>/`, as `copy`), and blocks only point at it:

  | Target | Mode | Block content |
  |---|---|---|
  | `~/.zshrc` | block | `source ~/.config/palmface/zsh/vibes.zsh` |
  | `~/.zprofile` | block | `source ~/.config/palmface/zsh/paths.zsh` (Homebrew and `~/.local/bin` on PATH, once) |
  | `~/.tmux.conf` | block | `source-file ~/.config/palmface/tmux/tmux.conf` |
  | `~/.gitconfig` | block | `[include] path = ~/.config/palmface/git/delta.gitconfig` |
  | `~/.config/ghostty/config` | block | `config-file = ~/.config/palmface/ghostty/config` |
  | `~/.claude/CLAUDE.md` | block | `@~/.claude/palmface/CLAUDE.md` import |
  | `~/.claude/settings.json` | json | from `claude/settings.template.json` (hooks; `voiceEnabled` and `voice.enabled`, left out with `PALMFACE_VOICE=off`; voice is also left out when the file already had `voiceEnabled` and no `voice.enabled`) and `statusline/settings.json` (statusLine) |
  | starship | none | `vibes.zsh` exports `STARSHIP_CONFIG=~/.config/palmface/starship.toml` |
  | skills, hooks, scripts | copy/tree | n/a |

  Install never writes through a symlink (dotfile repos). That covers a dest that is a symlink, a dest under a symlinked directory below `$HOME`, and a post script whose kit root sits under one. It skips the entry and prints the lines to add by hand. Install refuses to run as root.
- **The one exception: the login shell.** Install may run `chsh -s /bin/zsh`, and only after an explicit yes at its `[Y/n]` prompt (Return takes the default, yes). It asks once, at the end of a successful install, only when all of these hold: not `--dry-run`; the terminal layer is selected; stdin is a terminal; `$HOME` is the account's own home (`dscl` `NFSHomeDirectory`); the account's shell (`dscl` `UserShell`) ends in `/bash`; `/bin/zsh` is listed in `/etc/shells`. EOF or no terminal means no. A failed `chsh` is never fatal: install still exits 0 and prints the command to run later. A terminal-layer install sets `PALMFACE_SHELL_CHECKED=1`, so `terminal/post/shell-check.sh` skips its login-shell part, and on a login shell other than zsh it prints one warning before anything is written. Uninstall never changes the shell back; it says so. `PALMFACE_REAL_HOME`, `PALMFACE_USER_SHELL` and `PALMFACE_CHSH_CMD` are test seams standing in for the home, the account shell and `chsh`.
- **State.** `~/.palmface-backup/` holds:
  - `manifest.tsv`, append-only and write-ahead;
  - `<ts>/` dirs (`date +%Y%m%d-%H%M%S`, created only when something needs saving), holding:
    - original files under `files/<dest>`;
    - stashed user edits under `edited/<dest>`;
    - the json fragments Palmface merged, under `kit/<layer>/<dest>`;
  - a copy of `uninstall.sh`, placed when the state dir is first created, so it is there even if install fails.

  Manifest lines are TAB-separated:
  - `mkdir <dir>`, written before install creates a directory;
  - `touch <dest> <mode> <pre:absent|file> <backup|-> <backup-sha|-> <ts>`, written after the original is backed up and before `dest` is first written. A dest gets exactly one `touch` line ever, so originals are captured once, at first sight, and later runs never overwrite them.
  - `kit <dest> <fragment path> <sha>`, written before a json write, once per distinct fragment;
  - `edited <dest>`, written when install finds the user changed a dest since its last `done` and is about to rewrite it;
  - `done <dest> <sha256>`, written after each write. If a crash lost it and no `done` was ever recorded for that dest, the next install records it.
  - `note <key> <value>`, facts install records for uninstall's closing notes. Three keys. `format` (value `2`) is written once, as the first line of a manifest install creates; a manifest without it is from v0.1.x and gets both notes. `path-block` is written when the terminal layer's `.zprofile` block was written or is already recorded, never for a skipped symlinked `.zprofile`. `shell-switched` is written when the zsh offer ended in a `chsh` that exited 0 with no Ctrl-C. A fact is written once, and only into a manifest that has `format`. Readers ignore any `note` key they do not know.

  Writes are atomic: a temp file in the same dir is renamed over `dest`.
- **Idempotency.** A re-run with unchanged sources writes nothing: no manifest lines, no `<ts>` dir. When a dest was edited by the user since its last `done`:
  - a `copy` file's edit is stashed to `<ts>/edited/` before it is replaced;
  - `block` and `json` carry the edit into the new content.

  Either way an `edited` line is recorded.
- **Uninstall.** It reads the manifest and handles each dest in reverse order. A manifest path that is not a clean relative path (a leading `/` or `~`, a `.` or `..` part, an empty part) is never acted on: it is skipped with a warning, and uninstall exits 1. The chsh note prints only after `shell-switched`, the PATH note only after `path-block`, and both for a manifest without `format`.
  - Current sha equals the last `done` and the dest is not flagged `edited`: restore the original byte-for-byte with its mode, or delete the dest if `pre=absent`.
  - No `done` line (install crashed): stash the current file if it differs from the original, then restore.
  - Changed or `edited` after install. Every file is stashed to `uninstall-<ts>/kept/` before it is rewritten, then:
    - `copy`: restore the original.
    - `block`: strip every palmface block and keep the user's other edits. Unbalanced markers mean the file is left alone, with a warning.
    - `json`: unmerge with jq using the stored fragments. That removes keys Palmface added whose value is still Palmface's, and array items Palmface added that were not there before (so no dangling hooks). Everything else stays. If jq or the fragments are missing, the file is left alone and the backup path printed.
  - Directories: `mkdir`-recorded dirs go in reverse. The two kit-owned roots are removed recursively, but first every regular file in them that install never wrote (the token ledger, chain logs, anything the user put there) is moved to `uninstall-<ts>/kept/<path>`, and `--dry-run` lists each one. Only the caches the kit rebuilds are deleted with the roots: `~/.config/palmface/tmux/plugins/`, and `statusline/`, `context-guardian/`, `context-size/`, `closing-drip/` and `autopilot/` under `~/.claude/palmface/state/`. Other dirs are removed only if empty.

  `~/.palmface-backup/` is deleted, leaving the home byte-identical to before install, only when three things hold: everything restored exactly, nothing was kept by this run, and nothing worth keeping is on disk (`edited/`, `kept/`, earlier `manifest.uninstalled-*`). Otherwise the dir is kept, with the manifest renamed `manifest.uninstalled-<ts>.tsv`, and the kept items are listed. Uninstall also takes `--dry-run` and `--keep-backups`.
- **Tests.**
  - `tests/fresh-home.sh <install flags>` runs the real layers twice: once on an empty fake home, once on a fake home seeded with typical dotfiles (a `.zshrc` without a trailing newline, `settings.json`, a symlinked dotfile, a path with spaces). Each pass checks that dry-run leaves the tree unchanged, that every manifest dest exists with its `done` sha, that a second install changes nothing, and that uninstall gets back to the pre-install snapshot (sorted `find` with type, mode and sha256).
  - `tests/framework.sh` builds fixture layers and covers every mode, re-install, a changed kit source, user edits after install (also across a kit update), partial failure (an unwritable dir mid-run), a lost `done`, symlinked files and dirs, CRLF and unbalanced markers, stash survival, bad layer lines and uninstall with no manifest.
  - Both get the real home from `dscl . -read /Users/$(id -un) NFSHomeDirectory` and abort unless the fake home is a fresh dir under `$TMPDIR`.

## Leak-scan contract
- `scripts/leak-scan.sh [--no-denylist] [--history [REF]]`. Exit codes: 0 clean, 1 hits, 2 config error. It prints `path:line: rule-id` and never the matched text.
- Default scope is the publishable tree: `git ls-files -co --exclude-standard` (tracked plus untracked-not-ignored). It scans file contents, file paths, symlink targets, and binary files (via `strings`).
- `scripts/denylist.txt` is your own local list (gitignored, never committed), one entry per line:
  - default: case-insensitive whole-word match;
  - `sub:` prefix: substring;
  - `re:` prefix: an ERE;
  - `#` comments.

  A missing denylist is exit 2 unless `--no-denylist`.
- Allowlists hold fixed strings blanked out (case-insensitive) before matching, longer entries first:
  - `scripts/leak-allow.txt` (committed): the neutral noreply address, upstream credit addresses, `round-robin`, the kit's name, and GitHub noreply addresses in commit metadata. Nothing identifying.
  - `scripts/leak-allow.local.txt` (gitignored, read when present): your own strings, such as a credit line or a commit identity.

  Each entry is scoped:
  - plain: exempt everywhere;
  - `file:<path>:<string>`: exempt only in that file (its contents and path, in the tree and in `--history`);
  - `meta:<string>`: exempt only in commit author, committer and message lines.

  A `file:` entry without a string is exit 2. In `--history`, a blob is scanned once per path, so a `file:` entry never covers the same content at another path.
- Key shapes always run: `sk-…`, GitHub `gh?_`/`github_pat_`, Slack `xox?-`, AWS `AKIA`/`ASIA`, PEM `BEGIN` blocks, Google `AIza`, Stripe `_live_`, JWTs, Telegram bot tokens, hex runs of 32 or more, emails not allowlisted, and absolute `/Users/<name>` paths.
- `--history REF` also scans every blob reachable from REF plus commit author, committer and message.
