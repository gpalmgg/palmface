---
name: palmface-chain
description: Run a plan's numbered session prompts (docs/plans/<slug>/vN-session-prompt.md) back to back, each in a fresh headless claude -p inside a detached tmux session, with a prove and fix loop after each build and one review at the end. Stops at a broken relay, a GATE line in a handoff, a BROKEN prove verdict or a prompt marked HUMAN GATE. Use when a multi-session build has its prompts on disk and the user wants the remaining sessions run unattended instead of typing /clear between them. Triggers - "chain the sessions", "run the rest of the sessions", "activate the chain", "chain status", "stop the chain".
argument-hint: "[run|status|stop] <prompt-dir> --permission-mode MODE [--from N] [--until N] [--prove every|end|off]"
---

# palmface-chain

A relay for multi-session builds. Each build session reads a prompt file, does its work, commits,
writes `vN-handoff.md` and the next prompt, then ends. A small script in tmux runs the next prompt
in a fresh context, and after each build it runs a prove session and, when that finds defects, a
fix session, then proves again. State lives in files, so no session needs the previous one's
conversation.

The script is `~/.claude/skills/palmface-chain/scripts/chain.sh` (zsh, needs `git` and `tmux`;
`--help` lists every option). Prompts come from `/palmface-metaplan` or are written by hand. The
rules every session follows are in `references/` next to this file (the paths below are relative
to `~/.claude/skills/palmface-chain/`):
- `references/contract.md`: the loop's contract: files, placeholders, the two machine lines,
  classes A to D, `prove.md`, the ledger header;
- `references/pattern.md`: why the loop is built this way;
- `references/prove-session.md`, `references/fix-session.md`, `references/review-session.md`: the
  templates of the prompts the script writes for those sessions;
- `references/ledger.md`: the feedback ledger (the user's own words, and how its rows are checked);
- `references/front-door.md`: how to get from an idea to approved prompts before the first run;
- `references/chain-rows.md`: chains as rows in cmux (with the cmux layer), the bar on the row that
  launched a chain, and how to queue a chain behind the live ones.

## The loop

```
build N -> prove N, round 1 -> CLEAN: build N+1
                            -> FIXABLE: fix N, round 1 -> prove N, round 2 -> ...
                               (at most --rounds; the rounds stop when A+B does not shrink)
                            -> BROKEN: review, exit 10
a run that reaches its end:  one review session -> <prompt-dir>/REVIEW.md, one notification
                 (some stops skip the review: see "The stop rules and exit codes", below)
```

- **Prove** writes `<prompt-dir>/prove/<N>-<round>/report.md`, committed, ending with two machine
  lines: `VERDICT: CLEAN|FIXABLE|BROKEN` and `COUNTS: A=n B=n C=n D=n`. The script reads them; a
  missing line means the session failed and goes through the recovery leg, never "clean". The
  prove session follows `/palmface-prove`'s "Chain mode" and needs `<prompt-dir>/prove.md` (how to
  start the thing, what to walk, what is off-limits); if it is missing, round 1 writes it.
- **Must shrink:** when A+B does not drop from one round to the next, or the last round is still
  FIXABLE, the rounds stop, a `## Round stopped at N-R` note goes to `<prompt-dir>/for-you.md`,
  and the next build runs. Class C and D findings (taste, facts only the user knows) go to
  `for-you.md` too; the loop never fixes them.
- **Done test per session:** build and fix: `claude` exited 0, HEAD moved, the handoff exists.
  Prove: the same plus the two machine lines. Review: `REVIEW.md` written (if the review session
  fails, the script writes a short one itself).
- **Recovery leg:** a session that fails its done test is not the end. The script writes
  `<tag>-resume-K.md` and runs it in a fresh context, up to `--retries` times per session. A hung
  session is killed by the stall watchdog (`--stall`, no transcript, tree or CPU activity) or the
  wall clock (`--timeout`) and takes the same leg. A usage limit, an auth or a network failure
  waits and backs off instead, without using up retries.
- **State:** `<logdir>/state` holds the position. A relaunch without `--from` resumes from it;
  `--from` clears it.

## Run

1. Find the prompt folder (`docs/plans/<slug>/`) and list its `vN-session-prompt.md` files with
   which already have a `vN-handoff.md`. Say which range will run.
2. Pre-flight. Stop at the first failure and say why in one line:
   - the working tree is clean (the script refuses otherwise; never commit the user's work to
     make it clean);
   - the first prompt's "Before this prompt" git expectation matches `git log`;
   - the plan files and prompts are committed (`/palmface-metaplan` ends by committing them).
     The autopilot record (`.autopilot/`, `OUTBOX.md`, `REVIEW.md`) doesn't count as dirty;
   - any prompt that installs on real data, sends something to other people or spends money has a
     line that starts with `HUMAN GATE` (after any `#`, `>`, `*` or emoji). The chain stops before
     it. If the plan has such a step and the line is missing, add it to that prompt and tell the
     user. Don't start any other line with those words;
   - each prompt tells its subagents to write their findings to a file in the plan folder, so the
     result survives on disk and the session reads only what it needs;
   - with `--prove every` or `end`: `prove.md` in the prompt folder says how to start the thing
     and what is off-limits (or round 1 will write it), and the user knows what a prove session
     will run (step 3).
