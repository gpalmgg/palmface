---
name: palmface-code-review
description: Two-sided code review. "request" dispatches a fresh general-purpose reviewer subagent before merge, "receive" evaluates and implements review feedback with technical rigor (verify first, no performative agreement, push back when wrong). Use when finishing a task or feature, before merging, or when you have been handed review feedback. Triggers on "/palmface-code-review", "/palmface-code-review request", "/palmface-code-review receive", "review my code", "review before merge", "apply the feedback", "the reviewer said".
argument-hint: "[request|receive]"
---

# palmface-code-review

Two-mode skill for both sides of the code review loop.

## Mode Routing

| Invocation | Mode | When to use |
|---|---|---|
| `/palmface-code-review request` | REQUEST | Use when completing tasks, finishing features, before merging: you are the one asking for review |
| `/palmface-code-review receive` | RECEIVE | Use when you've been given feedback and need to evaluate + implement it |
| `/palmface-code-review` (no args) | REQUEST | Default |

---

## REQUEST MODE

*Fires on: "request code review", "review this PR", "review my code", "review before merge"*

Dispatch a fresh general-purpose subagent as the reviewer to catch issues before they cascade. (If the superpowers plugin is installed, `superpowers:requesting-code-review` and `superpowers:receiving-code-review` cover the same ground; this skill works without them.)

**Core principle:** Review early, review often.

### When to Request

**Mandatory:**
- After each task when you build a plan task by task (`/palmface-build` already sends each task to a fresh reviewer)
- After completing a major feature
- Before merge to main

**Optional but valuable:**
- When stuck (fresh perspective)
- Before refactoring (baseline check)
- After fixing a complex bug

### How to Request

**1. Get git SHAs:**
```bash
BASE_SHA=$(git rev-parse HEAD~1)  # or origin/main
HEAD_SHA=$(git rev-parse HEAD)
```

**2. Dispatch a fresh general-purpose subagent** as the reviewer, with one of the prompts below. It has no memory of your work, so the prompt must carry everything it needs.

**Placeholders to fill:**
- `{WHAT_WAS_IMPLEMENTED}`: What you just built
- `{PLAN_OR_REQUIREMENTS}`: What it should do
- `{BASE_SHA}`: Starting commit
- `{HEAD_SHA}`: Ending commit
- `{DESCRIPTION}`: Brief summary

**3. Act on feedback:**
- Fix Critical issues immediately
- Fix Important issues before proceeding
- Note Minor issues for later
- Push back if reviewer is wrong (with reasoning)

### THE EXACT PROMPT: Copy-Paste Request Templates

**Minimal (use when scope is clear):**
```
Review the changes from {BASE_SHA} to {HEAD_SHA}.
I implemented: {WHAT_WAS_IMPLEMENTED}
Requirements: {PLAN_OR_REQUIREMENTS}
Focus on: correctness, edge cases, security.
```

**Standard (most cases):**
```
Code review request:
- Changes: {BASE_SHA}..{HEAD_SHA}
- What was built: {WHAT_WAS_IMPLEMENTED}
- Should do: {PLAN_OR_REQUIREMENTS}
- Stack: {LANGUAGE/FRAMEWORK}

Look for: logic errors, missing error handling, security issues,
YAGNI violations, and anything that would break on edge cases.
Return: PASS or FAIL, with severity (Critical/Important/Minor) per issue.
```

**Pre-merge (strict):**
```
Pre-merge code review for {BRANCH_NAME} → main.
Diff: {BASE_SHA}..{HEAD_SHA}
Feature: {DESCRIPTION}

Be strict. I need this to be production-ready.
Flag anything Critical or Important. Minor issues are FYI.
Include: 1) Overall verdict (PASS/FAIL), 2) Issue list with severity,
3) Any patterns that suggest future problems.
```

### Integration with Workflows

| Workflow | When to review |
|---|---|
| Building a plan task by task (`/palmface-build`) | After EACH task: catch before they compound (the build skill does this for you) |
| Working through a plan yourself | After each batch of about 3 tasks |
| Ad-Hoc Development | Before merge / when stuck |

### Anti-Patterns: REQUEST Mode

| Don't | Why | Fix |
|-------|-----|-----|
| Skip review because "it's simple" | Simple changes cause most regressions | Always review, even 5-line changes |
| Request without providing git SHAs | Reviewer has no diff to work with | Always compute BASE_SHA + HEAD_SHA first |
| Request without stating requirements | Reviewer can't assess correctness vs intent | Include what it should do, not just what you did |
| Ignore Critical feedback | Indicates likely breakage or security risk | Fix all Criticals before next task |
| Proceed past Important feedback | Compounds into harder bugs later | Fix or explicitly defer with reason |
| Agree with feedback you haven't verified | May apply wrong fix or break related code | Verify against codebase before implementing |

### Red Flags

**Never:**
- Skip review because "it's simple"
- Ignore Critical issues
- Proceed with unfixed Important issues
- Agree with valid technical feedback you haven't verified

---

