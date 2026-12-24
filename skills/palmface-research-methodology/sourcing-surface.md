# The sourcing surface: where research information comes from

**Companion to [methodology.md](methodology.md).** That file is the *discipline* layer: how to **validate** what you pull (4-axis corroboration, longitudinal credibility, bias checklist, provenance). This file is the *sourcing* layer: **where information can come from at all**, and how to span it for breadth and depth.

They are orthogonal and both required. Methodology without sourcing is rigor applied to a thin slice. Sourcing without methodology is a big undifferentiated pile. Use them together.

> This file exists to defeat one anti-pattern named in methodology.md:
> **"Tool-biased framing: letting the tools you happen to have decide the question."**
> The map below is the menu you span *deliberately*, so the easy tool (usually a generic web search) doesn't silently narrow the question for you.

---

## Core reframe: diversity is spanning axes, not running more searches

Five searches that all land on the same few pages are **one** source. A web search, a primary document fetched from the originating body, and the user's own records are **three** genuinely independent retrievals. Source diversity is a function of how many *independent axes* you cross, not how many queries you fire.

### The six axes of source diversity

Every source sits somewhere on each axis. Diversity means deliberately occupying *different* positions.

| Axis | Shallow / cheap end | Deep / rich end |
|---|---|---|
| **Liveness** | model training (frozen) | live web, current primary records |
| **Ownership** | open public web | the user's own notes, files and records |
| **Specialization** | generic web search results | papers, standards, court filings, official statistics, archives |
| **Mind** | just one reasoner (you) | an independent re-derivation, a domain expert, the user's own judgment |
| **Rendering** | static pages (fetch) | JS-rendered, authenticated or interactive content |
| **Structure** | prose pages | structured data (registries, datasets, filings, logs) |

**The cheapest diversity lever is usually Specialization:** going from a news summary to the primary document it summarizes costs one more fetch and removes a whole link from the citation chain.

---

## The layer map

Each layer is a different region of the sourcing surface. Use only what the current environment offers: Claude Code's own WebSearch and WebFetch, files in the project, and whatever the user supplies. If a layer is out of reach, say so (see "Honest gaps").

### Layer 0: frozen knowledge (your own training)
Free, instant, broad, and **unverifiable and frozen at the cutoff**. Treat it as a *hypothesis generator*, never as a citation. Default confidence LOW (per methodology.md). Its specific failure: confidently stating outdated or invented specifics. Always corroborate against a live layer.

### Layer 1: live open web
The workhorse.
- **Web search** (WebSearch): finds candidate sources. Run differently worded queries, and prefer results from different publishers over several results from one.
- **Single-page fetch** (WebFetch): pull one known page and extract from it.
- **Following a whole source:** when you need a full source rather than one page, fetch its index or sitemap and then the pages that matter, one at a time.

Agreement across genuinely different publishers corroborates. Agreement within one publisher, or among outlets quoting the same wire story, does not.

### Layer 2: interactive or gated web
Content behind scripts, clicks or a login can return empty to a plain fetch. When that happens, do not give up and do not guess:
- look for the same content in another form (an official PDF, a data download, a press release, an archived copy of the page);
- ask the user to paste or save the page into the project if it is behind their login;
- say plainly that the page could not be read.

### Layer 3: independent re-derivation
Diversity of *mind*. Hand a fresh general-purpose subagent the question without your conclusion and compare its answer to yours. Disagreement shows where the answer is unsettled, and maps onto the confirmation-bias and strategic-narrative checks in methodology.md. Be honest about the limit: a subagent shares your training, so agreement is weaker evidence than agreement between independent live sources. Where a domain expert is available, the user is the strongest second mind.

### Layer 4: structured and non-prose records
Search results rarely reach these, and when the subject is an entity or an event, prose can omit what records state plainly:
- company, charity and property registries; domain registration and certificate records for a website;
- court filings, regulatory filings and official statistics;
- archived snapshots of pages that were changed or deleted;
- public code-hosting records (commits, contributors) for software questions.

