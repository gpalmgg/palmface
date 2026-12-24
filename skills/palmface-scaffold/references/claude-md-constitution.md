# CLAUDE.md Constitution Guide

How to write or audit a CLAUDE.md that makes planning effective.

## The Core Principle

CLAUDE.md is a **constitution**: it encodes principles and constraints, not micro-instructions. Plan quality is directly proportional to CLAUDE.md quality. Without good CLAUDE.md, plans are generic. With it, they fit your actual stack.

## The 50-Line Rule

> "If your CLAUDE.md is longer than about 50 lines, Claude starts losing track of individual rules."

Target: 30-50 lines. Every line must earn its place. For each line, ask: "Would removing this cause Claude to make mistakes?" If not, cut it.

## What to Include

### Build & Test Commands (MUST HAVE)
```markdown
# Commands
- Build: `npm run build`
- Test: `npm test` (or `npm test -- --watch` for dev)
- Lint: `npm run lint`
- Type check: `npx tsc --noEmit`
- Single test: `npm test -- path/to/test.ts`
```

### Code Conventions That Differ From Defaults (MUST HAVE)
```markdown
# Code Style
- Use ES modules (import/export), not CommonJS (require)
- Destructure imports: `import { foo } from 'bar'`
- Use DateTimeOffset, never DateTime
- Errors return Result types, not exceptions
```

### Architectural Decisions (MUST HAVE)
```markdown
# Architecture
- All database queries go through repository pattern (src/repositories/)
- Use server actions, not API routes
- State management: Zustand stores in src/stores/
- Auth: NextAuth with JWT strategy
```

### Project-Specific Gotchas (SHOULD HAVE)
```markdown
# Gotchas
- The Stripe webhook handler MUST be idempotent: duplicate events happen
- Never import from src/internal/ outside of src/core/
- The `users` table has soft deletes: always filter by deleted_at IS NULL
```

## What to Exclude

- Anything Claude can figure out by reading code
- Standard language conventions Claude already knows
- Detailed API documentation (link to docs instead)
- Information that changes frequently
- Long explanations or tutorials
- File-by-file descriptions of the codebase
- Self-evident practices like "write clean code"

## Authority Hierarchy

When documents conflict, higher authority wins:

```markdown
# Authority
1. This CLAUDE.md: supreme
2. ARCHITECTURE.md: structural decisions
3. CONTRIBUTING.md: code standards (if exists)
4. Other docs/ files: reference material
```

## Emphasis for Critical Rules

Claude responds to emphasis. Use it sparingly for rules that MUST be followed:

```markdown
# Critical
- NEVER commit .env files or secrets
- ALWAYS run verify.sh before declaring work complete
- IMPORTANT: All API responses must include request_id for tracing
```

But don't emphasize everything: if everything is critical, nothing is.

## Audit Checklist

When reviewing an existing CLAUDE.md:

- [ ] Under 50 lines?
- [ ] Build/test commands present and correct?
- [ ] Code conventions that differ from defaults documented?
- [ ] Architectural patterns specified?
- [ ] Authority hierarchy defined?
- [ ] No redundant instructions (things Claude already does)?
- [ ] No vague instructions ("write clean code", "be careful")?
- [ ] Emphasis used sparingly and only for true must-follow rules?
- [ ] Recently tested: does Claude actually follow these rules?

## Common Anti-Patterns

| Anti-Pattern | Fix |
|-------------|-----|
| 200+ lines | Ruthlessly prune. Move details to ARCHITECTURE.md or skills. |
| "Write clean, maintainable code" | Delete. Claude already does this. |
| Listing every file in the project | Delete. Claude can read the directory. |
| Copy-pasted documentation | Link instead: `See @docs/api-reference.md` |
| Rules Claude keeps ignoring | File is too long: the rule is getting lost. Shorten the file. |
| Rules that contradict each other | Pick one. Contradictions cause unpredictable behavior. |

## Template for New Projects

```markdown
# [Project Name]

## Commands
- Build: `[command]`
- Test: `[command]`
- Lint: `[command]`
- Type check: `[command]`

## Code Style
- [Convention that differs from default]
- [Convention that differs from default]

## Architecture
- [Key pattern: what goes where]
- [Key pattern: how data flows]
- [Key constraint: what's not allowed]

## Gotchas
- [Non-obvious thing that causes bugs]
- [Non-obvious thing that causes bugs]
```

~20-30 lines. Expand only when Claude makes mistakes that a rule would prevent.
