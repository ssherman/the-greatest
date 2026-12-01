# List audit prompt: ballot lists and poets — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Put Shane's two hand-pasted caveats (lists tallied from ballots, poets' catch-all books) into the list audit prompt, and fix the existing sentences that contradict them.

**Architecture:** Wording only. The prompt is the ERB template `web-app/config/mcp/books/prompts/list_audit.md.erb`, rendered by `Services::AgentPrompts.for_list_audit(list: nil | list)`. Tests assert phrases in the rendered prompt in both forms (queue and single list). The feature doc gets a matching sentence.

**Tech Stack:** Rails 8, ERB, Minitest.

**Spec:** `docs/superpowers/specs/2026-12-01-list-audit-ballots-and-poets-design.md`

## Global Constraints

- Only these files change: `web-app/config/mcp/books/prompts/list_audit.md.erb`, `web-app/test/lib/services/agent_prompts_test.rb`, `docs/features/list-audits.md`.
- Keep the prompt's voice: plain imperative sentences, bulleted rules, tool and field names in backticks.
- The template uses `trim_mode: "-"`. Add no ERB tags; the new text is static.
- Existing asserted phrases must still render verbatim, in particular `"Never link a row to a box set, omnibus, collection, translation or another edition"`, `"other than the established whole-work record above"`, `"Positions are never renumbered"`, `"set `items_need_revision` to true"`, `"Change a row only where the source contradicts it"`, `"Never add a row the source does not name"`.
- `search_admin_books` already searches titles, subtitles **and author names** (checked in `config/api/v1/admin_openapi.yaml`), so the poet rule names that tool.
- Run commands from `web-app/`. Lint is `bundle exec standardrb`, not rubocop.
- Every commit message ends with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **A truly wrong list hiding behind the ballot exemption.** The exemption must require that the source publishes individual ballots (or our own record says we tallied). A source with only a headline list never qualifies. Pin it: the test asserts the phrase `"the source publishes the individual ballots"`.
2. **The poet rule overriding a real standalone book.** "The Waste Land" or "Leaves of Grass" held as its own book must win over the catch-all. Pin it: the test asserts the own-book sentence renders **before** the catch-all sentence.
3. **The series rule's collection ban still unlinking catch-alls.** The ban's sentence must carry the poet exception inline, not only in a later section. Pin it: assert the phrase `"or a poet's catch-all record (see Poets)"`.
4. **The headline-order rule in "Record what the source states" still firing on ballot lists.** Pin it: assert `"except for a list tallied from ballots (see Rows)"` appears at least twice (that sentence and the positions sentence).
5. **The public "Who voted" sentence drifting.** It is shown publicly, so its exact copy is pinned in the test.

---

### Task 1: Ballot-tallied lists rule

**Files:**
- Modify: `web-app/config/mcp/books/prompts/list_audit.md.erb` (the "Record what the source states" bullet in the research section; the Rows section after the last series sub-bullet "In the note, quote the source entry…"; the "Positions are never renumbered" bullet)
- Test: `web-app/test/lib/services/agent_prompts_test.rb` (new test after `"list audit prompt states the series rule"`)

**Interfaces:**
- Consumes: none.
- Produces: a Rows bullet headed `**Lists tallied from ballots.**`, which Task 2's text refers to as "the ballot rules" only if needed (it doesn't need to).

- [ ] **Step 1: Write the failing test**

```ruby
test "list audit prompt states the ballot rule" do
  [AgentPrompts.for_list_audit, AgentPrompts.for_list_audit(list: lists(:books_list))].each do |prompt|
    [
      "**Lists tallied from ballots.**",
      "the source publishes the individual ballots",
      "Check each row against the ballots, not the headline list",
      "do not delete it because the headline list leaves it out",
      "Delete a row only when its book is on no ballot",
      "Never add a book from the ballots, and never change positions or order",
      "`number_of_voters` is the number of ballots",
      "The Greatest Books tallied this ranking from the individual ballots the source publishes, so its order is our count, not the source's.",
      "Differences from the headline list are not a reason to set `items_need_revision`"
    ].each { |phrase| assert_includes prompt, phrase }
    assert_operator prompt.scan("except for a list tallied from ballots (see Rows)").size, :>=, 2
  end
end
```