Fetch the record itself rather than an article about it.

### Layer 5: specialized research corpora
- Academic papers, preprints and datasets (reach them through web search and fetch the paper or its abstract page)
- Standards bodies and official documentation: technical ground truth for "what does the spec say"
- Official statistics and government or intergovernmental publications
- Transcripts, filings and reports published by the primary actor

### Layer 6: the user's own corpora (highest signal, most underused)
Check these **first**. The user may already own the answer, and past findings carry validation already done.
- Files in the project, especially earlier research under `docs/research/`
- Notes, documents and exports the user points you to
- Earlier conversation context and project memory files, where present

Skipping this layer is the most expensive habit: you re-research what is already known and risk contradicting settled work.

### Layer 7: real-time social signal
- Posts and threads on public platforms, when the user supplies them or a search surfaces them
- Apply methodology.md's coordinated-amplification check hardest here. Social is where amplification masquerades as confirmation.

---

## Two motions: breadth vs. depth

They are different and you choose deliberately:

- **Breadth = fan across layers.** One question goes to Layer 1, Layer 5 and Layer 6 together. It reveals the shape of the answer space and where sources disagree.
- **Depth = descend within one layer.** In Layer 1, read the whole authoritative source instead of one page. In Layer 4, run a full records pass on one entity.

For breadth across several independent questions, dispatch fresh general-purpose subagents in parallel, each with a narrow brief and the provenance fields from methodology.md. For depth, stay inline and apply the validation discipline as you go.

---

## The diverse-pull playbook

1. **Check the user's own corpora first (Layer 6).** Project files and earlier research, before any web call.
2. **Cross different publishers (Layer 1).** For a contested fact, use differently worded searches and require sources that do not cite each other.
3. **Go to the primary document (Layers 4 and 5).** "What does the filing, standard or dataset say" beats "what does the article about it say."
4. **Re-derive the uncertain claims (Layer 3).** Disagreement shows exactly where the answer is unsettled. Feed it to the bias checklist.
5. **Handle gated content honestly (Layer 2).** Empty fetch means look for another form, ask the user, or report the gap.
6. **Go deep, not just wide, when you need a whole source.** Read the source end to end.
7. **Then validate.** Hand everything to methodology.md before calling any of it a finding.

---

## Minimum diverse pull (run before delivering "I researched X")

```
[ ] Did I check the user's OWN corpora (Layer 6) before going to the open web?
[ ] For load-bearing facts, did I hit at least 2 INDEPENDENT sources (not 2 queries landing on one)?
[ ] Did I reach at least one primary or structured source (Layer 4 or 5), not only secondary coverage?
[ ] If content was gated or script-rendered, did I look for another form instead of giving up?
[ ] Did I name which layers I did NOT consult, and why?
[ ] Did I hand off to methodology.md's validation before calling any of it a finding?
```

If a box is unchecked, either fix it or surface it. The gap is part of the honest output.

---

## Honest gaps

Span the axes *knowing where the holes are*. In a plain Claude Code setup, expect these:
- **No authenticated access.** Anything behind a login is out of reach unless the user supplies it.
- **No bulk or database-scale querying.** Registries, paper databases and archives are reached one page at a time through search and fetch, so coverage is shallower than a dedicated tool would give.
- **Community discussion** (forums, comment threads) is often only visible as search snippets.
- **Images, audio and video** are only as good as the transcript, caption or description you can fetch.
- **Independent minds are limited.** A subagent shares your training. Say so when you rely on Layer 3.

State the gaps that apply to the question at hand. They belong in the output, not in a footnote.

---

## What is durable

The six axes, the layer concepts and the playbook are the durable part. Specific tools change; when they do, the concepts tell you *what kind of source you are missing*, and you fill the same axis with whatever is available then.
