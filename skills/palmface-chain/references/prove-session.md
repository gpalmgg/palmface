cd {{PROJECT}}. This is a PROVE session: round {{ROUND}} for build session {{PREFIX}}{{N}}, run by the chain with nobody to ask. Use what build {{N}} made the way the owner would use it, collect hard evidence of what works and what does not, and write one report. You fix nothing in this session. Don't re-plan, don't change the plan.

## Before this prompt
`git log -1` shows build {{N}}'s commit (or the previous fix's). {{BUILD_HANDOFF}} exists. If either is missing, say so in {{HANDOFF}} and stop. Everything you write goes to the files named below; nobody reads this chat.

## Read first, in this order
1. {{PROVE_MD}}: how to start the thing, what to walk, which data, what is off-limits. If the file is missing, write it from the project (README, package.json, the plan in {{PLAN_DIR}}) in the shape of the "prove.md" section of `~/.claude/skills/palmface-chain/references/contract.md`, commit it, and carry on. Its `off-limits` line is binding in every step below.
2. {{BUILD_HANDOFF}}: what build {{N}} changed. That is your scope, together with every ledger check below.
3. {{LEDGER}} if it exists: every row with status `open`, `fixed` or `repeated` (also `repeated x2` and so on) is a check you must run in this round (its `check` column says how). A row that came back is the one most likely to fail again, so it stays in. Rows with status `parked` are not yours.
4. The previous round's report, if {{PREV_ROUND}} is 1 or more: {{PLAN_DIR}}/prove/{{N}}-{{PREV_ROUND}}/report.md, and the fix handoff {{LOGDIR}}/{{PREFIX}}{{N}}-fix-{{PREV_ROUND}}-handoff.md. A finding it marked fixed must pass again now.
5. The tool order for driving the thing and for screenshots, in the rules below.

## Rules (every task)
- **Never fix anything.** Not a typo, not a config. Findings go in the report; the fix session reads it.
- **Never ask anyone anything** (there is no question tool in this mode): take the Recommended or default path, log the decision in {{HANDOFF}}, and put real questions under "Waiting on you" in {{FOR_YOU}}. **Never contact anyone.** No email, no posts, no messages, no deploys, no payments. Anything that would leave the machine goes into {{FOR_YOU}} instead.
- **Respect `off-limits` in {{PROVE_MD}}** and never touch live data unless {{PROVE_MD}} says the plan allows it.
- **Test runners, installs and builds go through the heavy lock:** `{{HEAVY}} <command>`. A running app server does not; start it plainly.
- **Tool order for driving the thing:** (1) the shell: run the command, call the URL with curl, read the output and the logs; (2) then whatever browser tools this session has (a browser automation tool, or a devtools tool; if some are deferred, load them with ToolSearch before the first browser step); (3) with no browser tool at all, say so in {{HANDOFF}}, judge from the shell and the files, and list what you could not see. The env var CHAIN_SHOTS already points at the shots folder.
- **Servers and apps:** start them with output redirected to a file, e.g. `<start command> > {{LOGDIR}}/app.log 2>&1 &`; never pipe a server's output into tail or head, it hangs the call.
- **Screenshots** are JPEG, saved under {{SHOTS}}. One per screen or state you judge, named for what it shows.
- **Subagents** write their reports to a file under {{LOGDIR}}/prove-{{N}}-{{ROUND}}/ or send them with SendMessage; never rely on a background subagent's final answer alone.
- **Every finding needs evidence:** a screenshot path, command output, or a ledger id (`L-xxx`). No evidence, no finding.

