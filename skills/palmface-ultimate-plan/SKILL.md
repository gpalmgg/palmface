---
name: palmface-ultimate-plan
description: The planning entry point. Routes planning to the local /palmface-deep-plan by default, or to Claude Code's cloud planning (ultraplan) only when the user passes --cloud and agrees after seeing what leaves the machine: on that path the planning prompt and the repository's code go to Anthropic's cloud. Either way the output is the same three plan artifacts (research.md, plan.md, build-spec.md in docs/plans/<slug>/), plus the brief. Use for any non-trivial feature, refactor or build that needs strategic planning. Triggers on "/palmface-ultimate-plan", "plan this", "ultimate plan", "plan in the cloud".
argument-hint: "\"description\" | @brief.md [--cloud | --local] [--research-first]"
---

# palmface-ultimate-plan: one entry, two engines, same artifacts

Announce: "Using palmface-ultimate-plan to route this through a planning engine and produce a full artifact set."

This skill is a router, not a replacement. It picks a planning engine, then hands off to `/palmface-deep-plan` sections 3 to 6 for the artifacts. The output shape is the same for both engines (the three plan artifacts `research.md`, `plan.md`, `build-spec.md` in `docs/plans/<slug>/`, plus `brief.md`), so `/palmface-build`, `/palmface-prove` and `/palmface-stress-test` keep working.

## What leaves the machine

- **Local engine (the default):** only what any Claude Code session sends. Nothing extra.
- **Cloud engine:** the planning prompt (built from the brief) and the repository's code go to Anthropic's cloud. Cloud planning is started by the user, in Claude Code, if their version offers it (see /help). This skill does not know exactly what that feature reads, so assume anything in the project, pushed or not, may leave the machine.

Do not use the cloud engine for code that may not be shared with Anthropic: code under an NDA, a client's code, or a repo with secrets in it. The cloud engine is not private.

## The two engines

| Engine | Where research runs | When to pick |
|---|---|---|
| `local` (default) | `/palmface-deep-plan` section 2 (and 2b), 1-3 general-purpose subagents on this machine | Almost always. Small or large repos, anything that must not leave the machine |
| `cloud` | Claude Code's cloud planning (ultraplan), started by the user | The user asked for it with `--cloud` and the code may be shared with Anthropic |

## Mode selection

Read `$ARGUMENTS`:

- `--cloud` (alias `--ultraplan`) asks for the cloud engine.
- `--local` (alias `--classic`), or no flag, means the local engine.
- `--research-first` passes through to the local engine (`/palmface-deep-plan` section 2b).

There is no auto-detection. The cloud engine runs only when both are true: the user passed `--cloud` in this invocation, and the user said yes after you showed the disclosure above (what leaves the machine). If either is missing, use the local engine. Show the chosen engine and the reason before you start:

```
Engine: local
Reason: default (no --cloud)
Override: --cloud (sends the repo to Anthropic's cloud)
```

On autopilot (the user switched it on for this folder with `/palmface-autopilot`, or `PALMFACE_AUTOPILOT=on`): never use the cloud engine. It shares code outward, and only the user can start ultraplan. Use the local engine, log the choice to `.autopilot/decisions.md`, and if `--cloud` was asked for, add one line to `.autopilot/queue.md` saying the cloud run was skipped. Read `~/.claude/palmface/references/autopilot.md` (point 3: anything that sends or shares outward is held, never done).

## 1. Entry: delegate to /palmface-deep-plan section 1

`/palmface-deep-plan` already handles entry (file ref, text, interview, `--research-first`, `--revise`). Do not reinvent it. Read `~/.claude/skills/palmface-deep-plan/SKILL.md` section 1 and follow it. Write the result to `docs/plans/<slug>/brief.md` (or use the brief file the user gave), and create the folder.

## 2. Research: engine-specific

### Engine = local

