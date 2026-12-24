# Chain rows in cmux

With the cmux layer installed, `palmface-rows chains` shows every live chain as a row in cmux's
sidebar. It runs once with `--once`, or in a loop (every 20 s) when the opt-in `rows` layer starts it
at login. It only reads the chain: it never signals, attaches to or writes to it.

The `rows` layer is opt-in (`install.sh --rows`, never part of `--all`), and it is a trade. It sets
cmux's socket to `automation` mode, so any program running as your user can then drive cmux (open,
rename and close rows, type into them), not only the programs cmux itself started. And it adds a
login item: the LaunchAgent `com.palmface.agent-rows`, restarted if it stops, running
`palmface-rows chains`. A `socketControlMode` your `cmux.json` already sets is left alone (install
prints the line to change). `uninstall.sh` stops the agent first. No network either way.

## The chain's own row

- Every tmux session named `chain-<name>` gets one row titled `⛓️ <name>`. Its UUID is kept under the
  rows state dir (`~/.claude/palmface/state/rows/chains/`), so renaming the row never makes a second one.
- The row runs a read-only view: `chain.sh status <prompt-dir> --name <name>` plus the last 15 lines of
  `chain.log`, redrawn every 20 s. The prompt directory comes from `<logdir>/prompt-dir`, which
  `chain.sh run` writes. The log dir is `$CHAIN_STATE_ROOT/<name>`, by default
  `~/.claude/palmface/state/palmface-chain/<name>`.
- The status pill says `build N`, `prove N · rR`, `fix N · rR` or `review`. A progress bar appears only
  when the run has a real total: pass `--until <N>` (the HUMAN GATE prompt's number, or the last
  prompt's when there is no gate). A range that ends in 999 shows no bar. A run resumed from its saved position with `--until <N>` also gets the bar, counted from the first prompt. A `--prefix` may hold digits and dots (`v3e-z`, `a.b`), but one that ends in a digit (`p2`) runs into the prompt number, so its bar can be wrong: end such a prefix with a letter, `-`, `.` or `_` (`p2-`).
- When the tmux session is gone the row turns `✅ <name>` (the last run ended done) or `⚠️ <name>` (it
  stopped at a gate and needs you, or it stopped for another reason), glows once and stays until you
  close it. The end is read from `chain.log`: the last run's `run ends: <reason> (exit N)` line, else
  its closing `chain exited N` line (0 done, 10 needs you, anything else stopped).
- `chain-stubtest-*` sessions (the engine's own stub suite) never get a row.

## The launcher bar

`chain.sh run` writes `<logdir>/launcher` (`<UUID> <time>`) when it was launched from a cmux row, and
removes it when it was launched from anywhere else. The row that launched the chain then shows the
chain's bar too, labelled `<name> · <status>`. Nothing else changes on that row: no pill, no rename, no
glow, because its title belongs to the session running in it.

- Several live chains launched from one row: the newest launch with a known total owns the bar. When
  none of them has a known total, the newest launch clears the row's bar once.
- At the end, when no live chain uses the row any more and the total was known, the bar reads
  `<name> · done` (full) or `<name> · stopped: needs you` (99%). It stays until the next launch from
  that row.

### Which row counts as the launcher

cmux gives every terminal it starts `CMUX_WORKSPACE_ID`, the UUID of its row. `chain.sh run` uses it
only outside tmux: inside tmux the variable comes from the tmux server's environment, which keeps the
value of whichever row first started that server, so it may name a different row. To name the row
yourself (from inside tmux, or from a script started elsewhere), set `CHAIN_LAUNCHER_WS=<UUID>` for the
`chain.sh run` call; it wins over `CMUX_WORKSPACE_ID`.

## Queueing a chain behind the live ones

`chain.sh run` refuses to start when `CHAIN_MAX_LIVE` chains (default 2) are already live (exit 72). To
queue one instead, start a waiting launcher in its own tmux session. It polls every 5 minutes and runs
the chain once a slot frees. `$CMUX_WORKSPACE_ID` is expanded when you queue it, so the bar still shows
on the row you queued it from:

```sh
tmux new-session -d -s chainwait-<name> "until [ \$(tmux ls 2>/dev/null | grep -c '^chain-') -lt 2 ]; do sleep 300; done; CHAIN_LAUNCHER_WS=$CMUX_WORKSPACE_ID /bin/zsh ~/.claude/skills/palmface-chain/scripts/chain.sh run <prompt-dir> --permission-mode <mode> --until <N>"
```

`tmux ls` shows it as `chainwait-<name>` while it waits. A `chainwait-` session never gets a row of its own.
Two queued launchers can wake at the same moment; `chain.sh`'s own limit is the backstop (the second
one exits 72 and you queue it again).