3. **Ask for the permission mode** with `AskUserQuestion`. It has no default and you never choose
   it for the user. In a headless session a tool that isn't allowed is denied, not asked, and
   every session has to edit files, run the tests and `git commit`. If it can't commit, the relay
   breaks after session one. So the real choice is:
   - **(Recommended, for a repository the user trusts)** `acceptEdits` plus allow rules for what
     the sessions must run: the test command, `git add` and `git commit`, for example
     `"permissions": {"allow": ["Bash(git add:*)", "Bash(git commit:*)", "Bash(npm test:*)"]}`.
     Propose them for the project's `.claude/settings.local.json`, which is yours alone and meant to
     stay out of git, not the committed `.claude/settings.json`, which would hand the same rules
     to everyone who clones the repository. Show the user the rules; they add them, or approve
     you adding them. If `git check-ignore .claude/settings.local.json` prints nothing, offer to
     add it to `.gitignore` too. Edits are allowed; everything else runs only if a rule allows it.
     `dontAsk` works the same way, with edits also under the rules. Tell the user three things
     before they pick:
     - **It is not a sandbox.** With edits allowed, `npm test` and `git commit` run whatever the
       repository's test script and git hooks say, so a session (or text it read and obeyed) can
       change those and run them, unattended. Use it only on a repository whose contents they
       wrote or fully trust, with prompt files they wrote. For anything else, run the chain in a
       container or a VM.
     - **Trust comes first.** Claude Code ignores a project's rules until that folder has been
       trusted, and headless sessions never show the trust prompt. If the user hasn't opened
       Claude Code in this project folder and accepted it, they do that once first, or session
       one can't commit (its `.err` says the rules were ignored).
     - **What trusting enables.** Trusting a folder also turns on that project's own Claude Code
       settings, including any hooks in its `.claude/settings.json`, which are commands Claude
       Code runs on its own. Fine for their own repository; a reason not to trust one they
       didn't write.
   - `bypassPermissions`: every session runs any command with no checks, unattended. Only for a
     throwaway or sandboxed checkout, never for a repo holding anything they can't lose;
   - `auto`, where the user's version has it: Claude Code's own checks decide each tool call
     instead of the user's rules. It is not a sandbox either;
   - `plan`, or the default ask-every-time mode: sessions can't make changes. Not useful here.

   **Prove and fix sessions run the product.** Under `acceptEdits` or `dontAsk` they are denied
   whatever no rule allows, and a prove round that cannot start the thing reports `BROKEN`, which
   ends the run after its first build. So with `--prove every` or `end` the rules also cover what
   `prove.md` starts and drives: the start command (`Bash(npm run dev:*)`, `Bash(./bin/app:*)`),
   the calls it makes (`Bash(curl:*)`), and any browser tool the user wants the prove session to
   use. The generated prompts run every test runner through the heavy lock by its full path, so
   allow each one that way, for example
   `Bash(<home>/.claude/skills/palmface-chain/scripts/heavy.sh npm test:*)` with the user's real
   home folder in place of `<home>` (a Bash rule is matched against the command as the session
   types it). Never allow the heavy lock on its own (`heavy.sh:*`): any command could run through
   it. `chain.sh run` prints a one-line warning whenever `--prove` is not `off` and the mode is
   not `bypassPermissions` or `auto`:
   "prove and fix sessions that run the product may be denied tools". It never stops the launch.
   If the user would rather not write those rules, `--prove off` is the safe route (the plain
   relay, plus the review).

   `claude --help` lists the modes the user's version has; the script passes the name through.
   On autopilot (the user switched it on for this folder with `/palmface-autopilot`, or
   `PALMFACE_AUTOPILOT=on`), follow `~/.claude/palmface/references/autopilot.md`: do not guess a
   riskier mode than the user has already stated; log the choice to `.autopilot/decisions.md`, or
   queue the question in `.autopilot/queue.md` and do not launch.