Follow `/palmface-deep-plan` section 2: dispatch 1-3 general-purpose subagents, consolidate into `research.md` and delete the per-area files. Skip its chat summary and closing question ("Research done. Anything missing or wrong before I draft?"): section 2.5 summarizes and asks once, and handles `--research-first` (deep-plan's 2b loop).

### Engine = cloud (manual pass-through)

Claude cannot start ultraplan itself: it is a feature of the user's Claude Code session, not a skill you can call. So the cloud engine is a pass-through: you prepare the prompt, the user runs it, the user brings the result back.

1. State the disclosure again, plainly: "With the cloud engine the planning prompt and this repository's code go to Anthropic's cloud. You start cloud planning yourself, in Claude Code, if your version offers it (see /help). Assume anything in the project, pushed or not, may leave your machine. Not for NDA, client or secret-bearing code." Ask the user to confirm. Without a clear yes, use the local engine.
2. Check the working tree (`git status --short`) and tell the user what is uncommitted or not pushed, so they know what the project holds before they start. Do not promise what the cloud run will or will not see.
3. Compose the research prompt: the brief from section 1 plus this suffix:
   > "Use the codebase context. Output a research.md with: (a) architecture map, (b) dependency analysis, (c) conventions, (d) recommended approach with 2-3 options including a wildcard, (e) anti-patterns to avoid. Do NOT output an implementation plan: research only. We will draft the artifacts locally afterward."
4. Save it to `docs/plans/<slug>/.ultraplan-prompt.txt` for the user to copy.
5. Stop and hand off with numbered steps:
   ```
   Cloud engine: manual handoff needed
   1. Open a Claude Code session in this repo.
   2. Start ultraplan the way your Claude Code version offers it (see /help).
      If it does not offer it, tell me and I will use the local engine.
   3. Paste the prompt from docs/plans/<slug>/.ultraplan-prompt.txt
   4. Review the result. If it drifts into implementation, comment:
      "Research only, no implementation plan."
   5. Approve it and bring the returned text back.
   6. Save the returned text to docs/plans/<slug>/research.md
   7. Reply "continue" here and I will proceed to drafting.
   ```
6. Wait for "continue". Do not try to start ultraplan yourself.
7. Read `docs/plans/<slug>/research.md`. If it is missing, stop and offer the local engine.
8. Gap check: the cloud run may not know the user's local skills or setup. Check `research.md` against the brief. If a gap matters, have one fresh general-purpose subagent enrich it locally, and note the addition under a heading `## Local enrichment (after the cloud run)` so it is clear what came from where.

## 2.5 Research review (both engines)

Summarize `research.md` in chat. Ask: "Research complete via [engine]. Anything missing or wrong before I draft the plan?" Wait for the answer. On autopilot, decide and log instead of asking.

With `--research-first` on the local engine, `/palmface-deep-plan` section 2b is the review: run its loop, and its per-round question takes the place of the single question above (not in addition to it).

## 3. Hand off to /palmface-deep-plan sections 3 to 6

From here the work is identical for both engines. Read `~/.claude/skills/palmface-deep-plan/SKILL.md` and follow its sections 3 (Draft), 4 (Annotation loop), 5 (Validate) and 6 (Handoff) yourself, with the `research.md` already in the folder standing in for section 2. Deep-plan does not skip its research on its own when a `research.md` exists, so do not call it from the top. For a later revision, use `/palmface-deep-plan --revise @docs/plans/<slug>/`.

All three artifacts get generated. Do not reimplement those sections here: trust them.

Deep-plan's section 6 ends by offering one challenge per planning cycle (`/palmface-stress-test`, `/palmface-heartwood`, `/palmface-premortem` or `/palmface-canopy`), then `/palmface-build`. After the build, `/palmface-prove` acceptance-tests it.

## Engine receipt

After the section 6 handoff, append one line:

```
Planning engine: <local|cloud>
```

It shows up in the handoff so later you can tell which engine produced the plan.

## Failure modes

| Failure | Recovery |
|---|---|
| Cloud engine: auth or access error | Ask the user to retry once. If it still fails, use the local engine and say so. |
| Cloud engine: the run stops before it finishes | Save what came back as `research.md`, mark it partial, and fill the gaps with the local research (section 2). |
| Cloud engine: no `research.md` after "continue" | Stop and offer the local engine. |
| The local research subagents fail too | Do the research yourself in the main session, then go on with section 2.5, and write incident notes to `docs/plans/<slug>/incidents.md`. |

## Integration

```
brief.md --+--> local (deep-plan research) --+
           |                                 +--> research.md --> deep-plan sections 3-6
           +--> cloud (ultraplan, --cloud) --+        --> research.md, plan.md, build-spec.md
                                                      --> one challenge --> /palmface-build
```

- **Upstream:** `/palmface-intake` briefs, `/palmface-seedbed`, and `superpowers:brainstorming` (optional, when the superpowers plugin is installed).
- **Downstream:** `/palmface-deep-plan` (sections 3 to 6), then one challenge (`/palmface-stress-test`, `/palmface-heartwood`, `/palmface-premortem` or `/palmface-canopy`), then `/palmface-build` and `/palmface-prove`.

## Does not

- Reimplement `/palmface-deep-plan`. It is a router; deep-plan's sections 3 to 6 are the artifact contract.
- Clone the cloud review UI. That is a feature on Anthropic's side; use it when routing to cloud, do not recreate it.
- Send code to the cloud on its own: the cloud is the user's explicit choice each time.
- Claim the cloud engine is private: it is not.