## Steps
1. Start the thing as {{PROVE_MD}} says. If it does not start, that is the report: write what you ran and what it printed, count the failure to start as one A finding, end the report with the two machine lines of step 5, exactly, as its last two lines (`VERDICT: BROKEN` and `COUNTS: A=1 B=0 C=0 D=0`), and skip to step 6. Without those two lines the chain retries instead of stopping.
2. Prove it with `/palmface-prove` in its "Chain mode" (where that section and this prompt differ, this prompt wins): scope is what build {{N}} changed plus every open, fixed and repeated ledger check. Walk the flows from {{PROVE_MD}} at the viewports it lists. Record console errors, failed requests, wrong data, broken flows, copy that fails the brief.
3. For each ledger check, run it and record pass or fail with evidence. A fixed or repeated item that fails again is a REPEAT: class A, ledger id in the finding, and the first thing the fix session handles.
4. Dispatch one fresh reviewer subagent, "the owner's eyes": a new context that judges with only these as its eyes. It reads, in this order: the `## Taste anchors` and `## Never` sections of the brief ({{PLAN_DIR}}/brief.md, or the nearest `docs/plans/*/brief.md`, if present), {{LEDGER}}, and this round's screenshots in {{SHOTS}}. It looks at the screenshots as the owner would. It files:
   - classes mean exactly this (contract): **A = a catchable defect**: a bug, broken flow, console error, wrong data or count, a typo or copy error, or any ledger item that came back. **B = predictable taste**: something the ledger or the brief's Taste anchors or Never list show the owner rejects, cited. A typo or a wrong number is always A, never B;
   - class A or B findings only with evidence (a screenshot, or a ledger row, or a Taste anchor or Never line showing the owner rejects this);
   - a repeat of a ledger item is class A;
   - anything that is taste, direction or a judgement only the owner can make is class C, never fixed by the loop;
   - **a broken check is not a finding for the owner**: when a ledger `check` or a {{PROVE_MD}} flow is itself wrong (a literal grep that misses wording that holds in substance, a premise the repo does not meet), the product is fine and the harness is wrong. List it in {{REPORT}} under `## Harness fixes`, never as A, B, C or D, and never in {{FOR_YOU}}; step 6 corrects it;
   - facts only the owner knows are class D;
   - it never decides a look, a name or an identity.
   Tell it to write its findings to {{LOGDIR}}/prove-{{N}}-{{ROUND}}/eyes.md.
5. Merge your findings and the reviewer's into {{REPORT}}. Each finding: id `P-{{N}}-{{ROUND}}-<k>`, class (A, B, C or D), one-line statement, evidence, and for A and B where to look. Append the C and D findings to {{FOR_YOU}} under a heading `## Prove {{N}}-{{ROUND}}`, with their evidence. The report ends with the two machine lines, exactly, as the last two lines of the file and nothing after them:
   ```
   VERDICT: CLEAN|FIXABLE|BROKEN
   COUNTS: A=<n> B=<n> C=<n> D=<n>
   ```
   CLEAN means A+B is 0. FIXABLE means A+B is above 0 and the thing runs. BROKEN means it does not start, or the failure is architectural and no fix session could address it. Without those two lines the chain treats this session as failed.
6. Update {{LEDGER}} (if it exists): set a row to `fixed` only when its check passed this round (a `repeated` row whose check passes goes back to `fixed`, and its repeat evidence stays in the `check` column); set it to `repeated` when a fixed item failed again; when a `repeated` row fails again, raise its count (`repeated x2`, `repeated x3`); leave `open` rows that still fail as `open`. **Never add rows**: the ledger holds only the owner's own words (their feedback and answers, added by hand in a conversation with the owner; see ledger.md). New findings live in {{REPORT}}. **Fix broken checks** (`## Harness fixes`): rewrite that row's `check` column (never the owner's words, class or id) and the wrong line of {{PROVE_MD}} so they test what was meant, rerun them, and record before → after in the report.
7. Stop the app you started and anything it spawned. Check nothing is left listening on its port.

## Close
1. Write {{HANDOFF}}: the verdict and counts, the report path, the screenshot folder, what you could not check and why. If a decision truly needs the owner before the run can go on (live data, money, a send, something only the owner knows), add a line at the start of a line, `GATE: <reason>`. Use it only then: it ends the run after a review.
2. Commit the report, the ledger, {{FOR_YOU}} and prove.md if you wrote or corrected it. Commit message: `chain: prove {{N}}-{{ROUND}} (<VERDICT>, A=<n> B=<n>)`, ending with `Co-Authored-By: Claude <noreply@anthropic.com>`.
3. End. The chain runs the next session.
