# The session-chain pattern (portable layer)

This is the part that survives a change of tool. The script in `scripts/chain.sh` is the wiring and will rot.

## The pattern

A multi-session build is a relay. Each session:

1. starts from a **prompt file on disk** that a fresh context can act on alone: where the repo stands (expected commit on top), what to build, what to read first and in which order, the rules, and what to leave behind;
2. does its work with per-task review and a gate;
3. writes a **handoff file** (what exists, shapes as built, judgement calls, follow-ups outside its scope);
4. writes the **next session's prompt file** in the same shape;
5. commits, and ends. The session never ends by asking a person to clear context or paste a prompt: the close is "the chain runs the next session".

A loop outside the session runs the files in order, each in a fresh context. When a session ends without finishing (no commit, no handoff, non-zero exit, killed by a wall clock), the loop does not stop: it writes a **resume prompt** (the original prompt, why the run stopped, the commits since it started, the state of the tree and any side worktrees, where the subagents' reports are) and runs that in a fresh context, a bounded number of times. Only then does it stop. The hard stops are the ones a model should not decide: no next prompt, a dirty tree at launch, a session marked as a human gate.

The resume prompt is the part that makes it a chain rather than a queue. Without it, one killed subagent ends the night; with it, the next context picks up the half-built work the way a colleague would the next morning: read the log, read the diff, finish, hand off.

## The build, prove, fix, review loop (portable)

Building is half of a run. Between builds the loop checks the work the way its owner would, then repairs, then checks again:

1. **Build N** (as above).
2. **Prove N:** a fresh session uses the real thing at real data size (not fixtures), against a **ledger** of the owner's past feedback. It writes a report whose last two lines are machine-readable: a verdict (clean, fixable, broken) and counts by class (A catchable defect, B predictable taste, C taste only the owner can judge, D facts only the owner knows). A fresh reviewer subagent reads the ledger and the brief's Taste anchors and Never list, and files A and B only with evidence; taste goes to the owner as C, never decided by the loop. A report without the machine lines is a failed session, never a clean one.
3. **Fix:** a fresh session fixes A first (ledger items that came back before everything else), then B; C and D wait for the owner. One fresh subagent per finding.
4. **Prove again.** Rounds are bounded and **must shrink**: if A+B does not fall, the rounds stop and the remainder goes to the owner's list.
5. **Review:** every run that stops on its own terms ends in one review file for the owner (why it stopped, what was built, proof table, ledger, what waits for them, cost), and a notification with the reason; a dirty tree stops at once with only the notification.

Files are the only state (a position file lets a killed loop resume at the exact session). The loop distinguishes failures that come from the environment (usage limit, auth, network, unknown fast failure: wait and retry, retries untouched) from failures in the work (bounded retries), and detects stalls by watching for progress (transcript, files, CPU of the process tree), not by the clock alone.

## Parallel work inside a session

A session may run independent tasks at once as subagents: at most 3 at the same time, only tasks that share no files, code tasks each in their own git worktree that the session merges after reading the diff. Each subagent writes its report to a file. A task that needs another's output waits for it.

## One heavy job at a time

On a small machine two chains must not run installs, builds or test runners at the same moment. `scripts/heavy.sh <cmd>` (never call it inside another heavy.sh or inside a script that takes it: a nested call deadlocks) wraps those commands in a machine-wide lock (a mkdir lock whose holder file carries the pid and the process start time, so a reused pid cannot hold it forever; it waits up to an hour and fails loudly, exit 75). The pattern: a cheap atomic lock around the heavy step only, never around a long-running server, so chains interleave instead of serializing.

## Why it works

- State lives in files, not in a conversation. A fresh context costs nothing in fidelity if the prompt is complete.
- The handoff is written by the session that knows the most, right after it finished, not reconstructed later.
- The stop rules are mechanical and cheap: git state and file existence, not model judgement.
- Human gates stay human. Anything that touches live data, money or other people is a `HUMAN GATE` line at the top of its prompt and the loop refuses to run it.

## Prompt-file shape that has worked

```
cd <repo>. <one paragraph: what is approved, what is built, what this session builds. "Don't re-plan.">

## Before this prompt
<git log expectation; "if not, say so and stop">; the handoff to read first.

## Start
<the command to run, e.g. /palmface-build @docs/plans/<x>/ session N; task order and parallel groups>

## Read first, in this order
<numbered list of files with the sections that matter>

## Rules for this build
<test discipline, frozen files, gate command, baseline reds, commit format, who commits, where ADR drafts go, "subagents send reports with SendMessage">

## After <session>
<tick build-spec, write <next>-handoff.md, write <next+1>-session-prompt.md in this file's shape, commit. The chain runs the next session; never tell the owner to /clear or paste.>
```

Also written per plan: `prove.md` (how to start the thing, URL or command, flows to walk, which data, off-limits, `mode: run` or `review-only` for documents). See `contract.md` for its exact shape.

## Failure seen in the wild

Headless `claude -p` kills background subagents still running 10 min after the orchestrator's last turn (`CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS`). One early run lost its two implementers mid-build, exited 0 without a handoff, and the chain stopped. Both implementers' worktrees held passing work. Two lessons: the loop must wait for background work (set the ceiling to 0, add a wall clock instead), and a stopped session's leftovers are inputs for the resume, not garbage.

A nightly "commit everything" backup job is a second hazard: it commits half-done work under its own message and fools a HEAD-advanced check. The loop leaves a `running` marker so such jobs can skip a repo with a live chain.

## Known limits

- Headless mode gives no progress stream; the signals are HEAD advancing, the handoff appearing, and (for stalls) the transcript, the project tree and CPU time of the session's process tree.
- A session that stalls on a question has nobody to ask. Prompts must make the judgement calls or name the default.
- Cost: one fresh orchestrator per session plus its subagents. Pick the model deliberately.
