---
name: palmface-prove
description: Acceptance testing of a built system through its real interfaces, the way its user would use it, producing hard evidence (commands run, output captured, screenshots) and an honest verdict. Two independent testers, one with fresh eyes and one who also knows how the build went, each write to their own folder. Use after a build is finished and before handoff or release, or when the user says "/palmface-prove", "prove it works", "acceptance test this", "try it as a user would".
argument-hint: "[slug]"
---

# palmface-prove: does it actually work for the person who will use it?

Goal: the user can pick up the built thing and use it immediately, with no errors, no missing dependencies and no "it works if you first do X". `/palmface-prove` finds out whether that is true.

Principles:
- **Interfaces only.** You test through what a user touches (CLI, URL, UI, API, files produced). You do not read source code to decide whether something works. A system that works with ugly code passes; a system with tidy code that fails when run, fails.
- **Function and breakage, not taste.** For anything visual, check that nothing is broken and hand the look to `/palmface-look`. Report `LOOK: awaiting the user` rather than judging style.
- **"It loads" is not "it works".** Use the feature, then check the result.
- **Evidence or it did not happen.** Every PASS cites a command and its output, or a saved screenshot.
- **No persona.** There is no imagined person to simulate. You work from the spec and the user's stated goals only.

## Chain mode

Active only in a prove session that `/palmface-chain` started: its environment has `CHAIN_PHASE=prove` (with `PALMFACE_AUTOPILOT=on`, `CHAIN_NAME`, `CHAIN_TAG` and `CHAIN_SHOTS`), and its prompt names the files below. Anywhere else this section is ignored and the rest of the skill runs as written. Where the two disagree, this section wins, and the session prompt wins over both. The loop's rules are in `~/.claude/skills/palmface-chain/references/contract.md`. The prompt gives the exact paths of the report, the shots folder, the handoff, the ledger, `for-you.md`, `prove.md` and the heavy-lock command: use those, not the interactive `prove.md` and `prove/fresh/` layout.

**Tool order for driving the thing.** Use the first that works, fall back down the list, and say in the handoff which one you used.
1. The shell: run the command, call the URL with `curl`, read the output, the files produced and the logs. For a CLI, a library or files, a saved command transcript is the evidence; there are no screenshots to take.
2. Your own browser tools, if this session has any (a browser-automation or devtools tool; load deferred ones with ToolSearch before the first browser step). The kit wires no browser tool of its own. Screenshots go to the shots folder (`CHAIN_SHOTS` points at it), one per screen or state you judge, named for what it shows.
3. No browser tool at all: say so in the handoff, judge from the shell and the files, and list what you could not see.

**No stops.**
- No questions (there is no question tool), no `LOOK: awaiting the user`, no escalation, no "ask after three rounds". The chain reads the report and decides what runs next.
- Fix nothing in the product, not even a typo: the chain's fix session reads the report. You write only the report, `for-you.md`, the handoff, and the ledger and `prove.md` corrections below.
- Never judge the look. Taste is class C and goes to `for-you.md`; facts only the user knows are class D.
- Native desktop apps that need screen control are skipped: list them under "Waiting on you" in `for-you.md` and in the handoff. The skip is not a defect.
- The thing does not start, or the failure is architectural and no fix session could address it: that is `VERDICT: BROKEN`. Write it up and finish.

**Testers and files.** The two-tester split above does not apply here: you are the tester, and the fresh reviewer the prompt asks for is the second pair of eyes. Every subagent runs on its own (one at a time) and writes its notes to a file in the round's folder under the log folder the prompt names (`prove-<N>-<round>/`), never only into the conversation. You merge everything into the one report and commit it. Test runners, installs and builds go through the heavy lock, `~/.claude/skills/palmface-chain/scripts/heavy.sh <command>` (one heavy job at a time, never nested); a server that keeps running is never wrapped: start it with its output sent to a file.

