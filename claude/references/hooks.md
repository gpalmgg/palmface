# Palmface's hooks

Small scripts Claude Code runs at fixed moments. Each one backs a section of Palmface's
`CLAUDE.md`, and each one is a single switch away from off.

They live in `~/.claude/palmface/hooks/` and are registered in `~/.claude/settings.json` as
`/bin/bash "$HOME/.claude/palmface/hooks/<name>.sh"`. They need nothing beyond stock macOS
(bash, `plutil`, awk, grep): no python, jq or node. The one exception is the session namer
(below), which needs the Command Line Tools' `python3`. Every one exits 0 when something goes
wrong, so a broken hook never stops your session.

## The list

| Hook | When it runs | What it does | Blocks? | Switch |
|---|---|---|---|---|
| `critter-of-the-turn.sh` | each prompt | hands Claude one critter for the reply (owls at night, cats by day) | no | `PALMFACE_CRITTERS=off` |
| `vibe-sound.sh` | turn ends · needs you | a soft macOS system chime | no | `PALMFACE_SOUNDS=off`, or the file `~/.claude/palmface/sounds.off` |
| `judgment-preflight.sh` | each prompt | when you ask for an assessment, reminds Claude to name assumptions, unknowns and risks first | no | `PALMFACE_PREFLIGHT=off` |
| `sycophancy-stop.sh` | turn ends | sends back a reply that leans on agreement or praise instead of substance | once | `PALMFACE_SYCOPHANCY=off` |
| `closing-drip.sh` | each prompt + turn ends | after "are we done?", sends back a reply that hands you a fresh list of open work | once | `PALMFACE_CLOSING=off` |
| `anti-guessing.sh` | turn ends | sends back a reply that ends on a question in prose, or rests on an unasked guess | once | `PALMFACE_GUESSING=off` |
| `context-size.sh` | each prompt | when the context passes 150K, 250K and 400K tokens, asks Claude (once each) to tell you and offer a handoff file | no | `PALMFACE_CONTEXT=off`; first threshold `PALMFACE_CONTEXT_NUDGE` |
| `context-guardian.sh` | before a compaction · right after | saves a snapshot of the session (last request, files edited, git state, plan files), then hands it back to Claude | no | `PALMFACE_GUARDIAN=off` |
| `cost-tracker.sh` | turn ends | keeps a token ledger per session and model; `cost-tracker.sh report` reads it | no | `PALMFACE_COST=off` |
| `session-namer/hook.sh` (cmux layer) | each prompt, until the session has a name | names a new session from its first prompt: the one hook that uses the network (see "The session namer") | no | `PALMFACE_NAMER=off` |
| `session-namer/applier.sh` (cmux layer) | each prompt · session start | hands that name to Claude Code as the session title, never over a title you gave it | no | `PALMFACE_NAMER=off` |

`PALMFACE_HOOKS=off` turns every one of them off at once. (It doesn't touch the statusline. To
remove that, delete `statusLine` from `~/.claude/settings.json`.)

## Setting a switch

Put it in the `env` block of `~/.claude/settings.json`, which every session reads:

```json
{ "env": { "PALMFACE_GUESSING": "off" } }
```

or export it in the shell you start `claude` from.

## The session namer

The cmux layer adds two hooks that give each new interactive session a short name, such as
`🦉 cmux setup`, so you can find it again in the session list. It is on by default, and it is
the one Palmface hook that uses the network. Every other hook stays off it.

- **What is sent:** the first prompt of the session, at most 1500 characters (a prompt under
  three words waits for the next one). Nothing else from the session.
- **To whom:** to Anthropic, through your own Claude Code login: `claude -p` with the small
  `haiku` model, no tools, no hooks, nothing saved as a session. The call keeps Claude Code's
  environment apart from the `CLAUDE_CODE_*` and `CMUX_*` variables, so `ANTHROPIC_*` variables are
  followed: with a gateway or proxy set in `ANTHROPIC_BASE_URL`, the first prompt goes to that
  gateway, and an `ANTHROPIC_API_KEY` is used as it is. A Bedrock or Vertex setup
  (`CLAUDE_CODE_USE_BEDROCK`, `CLAUDE_CODE_USE_VERTEX`) is not followed, nor a login held only in
  `CLAUDE_CODE_OAUTH_TOKEN`: with one of those and no Anthropic login the call fails, and the
  session stays unnamed. Nothing goes to any other party than Anthropic, or the gateway you set
  with `ANTHROPIC_BASE_URL`.
