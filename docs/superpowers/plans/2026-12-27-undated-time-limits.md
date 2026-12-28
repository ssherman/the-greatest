# Undated Time Limits Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** List audits record an inferred `num_years_covered` when a source limits the whole list to modern, contemporary or recent books without giving dates.

**Architecture:** Wording only. Penalty 17's guidance holds the full rule. The shared research prompt gets an exception to its burden-of-proof rule and points to penalty 17. No ranking code changes.

**Tech Stack:** Rails 8, YAML guidance file, ERB prompt partials, Minitest.

**Spec:** `docs/superpowers/specs/2026-12-27-undated-time-limits-design.md`

## Global Constraints

- Modern or contemporary books, modern classics, living authors: 50 years. Recent or new books: 25.
- An older pick extends the span to `year_published` minus its first publication year, plus 1. The span never goes below 50 or 25.
- Dates or a period the source gives always win. A recorded span stays unless the source contradicts it.
- The full rule is stated once, in penalty 17's guidance. The prompt points to it and does not repeat the numbers.
- Run Rails commands from `web-app/`. Lint with `bundle exec standardrb`. Do not run brakeman.
- End commit messages with `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`. Do not push without Shane's word.

## Review Focus

Each line is pinned by an assertion in the task named.

- A list mixing classics with contemporary books must stay blank (Task 1).
- "Modern" in a publisher's name, about the voters, or in "modernist" is not a limit (Task 1).
- A pick that is an old book in a new translation counts from its first publication in any language, not the translation's date (Task 1).
- A span an earlier audit took from the source must not be replaced by 50 (Task 1).
- The burden-of-proof rule must not still forbid the inference in any of the three list prompts (Task 2).

---

### Task 1: Penalty 17's guidance

**Files:**
- Modify: `web-app/config/penalties/guidance.yml` (entry `id: 17`)
- Modify: `docs/features/list-audits.md` (end of the "Guidance changes" bullets)
- Test: `web-app/test/config/penalty_guidance_file_test.rb`

**Interfaces:**
- Produces: the rule Task 2's prompt text refers to as "penalty 17's guidance".

- [ ] **Step 1: Write the failing test**

```ruby
test "17 infers a span when the source limits the whole list to modern or recent books without dates" do
  guidance = @entries.find { |entry| entry["id"] == 17 }["guidance"]

  [
    "Dates or a period the source gives always win",
    "50 for modern or contemporary books, modern classics or living authors",
    "25 for recent or new books",
    "the list's `year_published` minus the year that book was first published in any language, plus 1",
    "Never go below the 50 or 25",
    "a mix (\"classic and modern\"",
    "the Modern Library", "fifty contemporary writers", "modernist novels",
    "not our translated title",
    "say in the note that the span was inferred",
    "Keep a span already recorded unless the source contradicts it",
    "Leave it null for an all-time list and for a list with a `covered_year`"
  ].each { |phrase| assert_includes guidance, phrase }
end
```

- [ ] **Step 2: Run it and see it fail**

Run: `bin/rails test test/config/penalty_guidance_file_test.rb`
Expected: 1 failure, on "Dates or a period the source gives always win".

- [ ] **Step 3: Replace the `guidance` value of entry 17** (leave `id` and `name` alone)

```yaml
  guidance: 'Set `num_years_covered` to the span of publication years that were eligible: 1 for a yearly award or "best of 2023", 10 for a decade, 25 for "the 21st century so far" (count to the list''s year), 100 for a century. Dates or a period the source gives always win. When the source limits the whole list to a period without giving dates, infer the span: 50 for modern or contemporary books, modern classics or living authors, and 25 for recent or new books. If the oldest book the source picked is older than that, use the span back to it instead: the list''s `year_published` minus the year that book was first published in any language, plus 1. Never go below the 50 or 25. Judge the source''s words in its own language, not our translated title. It is not a limit when the words describe a mix ("classic and modern", "from early tales to contemporary fiction"), belong to a name (the Modern Library), describe the voters ("fifty contemporary writers") or name a movement (modernist novels). Quote the words and say in the note that the span was inferred. Keep a span already recorded unless the source contradicts it. Leave it null for an all-time list and for a list with a `covered_year`; null means no time penalty.'
```

