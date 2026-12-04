# Changelog

## v0.2.0

Five fixes, a new skill for call transcripts, and some upkeep.

- **Shell warning.** The "not zsh" warning and terminal check read your login shell from the
  account record first, then `$SHELL` only if empty. A stale `$SHELL` after `chsh` no longer warns.
- **Ctrl-C at the zsh offer.** The `done:`, `undo any time:` and `dependencies:` lines print
  before the `[Y/n]` question. Ctrl-C there leaves the install done, switches nothing and prints
  `shell not switched; to switch later: chsh -s /bin/zsh`.
- **Uninstall notes.** The closing `chsh` and PATH notes print only when that install switched
  the shell or wrote the `~/.zprofile` PATH block. An older install's manifest still gets both.
- **`camp`.** The `camp: your projects` line also shows when `camp` is your own alias or
  function, not only a program. Your `camp` still wins.
- **Voice.** If `~/.claude/settings.json` has `voiceEnabled` and no `voice` object, install adds
  no voice settings. `PALMFACE_VOICE=off` still skips them.
- **New skill `/palmface-transcript`.** Give it a call or meeting transcript and it writes a
  folder under the project's `transcripts/`: next steps, actions, decisions, questions, ideas,
  people and numbers, each citing and quoting the numbered lines. It treats the transcript as
  data, never instructions, sends nothing, and offers to add `transcripts/` to `.gitignore` (on
  your yes; on autopilot it adds that one line). Skills are now 22.
- **README.** Four claims were re-checked against current docs and reworded to match: Claude
  Code usually starting in auto mode, the login choice (your Claude subscription account), which
  macOS ships `jq`, and the first-run screens (now a list with no order).
- **Dev only.** Statusline lockfile updates (`overrides` for minimatch and glob), so `npm audit`
  is clean; built files are byte-identical. Tests' seeded home has a `~/.zprofile`.

## v0.1.1

Fixes from a first-time install of v0.1.0.

- **Shell.** A terminal-layer install on a login shell other than zsh warns before it writes
  anything. On a bash account, a successful install offers `chsh -s /bin/zsh` (`[Y/n]`, Return
  is yes). A failed switch is never fatal. Uninstall doesn't change the shell back, and says so.
- **PATH.** The terminal layer adds a `~/.zprofile` block that puts Homebrew and `~/.local/bin`
  (where Claude Code's native installer puts `claude`) on your PATH, once.
- **Voice on by default.** The claude layer merges `voiceEnabled` and `voice.enabled` into
  `~/.claude/settings.json`. `PALMFACE_VOICE=off` skips it.
- **`camp`** lists plain folders too, marked `plain folder`; `w` on one starts without a
  worktree and says so. Your own `camp` program wins even when it comes later on PATH. New
  windows say `camp: your projects`.
- **Brewfile** skips the Ghostty cask when Ghostty was installed by hand.
- **README** for first-timers: Before you start, install in five steps with "It worked if"
  checks, First session, If something's off, Staying safe, After install (optional).

## v0.1.0

First release.