- [ ] **Step 2: Run it and see it fail**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb -n "/ballot rule/"`
Expected: FAIL, the first phrase missing.

- [ ] **Step 3: Edit the template**

Insert the spec's "Lists tallied from ballots" block (spec section "The rules") into Rows as a top-level bullet with sub-bullets, right after the series rules' last sub-bullet. Use the spec's text, adjusted only so every asserted phrase above renders verbatim. Then:
- In the "Record what the source states" bullet, the sentence beginning "If the books on our list don't match the source": insert `except for a list tallied from ballots (see Rows)` so it reads "…set `items_need_revision` to true, except for a list tallied from ballots (see Rows), and say what differs in the note." Keep `set `items_need_revision` to true` intact.
- In the "Positions are never renumbered" bullet: append `, except for a list tallied from ballots (see Rows)` to the clause "set each row's position to what the source states".

- [ ] **Step 4: Run the prompt tests**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb`
Expected: all pass (the new test and every existing phrase test).

- [ ] **Step 5: Commit**

```bash
git add web-app/config/mcp/books/prompts/list_audit.md.erb web-app/test/lib/services/agent_prompts_test.rb
git commit -m "List audit prompt: rule for lists tallied from ballots"
```

### Task 2: Poets' catch-all rule, and the docs

**Files:**
- Modify: `web-app/config/mcp/books/prompts/list_audit.md.erb` (the series sub-bullet "Never link a row to a box set…"; Rows, a new bullet after the ballot bullet from Task 1)
- Modify: `docs/features/list-audits.md` (the "The prompt's row rules" bullet, around line 89)
- Test: `web-app/test/lib/services/agent_prompts_test.rb` (new test after the ballot test)

**Interfaces:**
- Consumes: the Rows bullet `**Lists tallied from ballots.**` from Task 1 (the poet bullet goes after it).
- Produces: nothing later tasks use.

- [ ] **Step 1: Write the failing test**

```ruby
test "list audit prompt states the poetry rule" do
  [AgentPrompts.for_list_audit, AgentPrompts.for_list_audit(list: lists(:books_list))].each do |prompt|
    own_book = "A single poem or a named collection that the catalogue holds as its own book"
    catch_all = "Otherwise the poet's poems as a whole, a single poem, or a collected, complete or selected edition goes on the poet's catch-all record"
    [
      "**Poets.**",
      "find it with `search_admin_books` by the poet's name, not by the title",
      own_book, catch_all,
      "Never `request_book` a single poem",
      "the poet needs a catch-all record",
      "The catch-all record is not a box set, omnibus or collection under the series rules",
      "or a poet's catch-all record (see Poets)"
    ].each { |phrase| assert_includes prompt, phrase }
    assert_operator prompt.index(own_book), :<, prompt.index(catch_all)
  end
end
```

- [ ] **Step 2: Run it and see it fail**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb -n "/poetry rule/"`
Expected: FAIL, `**Poets.**` missing.

- [ ] **Step 3: Edit the template and the doc**

- Add the spec's "Poets" block to Rows as a top-level bullet with sub-bullets, after the ballot bullet. Use the title examples from the spec ("Poems of X", "The Poems of X", "Poems by X", "Collected Poems", "Complete Poems", "Selected Poems") and the standalone examples ("The Waste Land", "Howl", "Leaves of Grass", "Ariel"). The search sentence reads: "…so find it with `search_admin_books` by the poet's name, not by the title."
- In the series sub-bullet "Never link a row to a box set, omnibus, collection, translation or another edition, other than the established whole-work record above, of a book…": change the exception to "other than the established whole-work record above or a poet's catch-all record (see Poets), of a book…". Both existing asserted phrases must still render.
- `docs/features/list-audits.md`, the "The prompt's row rules" bullet: append two sentences. One for ballot lists: a list counts as tallied when our record says so or the source publishes individual ballots and our rows don't match its headline list; rows are checked against the ballots, never reordered or added to, and the agent records the method in `voter_details`. Added after an audit "corrected" a hand-tallied Spanish list back to its printed top 100. One for poets: entries naming a poet's poems, a single poem or a generic collected edition go on the poet's catch-all record unless the catalogue holds that poem or collection as its own book. Cite `docs/superpowers/specs/2026-12-01-list-audit-ballots-and-poets-design.md`.

- [ ] **Step 4: Run the full suite and lint**

Run: `bin/rails test` then `bundle exec standardrb`
Expected: 0 failures, 0 errors, no new warning lines; standardrb prints nothing.

- [ ] **Step 5: Render the prompt once and read the Rows section**

Run: `bin/rails runner 'puts Services::AgentPrompts.for_list_audit' | sed -n '/^Rows:/,/^Tools:/p'`
Expected: the series rules, then the ballot bullet, then the poets bullet, then "Search the catalogue…". No stray blank ERB lines, and the sentences read naturally.

- [ ] **Step 6: Commit**

```bash
git add web-app/config/mcp/books/prompts/list_audit.md.erb web-app/test/lib/services/agent_prompts_test.rb docs/features/list-audits.md
git commit -m "List audit prompt: poets' catch-all rule; document both rules"
```
