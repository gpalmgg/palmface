---
name: palmface-research-methodology
description: Portable research discipline. A validation-first workflow with 4-axis corroboration (time, location, actor, action), longitudinal source credibility, provenance fields and a bias self-checklist, paired with a map of where information can come from. Use when verifying a single claim, vetting a source, reconstructing a timeline, auditing a research output for bias, or answering "how confident are we" and "how was this verified". Also load it alongside any research task to apply its checks before delivering. Triggers on "/palmface-research-methodology", "research methodology", "verify this claim", "how confident", "source credibility", "validate this", "corroborate", "bias check on".
argument-hint: "[the claim, source or research output to check]"
---

# Research methodology: the portable discipline

This is the discipline layer under any research work. The methodology survives when specific tools change. When you are doing research of any kind, apply these checks. When invoked on its own, run them against the input the user gives you (a claim, a source, a document, a draft synthesis).

The method follows open-source investigation practice and the structured-analytic-techniques literature, stated as this skill's own rules in [methodology.md](methodology.md).

---

## Companion: the sourcing surface

This file is the **validation** layer: how to vet what you pull. Its paired half is [sourcing-surface.md](sourcing-surface.md), the **sourcing** layer: where information can come from at all (six axes of source diversity, an eight-layer source map (layers 0 to 7), and a diverse-pull playbook). They are orthogonal and both required:

- **sourcing-surface.md** answers "did I pull from enough independent axes?" It defeats the tool-biased framing anti-pattern.
- **this file and methodology.md** answers "does what I pulled survive validation?" It defeats confidence inflation and citation-chain laundering.

Load both for serious research: span the surface first, then validate what it returns.

---

## The full methodology

The full validation discipline lives in **[methodology.md](methodology.md)**: Core Principle, 4-Axis Corroboration, Longitudinal Source Credibility, the 7-item Bias Self-Checklist, Provenance Discipline, the Activity-Based Intelligence pattern, the 6-step Triage Workflow, Anti-Patterns, and the Self-Audit checklist.

Read that file in full when applying the discipline to a research output. The methodology itself is plain markdown; only this SKILL.md is tied to Claude Code's skill loading.

The installed paths are `~/.claude/skills/palmface-research-methodology/methodology.md` and `~/.claude/skills/palmface-research-methodology/sourcing-surface.md`.

---

## Where the methodology applies

| Situation | Where the checks apply |
|---|---|
| A research task in this conversation | Originality gate when sources arrive; 4-axis decomposition of each load-bearing claim; bias check and confidence labels before you deliver |
| A research subagent you dispatch | Put the confidence rubric (HIGH / DEFENSIBLE / SINGLE-SOURCE / UNVERIFIED) and the provenance fields in its brief; check its return against the Self-Audit |
| `/palmface-heartwood` | The bias self-checklist becomes part of the adversarial rubric |
| `/palmface-honest-take` | Confirmation bias and strategic-narrative checks are mandatory |
| Fact-checking one claim | 4-axis decomposition is the verification core |

Research is *complete* only when it implements at least: an originality gate, corroboration on at least 2 axes, a bias check, and a provenance record. If a piece of research skips any of these, name the gap explicitly to the user.

When you write findings down, write them to a file in the project (for example `docs/research/<slug>.md`), with the provenance fields from methodology.md.
