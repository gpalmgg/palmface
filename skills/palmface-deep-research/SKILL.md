---
name: palmface-deep-research
description: Parallel multi-track research. 4 to 8 general-purpose subagents each research a topic from a different angle and write their own file, then one synthesis subagent weaves the files into a new argument. It costs real tokens (one full subagent run per track plus a long synthesis read). Use for strategic deep-dives, mapping a domain, worldbuilding and intellectual exploration. Not for a single fact (use a web search), a codebase question (read the code) or checking one claim or source (use /palmface-research-methodology). Triggers "/palmface-deep-research", "deep research", "research swarm", "research this from several angles".
argument-hint: "<topic> [--tracks N] [--output path] [--tone voice]"
---

> **Sourcing and validation pairing.**
> Span the source kinds first: `~/.claude/skills/palmface-research-methodology/sourcing-surface.md` is the sourcing layer (the axes of source diversity and a map of where information can come from).
> Validate before delivery: `~/.claude/skills/palmface-research-methodology/methodology.md` is the discipline layer (corroboration, source credibility, a bias checklist, provenance).

# Deep Research

Parallel multi-track research. Launch 4 to 8 specialized general-purpose subagents to research a topic from several angles at the same time, then synthesize their findings into one document.

## Workflow

### Phase 1: Track Design

Read `$ARGUMENTS`:

- `--tracks N`: the number of tracks to generate, in place of the default 6. It is held to the range 4 to 8: below 4 or above 8, say so and use the nearest bound. It is still shown with the cost line before launch. `--tracks 7` or `--tracks 8` is not the yes: still ask, and launch 7 to 8 tracks only after the user says yes. On autopilot it is capped at 6 (see "On autopilot").
- `--output path`: the output folder, in place of `research/<topic-slug>/`.
- `--tone voice`: the tone, in place of the default tone.
- Tracks the user names in the request (by topic) are used as given. Their count is held to the same range and the same yes.

1. Parse the user's topic, any tracks the user named, and the flags above.
2. If the user named no tracks, generate N tracks (`--tracks N`, default 6, range 4 to 8). Read `references/prompt-patterns.md` for the default track categories and worked examples.
3. Present the tracks to the user for approval, with the cost line from "Cost" below. Adjust if asked.
4. Determine the output path (`--output`, or default `research/<topic-slug>/` in the current project).
5. Determine the tone (`--tone`, or default "clear and precise; every claim sourced; speculation flagged as speculation").

### Phase 2: Agent Dispatch

HARD STOP: read `~/.claude/skills/palmface-deep-research/references/prompt-patterns.md` (the same file as `references/prompt-patterns.md`) before writing agent prompts. Do not write them without reading it.

For each track, launch a parallel background subagent:

- **Every agent** is `subagent_type: general-purpose` with `run_in_background: true`.
- **Research tracks** get the research brief: search the web (WebSearch and WebFetch) for real data and cite sources. The brief also carries the confidence rubric and the seven provenance fields, and asks the track to end with what is missing (see `references/prompt-patterns.md`).
- **Writing tracks** (worldbuilding, scenarios, essays) get the writing brief: write prose, no web search needed.
- **Each agent writes its own file**: `NN-track-slug.md`.

Each agent prompt MUST include 5 to 8 specific numbered sub-questions. Vague prompts produce vague output.

### Phase 3: Status Tracking

Show a short status table after dispatch (track, file, state). Update it as each agent completes, reporting key findings per track. Do NOT duplicate the agents' work.

Check each research track's return as it finishes, against the self-audit at the end of `~/.claude/skills/palmface-research-methodology/methodology.md`: the provenance fields and the confidence labels. A track that returns without them is re-briefed and relaunched, or the gap is told to the user; do not fill them in yourself. Writing tracks are not checked: they cite nothing and flag anything invented as invented. Phase 4 starts only when every research track has its fields and labels, or its gap was told to the user.

### Phase 4: Synthesis

Once ALL tracks complete, launch one more general-purpose subagent, in the foreground, that reads every track file and writes `synthesis.md`. The synthesis weaves the threads into a new argument, not a summary. The synthesis runs the 7-item bias checklist, then ends with the 2-line bias note, both from `~/.claude/skills/palmface-research-methodology/methodology.md`. On every run, before delivery, the main session runs the self-audit at the end of that file once more, over the research track files and `synthesis.md` (writing tracks are not audited). A track relaunched after the synthesis ran means the synthesis runs again. An unchecked box is fixed before delivery or surfaced to the user, as that file says.

### Phase 5: Delivery

Present the final status table with file counts and word counts. Highlight the 3 to 5 most important findings. Suggest next actions.

## Track Count Guidelines

Range: 4 to 8 tracks, default 6. Word counts are rough targets to aim for, not a promise.

| Complexity | Tracks | Aim for |
|-----------|--------|---------|
| Quick | 4 | ~10k words |
| Standard | 5-6 | ~20k words |
| Deep | 7-8 | ~30k words |

## Cost

Be honest about it. Each track is a full subagent run with its own context and its own web searches, so the cost grows with the track count, and the synthesis adds a long read of every track file. On a subscription that comes out of the same usage limits as the rest of the user's work; on the API it is billed per token.

- Writing tracks cost less than research tracks, because they do not search.
- Wider coverage (more tracks) means more synthesis load.
- Before launching, tell the user the track count and this cost in one line. Launch 7 to 8 tracks only after the user says yes.

## On autopilot

If `/palmface-autopilot` is on (or `PALMFACE_AUTOPILOT=on`): take the default track set without asking, cap at 6 tracks, even with `--tracks 7` or `--tracks 8` (no 7 to 8 without the user's yes), and log the track list and the cost line to `.autopilot/decisions.md`.

## Background Agent Hygiene

Tracks run in the background. Each writes its own file. If a track:

- **Hangs more than 10 minutes past its peers**: check its file. If empty or partial, abort it and relaunch with a tighter prompt.
- **Returns an error**: relaunch only that track. Do not restart the whole run.
- **Writes drift or off-topic content**: the prompt was too vague. Re-read `references/prompt-patterns.md` and add 2 to 3 more numbered sub-questions.

Never proceed to Phase 4 (Synthesis) with incomplete or low-quality track files: synthesis can only weave what it is given.

## Non-Worldbuilding Example Track Set

For a market or technical deep-dive (for example "Synthetic biology platforms: incumbents, capital, regulatory frontier"):

1. **Incumbent Mapping** (research): named companies, funding rounds, platform capabilities, customer wins
2. **Capital Flows** (research): investor theses, public-market signals, M&A activity, named investors
3. **Regulatory Frontier** (research): recent rulings by the relevant agencies, jurisdictional differences, pending legislation
4. **Technical Bottlenecks** (research): what does not work yet, named failure modes, papers cited
5. **Adjacent Tech Vectors** (research): AI protein design, microfluidics, automation, and what is spilling in from them
6. **Strategic Implications** (writing): what these signals mean for builders, investors and policy; argumentative

This pattern works for any "map this domain" research: incumbents, capital, regulation, technical limits, adjacent forces, then strategic synthesis. Pair it with the speculative example in `references/prompt-patterns.md` to calibrate register: speculative and poetic versus analytical and strategic.

## Defaults

- **Tone:** clear and precise; every claim sourced; speculation flagged as speculation.
- **Track count:** 6 (range 4 to 8)
- **Output:** `research/<topic-slug>/` in the current project: one `NN-track-slug.md` per track plus `synthesis.md`
- **Synthesis:** always written after all tracks complete, ending with the bias checklist and note, then the self-audit before delivery.
