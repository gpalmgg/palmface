# FEEDBACK-LEDGER.md spec (v1, 2026-11-27)

One file per project that remembers everything the owner has said about a build, so the same complaint never comes back unchecked. Built against `contract.md` (Ledger, Classes). Portable layer: the table and the four classes. Wiring (who changes what, and when) is in the "Who changes what" table below: rows are added by hand in the owner's own words (see Seeding), and the prove/fix session templates set the status and the `fix` column.

## Location

`{{PROJECT}}/FEEDBACK-LEDGER.md` (repo root). A plan can override with a `ledger: <path>` line in its `prove.md`. One ledger per project, never per plan.

## Format

A short intro (what this is, date started), then one table. Exact header:

```
| id | date | source | owner's words | class | status | check | fix |
|---|---|---|---|---|---|---|---|
```

| Column | Rule |
|---|---|
| id | `L-001`, `L-002`, ... Never reused, never renumbered. Next id = highest + 1. |
| date | ISO date of the owner's feedback (not of the entry). |
| source | Path of the file the owner said it in, relative to the project (transcript folder, handoff, answers file). Line or point number when there is one: `transcripts/2026-11-25-walk/decisions.md#12`. |
| owner's words | The owner's words, shortened, in quote marks. Never reworded. Max about 20 words. `...` for cuts. |
| class | `A`, `B`, `C` or `D`, per the rubric below. |
| status | `open`, `fixed`, `repeated`, `parked`. |
| check | A concrete way to verify, see below. Empty is allowed only for C and D. |
| fix | Commit hash (short) or `P-N-R-k` finding id once fixed. Empty while open. |

Use `\|` for a pipe inside a cell. One line per row.

## Rubric

Judge by one question: could a careful reviewer who used the real build at real data size have caught this without the owner?

| Class | Meaning | Example 1 | Example 2 |
|---|---|---|---|
| **A** catchable defect | Bug, broken flow, wrong data, unclear copy, console error, dead button. A repeat of any earlier row is always A. | "The sort button does nothing." | "Two labels overlap on the phone." |
| **B** predictable taste | A preference the ledger or the brief's Taste anchors or Never list already show, with a citable row or line. | "Too many boxes on one screen" (L-004 said the same about another screen). | "Don't use the gold accent" (the owner's stated never-list in the brief's Never section). |
| **C** emergent taste / direction | Only visible once the owner sees it; a new desire, a rename, a look. Only the owner can judge. | "I want this as a menu, not a list." | "Call it something warmer." |
| **D** facts only the owner knows | Data about the owner's world that no file holds. | "I only have one calendar, not four." | "We're not doing that class any more." |

When unsure between A and C, ask: was it already specified or already complained about? Yes = A. Mark the doubt in `owner's words` with `(?)` and let the prove reviewer confirm. Between A and D: if a file in the project could have shown it, A; if only the owner knows, D.

## Status lifecycle

```
open --> fixed --> repeated   (the owner or a prove session sees it again)
repeated --> fixed            (its check passes again in a later prove round)
open --> parked               (only the owner)
```

- **open**: recorded, not fixed.
- **fixed**: a fix is committed and its `check` passed in a later prove round (or, for a seeded row, the files record it as done). `fix` filled.
- **repeated**: a fixed row came back. Set status to `repeated`, add the new evidence to the row's check, and raise a **new A finding** (a repeat is always A, fixed first). Every prove round runs the check of a `repeated` row too. If it passes, the row goes back to `fixed` and the repeat's evidence stays in the check column. If the same item returns again, it stays a repeat: append `x2`, `x3` to the status text (`repeated x2`), counting from the repeat evidence in the check column.
- **parked**: the owner decided to wait, drop or defer it.

Who changes what:

