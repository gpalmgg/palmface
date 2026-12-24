---
name: palmface-scaffold
description: Set up a project's docs structure and CLAUDE.md for planning-ready development. Adaptive: fills gaps in existing projects, full scaffold for new ones. Use once per project. Triggers on "/palmface-scaffold", "set up the project", "make this project planning-ready", "create project docs".
---

# palmface-scaffold: make any project planning-ready

One-time project setup. Creates the docs structure and CLAUDE.md constitution that help `/palmface-deep-plan` and `/palmface-stress-test` work well. Neither requires them. Adaptive: checks what exists, fills gaps, never overwrites.

**Announce:** "Using palmface-scaffold to assess this project and set up the planning infrastructure."

## Phase 1: Assess what exists

Scan the project for:
- `CLAUDE.md` (any location: root, `.claude/`, parent dirs)
- `docs/` directory and contents
- `ARCHITECTURE.md`, `TASKS.md`, `ROADMAP.md`, `DECISIONS.md`, `LESSONS-LEARNED.md`
- `docs/plans/` directory
- `verify.sh` or equivalent (test/lint/typecheck scripts)
- `package.json`, `Makefile`, `Cargo.toml`, etc. (for generating verify.sh)
- Existing `.claude/skills/`, `.claude/agents/` (for context)

## Phase 2: Gap report

Present what exists and what's missing:

```
Project: <name>
Root: <path>

EXISTS:
  CLAUDE.md          47 lines (may need audit)
  docs/plans/        3 files
  package.json       has test + lint scripts

MISSING:
  ARCHITECTURE.md    system structure + data flow
  TASKS.md           current work tracking
  ROADMAP.md         feature priorities
  DECISIONS.md       architectural decision records
  LESSONS-LEARNED.md failure modes + fixes
  verify.sh          consolidated check script
  docs/plans/<name>/ per-feature plan folders
```

Ask: **"Here's what I'd create. Approve, or remove anything you don't need?"**

Wait for approval before creating files.

## Phase 3: Create what's missing

Read `~/.claude/skills/palmface-scaffold/references/doc-templates.md` for templates.

For each approved file:

| File | How it's generated |
|------|--------------------|
| `ARCHITECTURE.md` | Analyze codebase: directory structure, key modules, data flow, tech stack. Present draft for review. |
| `TASKS.md` | Empty template with format (status, priority, description columns) |
| `ROADMAP.md` | Interview-driven: ask about current priorities, or generate from existing issues/TODOs |
| `DECISIONS.md` | Empty template with ADR format (context, decision, consequences) |
| `LESSONS-LEARNED.md` | Empty template (what happened, why, fix) |
| `verify.sh` | Generated from package.json/Makefile: consolidates test + lint + typecheck into one script |
| `docs/plans/` | Create directory if missing |
| `docs/plans/<name>/metaplan.md` | *(Multi-session builds only)* If brief.md indicates a large, multi-session project, note this as an expected artifact. Do NOT generate it: `/palmface-metaplan` writes it, along with the `vN-session-prompt.md` files. |

**Never overwrite existing files.** Only create missing ones.

For generated files (ARCHITECTURE.md, verify.sh): present draft in chat for review before writing.

## Phase 4: CLAUDE.md audit

Read `~/.claude/skills/palmface-scaffold/references/claude-md-constitution.md` for the constitution guide.

**If CLAUDE.md exists:**
- Check length (flag if >50 lines; rules get lost)
- Check for essential sections: build commands, code conventions, architecture decisions, gotchas
- Check authority hierarchy (CLAUDE.md > ARCHITECTURE.md > CONTRIBUTING.md)
- Suggest specific improvements. Present them as a diff, don't auto-apply

**If no CLAUDE.md:**
- Analyze the codebase for: build/test commands, code patterns, framework conventions, project-specific gotchas
- Generate a draft constitution (~30-50 lines)
- Present for review before writing

**Principles for CLAUDE.md:**
- Encode principles, not micro-instructions
- Include only what Claude can't infer from reading code
- Build commands, code style deviations from defaults, testing preferences, architectural patterns
- Cut anything that doesn't prevent mistakes

## Completion

```
Project scaffolded:
  Created: [list of new files]
  Audited: CLAUDE.md [changes suggested / looks good]

This project is now planning-ready.
  /palmface-deep-plan: start planning a feature
  /palmface-metaplan: plan a multi-session build
```

**Multi-session note:** If the project has a `docs/plans/<name>/metaplan.md`, mention it in the completion output as an existing planning artifact.

## Integration

```
/palmface-intake → /palmface-scaffold → /palmface-deep-plan → /palmface-stress-test → /palmface-build
                          │
                     creates docs/
                     + CLAUDE.md
```

- **Upstream:** `/palmface-intake` (brief.md tells scaffold what kind of project this is, which helps generate better ARCHITECTURE.md and CLAUDE.md)
- **Downstream:** `/palmface-deep-plan` (uses the docs/plans/ structure; it does not read ARCHITECTURE.md on its own, but you can point its research phase at it)
- **Downstream:** `/palmface-stress-test` (its architecture-fit check reads the project's rules in CLAUDE.md; it does not read ARCHITECTURE.md on its own)
- **Downstream:** `/palmface-build` (uses CLAUDE.md for boundaries and conventions)
- **Peer:** `/palmface-status` (scaffold creates the docs/ structure that status scans for pipeline artifacts)
