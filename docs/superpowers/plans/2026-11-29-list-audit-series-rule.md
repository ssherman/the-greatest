# List Audit Series Rule Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give the list-audit prompt one rule for series, so audits stop relinking curated rows to box sets, collections and translations.

**Architecture:** Prompt text only. A new "Series" block in the "Rows" section of `config/mcp/books/prompts/list_audit.md.erb`, pinned by the existing phrase test, and one bullet in the feature doc. No code, API or data change.

**Tech Stack:** ERB prompt template, Minitest.

**Spec:** `docs/superpowers/specs/2026-11-29-list-audit-series-rule-design.md`

## Global Constraints

- "Established" = a `rank` of 2,000 or better from `search_admin_books`.
- Applies to every series, no exceptions. The whole-work record is the combined book (*In Search of Lost Time* #225), never book 1's own record.
- The agent never merges records during an audit; it names a likely duplicate in the note.
- Run Rails commands from `web-app/`. Lint is `bundle exec standardrb`.

## Review Focus

1. A source naming an alternate title of the whole work ("Remembrance of Things Past"): the prompt must send the agent to the whole-work record, not the volume records search returns first. Pinned by the "also search the whole work's usual English title" phrase.
2. The old row rule ("Change a row only where the source contradicts it") must not be read as making a series entry a contradiction of a book-1 or whole-work row. Pinned by the "does not contradict" phrase.
3. A later volume named on its own (*Paradiso*) must stay on that volume. Pinned by the "later book" phrase.

---

### Task 1: The series rule in the audit prompt

**Files:**
- Modify: `web-app/config/mcp/books/prompts/list_audit.md.erb` (the "Rows:" section, after the "Change a row only where the source contradicts it" bullet)
- Modify: `docs/features/list-audits.md` (the "The prompt's row rules" bullet under "## List rows")
- Test: `web-app/test/lib/services/agent_prompts_test.rb`

**Interfaces:**
- Consumes: `AgentPrompts.for_list_audit` (existing; renders the template with or without `list:`).
- Produces: nothing other tasks use.

- [ ] **Step 1: Write the failing test** in `agent_prompts_test.rb`, next to `"list audit prompt states the server's rules"`:

```ruby
test "list audit prompt states the series rule" do
  [AgentPrompts.for_list_audit, AgentPrompts.for_list_audit(list: lists(:books_list))].each do |prompt|
    [
      "a `rank` of 2,000 or better",
      "goes on the series' established whole-work record when one exists",
      "Swann's Way → In Search of Lost Time",
      "When none exists, it goes on the first book",
      "A source entry that names a later book in a series goes on that book",
      "also search the whole work's usual English title",
      "do not merge during an audit",
      "Never link a row to a box set, omnibus, collection, translation or another edition",
      "A source entry that names a series is one row",
      "does not contradict a row these rules already point to",
      "say which of these rules you applied"
    ].each { |phrase| assert_includes prompt, phrase }
  end
end
```

(`lists(:books_list)` is the fixture the neighbouring single-list tests use.)

- [ ] **Step 2: Run it to verify it fails**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb -n "/series rule/"`
Expected: FAIL on the first phrase.

- [ ] **Step 3: Add the block to the template.** Insert this text verbatim as a new bullet after the "Change a row only where the source contradicts it…" bullet in "Rows:":

```markdown
- **Series and multi-volume works.** A source entry can name a whole series ("the Harry Potter series", "In Search of Lost Time"), only its first book ("Swann's Way", "Dante's Inferno"), an alternate title of the whole work ("Remembrance of Things Past"), or a later book ("Paradiso"). A whole-work record is established when `search_admin_books` gives it a `rank` of 2,000 or better; a box set, omnibus or collection that is unranked or ranked below that is not. The rules below apply to every series, with no exceptions:
  - A source entry that names a whole series, or only its first book, goes on the series' established whole-work record when one exists (Inferno → The Divine Comedy, The Fellowship of the Ring → The Lord of the Rings, Swann's Way → In Search of Lost Time, The Golden Compass → His Dark Materials). When none exists, it goes on the first book (the Harry Potter series → Harry Potter and the Philosopher's Stone).
  - A source entry that names a later book in a series goes on that book (Paradiso, Harry Potter and the Prisoner of Azkaban).
  - Searching the source's wording often misses the whole-work record, so also search the whole work's usual English title, and check a candidate's `alternate_titles` with `get_admin_book`. If two records hold the same whole work, use the established one and name the other in the note as a likely duplicate; do not merge during an audit.
  - Never link a row to a box set, omnibus, collection, translation or another edition of a book the catalogue holds under its usual title.
  - A source entry that names a series is one row. Remove the rows for the series' other books that the source does not name on their own.
  - A source that names a series or its first book does not contradict a row these rules already point to: leave that row as it is.
  - In the note, quote the source entry and say which of these rules you applied.
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb`
Expected: all pass, including the existing `"list audit prompt states the server's rules"`.

- [ ] **Step 5: Update the feature doc.** In `docs/features/list-audits.md`, extend "The prompt's row rules" bullet with one sentence: a series named as one entry (or by its first book) is one row on the established whole-work record (rank 2,000 or better) or else book 1; a later book named alone stays on that book; never a box set, omnibus, collection or translation; see `docs/superpowers/specs/2026-11-29-list-audit-series-rule-design.md`.

- [ ] **Step 6: Full verification**

Run: `bin/rails test` then `bundle exec standardrb`
Expected: 0 failures, 0 errors, no new warning lines; standardrb clean.

- [ ] **Step 7: Commit**

```bash
git add web-app/config/mcp/books/prompts/list_audit.md.erb web-app/test/lib/services/agent_prompts_test.rb docs/features/list-audits.md
git commit -m "feat(list-audits): one rule for series in the audit prompt"
```

(End the message with the session's Co-Authored-By line.)

### After merge (not part of this plan; needs Shane's OK)

Repair lists 173, 481 and 578 through the admin MCP under the new rule.
