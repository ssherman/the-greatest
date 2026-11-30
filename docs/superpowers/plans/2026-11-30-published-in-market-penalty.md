# Penalty 50 (published in one market) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Tell the list-audit agent to attach penalty 50 when a list's source states a publication or edition requirement in one country/language market, and stop penalties 15 and 6 from saying nothing applies.

**Architecture:** Text only. Penalty guidance lives in `config/penalties/guidance.yml` and is loaded into the `penalties.guidance` column by `bin/rails penalties:load_guidance OVERWRITE=1`. The agent's rules live in the ERB prompt `config/mcp/books/prompts/list_audit.md.erb`. No calculator, model or API change: 50 is an ordinary static penalty that already exists in production.

**Tech Stack:** Rails 8, Minitest, YAML, ERB.

**Spec:** `docs/superpowers/specs/2026-11-30-published-in-market-penalty-design.md`

## Global Constraints

- Run Rails commands from `web-app/`. Docs live in `docs/` at the repo root.
- The YAML `name` for id 50 must be exactly `List: only covers books published in 1 specific country/language market`. `load_guidance` refuses a name that differs from production.
- Penalty 50 is **not** `location_specific`, and it leaves the western-canon penalty (23) in force.
- Penalty 50 applies only when the source **states** the requirement. It does not apply to an implied market.
- Lint with `bundle exec standardrb`, not rubocop. No brakeman.

## Review Focus

- A list of one country's own literature ("best Australian novels") must still read as 15, not 50. The 15 and 50 guidance must each send the other case away.
- A list limited to books originally written in one language must still read as 6. A list requiring an edition in a language, with translations allowed, must read as 50.
- Charging 50 together with 15 or 6 for the same limit would double-charge. The 50 guidance must forbid that, and the prompt's existing "do not charge a limit twice" rule must still hold.
- The quoting style of the YAML: single-quoted strings with `''` for an apostrophe. A syntax error loads none of the guidance (`penalty_guidance_file_test.rb` parses the real file).

---

### Task 1: Guidance for 50, 15 and 6

**Files:**
- Modify: `web-app/config/penalties/guidance.yml` (entries id 6 and id 15; new entry id 50 after id 49)
- Test: `web-app/test/config/penalty_guidance_file_test.rb`

**Interfaces:**
- Produces: a YAML entry `{id: 50, name: <exact name above>, guidance: <text>}`.

- [ ] **Step 1: Write the failing test** in `penalty_guidance_file_test.rb`:

```ruby
test "penalty 50 covers a publication-market requirement, and 6 and 15 point to it" do
  by_id = @entries.index_by { |entry| entry["id"] }

  assert_equal "List: only covers books published in 1 specific country/language market", by_id[50]["name"]
  assert_includes by_id[15]["guidance"], "penalty 50"
  assert_includes by_id[6]["guidance"], "penalty 50"
  refute_includes by_id[15]["guidance"], "is not a limit by place"
  refute_includes by_id[6]["guidance"], "is not a language limit and does not take this"
end
```

- [ ] **Step 2: Run it to make sure it fails**

Run: `bin/rails test test/config/penalty_guidance_file_test.rb`
Expected: FAIL (`by_id[50]` is nil).

- [ ] **Step 3: Edit `guidance.yml`**

- **New id 50 guidance** must say, in the style of its neighbours: it applies when the source states that a book had to be published, or have an edition, in one country or one language market, and books from elsewhere qualified (translations allowed). Give the two examples: Aladin's poll of books published in Korean, and the New York Times' "English-language edition published in the United States". Say why it is a weaker guide: great books never translated or published there could not be chosen. Not for books from or about a place (15) or books originally written in one language (6), and never together with either for the same limit. Not for an unstated market (a "best of 2023" that tacitly covers one country's releases). It stacks with 8, because 8 is about who voted, and it does not exempt the list from 23.
- **15**: replace the last sentence ("A requirement about where a book was published or sold ... books from anywhere qualified.") with one that says such a requirement is not a limit by place and is penalty 50 instead.
- **6**: replace the last sentence ("A requirement that an edition exists in a language ... does not take this.") with one that says such a requirement is penalty 50 instead.

- [ ] **Step 4: Run the test**

Run: `bin/rails test test/config/penalty_guidance_file_test.rb test/lib/services/penalties/load_guidance_test.rb test/lib/tasks/penalties_rake_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/config/penalties/guidance.yml web-app/test/config/penalty_guidance_file_test.rb
git commit -m "Penalty guidance: 50 for a publication-market requirement; 6 and 15 point to it"
```

### Task 2: Audit prompt geography rule

**Files:**
- Modify: `web-app/config/mcp/books/prompts/list_audit.md.erb` (the line beginning "Geographic scope is the `location_specific` flag", about line 41)
- Test: `web-app/test/lib/services/agent_prompts_test.rb` (the list of expected phrases near line 386)

- [ ] **Step 1: Write the failing test.** Add `"A requirement that a book was published, or had an edition, in one country or language market is penalty 50, not the flag"` to the expected-phrases array next to `"Geographic scope is the \`location_specific\` flag"`.

- [ ] **Step 2: Run it to make sure it fails**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb`
Expected: FAIL on the new phrase.

- [ ] **Step 3: Append that exact sentence to the geography line**, followed by: "It leaves `percentage_western` in force."

- [ ] **Step 4: Run the test**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/config/mcp/books/prompts/list_audit.md.erb web-app/test/lib/services/agent_prompts_test.rb
git commit -m "List audit prompt: publication-market requirement is penalty 50"
```

### Task 3: Docs and full verification

**Files:**
- Modify: `docs/features/list-audits.md` (the "Guidance changes" list near line 125; the "Geography penalties" section near line 59)
- Modify: `docs/launch-todo.md` (section 4, step 12 "List audits", line 312)

- [ ] **Step 1: `list-audits.md`.** In "Guidance changes", add a bullet for **50**, dated 2026-11-30, and reword the **6** and **15** bullets to say these cases are now penalty 50. Give the reason: lists 431 and 794 were left uncharged for a real but small limit. Reusing `location_specific` was rejected because it costs 20 and exempts the list from 23. In "Geography penalties", add one sentence: a publication or edition requirement is penalty 50, not the flag.
- [ ] **Step 2: `launch-todo.md` step 12.** Add a sub-item: after this branch deploys, run `bin/rails penalties:load_guidance OVERWRITE=1`, set 50's value (5) and description in the admin if that is not done yet, and re-audit the lists flagged in the spec's "Re-auditing" section (ids listed there), then Refresh Rankings.
- [ ] **Step 3: Full suite and lint**

Run: `bin/rails test` and `bundle exec standardrb`
Expected: 0 failures, 0 errors, no new warning lines. standardrb clean.

- [ ] **Step 4: Commit**

```bash
git add docs/features/list-audits.md docs/launch-todo.md
git commit -m "Docs: penalty 50 and its post-deploy steps"
```
