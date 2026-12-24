# Security

Palmface runs code on your machine: hooks on every Claude Code turn, a statusline on every
redraw, shell and tmux configuration. A problem in it is worth reporting.

## Reporting a vulnerability

Report it privately, through GitHub's private vulnerability reporting: the **Security** tab of
this repository, then **Report a vulnerability**. Please don't open a public issue or pull
request for a security problem, and don't send one by email or direct message.

Include what you found, how to reproduce it, and what it lets someone do. You will get an answer
in the advisory thread.

Supported version: the latest tagged release.

## How Palmface is never updated

The maintainer never sends updates, patches, fixes or install instructions through issues, pull
requests, comments, email, direct messages or any other repository. Only tagged releases in this
repository count. Anything else that claims to be a Palmface update, including a request to run
`curl … | bash`, is not one. Check a release before you install it: the README says how.

## What runs on your machine

- **`install.sh`**, when you run it: it copies kit files into `~/.config/palmface/`,
  `~/.claude/palmface/` and `~/.claude/skills/palmface-*/`, adds one marked block to a few
  dotfiles, merges hook entries and the voice setting into `~/.claude/settings.json`, and backs
  up every original in `~/.palmface-backup/`. It never uses sudo and never runs Homebrew. On an
  account whose login shell is bash, it then asks whether to switch the login shell to zsh, and
  runs `chsh -s /bin/zsh` only if you say yes. `chsh` asks for your Mac password itself;
  Palmface never sees it.
- **The tmux plugins**, fetched once by the terminal layer's install from GitHub, each at a
  pinned commit that is checked before use. tmux runs them when it starts. tmux-resurrect saves
  each pane's command line every 15 minutes (the tmux config says how to turn that off).
- **The Claude Code hooks**, on events in every session: each prompt, each finished turn, before
  and after a compaction. They are bash, read the hook input and the session transcript, and
  write only under `~/.claude/palmface/state/` (files readable by you alone), apart from the
  namer's one title line (below). None approves a tool call or a permission. All of them but one
  stay off the network.
- **The session namer**, the one hook that uses the network (cmux layer, on by default). For
  each new interactive session it sends the first prompt, at most 1500 characters, to Anthropic
  through your own Claude Code login, with `claude -p` and the small `haiku` model: no tools, no
  hooks, nothing saved as a session. The call keeps Claude Code's environment apart from the
  `CLAUDE_CODE_*` and `CMUX_*` variables, so `ANTHROPIC_*` variables are followed: with a gateway
  or proxy set in `ANTHROPIC_BASE_URL`, the first prompt goes to that gateway, and an
  `ANTHROPIC_API_KEY` is used as it is. A Bedrock or Vertex setup (`CLAUDE_CODE_USE_BEDROCK`,
  `CLAUDE_CODE_USE_VERTEX`) is not followed, nor a login held only in `CLAUDE_CODE_OAUTH_TOKEN`:
  with one of those and no Anthropic login the call fails and the session stays unnamed.
  It gets back a short name, writes it under `~/.claude/palmface/state/session-names/` and
  appends one title line (the line `/rename` writes) to that session's transcript. Nothing goes
  to any other party than Anthropic, or the gateway you set with `ANTHROPIC_BASE_URL`. A session
  usually costs one small call from your own Claude usage, or from the API key you set. If the
  reply breaks the name rules it asks once more; if naming fails it tries again on the next
  prompts, at most 3 tries (6 calls) per session, then stops. It stays out of headless and chain
  runs by checking for them: a `claude -p` parent process, and the markers `PALMFACE_AUTOPILOT`,
  `AUTONOMOUS` and `CLAUDE_CODE_SESSION_ATTENDED=0`. Without the Command Line Tools' `python3` it
  stays quiet. Switch it off with `PALMFACE_NAMER=off` given to `install.sh` (nothing is
  registered), or at run time with `PALMFACE_NAMER=off` or `PALMFACE_HOOKS=off` in Claude Code's
  environment: the `env` block of `~/.claude/settings.json`, or an `export` in your shell's rc
  file.
- **The cmux layer's commands**, run when you start them from cmux or the shell, or from the
  `--rows` agent below. No network. `palmface-pick` (the `+` picker) reads your projects folder
  and `~/.claude/projects`, and asks cmux to open a row; it writes no file. `palmface-rows`
  (sleep and wake, `doctor`, the chain rows) talks to cmux through its own command, reads `ps`
  and tmux, and writes only under `~/.claude/palmface/state/rows/`. Putting a session to sleep
  ends its `claude` process (busy sessions are refused); waking types the resume line into the
  row. cmux itself sends anonymous usage data by default (`sendAnonymousTelemetry`, in the
  `"app"` section of `~/.config/cmux/cmux.json`): that is cmux's own setting, and Palmface leaves
  it alone.
- **The chain rows agent**, only with `--rows` (never part of `--all`). `--rows` sets cmux's
  socket to `automation` mode, so any program running as your user can then drive cmux (open,
  rename and close rows, type into them), not only the programs cmux itself started. It also
  adds a login item: a LaunchAgent named `com.palmface.agent-rows` that starts at login, is
  restarted if it stops, and runs `palmface-rows chains`, which looks for chains every 20 seconds
  and only reads them. No network. If your `cmux.json` already sets `socketControlMode`,
  Palmface leaves it and prints the line to change. `uninstall.sh` stops the agent first, then
  removes it and puts `cmux.json` back. Without `--rows`, neither the agent nor the mode exists.
- **The statusline**, a node script Claude Code runs on every redraw. It reads the session
  transcript and runs read-only `git` in the project. Its one network call, to wttr.in, happens
  only if you set `PALMFACE_CITY`.
- **The shell layer** (`vibes.zsh`, the `camp` launcher), each time zsh starts, and the
  screensaver, after an idle stretch. No network.
- **The skills**, which are instructions Claude reads. Their scripts run only when a skill or you
  call them: `/palmface-chain` starts headless `claude -p` sessions in tmux, with the permission
  mode you choose. `/palmface-ultimate-plan` plans on your machine unless you pass `--cloud` and
  then say yes: only then do the planning prompt and your repository's code go to Anthropic's
  cloud planning, never on autopilot. `/palmface-transcript` writes the transcript and its
  record into your project (`transcripts/`), may add one line, `transcripts/`, to the
  project's `.gitignore` (on your yes, or on autopilot, which includes a run that cannot ask
  you, such as `claude -p`), and never sends it anywhere. The sub-agents it launches are told
  to only read, and Claude Code does not enforce that; the main thread does all the writing.

The README lists every file each layer writes, every switch that turns a part off, and how
uninstall puts things back.
