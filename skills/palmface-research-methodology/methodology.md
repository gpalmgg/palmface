# Research methodology: the portable discipline

> The validation layer of the `palmface-research-methodology` skill. Paired with [sourcing-surface.md](sourcing-surface.md): that file is the sourcing layer (where information can come from); this file is the validation layer (how to vet what comes back). Load both together for serious research work.
>
> The methodology survives when specific tools change. When doing any research, apply these checks. When invoked on its own, run them against the input the user gives you.

**Background:** the checks follow open-source investigation practice and the structured-analytic-techniques literature. They are stated here as this skill's own rules.

---

## Core principle: validation-centric, not collection-centric

The advantage is not access to sources. It is the ability to structure, validate and fuse what they say into one coherent picture.

**The shift:** treat all incoming content as **unverified by default**. The deliverable is not "what did the sources say" but "what survives validation." Pure collection without validation is search, not research.

**What this means in practice:**
- Default confidence for any new claim: LOW until corroborated
- Originality check: is this the *first* report or a recycled or manipulated reshare?
- Distinguish what a source *says* from what it *demonstrates*
- A finding is not a conclusion. It is an input that must pass validation

---

## The 4-axis corroboration discipline

Every claim of substance decomposes into 4 independently verifiable axes. A claim is *defensible* only when at least 2 axes corroborate, *high-confidence* only when all 4 axes corroborate. With 2 or 3 axes it stays defensible.

| Axis | What you verify | Methods |
|---|---|---|
| **Time** (chronolocation) | When did this happen? | Timestamps in metadata, sun/shadow analysis in images, news cross-reference, archived snapshots of the page, posting timestamps across platforms |
| **Location** (geolocation) | Where did this happen? | Visual landmarks, satellite cross-reference, GPS in metadata, language/signage, infrastructure clues |
| **Actor** | Who did/said this? | Account history, prior posts, network position, voice/face match, named-entity resolution against official registries |
| **Action** | What actually occurred? | Multi-source agreement on the act itself, equipment/object identification, before/after comparison |

**Rule:** if you can corroborate only 1 axis, the claim is **single-source**. Surface that explicitly. Don't smuggle single-source claims into synthesis as if they were established.

**Output format for a corroborated claim:**
```
CLAIM: <statement>
  Time:     [corroborated by sources A,B] | [single-source C] | [unverified]
  Location: [corroborated ...] | ...
  Actor:    [corroborated ...] | ...
  Action:   [corroborated ...] | ...
  -> Confidence: HIGH (4/4) | DEFENSIBLE (2-3/4) | SINGLE-SOURCE (1/4) | UNVERIFIED (0/4)
```

---

## Longitudinal source credibility

A source isn't credible or not. It has a **track record**. Score sources over time, not per finding.

**Per-source rolling scores (3 dimensions):**

| Dimension | What you measure | Update trigger |
|---|---|---|
| **Originality** | First-report rate vs. reshare rate | Each time the source is cited, mark whether they originated or reshared |
| **Timeliness** | Median lag from real event to source posting | Compare source post-time to ground-truth time |
| **Accuracy** | Hit rate on retrospectively verified claims | When a claim resolves (true/false/partial), update the source(s) |

**Practical wiring:** keep these scores in a source log in the project (for example `docs/research/sources.md`) or in whatever notes the user already maintains. Don't trust a source on a *new* claim more than its longitudinal score warrants. If there is no log yet, say so and treat every source as unscored.

**Trust drift signals:**
- Sudden change in posting cadence may indicate account compromise or coordinated activity
- Topic drift outside the source's prior beat lowers how far its credibility transfers
- Cross-source agreement clusters may indicate coordination, not independent confirmation

---

## The bias self-checklist

Research rarely fails for lack of data. It fails in how people process a lot of complex, contested data.

Run this **before delivering any synthesis**. Numbered so the user can challenge specific items.

### 1. Survivorship bias
Am I overweighting visible, shareable evidence and missing what doesn't get posted?
- Example: some events film well and others do not, so what films well gets overweighted.
- Another case: funded grants are visible and rejections aren't. Wins are announced, failures aren't. Adjust.

### 2. Selection / coverage bias
Where is the data thick vs. thin? Urban vs. rural, English vs. local-language, popular accounts vs. obscure ones.
- The story may be in the *gap*. Name what's missing.

### 3. Coordinated amplification is not independent confirmation
Multiple sources saying the same thing might mean (a) it's true, or (b) they're amplifying one origin.
- Trace back to the first source. If 10 sources cite 1, you have 1 source, not 10.

### 4. Recency bias
Am I weighting the latest finding too heavily because it's fresh, vs. older findings that may carry more signal?

### 5. Confirmation bias
What would *disconfirm* my emerging conclusion? Did I look for that as hard as I looked for confirmation?