4. Preview, then launch:

   ```
   ~/.claude/skills/palmface-chain/scripts/chain.sh run <prompt-dir> --permission-mode MODE --dry-run
   ~/.claude/skills/palmface-chain/scripts/chain.sh run <prompt-dir> --permission-mode MODE
   ```

   The options:

   | Option | Default | What it does |
   |---|---|---|
   | `--from N`, `--until N` | the first prompt without a handoff, to the last | the range; `--until` below `--from` is refused (exit 2) |
   | `--prove every\|end\|off` | `every` | prove after every build, only after the last one, or never |
   | `--rounds N` | 3 | prove and fix rounds per build at most |
   | `--review on\|off` | `on` | one review session at the end that writes `REVIEW.md` |
   | `--retries N` | 2 | fresh-context resumes of a failed session |
   | `--timeout S` | 28800 | wall clock per session, in seconds |
   | `--stall MIN` | 45 | kill a session after MIN minutes with no activity (0 is off) |
   | `--model M`, `--fallback M` | claude's own, none | passed as `--model` and `--fallback-model` |
   | `--prefix P`, `--name NAME` | `v`, the folder name | file prefix; tmux session `chain-NAME` |
   | `--resume` | off | with `--from N`: that session's earlier run stopped; resume it |
   | `--project DIR`, `--claude-bin PATH`, `--max N` | git root, `claude` on PATH, 999 | |
   | `--dry-run` | | print what would run; start nothing, write nothing |

   The script sets `PALMFACE_AUTOPILOT=on`, `CHAIN_NAME`, `CHAIN_TAG` and `CHAIN_PHASE` for every
   headless session and clears every `CMUX_*` variable first. It holds the Mac awake with
   `caffeinate` while it runs and waits (up to 12 hours) while the Mac is on battery or the lid
   is closed; a closed lid still sleeps the Mac, so tell the user to keep it open.
5. Report in one short block: range, permission mode, prove mode, tmux name (`chain-<name>`), log
   folder, the stop rules, where the human gate is, and the warning if the script printed one.
   Then stop. Do not poll.

## The stop rules and exit codes

The run ends through the review session (unless `--review off`) when:
- the next build prompt is missing (the run is done, exit 0);
- a prompt, generated ones included, has a `HUMAN GATE` line, a handoff has a line starting
  `GATE:`, or a prove verdict is `BROKEN` (exit 10);
- a session still fails its done test after `--retries` resumes (exit 5); stalls used up the
  retries (exit 11); an environmental wait (usage, auth, network, power) ran past its cap (exit 12).

A dirty working tree before a build stops the run at once (exit 3) with the notification only: no
review session and no REVIEW.md. `chain.log` lists the stray files. Clean or commit them, then run
again; the saved position resumes. Two rare ends also skip the review: the loop finding nothing to
run at its start (exit 0), and a state file that names an unknown phase or holds no position
(exit 67; the state file is kept for you to look at).

`chain.log` ends with `run ends: <why> (exit N)` and `chain exited N`; every end sends one
notification. At launch the script refuses with: 2 a usage error, 3 `tmux` or `claude` missing,
66 no such folder, 67 nothing to run (every prompt through `--until` has a handoff, or the saved
position is past `--until`), 68 this chain is already running (or its tmux name belongs to another
project), 69 a dirty tree, 70 no first prompt, 71 the first prompt is a HUMAN GATE, 72 too many
chains are live (two by default).

Logs and per-session output are in `~/.claude/palmface/state/palmface-chain/<name>/` (`chain.log`,
`state`, `rounds.tsv`, `running`, `<tag>.out`, `<tag>.err`, the generated prompts and handoffs,
`shots/`); a session's `.out` file stays empty until that session ends, which is normal.

## The heavy lock

`~/.claude/skills/palmface-chain/scripts/heavy.sh <command>` runs an install, a build or a test
runner while it holds one lock for the whole machine
(`~/.claude/palmface/state/heavy-lock/`), so two sessions never run heavy jobs at once. The
generated prompts tell every session to wrap those commands in it. It waits up to
`HEAVY_WAIT_MIN` minutes (default 60); exit 75 means it never got the lock. A stale lock (dead or
reused process) is cleared. Never wrap a server that keeps running, and never call it from inside
another `heavy.sh` call: the inner call waits for the outer lock and gives up with 75.

## Status and stop

- `chain.sh status <prompt-dir>`: tmux state, the saved position, last log lines, `git log -3`,
  `git status`. Add one sentence: which session is running, which stopped and why.
- `chain.sh stop <prompt-dir>`: kills the loop and its tmux session. Committed work stays;
  uncommitted work stays in the tree. Say so and show `git status --short`.

## When the chain stopped early

Read `chain.log`, the last `.err` and `REVIEW.md`. Report the reason in two sentences. Check
`git worktree list` for half-built work. Do not relaunch unless asked; when asked, relaunch once
the tree is clean or the leftovers are committed or discarded by the user. Without `--from` the
script resumes from its saved position; `--from N --resume` does the same by hand for a build
session whose leftovers are its input. Never hand-write a resume prompt.

## Rules

- Never chain a HUMAN GATE prompt; never delete a `HUMAN GATE` line.
- One chain per project at a time. Parallel headless sessions are heavy on a laptop.
- A session with nobody to ask must make its judgement calls from the prompt. If a prompt leaves
  a real decision open, fix the prompt before launching.
- A scheduled "commit everything" job (cron, launch agent) can fool the HEAD-moved check by
  committing half-done work. Mention this if the chain will run through such a job's time.

## Writing a good session prompt

Each prompt must work for a reader with no memory. Shape: where the repo stands (expected top
commit; "if not, say so and stop"), what to build, what to read first in order, the rules (tests,
frozen files, commit format, heavy jobs through the heavy lock), and what to leave behind (tick
`build-spec.md`, write `vN-handoff.md`, write the next prompt in this same shape, commit).
