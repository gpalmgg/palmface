# chain front door: "run chain on <project>" with no plan yet

The whole system is called **chain**: one intake, an approved plan, then build / prove / fix rounds headless, then one REVIEW. When you say "run chain on X" and X has no `*-session-prompt.md` files yet, `/palmface-chain` runs these steps in the main conversation. Don't hand the planning to a subagent, except for the read-only map in step 0 and the fresh-eyes reviews the planning skills dispatch themselves.

The chain never launches without your own approval of the plan and an explicit permission mode that you pick. On autopilot, follow `/palmface-autopilot` instead of guessing a riskier mode than you have already stated.

0. **Map first.** Dispatch a subagent (read-only) to map where X stands: the canonical folder, what is built, the deploy path (does a push to main deploy?), the latest handoffs and open items, data and anything sensitive, git state, other chains in the same repo, and how to run and test. Write the map to a file.
1. **Brainstorm the scope with the owner of the repo.** Offer 3 or 4 options sized for an unattended run on real work, not small side ideas. Ask with the question tool, recommendation first.
2. **`/palmface-intake`:** the facts only the owner knows. It writes brief.md: goal, stakeholders, constraints, success criteria, scope and size.
   - Intake does not ask for taste. In the same step, ask the owner with the question tool for their taste anchors (what they like and what they reject, with examples), a never-list, and what the big jump should show. Append them to the same brief.md under `## Taste anchors`, `## Never` and `## The big jump`.
   - The prove reviewer reads `## Taste anchors` and `## Never`; class B findings cite them.
3. **Plan mode, then `/palmface-deep-plan`, then `/palmface-stress-test`** (plus `/palmface-heartwood --malicious` on specs when stakes are high, and `/palmface-premortem` or `/palmface-canopy` when the timeline is uncertain; `/palmface-metaplan` for work that spans several sessions). The plan writes:
   - the chain prompts `<p>N-session-prompt.md`, in the shape in `pattern.md`, with `HUMAN GATE` lines on anything that deploys, sends, spends or touches live data;
   - `prove.md` per `contract.md`: `mode: run` for a site or tool, `review-only` when the output is only documents;
   - `FEEDBACK-LEDGER.md`, seeded from the owner's past feedback on X (spec `ledger.md`, their words only).

   Dry-check every route a gate or session depends on before launch: a gate that assumes a token or a file can reach a headless session may never work. If a push to main deploys, the chain runs on a branch in a worktree, never on main.

   **Adopted plan already there?** If the project has a plan the owner adopted and that was stress-tested, skip the brainstorm and `/palmface-deep-plan`. In plan mode, turn that plan into chain prompts and prove.md, then run `/palmface-stress-test` on the prompts.
4. **Approval.** Exit plan mode for the owner's approval; never ask "should I proceed?" in prose. After approval: commit the plan and leave the tree clean. Then choose the permission mode with the owner (`/palmface-chain` explains the options and what each allows), and preview with `chain.sh run <prompt-dir> --permission-mode MODE --dry-run`.
   - Launch per `/palmface-chain` "Run": `chain.sh run <prompt-dir> --permission-mode MODE --until <gate> --prove every --rounds 3`, adding `--model` only when the owner names one. There is no model default and no permission-mode default.
   - Pass `--until <gate>`: the number of the HUMAN GATE prompt, or of the last prompt when there is no gate (every prompt is written by now). The run still ends the same way: it stops at the gate prompt (exit 10, "needs you"). Never set it to the session before the gate: the run would then end "done" (exit 0) with the gate still waiting.
   - Check `tmux ls 2>/dev/null | grep -c '^chain-'` first. Several chains at once are heavy on a laptop; if one is already live, tell the owner and let them decide whether to wait. Don't start a second chain on your own, and don't queue a background launcher.
   - Word the first prompt's git expectation as "history contains <plan sha>", not "HEAD is <sha>", so a later commit doesn't stop it.
5. **The owner comes back once**, for REVIEW.md. Their feedback on it is added to FEEDBACK-LEDGER.md by hand, one row per point in their own words (spec `ledger.md`). If it was a call, run `/palmface-transcript` first and copy from its files.
6. **Never ask the owner to clear, compact or paste.** State lives in files.
7. **Log the chain's own bugs and friction** (and anything that reached the owner but should not have) in a file in the plan folder, so `/palmface-retro` can use it.