## RECEIVE MODE

*Fires on: "receiving code review", "reviewer said", "apply feedback", "fix items 1-6"*

This receive half is adapted in part, with changes, from the receiving-code-review skill of the superpowers plugin (https://github.com/obra/superpowers), MIT License, Copyright (c) 2025 Jesse Vincent. The licence text is in Palmface's `THIRD-PARTY-NOTICES.md`.

**Core principle:** Verify before implementing. Ask before assuming. Technical correctness over social comfort.

### Response Pattern

```
1. READ:    complete feedback without reacting
2. RESTATE: restate each requirement in own words (or ask)
3. VERIFY:  check against codebase reality
4. EVALUATE: technically sound for THIS codebase?
5. RESPOND: technical acknowledgment or reasoned pushback
6. IMPLEMENT: one item at a time, test each
```

### Forbidden Responses

**NEVER:**
- "You're absolutely right!" (performative)
- "Great point!" / "Excellent feedback!" (performative)
- "Let me implement that now" (before verification)
- Thanks in place of action: act on the point or push back with a reason (a plain thanks next to the fix is fine)

**INSTEAD:**
- Restate the technical requirement
- Ask clarifying questions
- Push back with technical reasoning if wrong
- Just start working (actions > words)

### Handling Unclear Feedback

```
IF any item is unclear:
  STOP: do not implement anything yet
  ASK for clarification on ALL unclear items

WHY: Items may be related. Partial understanding = wrong implementation.
```

**Example:**
```
Feedback: "Fix 1-6"
Understand 1,2,3,6. Unclear on 4,5.

WRONG: Implement 1,2,3,6 now, ask about 4,5 later
RIGHT: "I understand items 1,2,3,6. Need clarification on 4 and 5 before proceeding."
```

### Source-Specific Handling

**From the user:**
- Trusted: implement after understanding
- Still ask if scope is unclear
- No performative agreement
- Skip to action or technical acknowledgment

**From External Reviewers:**
```
BEFORE implementing:
  1. Technically correct for THIS codebase?
  2. Breaks existing functionality?
  3. Reason for current implementation?
  4. Works on all platforms/versions?
  5. Does reviewer understand full context?

IF suggestion seems wrong → push back with technical reasoning
IF can't verify → "I can't verify this without [X]. Should I [investigate/ask/proceed]?"
IF conflicts with the user's prior decisions → stop and discuss with the user first
```

### YAGNI Check

```
IF reviewer suggests "implementing properly":
  grep codebase for actual usage

  IF unused: "This endpoint isn't called. Remove it (YAGNI)?"
  IF used: Then implement properly
```

### Implementation Order

```
FOR multi-item feedback:
  1. Clarify anything unclear FIRST
  2. Implement in order:
     - Blocking issues (breaks, security)
     - Simple fixes (typos, imports)
     - Complex fixes (refactoring, logic)
  3. Test each fix individually
  4. Verify no regressions
```

### When To Push Back

Push back when:
- Suggestion breaks existing functionality
- Reviewer lacks full context
- Violates YAGNI (unused feature)
- Technically incorrect for this stack
- Conflicts with the user's architectural decisions

**How:** Technical reasoning, not defensiveness. Reference working tests/code. Involve the user if architectural.

### Acknowledging Correct Feedback

```
RIGHT: "Fixed. [Brief description of what changed]"
RIGHT: "Good catch: [specific issue]. Fixed in [location]."
RIGHT: [Just fix it and show in the diff]

WRONG: "You're absolutely right!"
WRONG: "Thanks for catching that!" (and nothing else: no fix, no reason)
```

### Correcting Your Own Pushback

```
RIGHT: "You were right: I checked [X] and it does [Y]. Implementing now."
RIGHT: "Verified this and you're correct. My initial understanding was wrong because [reason]. Fixing."

WRONG: Long apology
WRONG: Defending why you pushed back
```

### Validation Checklist: RECEIVE Mode

Done when:
- [ ] All feedback items numbered and enumerated (count confirmed)
- [ ] Unclear items asked about before implementing anything
- [ ] Each item verified against the codebase before implementing
- [ ] Items from external reviewers checked for context-correctness
- [ ] YAGNI check run for any "implement properly" suggestions
- [ ] Each fix implemented one at a time and tested individually
- [ ] No performative agreement used anywhere in responses
- [ ] Pushbacks include technical reasoning, not defensiveness

---

### GitHub Inline Comments

Reply in the comment thread, not as a top-level PR comment. With the GitHub CLI installed, that is `gh api repos/{owner}/{repo}/pulls/{pr}/comments/{id}/replies`.

### Common Mistakes

| Mistake | Fix |
|---------|-----|
| Performative agreement | State requirement or just act |
| Blind implementation | Verify against codebase first |
| Batch without testing | One at a time, test each |
| Assuming reviewer is right | Check if it breaks things |
| Avoiding pushback | Technical correctness > comfort |
| Partial implementation | Clarify all items first |
| Can't verify, proceed anyway | State limitation, ask for direction |
