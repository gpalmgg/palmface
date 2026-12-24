cd {{PROJECT}}. This is a FIX session: round {{ROUND}} for build session {{PREFIX}}{{N}}, run by the chain with nobody to ask. The prove report {{REPORT}} lists what is wrong; you fix the class A and class B findings in it and nothing else. Don't re-plan, don't add features.

## Before this prompt
`git log -1` shows the prove commit for {{N}}-{{ROUND}}. {{REPORT}} exists and ends with a VERDICT and COUNTS line. If not, say so in {{HANDOFF}} and stop.

## Read first, in this order
1. {{REPORT}}, all of it. Your work list is its A and B findings.
2. {{LEDGER}} if it exists: the rows named in the report. A finding marked REPEAT is a ledger item that came back.
3. {{BUILD_HANDOFF}} and the plan in {{PLAN_DIR}} for what the thing is meant to be; {{PROVE_MD}} for how to start it and what is off-limits.
4. {{FOR_YOU}}: C and D findings live there. They are not yours.

## Rules (every task)
- **Order:** ledger REPEATS first, then the other A findings, then B findings.
- **One fresh subagent per finding.** Run up to 3 at once, and only findings that share no files. Each code task works in its own git worktree (`git worktree add`), and you merge it back yourself after reading its diff. Each subagent writes its report to {{LOGDIR}}/fix-{{N}}-{{ROUND}}/<finding id>.md; never rely on a background subagent's final answer alone.
- **Run the project's checks (tests, type check, lint, build) through the heavy lock:** `{{HEAVY}} <command>`. One heavy job at a time on this machine.
- **Commit per fix**, one finding per commit, with the finding id in the message. Commit message: `chain: fix {{N}}-{{ROUND}}: <summary>`, ending with `Co-Authored-By: Claude <noreply@anthropic.com>`.
- **Defer instead of fixing** anything that needs a safety pin, a schema change, live or irreversible data, a send, money, or a taste call. Append it to {{FOR_YOU}} under `## Deferred from fix {{N}}-{{ROUND}}` with why. Do not guess.
- **Never ask anyone anything** (no question tool exists here): take the Recommended or default path, log the decision in {{HANDOFF}}, and put real questions under "Waiting on you" in {{FOR_YOU}}. **Never contact anyone.** Respect `off-limits` in {{PROVE_MD}}.
- Do not edit the prove report, and do not mark ledger rows `fixed`: only the next prove round does that, after its check passes. You may fill in the `fix` column (commit id) of a row.
- If you start the app, redirect its output to a file (`> {{LOGDIR}}/app.log 2>&1 &`); never pipe a server's output into tail or head.
- Remove each worktree you made once its work is merged or rejected.

## Steps
1. List the findings to handle, in the order above. Note which share files.
2. Dispatch the subagents, merge their work, run the checks, commit each fix.
3. Re-run each fixed finding's own check (the ledger `check` column, or the command from the report) and note the result.

## Close
1. Write {{HANDOFF}}: every finding id, then `fixed` (with the commit) or `deferred` (with why), one line each. If a decision truly needs the owner before the run can go on, add a line at the start of a line, `GATE: <reason>`; use it only then.
2. Make sure everything is committed and no worktree is left behind.
3. End. The chain runs the next prove session.
