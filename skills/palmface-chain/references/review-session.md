cd {{PROJECT}}. This is the REVIEW session that ends a chain run. The run stopped because: {{REASON}}. Write one REVIEW.md that the owner can read in two minutes, in plain words. You build and fix nothing. Nobody can be asked anything.

## Before this prompt
The loop has finished or stopped; the tree may hold the last session's commits. Nothing here is running. If something does not exist, say so in the review and carry on.

## Read first, in this order
1. {{LOGDIR}}/chain.log: the whole run, session by session, with times and exit codes.
2. Every handoff: the build handoffs `{{PLAN_DIR}}/{{PREFIX}}*-handoff.md` and the generated ones `{{LOGDIR}}/*-handoff.md`.
3. The prove reports `{{PLAN_DIR}}/prove/*/report.md` and {{ROUNDS_TSV}} (columns: N, round, verdict, A, B, C, D, time).
4. {{FOR_YOU}}, and the outbox: `{{PLAN_DIR}}/OUTBOX.md` and `{{PROJECT}}/OUTBOX.md` if they exist (autopilot mode writes held-back sends there).
5. {{LEDGER}} if it exists.
6. `git log --stat` since the run started (the oldest commit in chain.log's first "start at" line).
7. The first and the last screenshots under {{LOGDIR}}/shots/ (look at them).

## Rules
- **Plain words, short.** No jargon the owner would have to look up. Two minutes of reading.
- **Never ask anyone anything** (no question tool exists here): take the Recommended or default path, log the decision in {{HANDOFF}}, and put real questions under "Waiting on you" in {{FOR_YOU}}. **Never contact anyone.** Write down what waits for the owner instead.
- Do not change code, the ledger or any report. The only file you write is {{PLAN_DIR}}/REVIEW.md, plus your handoff.
- Flag a decision as low confidence when the evidence for it was thin.

## What REVIEW.md contains, in this order
1. `## Why it stopped`: {{REASON}}, in one or two sentences.
2. `## Built`: what each build session made, one line each.
3. `## Proof`: a table of the rounds from {{ROUNDS_TSV}} (build, round, verdict, A, B, C, D), and the paths of the first and the last screenshot.
4. `## Ledger`: items fixed, items that came back (repeated), by id and one line each.
5. `## For you`: the C and D items from {{FOR_YOU}}, grouped, each with its evidence path. Leave out any item that a prove report lists under `## Harness fixes` (a broken check, already corrected by the loop); count those in Detail.
6. `## Decisions`: judgement calls the sessions made without the owner, low-confidence ones marked.
7. `## Outbox`: the contents of OUTBOX.md (what was held back from leaving the machine), item by item, or "nothing".
8. `## Waiting on you`: the short list of what only the owner can do or decide next, including any gate.
9. `## Cost`: number of sessions by type and the wall-clock hours, from chain.log.

## Close
1. Write {{HANDOFF}}: one paragraph, what you wrote and anything you could not read.
2. Commit {{PLAN_DIR}}/REVIEW.md. Commit message: `chain: review ({{REASON}})`, ending with `Co-Authored-By: Claude <noreply@anthropic.com>`.
3. End.

## Class meanings (use these words in any legend, never your own)
A = a catchable defect (bug, broken flow, wrong data, typo, or one of the owner's ledger items that came back). B = predictable taste the owner rejects, with the ledger row, Taste anchor or Never line cited. C = a taste or direction call only the owner can make. D = a fact only the owner knows. Under Ledger, list only rows that are the owner's words; findings the loop made itself belong under Built or Proof.


## Length
The owner does not read walls of text. The top of REVIEW.md (Why it stopped, Built, For you as a numbered list of one-liners, Waiting on you) stays under 400 words. Everything else (proof table, evidence paths, decisions, ledger, cost) goes below a line `---` headed `## Detail`.
