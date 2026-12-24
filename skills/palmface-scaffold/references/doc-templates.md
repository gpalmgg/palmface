# Document Templates

Templates for each file that `/palmface-scaffold` creates. Adapt to the project: don't create generic boilerplate.

## ARCHITECTURE.md

```markdown
# Architecture

## Overview
[2-3 sentences: what this system does and how it's structured]

## Tech Stack
| Layer | Technology | Purpose |
|-------|-----------|---------|
| [Frontend/Backend/DB/etc] | [specific tech] | [why this choice] |

## Directory Structure
```
[actual project structure, annotated with what each directory does]
```

## Key Modules
### [Module Name]
- **Purpose:** [what it does]
- **Key files:** [paths]
- **Dependencies:** [what it depends on]
- **Consumers:** [what depends on it]

## Data Flow
[How data moves through the system: request lifecycle, event flow, etc.]

## Key Decisions
[Major architectural choices and why: link to DECISIONS.md for details]
```

**Generation instructions:** Analyze the actual codebase. Don't guess: read package.json/Cargo.toml/etc., scan directory structure, identify patterns. Present draft for review.

## TASKS.md

```markdown
# Tasks

## In Progress
| Task | Owner | Started | Notes |
|------|-------|---------|-------|

## Todo
| Task | Priority | Complexity | Notes |
|------|----------|-----------|-------|

## Done
| Task | Completed | Notes |
|------|-----------|-------|
```

**Generation instructions:** Empty template. Optionally scan for TODO/FIXME/HACK comments in code and pre-populate.

## ROADMAP.md

```markdown
# Roadmap

## Current Phase: [Name]
[What we're building now and why]

### Milestones
- [ ] [Milestone 1: brief description]
- [ ] [Milestone 2: brief description]

## Next Phase: [Name]
[What comes after, and what triggers the transition]

## Future (Not Yet Planned)
- [Feature/capability idea]
- [Feature/capability idea]
```

**Generation instructions:** Interview-driven. Ask about current priorities, upcoming work, long-term vision. Or generate from existing GitHub issues/TASKS.md.

## DECISIONS.md

```markdown
# Architectural Decision Records

## ADR-001: [Decision Title]
**Date:** YYYY-MM-DD
**Status:** Accepted | Superseded | Deprecated

### Context
[What prompted this decision]

### Decision
[What we decided]

### Consequences
- [Positive consequence]
- [Negative consequence / trade-off]
- [What this means for future work]
```

**Generation instructions:** Empty template with one example ADR. Optionally scan CLAUDE.md and code comments for implicit decisions and offer to document them.

## LESSONS-LEARNED.md

```markdown
# Lessons Learned

Record failure modes and fixes so they don't repeat.

## Template
### [Date]: [Title]
**What happened:** [the failure]
**Why:** [root cause]
**Fix:** [what the spec/plan/code should have included]
**Prevention:** [how to catch this earlier next time]
```

**Generation instructions:** Empty template. This gets populated over time as builds reveal failure modes.

## verify.sh

```bash
#!/bin/bash
set -e

echo "=== Running verification ==="

# Type checking
echo ">>> Type check..."
[typecheck command from package.json/tsconfig/etc]

# Linting
echo ">>> Lint..."
[lint command]

# Tests
echo ">>> Tests..."
[test command]

# Build check (optional)
echo ">>> Build..."
[build command]

echo "=== All checks passed ==="
```

**Generation instructions:** Read package.json scripts, Makefile targets, or equivalent. Map to the four standard checks: typecheck, lint, test, build. Make executable with `chmod +x`. Test it runs successfully before saving.