- [ ] **Step 4: Run the test file again.** Expected: all pass.

- [ ] **Step 5: Add a "Guidance changes" bullet for 17 to `docs/features/list-audits.md`**, dated 2026-12-27. It says: a whole-list limit with no dates now gets an inferred span (50 or 25, longer when a pick is older); why modern and contemporary share a number (11813's title says "Modern", and the source word can be read either way); and the spec's path.

- [ ] **Step 6: Commit** the three files: `Penalty 17: infer the span when a source limits a list to modern or recent books`

### Task 2: The shared list prompt

**Files:**
- Modify: `web-app/config/mcp/books/prompts/_list_research_rules.md.erb` (the "Burden of proof" bullet, and the bullet that starts "A null `number_of_voters` or `num_years_covered`")
- Modify: `docs/features/list-audits.md` ("Burden of proof" bullet), `docs/launch-todo.md` (section 4, step 12)
- Test: `web-app/test/lib/services/agent_prompts_test.rb`

**Interfaces:**
- Consumes: penalty 17's guidance from Task 1, by reference only.

- [ ] **Step 1: Write the failing test**, next to "the year override of num_years_covered reaches every list prompt"

```ruby
test "every list prompt lets an undated time limit fill num_years_covered under penalty 17" do
  [
    AgentPrompts.for_list_audit,
    AgentPrompts.for_list_audit(list: lists(:books_list)),
    AgentPrompts.for_unapproved_lists,
    AgentPrompts.for_new_lists(ranking_configuration: ranking_configurations(:books_global))
  ].each do |prompt|
    assert_includes prompt, "Four exceptions, besides a blank `year_published`"
    assert_includes prompt, "A blank `num_years_covered` may be filled with an inferred span, under penalty 17's guidance"
    assert_includes prompt, "is not an all-time list, even when the source gives no dates"
  end
end
```

- [ ] **Step 2: Run it and see it fail**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb`
Expected: 1 failure, on "Four exceptions".

- [ ] **Step 3: Edit the "Burden of proof" bullet.** Change "Three exceptions" to "Four exceptions". Directly before "`description` and `voter_details` follow their own rules", insert:

```text
A blank `num_years_covered` may be filled with an inferred span, under penalty 17's guidance, when the source limits the whole list to modern, contemporary or recent books, or to living authors, without giving dates; quote its words and say in the note that the span was inferred.
```

- [ ] **Step 4: Edit the null-fields bullet.** Directly after "Leave `num_years_covered` null for an all-time list (when set it must be above 0).", insert:

```text
A list limited to modern, contemporary or recent books, or to living authors, is not an all-time list, even when the source gives no dates: set it under penalty 17's guidance.
```

- [ ] **Step 5: Run the test file again.** Expected: all pass.

- [ ] **Step 6: Update the docs.** In `list-audits.md`, add the exception to the "Burden of proof" bullet in one sentence. In `launch-todo.md`, add a sub-step at the end of section 4, step 12, with the three steps under "After the merge" below, including the list table.

- [ ] **Step 7: Run the full checks**

Run: `bin/rails test && bundle exec standardrb`
Expected: 0 failures, 0 errors, no lint offences.

- [ ] **Step 8: Commit** the four files: `List prompts: an undated time limit may fill num_years_covered`

---

## After the merge (production, not a code task)

Merging deploys, and it needs Shane's word.

1. **Load the guidance.** In the production web container: `bin/rails penalties:load_guidance OVERWRITE=1`. Expect `overwritten: [17]`, and `mismatched` and `missing` empty. If another id is overwritten, its text had been edited in the admin: compare it with the file before going on.
2. **Correct three lists** through the admin MCP. For each: `start_list_audit`, open the source and confirm it limits the whole list, find the first publication year of the oldest pick, set `num_years_covered` with `update_admin_list`, then `finish_list_audit` with a note that quotes the source's words and penalty 17's guidance and says the span was inferred. Change nothing else.

   | List | Expected span | Expected weight |
   |---|---:|---:|
   | 11813 Vogue Ukraine | 50 | 29 to 18 |
   | 11817 Kirkus | 50 | 25 to 15 |
   | 552 Orange Prize | 50 | 20 to 10 |

3. **Refresh Rankings** on the main books ranking, then check the three weights with `get_admin_list`.