| Actor | May do |
|---|---|
| The main conversation with the owner (the front door when the ledger is first seeded, and after REVIEW.md when the owner gives feedback) | Adds rows by hand, in the owner's own words. New feedback rows are always `open`; when first seeding the ledger, follow "Seeding" below (`fixed` for items the files record as done, `repeated` for the later row of a repeat). When the feedback came as a recorded call, run `/palmface-transcript` first and copy the rows from its files. |
| Prove session | Cites rows by id (`L-xxx`) in its report. Runs the check of every row that is not `parked`. Sets `open` or `repeated` to `fixed` only when the row's check passes this round, a `fixed` row to `repeated` when the same thing shows again, and raises the count of a `repeated` row that fails again (`repeated x2`). Adds no rows of its own: rows are only what the owner said. |
| Fix session | Fills the `fix` column (the commit). Never sets `fixed`: only the next prove round does, once the check passes. Never edits `owner's words`, `class` or `date`. |
| Only the owner | Sets `parked`. Nobody else parks, drops or deletes a row. Reclassifying C or D to A or B needs the owner's word too. |

C and D rows are never `fixed` by the loop. They stay `open` until the owner answers, then the answer becomes a new row or the owner parks it.

## The check column

A way to verify that a stranger could run in under a minute. It names the real thing, real data size and the expected result.

Good: `open the groups page with the 300-chat import; the list collapses and the count reads 300`. `run the draft call on 3 different people; the 3 drafts differ`. `grep the built page for "undefined"; 0 hits`.
Bad: `looks fine`, `check again`, `fixed`.

Checks must not use fake or fixture data when the owner's complaint was about real-sized data. A check that passes on toy data does not close the row.

## Privacy

If the project holds private data (messages, contacts, health, finance), strip names from `owner's words` and `check`: use roles (`a friend`, `my partner`, `the events group`). Keep only what is needed to recognise the item. Never paste message contents or account identifiers. The ledger is committed to the repo, so write it as if it will be read by a stranger.

## Seeding (a project's first run)

If the project has no ledger, the first run builds it before anything else, from whichever of these exist:

1. `transcripts/YYYY-MM-DD-<slug>/` (decisions.md, ideas.md, questions.md, written by `/palmface-transcript`) for review feedback
2. `REVIEW.md`
3. `docs/plans/*/answers.md`
4. `owner-*.md` answer files from earlier sessions, wherever the project keeps them
5. `for-you.md` in the plan folder (the owner's answers to what the chain asked)
6. `*-feedback-*.md` anywhere in the repo

Rules for seeding:
- Only the owner's feedback on a build or a plan: complaints, requests, corrections. Not approvals ("looks great") and not planning chatter.
- Oldest first, so ids follow time. One row per point, `status: open`, except items the files clearly record as done: those get `fixed` with the commit if named, else `fixed` with `fix` = `unknown (seed)`.
- Classify every row. When a source holds a repeat, add both rows and mark the later one `repeated`.
- Keep a count line under the table: `Seeded 2026-xx-xx from N files, M rows.`
- Do not open files outside the project (private app data folders stay closed). If a source is private and unreadable, note it in the intro and move on.

## Example

```
| id | date | source | owner's words | class | status | check | fix |
|---|---|---|---|---|---|---|---|
| L-001 | 2026-11-12 | transcripts/2026-11-12-walk/decisions.md#3 | "the extras switch does nothing" | A | repeated | toggle extras with 200 items loaded; the list changes | a1b2c3d |
| L-002 | 2026-11-12 | transcripts/2026-11-12-walk/decisions.md#7 | "I don't like it as a list, make it a menu" | C | open | | |
| L-003 | 2026-11-16 | notes/owner-2026-11-16.md#9 | "every group in my events folder is an event source" | D | fixed | import with the real folder list; those groups appear under Events | e4f5a6b |
| L-004 | 2026-11-25 | transcripts/2026-11-25-walk/decisions.md#12 | "the extras switch does nothing" (again) | A | open | same as L-001, with 1000 items | |
```
