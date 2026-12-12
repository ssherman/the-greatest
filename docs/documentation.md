# The Greatest - Documentation Guide

## Documentation Philosophy

**Code is the source of truth.** We document features and architecture at a high level, not individual classes.

### Why Not Per-Class Documentation Files?

The project once kept one Markdown file per class under `docs/models/` and `docs/lib/`. That tree
was deleted on purpose and must not come back:

- **Maintenance burden**: Class-specific docs quickly become stale and misleading
- **AI agents read code well**: Modern LLMs understand Ruby classes, associations, validations, and method signatures directly from source code
- **Duplication**: Class docs duplicate what's already clear from well-written code with good naming

**This rule is about files under `docs/`, not about comments in the code.** A class-header or
method comment that explains *why* the code is shaped the way it is (the constraint it works
around, the measurement that set a number, the alternative that was rejected) belongs in the
source and is welcome; `FooterComponent` and `Books::GlobalCanonQuery` carry such headers. What
a method does is usually clear from its name and body and needs no comment. A reviewer who sees
a header comment and reaches for "the project prohibits class-level documentation" has misread
this rule: the prohibition is on a `docs/<something>/<class>.md` file, never on a comment.

### What We Document

| Type | Location | Purpose |
|------|----------|---------|
| **Feature docs** | `docs/features/` | High-level architecture, flows, patterns, usage examples |
| **Object models** | `docs/object_models/` | Data model diagrams and relationships |
| **Specs** | `docs/specs/` | Feature specifications (planned and completed) |
| **Guides** | `docs/*.md` | Setup, testing, conventions, principles |

## Documentation Structure

```
docs/
├── features/           # High-level feature documentation
│   ├── authentication.md
│   ├── data_importers.md
│   ├── igdb-api-wrapper.md
│   ├── rankings.md
│   └── ...
├── object_models/      # Data model diagrams
│   └── music/
├── specs/              # Feature specifications
│   ├── completed/      # Implemented specs
│   └── *.md            # In-progress specs
├── dev_setup.md        # Development environment setup
├── dev-core-values.md  # Coding principles and style
├── testing.md          # Testing conventions
├── spec-instructions.md # How to write specs
├── view-components.md  # ViewComponent patterns
└── summary.md          # Project overview
```

## Feature Documentation

Feature docs in `docs/features/` explain **how things work together** - the "why" and "how" that isn't obvious from reading individual files.

Every doc in `docs/features/`, `docs/data-quality/` and `docs/guides/` has an entry in
`docs/manifest.yml` (path, title, a short summary, `domains` and `kind` tags), which is how
agents find the doc they need. A new doc gets an entry in the same commit, and a substantial
rewrite updates its summary. `web-app/test/lint/docs_manifest_test.rb` fails on a missing or
dead entry; it cannot catch a stale summary.

### When to Create Feature Documentation

- New features spanning multiple classes
- Complex integrations (APIs, external services)
- Architectural patterns used across the codebase
- Workflows involving multiple components

### Feature Doc Template

```markdown
# Feature Name

## Overview
One paragraph explaining what the feature does and why it exists.

## Architecture
- Component diagram or layer diagram
- How pieces fit together
- Key design decisions

## Key Files
Table of important files with their purposes.

## Usage Examples
Code examples showing how to use the feature.

## Key Patterns
Important patterns, conventions, or gotchas.

## Related Documentation
Links to related features, specs, or external docs.
```

### Good Feature Doc Examples

- `features/authentication.md` - Auth flow diagrams, provider patterns, key files table
- `features/data_importers.md` - Strategy pattern, provider architecture, extension points
- `features/igdb-api-wrapper.md` - API wrapper architecture, rate limiting, query builder
- `features/amazon-creators-api.md` - Amazon product enrichment, credentials, PA-API migration reference

## Specifications

Specs in `docs/specs/` define features **before** implementation. See `spec-instructions.md` for the full spec template.

### Spec Lifecycle

1. Create spec in `docs/specs/` with status "Proposed"
2. Update status to "In Progress" when work begins
3. Move to `docs/specs/completed/` when done
4. Update spec with implementation notes and deviations

## What NOT to Document

- **Individual classes** - The code documents itself
- **Method signatures** - Read the source
- **Validations and associations** - Visible in model files
- **Implementation details** - These change frequently
- **Obvious Rails conventions** - Standard Rails patterns don't need explanation

## For AI Agents

When working with this codebase:

1. **Read the code directly** - Don't look for class-specific docs; they don't exist
2. **Check `docs/features/`** - For understanding how features work together
3. **Check `docs/specs/`** - For feature requirements and design decisions
4. **Use codebase exploration** - Glob, Grep, and Read tools to understand code

### Finding Information

| Need to understand... | Do this |
|-----------------------|---------|
| How a feature works | Read `docs/features/<feature>.md` |
| Data model relationships | Check `docs/object_models/` |
| Feature requirements | Check `docs/specs/` |
| How a class works | Read the class file directly |
| Testing patterns | Read `docs/testing.md` |
| Project conventions | Read `docs/dev-core-values.md` |