- **When:** on a new session's first prompt, in the background (it never slows a reply). If
  naming fails it tries again on the next prompts, at most 3 tries per session. It stays out of
  headless and chain runs by checking for them: a `claude -p` parent process, the markers
  `PALMFACE_AUTOPILOT` (any value but `off`), `AUTONOMOUS`, and `CLAUDE_CODE_SESSION_ATTENDED=0`
  (which Claude Code sets for unattended runs in the versions that set it). A run started some
  other way without those markers is not recognised. A session that already has a title (one
  you gave it with `/rename`, a chain's) is never renamed.
- **What it costs:** usually one small call per new session, from your own Claude usage, or from
  the API key you set. If the reply breaks the name rules it asks once more, so a try is at most 2
  calls; a session gets at most 3 tries, so at most 6 calls. Once its tries are used up, the
  session stays unnamed.
- **Off:** `PALMFACE_NAMER=off` given to `install.sh` registers nothing. At run time the hooks
  read `PALMFACE_NAMER=off` (or `PALMFACE_HOOKS=off`) from Claude Code's environment, so set
  it in the `env` block of `~/.claude/settings.json` or `export` it in your shell's rc file;
  setting it only for the install command does not switch off hooks already registered.
- **Needs:** the Command Line Tools' `python3`. Without it the namer stays quiet; it never runs
  `/usr/bin/python3`, which on a Mac without the tools opens an installer dialog.
- **Test seams:** `SESSION_NAMER_PYTHON` and `SESSION_NAMER_CLAUDE_BIN` choose the python and
  the `claude` it runs, for the kit's tests. Leave them unset.

## How "blocks once" works

A Stop hook that disagrees with a reply exits with code 2 and writes a short note. Claude Code
shows the note to Claude, which then writes a corrected follow-up (the original reply has
already been shown to you). Claude Code marks that follow-up turn, and Palmface's hooks never
block it, so each reply is sent back at most once and nothing can loop.

Words inside code, inside "double quotes" and in `>` blockquotes are ignored, so Claude can
discuss these phrases without tripping anything.

## Quiet on autopilot

`closing-drip`, `anti-guessing` and `context-size` stay quiet when nobody is there to answer:

- while the user has switched autopilot on for the project folder with `/palmface-autopilot`
  (the switch is in `~/.claude/palmface/state/autopilot/`; a `.autopilot/on` file inside a
  project is ignored, so a repository can't quiet them; see `autopilot.md`);
- with `PALMFACE_AUTOPILOT=on` set (handy for `claude -p` and scripted runs);
- when Claude Code marks the run unattended (`CLAUDE_CODE_SESSION_ATTENDED=0`, in versions
  that set it).

They also stay quiet for a turn in which Claude already used `AskUserQuestion`.

## Files they read and write

| Hook | Reads | Writes |
|---|---|---|
| critter-of-the-turn | `~/.claude/palmface/critters.txt`, your `~/.claude/palmface-local/critters.txt` | nothing |
| vibe-sound | `/System/Library/Sounds/` | nothing |
| judgment-preflight, sycophancy-stop | the hook's JSON | nothing |
| anti-guessing | the hook's JSON, the session transcript | nothing |
| closing-drip | the hook's JSON, the session transcript | `~/.claude/palmface/state/closing-drip/` (a flag per session, removed after the reply) |
| context-size | the session transcript | `~/.claude/palmface/state/context-size/` (one number per session) |
| context-guardian | the session transcript, git | `~/.claude/palmface/state/context-guardian/<session>.md` (key-shaped strings in the last request masked; lists only files this session wrote) |
| cost-tracker | the session transcript and its subagents' transcripts | `~/.claude/palmface/state/cost-tracker/sessions.tsv` |
| session-namer | the hook's JSON, the session transcript's first lines | one title line appended to the transcript (the line `/rename` writes); `~/.claude/palmface/state/session-names/` (a name and a marker per session) |

The transcript is the file Claude Code itself names in each hook's input. It is only read,
except that the namer appends its one title line.
The hooks write with `umask 077`: state folders are 0700 and files 0600, readable by you alone.
When you uninstall Palmface, the cost ledger, chain logs and anything else made under
`~/.claude/palmface/` after install are moved to `~/.palmface-backup/uninstall-<ts>/kept/`; the
statusline caches, the guardian's snapshots and the namer's names are removed.
Old state is swept as it goes (a day for closing-drip, a week for context-size and the
guardian). The cost ledger is a ledger: it keeps one row per session and model until you delete
it.

## Known limits

- The Stop hooks read prose with patterns. They will sometimes miss, and now and then they
  will send back a reply that was fine. One extra turn is the cost; switch a hook off if it
  keeps misfiring for the way you work.
- In a session without `AskUserQuestion` (some headless setups), `anti-guessing` would ask for
  a tool Claude can't use. Run those with `PALMFACE_AUTOPILOT=on` or `PALMFACE_GUESSING=off`.
- `cost-tracker` counts tokens only. For dollars, write your own
  `~/.claude/palmface-local/prices.tsv` (format in the script's header). Prices change, so
  Palmface ships none. If your Claude Code copies an old conversation into a new session when
  you resume it, the copied replies are counted again under the new session.
- The Stop hooks read Claude's reply from the hook's input, or from the transcript's last
  reply on Claude Code versions that don't send it. The transcript readers follow Claude Code's
  current transcript format; if that format changes, they go quiet rather than break.
- The patterns read English only.
