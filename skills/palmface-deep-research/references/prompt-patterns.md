# Agent Prompt Patterns

Patterns for writing effective research agent prompts. The quality of the prompt determines the quality of the output. A vague prompt ("research X") produces vague output. A specific prompt with numbered sub-questions produces structured, detailed research.

## The Anatomy of a Good Track Prompt

```
You are researching [TRACK NAME]: [one-sentence scope]. This is for [context about who/what/why]. Tone: [voice instructions].

Research and write a comprehensive document covering:

1. **[Sub-topic A]**: [2-3 specific questions]. [What to look for]. [Specific examples to find].

2. **[Sub-topic B]**: [2-3 specific questions]. [Named projects/people/orgs to investigate].

3. **[Sub-topic C]**: [specific angle]. [What numbers/data to find].

...5-8 sections total...

Search the web for real data, real projects, real numbers. No speculation without flagging it.

For each load-bearing finding record: source_url, source_mode, captured_at, claim_axis, confidence, corroborators, originality (first report or reshare). Label confidence by how many of the 4 axes (time, location, actor, action) corroborate: HIGH (all 4), DEFENSIBLE (2 to 3), SINGLE-SOURCE (1) or UNVERIFIED (0). Trace each claim to its first source, not an intermediary. Definitions: ~/.claude/skills/palmface-research-methodology/methodology.md.
End the file with a short Missing section: gaps, and axes without corroboration.
A source that is not on the web (a paper behind a login, an archive, a person to ask) goes under Missing as "ask <who>".

Write to: [exact file path]

Format as a research document with sections, specific numbers, and source attributions.
```

For a writing track, replace the "search the web" line and the provenance lines after it (down to the "ask <who>" line) with "Write prose; no web search is needed. Flag anything you invent as invented.", and change the last line to "Format as a document with sections. No source attributions." Research tracks keep the source attributions.

## Key Rules

1. **5-8 numbered sections per prompt**: gives the agent structure
2. **Name specific things to find**: people, projects, organizations, papers
3. **Ask for specific numbers**: MW, dollars, hectares, species counts
4. **Include tone instructions**: every agent gets the same voice direction
5. **Specify the output path**: agents write their own files
6. **Give context**: "This is for the user's essay on urban heat" helps the agent calibrate
7. **Distinguish research from writing**: research briefs tell the agent to search the web (WebSearch and WebFetch) and cite sources; writing briefs tell it to write prose
8. **Put the rubric in the research brief**: confidence labels, the seven provenance fields, first source over intermediary, and a closing Missing section. The Phase 3 return check and the Phase 4 self-audit check for them

## Which Brief to Give the General-Purpose Subagent

Every agent is `subagent_type: general-purpose`. What changes per track is the brief.

| Track type | Brief | Why |
|-----------|-------|-----|
| Facts, data, precedents, case studies | Research brief | Needs web search and citations |
| Policy, economics, analysis | Research brief | Needs real data from the web |
| Worldbuilding, fiction, scenarios | Writing brief | Prose and sensory language matter; no web search needed |
| Philosophy, theory, intellectual frames | Research brief | Needs to find real scholarship |
| Creative nonfiction, essays | Writing brief | Voice and flow matter more than data |

## Example: Speculative Track Set (for "Streets Without Private Cars, 2050")

An illustration of a 6-track set for a speculative topic, mixing research with one writing track:

1. **Existing Precedents** (research): car-free districts and street conversions that exist today, with real numbers
2. **Transport Economics** (research): costs, ridership and freight data from those places
3. **Street Design** (research): design frameworks and built examples
4. **Political Economy** (research): who gains, who loses, which conflicts came up
5. **Worldbuilding** (writing): 5 vivid scenes of one such street, fiction-grade prose
6. **Philosophical Frame** (research): what streets are for, in the scholarship on public space

Advice that follows from this shape: a writing track is cheaper and usually finishes sooner because it does no web research. Tracks on precedents and political economy usually have the most real-world data to find. A philosophical track is where unexpected connections tend to turn up, so give it room.

## Synthesis Agent Prompt Pattern

The synthesis agent (also general-purpose, run in the foreground) reads all track files and writes a document that:

1. States the core argument in its strongest form
2. Summarizes what already exists (evidence)
3. Identifies the gap (what nobody is doing)
4. Where the topic calls for it, describes the proposed solution
5. Where the topic calls for it, makes the strategic case
6. Where the topic calls for it, states the underlying claim
7. Lists open questions (5-7)
8. Suggests what this could become (forms, outlets, next steps)
9. Keeps each claim's confidence label from the track files and never raises it
10. Runs the 7-item bias checklist from `~/.claude/skills/palmface-research-methodology/methodology.md`, then ends with the 2-line bias note

The synthesis is NOT a summary. It weaves threads together into a new argument that none of the individual tracks could make alone.
