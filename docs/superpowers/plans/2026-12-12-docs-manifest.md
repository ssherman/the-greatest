# Docs Manifest Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add `docs/manifest.yml`, a summary-and-tags index of every feature, data-quality and guide doc, kept complete by a CI-run Minitest lint, and point agents at it.

**Architecture:** One hand-written YAML file at the repo root's `docs/`. A lint test in `web-app/test/lint/` loads it and compares it to the doc files on disk. Agent-facing guidance (AGENTS.md, `docs/documentation.md`, the technical-writer agent) gets a pointer.

**Tech Stack:** YAML (`YAML.safe_load_file`), Minitest (`ActiveSupport::TestCase`).

**Spec:** `docs/superpowers/specs/2026-12-12-docs-manifest-design.md`

## Global Constraints

- Scope is exactly `docs/features/*.md`, `docs/data-quality/*.md`, `docs/guides/*.md` (non-recursive; 80 files today). Not `docs/specs/`, not `docs/superpowers/`, not loose `docs/*.md`, not `.jsonl.gz`.
- Paths in the manifest are relative to the repo root (`docs/features/rankings.md`).
- Closed lists, declared at the top of the manifest: `domains: [books, music, games, shared]`, `kinds: [feature, data-service, infrastructure, external-api, testing, data-quality, guide]`.
- Each entry: `path`, `title`, `summary` (1–3 sentences on what the doc covers, using the nouns an agent would search for), `domains` (non-empty array from the list), `kind` (one string from the list). Entries sorted by `path`.
- Every summary is written from the doc's content, not its filename. Never mention movies (out of scope; `shared` covers cross-site code).
- Lint: `bundle exec standardrb`. Never commit to `main`: work on a branch (create the worktree with the `EnterWorktree` tool). Commit messages end with the session's `Co-Authored-By` trailer. No push or PR without asking.

## Review Focus

1. A summary written as a folded scalar (`>`) that is only whitespace: must count as blank.
2. `kind` given as an array, or `domains` as a bare string or empty array: must fail, not pass by coercion.
3. A doc added in a nested folder (`docs/features/foo/bar.md`) is out of scope by design; the glob must stay non-recursive so it neither fails nor silently half-indexes.
4. A manifest path written as `./docs/...` or `web-app/../docs/...`: must fail as "no such file / not in scope", not match.
5. The test runs from a worktree checkout and from CI (`working-directory: web-app`): resolve the repo root as `Rails.root.join("..")`, never from `Dir.pwd`.

Each is covered in Task 1, Step 4.

---

### Task 1: Manifest and its lint test

**Files:**
- Create: `web-app/test/lint/docs_manifest_test.rb`
- Create: `docs/manifest.yml`

**Interfaces:**
- Produces: `docs/manifest.yml` with top-level keys `domains`, `kinds`, `docs` (Task 2 links to it).

- [ ] **Step 1: Write the failing test** — `class DocsManifestTest < ActiveSupport::TestCase`, with a header comment in the style of `test/lint/daisyui_v4_classes_test.rb` saying why it exists (agents trust the manifest, so a missing entry is worse than no manifest) and that the fix for a failure is to add/fix the entry. Constants: `REPO_ROOT = Rails.root.join("..").expand_path`, `MANIFEST = REPO_ROOT.join("docs/manifest.yml")`, `SCOPE_GLOBS = %w[docs/features/*.md docs/data-quality/*.md docs/guides/*.md]`. Tests (each failure message names the offending paths and says what to do):
  - `"every doc in scope has a manifest entry"`: `assert_empty docs_on_disk - manifest_paths`
  - `"every manifest entry points to a doc in scope"`: `assert_empty manifest_paths - docs_on_disk`
  - `"manifest paths are unique"`: duplicates of `manifest_paths` are empty
  - `"manifest entries are sorted by path"`: `assert_equal manifest_paths.sort, manifest_paths`
  - `"every entry has a title and summary"`: no entry whose `title` or `summary` is not a `String` or is blank after `strip`
  - `"tags come from the closed lists"`: for each entry, `domains` is a non-empty `Array` ⊆ manifest `domains`, and `kind` is a `String` in manifest `kinds`

  `docs_on_disk` = `SCOPE_GLOBS.flat_map { Dir.glob(it, base: REPO_ROOT) }.sort`; `manifest_paths` = `entries.map { it["path"] }`; `entries` = `YAML.safe_load_file(MANIFEST).fetch("docs")`.

