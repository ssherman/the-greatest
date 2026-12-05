# Penalty 10 Covers Non-Book People Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Penalty 10's audit guidance charges lists chosen mostly by people who are not book people (celebrities, public figures, visual artists, general outlet staff, the public), 44 covers mixed panels, and 11 stops calling an outlet's staff experts.

**Architecture:** Text-only change to `web-app/config/penalties/guidance.yml`, which `bin/rails penalties:load_guidance OVERWRITE=1` copies into `penalties.guidance` in production; the list-audit agent reads it from there. No code, calculator, value or name changes. A file test pins the new rule's key phrases.

**Tech Stack:** YAML, Minitest (`test/config/penalty_guidance_file_test.rb`).

**Spec:** `docs/superpowers/specs/2026-12-04-penalty-10-book-people-design.md`

## Global Constraints

- Do not change any entry's `id` or `name` (load_guidance exits 1 when a name differs from production).
- Book people = critics, authors of books, literary scholars and teachers, librarians, booksellers, editors and publishers of books; for a one-subject list, experts in that subject.
- Not book people = the general public, celebrities and public figures (actors, musicians, athletes, politicians, business leaders), visual artists, an outlet's general staff outside its books coverage.
- Mostly not book people → 10; roughly half → 44; mostly book people → neither. 44 still covers the public voting on an expert shortlist.
- YAML strings are single-quoted; an apostrophe inside is doubled (`''`). A syntax error loads no guidance at all in production.

## Review Focus

- A newspaper's books desk (critics, books editors) must still read as book people; only staff outside books coverage are not. Pinned by the "books desk" assertion in Task 1.
- The public voting from an expert shortlist must still be 44, not 10. Pinned by the shortlist assertion in Task 1.
- 11 must still refuse professions (librarians, critics) as a demographic limit after "one publication's staff" moves out of its "experts" sentence. Pinned by the 11 assertions in Task 1.
- A file that no longer parses breaks production guidance loading. Covered by the existing "parses to a list of entries" test.

---

### Task 1: Guidance for 10, 44 and 11, its test, and the launch step

**Files:**
- Modify: `web-app/config/penalties/guidance.yml` (entries `id: 10` line 29–31, `id: 11` line 32–34, `id: 44` line 74–76)
- Test: `web-app/test/config/penalty_guidance_file_test.rb` (add one test)
- Modify: `docs/launch-todo.md` (add sub-step 5 under section 4, step 12 "List audits", after sub-step 4 "Award lists count one year's panel")

**Interfaces:**
- Consumes: nothing.
- Produces: guidance text that `penalties:load_guidance` loads unchanged.

- [ ] **Step 1: Write the failing test** in `penalty_guidance_file_test.rb`

```ruby
test "10 charges panels of people who are not book people, 44 the mixed ones, and 11 names no staff as experts" do
  by_id = @entries.index_by { |entry| entry["id"] }

  ten = by_id[10]["guidance"]
  ["celebrities", "public figures", "visual artists", "general staff outside its books coverage",
    "librarians", "booksellers", "books desk", "Mostly not book people", "roughly half"].each do |phrase|
    assert_includes ten, phrase
  end
  assert_includes ten, "use 44"

  forty_four = by_id[44]["guidance"]
  assert_includes forty_four, "book people"
  assert_includes forty_four, "the public voted from a shortlist"

  eleven = by_id[11]["guidance"]
  assert_includes eleven, "never takes this"
  refute_includes eleven, "one publication's staff) never takes this: experts choosing books"
end
```

- [ ] **Step 2: Run it to see it fail**

Run (from `web-app/`): `bin/rails test test/config/penalty_guidance_file_test.rb`
Expected: 1 failure, `Expected "The general public chose the books ..." to include "celebrities"`.

- [ ] **Step 3: Rewrite the three guidance entries**

- **10:** state who is not a book person and who is (the Global Constraints lists, verbatim in meaning), say a newspaper's books desk counts as book people while its other staff do not, give the majority rule (mostly not book people → this; roughly half → use 44; mostly book people → neither), and keep "reader polls, public votes, Goodreads-style voting" as examples of the public. Must contain each phrase the test asserts.
- **44:** a panel mixing book people with people who are not (as penalty 10 defines them), roughly half each, or the public voted from a shortlist that critics, editors or experts chose; if mostly not book people, use 10.
- **11:** keep everything, but the professions sentence must no longer call "one publication's staff" experts. Suggested: "A profession (librarians, critics, novelists, booksellers, academics, one publication''s staff) never takes this: whether the voters know books is penalty 10's question."

- [ ] **Step 4: Run the file test and the rake test**

Run: `bin/rails test test/config/penalty_guidance_file_test.rb test/lib/tasks/penalties_rake_test.rb`
Expected: 0 failures, 0 errors.

- [ ] **Step 5: Add launch-todo §4 step 12, sub-step 5**, in the style of sub-steps 2–4

"**Penalty 10 covers anyone who is not a book person.** After the branch that adds it deploys: run `bin/rails penalties:load_guidance OVERWRITE=1` (empty `mismatched` and `missing`), so audits charge 10 on lists chosen mostly by celebrities, public figures, visual artists or an outlet's general staff, and 44 on roughly half-and-half panels. Penalty 10 was attached by hand on 2026-12-04 to lists 143, 148, 150, 228, 288 and 342 (and 7 to 143); those need a Refresh Rankings whether or not this branch has deployed. Design: `docs/superpowers/specs/2026-12-04-penalty-10-book-people-design.md`."

- [ ] **Step 6: Lint and full suite**

Run: `bundle exec standardrb test/config/penalty_guidance_file_test.rb` then `bin/rails test`
Expected: no offenses; suite green with no new warning lines.

- [ ] **Step 7: Commit**

```bash
git add web-app/config/penalties/guidance.yml web-app/test/config/penalty_guidance_file_test.rb docs/launch-todo.md docs/superpowers/plans/2026-12-04-penalty-10-book-people.md
git commit -m "Penalty 10 guidance: anyone who is not a book person, not only the public"
```