**Scope.** What the build session changed (its handoff and `git log`) plus every ledger row with status `open`, `fixed` or `repeated`. `prove.md` says how to start and stop the thing, which flows to walk and what is off-limits. Stop what you started when you are done.

**Classes and evidence.**
- **A**, a catchable defect: a bug, a broken flow, an error, wrong data or a wrong count, a typo, or a ledger item that came back (a repeat is always A).
- **B**, predictable taste: something the ledger or the brief's Taste anchors or Never list show the user rejects, cited.
- **C**, taste, direction or a call only the user can make; the loop never fixes it. **D**, a fact only the user knows. Both go to `for-you.md` too.
- Every finding has an id `P-<N>-<round>-<k>`, a class, one line, and its evidence: a screenshot path, a saved command output, or a ledger id. No evidence, no finding. A criterion ticked in the build spec that you cannot reproduce is a finding.

**The ledger holds the user's words only.** Never add a row: new findings live in the report. Change a row's status only on this round's check: `fixed` when its check passed (a `repeated` row whose check passes goes back to `fixed`), `repeated` when a fixed row failed again, `repeated x2` and so on when a repeated row fails again; an `open` row that still fails stays `open`. When a check is itself wrong (a literal grep that misses wording that holds in substance, a premise the repo does not meet), the product is fine and the harness is not: list it in the report under `## Harness fixes`, never as A, B, C or D and never in `for-you.md`. Then correct that row's `check` column (never the user's words, class or id) or the wrong line of `prove.md`, rerun it, and record before and after.

**The report ends with the two machine lines**, exactly, as its last two lines, with nothing after them:

```
VERDICT: CLEAN|FIXABLE|BROKEN
COUNTS: A=<n> B=<n> C=<n> D=<n>
```

`VERDICT: CLEAN` when A+B is 0; `VERDICT: FIXABLE` when A+B is above 0 and the thing runs; `VERDICT: BROKEN` when it does not start or no fix session could address it. If you cannot finish, still write the report with `VERDICT: BROKEN` and the reason: a report without the two lines counts as a failed session, and the chain runs it again.

## Inputs

Find the plan folder `docs/plans/<slug>/` (argument, or the most recently changed one). Read:
- `brief.md`: the user's goals. This is the lens for every judgment.
- `build-spec.md`: tasks (`- [ ] T<n>: ...`) with their acceptance criteria as indented `- [ ]` / `- [x]` `T<n>.AC<k>:` lines, each with Setup, Verify and Depth. This is what to test; refer to criteria by their `T<n>.AC<k>` IDs.
- `plan.md`, if present, for how the system is meant to be started and used.

No folder? Use the user's original request as the brief and derive acceptance criteria from it; say so in the report. Write the report to `docs/plans/<slug>/prove.md` (create the folder if needed) and keep captured output in separate folders per tester: `docs/plans/<slug>/prove/fresh/` (tester A) and `docs/plans/<slug>/prove/informed/` (tester B). `prove.md` stays the combined verdict.

## Two testers

Dispatch two general-purpose agents (Agent tool), each with a written brief stating the goal, the inputs, the 7 steps below, its own output folder, and the report format. Each tester writes only inside its own folder, and its report to `<folder>/report.md`. If the system needs an exclusive resource (a port, a database, one browser profile), run the testers one after the other (A, then B) instead of in parallel; otherwise dispatch both in a single turn.

- **Tester A, fresh eyes.** Gets only the brief, the acceptance criteria, how to start the system, and the built system on disk. Mindset: "I have never seen this. I am opening it for the first time." It gets no build logs and no earlier verdicts.
- **Tester B, build-informed.** Gets everything A gets, plus the build-spec checkbox state, any build notes or handoff files, and `git log` for the work. Mindset: "I know what was tricky. I will lean on those areas."

Then you synthesize: read both reports, tag findings `[Fresh Eyes]` and `[Build-Informed]`, and make a divergence map wherever they disagree on a criterion (use the harsher result). **The final verdict is the worse of the two verdicts.** Severity, lowest to highest: WORKS, WORKS WITH ISSUES, BROKEN, WON'T START.

## The 7 steps (each tester does all of them)

1. **Read the brief.** Hold the user's intent as the north star. The criteria decompose it; they do not replace it.
2. **Set up the environment exactly as a newcomer would.** Install, configure, seed, start. Capture stdout and stderr, wait up to 30 seconds for a ready signal, and track background processes so you can stop them at the end, even after failures. If setup fails, that is the most important finding: a system that cannot start cannot be used. Diagnose briefly and test whatever still can be tested.
3. **Use it freely first.** Before touching the criteria, spend real time doing what the brief's user would do first: the main workflow, the main screen, the core command. Write down what you tried and noticed. An empty or one-line section here is a failed run.
   - Web: open each page (a browser-automation tool if you have one, otherwise `open <url>` plus fetching with `curl`), check the console for errors, read the page content, interact with the primary control, verify the outcome. Any console error fails that page. Per page: no console errors, data actually rendered, primary interaction works, you can get there and leave.
   - CLI: `--help`, the golden path, a bad input, a missing argument.
   - Library or API: call it the way its documentation says; try one wrong call.
4. **Capture evidence.** Save command output, response bodies and screenshots under your own folder (`prove/fresh/` or `prove/informed/`). A file that only contains a path is not evidence.
5. **Run the criteria.** For each acceptance criterion (`T<n>.AC<k>`) run its Setup and Verify (or write them) and record pass, fail or could-not-test, with the output. A criterion ticked in the build-spec that you cannot reproduce is a finding, not a pass.
6. **Edge cases.** Empty input, very long input, repeated runs (idempotence), wrong working directory, missing optional dependency, a restart in the middle of use, a second run on a clean machine state. Pick the ones that fit this system.
7. **Report honestly.** Say what you could not test and why. Never claim "all tests pass" beyond what you ran. Do not touch the code to make a test pass.

Never run steps with side effects on real accounts or data (sending messages, charging, deleting, deploying). Use test data, a throwaway directory, or mark the step "could not test: side effects".

## Report (`prove.md`)

```
# Prove report: <slug>

Verdict: WORKS | WORKS WITH ISSUES | BROKEN | WON'T START
Testers: A <verdict>, B <verdict>   Divergences: <n>

## First impression
<what a newcomer meets in the first two minutes>

## Walkthrough
### <feature> (T1.AC1, T1.AC2)
- Did: ...   Saw: ...   Evidence: prove/fresh/<file>   Result: pass | fail

## Criteria table
| ID | Criterion | Result | Evidence | Found by |

## Edge cases
## Divergence map
## What could not be tested, and why
## Fixes needed (ordered, smallest first)
LOOK: awaiting the user (<screens to look at>)   <- only for visual work
```

## After the verdict

- **WORKS:** hand off (`/palmface-retro` is the natural next step).
- **WORKS WITH ISSUES / BROKEN / WON'T START:** list targeted fixes. Fix the failing items only, then re-run just the failed criteria and the setup step, and append the second round to `prove.md`. Stop after three fix rounds and ask the user (`AskUserQuestion`) how to proceed. On autopilot (the user switched it on for this folder with `/palmface-autopilot`, or `PALMFACE_AUTOPILOT=on`), follow `~/.claude/palmface/references/autopilot.md`: decide, log the decision to `.autopilot/decisions.md`, queue what must wait in `.autopilot/queue.md`, hold sends in `OUTBOX.md`.

## What prove does not do

It does not review code quality (`/palmface-qc` and `/palmface-heartwood` do), judge visual taste (`/palmface-look`), or rewrite the plan. It does not tick criteria in `build-spec.md`; it reports, and `/palmface-build` or you tick boxes after a verified fix.

If a tool is missing (no browser automation, no `pdftotext`), say which checks were skipped and mark them could-not-test instead of passing them.