### 6. Framing manipulation
Has the source selectively cropped or decontextualized authentic content? (Successful strikes shown, failures omitted; clips without time or location markers.) Selective truth is still manipulation.

### 7. Strategic narrative
Who *benefits* from this framing being accepted? If the answer is one party, treat the framing itself as an adversarial input.

**Output format:** at the end of any synthesis, include a 2-line bias note:
```
Bias check: [items I considered] | [items I'm flagging as live concerns]
```

---

## Provenance discipline

Findings without provenance are unfalsifiable. Every claim must trace to a source.

**Minimum provenance fields per finding:**
- `source_url`: the URL or identifier of origin
- `source_mode`: how it was retrieved (web search, fetched page, document, user-supplied, handoff from another agent)
- `captured_at`: UTC timestamp of capture
- `claim_axis`: which axis (time/location/actor/action) this finding speaks to
- `confidence`: your assigned confidence after validation
- `corroborators`: list of other findings that corroborate (empty = single-source)
- `originality`: first-report | reshare | derived (your judgment)

**For evidentiary work** (due diligence, documentation of events, regulated settings): also preserve the original page or a screenshot, plus a SHA256 of the saved content, so the record can be re-checked later.

Write the findings and their fields to a file in the project (for example `docs/research/<slug>.md`), one entry per finding, so a later session can audit them.

---

## Activity-based intelligence (ABI) pattern

Organize findings around **patterns of activity**, not around individual sources or objects.

**Why:** sources rot. Objects move. Patterns persist longer and reveal more.

**Pattern primitives:**
- *Movement*: flow of people, funds or messages between nodes over time
- *Cadence*: regular vs. irregular timing of activity
- *Convergence*: multiple actors clustering around a topic, place or time
- *Divergence*: usual co-actors separating
- *Anomaly*: break from established cadence

**Application:** when you produce a synthesis, ask "what *pattern* connects these findings, not just what *topic*?" The pattern is the durable insight.

---

## Triage workflow (incoming content)

When N pieces of content arrive (URLs, articles, posts), sort them through this triage before deep analysis:

```
Step 1: Originality gate
  Is this a first-report or a reshare?
  Reshare -> mark [DERIVED], demote unless it adds new analysis
  First-report -> continue

Step 2: Source-credibility gate
  Look up the source's longitudinal score (if there is one)
  Below threshold -> mark [LOW-CRED], require 2+ corroborators before acting
  Above -> continue

Step 3: 4-axis decomposition
  Decompose claim into time/location/actor/action
  For each axis: do we have it explicit, or is it ambiguous?
  Flag ambiguous axes as gaps

Step 4: Cross-source corroboration
  For each axis with a claim: search for independent corroboration
  Apply the "trace to first source" rule: a citation chain is not independent

Step 5: Bias check
  Run the 7-item checklist
  Flag concerns inline, don't bury them

Step 6: Confidence label and provenance write
  Assign HIGH/DEFENSIBLE/SINGLE-SOURCE/UNVERIFIED
  Write the finding with its full provenance fields
```

---

## Anti-patterns (don't do these)

- **Citation-chain laundering.** N sources citing 1 source is not N independent confirmations. Trace upstream.
- **Confidence inflation.** "Multiple sources confirm" when only one is original. Use first-source count, not total-source count.
- **Single-axis confidence.** Asserting HIGH confidence on a claim that is not verified along all 4 axes. A claim verified along only one axis (for example, we know the place but not the time) is SINGLE-SOURCE. HIGH needs all 4 axes; 2 axes is the floor for DEFENSIBLE.
- **Survivorship-blind synthesis.** Drawing conclusions from visible cases without naming the invisible failure population.
- **Tool-biased framing.** Letting the tools you happen to have decide the question. (For example, overweighting one social platform's signals because it is easy to fetch.)
- **Sudden source promotion.** Trusting a source on a new claim more than its longitudinal score allows.
- **Output without a bias note.** Every synthesis needs the 2-line bias check at the end. No exceptions.

---

## Self-audit (run before delivering any research output)

```
[ ] Did I distinguish first-report from reshare for each citation?
[ ] Did I trace each claim to its first source rather than just citing intermediaries?
[ ] For each load-bearing claim, do I have at least 2 axes corroborated?
[ ] Did I run the 7-item bias checklist?
[ ] Did I include the bias note in the output?
[ ] Did I write provenance fields (source_url, source_mode, captured_at, claim_axis, confidence, corroborators, originality)?
[ ] Did I name what's MISSING (gaps in coverage, axes without corroboration)?
[ ] Did I label confidence honestly (HIGH/DEFENSIBLE/SINGLE-SOURCE/UNVERIFIED)?
```

If any box is unchecked, fix it before delivery, or surface the unchecked box to the user and let them decide.