- [ ] **Step 2: Run it to verify it fails**

Run (from `web-app/`): `bin/rails test test/lint/docs_manifest_test.rb`
Expected: errors with `Errno::ENOENT` for `docs/manifest.yml`.

- [ ] **Step 3: Write `docs/manifest.yml`** — a 2–3 line header comment (what the file is, that `test/lint/docs_manifest_test.rb` enforces it, add an entry when adding a doc), the two closed lists, then one entry per file in scope, sorted by path. Read each doc (at least its overview and headings) before writing its summary. For ambiguous neighbours (`goodreads-import` / `goodreads-rebuild` / `goodreads-reimport`; `enrichment-queue` / `enrichment-workflows` / `books_enrichment` / `work-queue`) the summaries must make the difference clear. Drafting batches in parallel is fine; the merged file is reviewed as a whole for consistent voice and tag use.

- [ ] **Step 4: Run the test to verify it passes, then prove each check bites** — run the command from Step 2 (expected: 6 runs, 0 failures). Then make each of these temporary edits one at a time, confirm the named test fails with a readable message, and revert:
  - `touch ../docs/features/zz-scratch.md` → "every doc in scope has a manifest entry"
  - change one path to `./docs/...` → "every manifest entry points to a doc in scope"
  - swap two adjacent entries → "sorted by path"
  - set one `summary: >` followed by a blank line → "title and summary"
  - set one `kind: [feature]` and, separately, `domains: books` and `domains: []` → "closed lists"
  - `mkdir ../docs/features/zz && touch ../docs/features/zz/x.md` → still passes (non-recursive); remove the folder

  Confirm `git status` is clean of scratch files afterwards.

- [ ] **Step 5: Lint and full suite**

Run (from `web-app/`): `bundle exec standardrb test/lint/docs_manifest_test.rb && bin/rails test`
Expected: no offenses; suite green with no new warning lines.

- [ ] **Step 6: Commit**

```bash
git add docs/manifest.yml web-app/test/lint/docs_manifest_test.rb docs/superpowers/specs/2026-12-12-docs-manifest-design.md docs/superpowers/plans/2026-12-12-docs-manifest.md
git commit -m "Add docs/manifest.yml: a summary index of feature, data-quality and guide docs, enforced by a lint test"
```

### Task 2: Point agents at the manifest

**Files:**
- Modify: `AGENTS.md` ("Deeper docs" section, the `docs/features/` bullet)
- Modify: `docs/documentation.md` ("Feature Documentation" section)
- Modify: `.claude/agents/technical-writer.md` ("What exists, and what does not" list)

**Interfaces:**
- Consumes: `docs/manifest.yml` and `web-app/test/lint/docs_manifest_test.rb` from Task 1.

- [ ] **Step 1: AGENTS.md** — add a first bullet under "Deeper docs": `docs/manifest.yml` is the index of feature, data-quality and guide docs (summary + `domains`/`kind` tags per doc); read it first when you need to understand a part of the system. Replace the `docs/features/` bullet's hand-picked example list with "listed in `docs/manifest.yml`". Add one line: adding, renaming or substantially rewriting a doc means adding or updating its entry; `test/lint/docs_manifest_test.rb` fails on a missing or dead entry. Keep the `docs/data-quality/` and `docs/documentation.md` bullets as they are.

- [ ] **Step 2: `docs/documentation.md`** — in "Feature Documentation", one short paragraph: every new feature, data-quality or guide doc gets a `docs/manifest.yml` entry (the lint test enforces it), and a substantial rewrite updates its summary.

- [ ] **Step 3: technical-writer agent** — add a bullet to "What exists, and what does not": `docs/manifest.yml` indexes every doc in `docs/features/`, `docs/data-quality/`, `docs/guides/`; when you create, rename or substantially rewrite one, add or update its entry (sorted by path, tags from the file's closed lists).

- [ ] **Step 4: Verify** — `grep -n "manifest.yml" AGENTS.md docs/documentation.md .claude/agents/technical-writer.md` shows all three; `cd web-app && bin/rails test test/lint/docs_manifest_test.rb` still passes.

- [ ] **Step 5: Commit**

```bash
git add AGENTS.md docs/documentation.md .claude/agents/technical-writer.md
git commit -m "Point agents at docs/manifest.yml"
```
