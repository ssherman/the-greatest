# List audits: a combined award list counts one year's panel — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop the list auditor from setting `number_of_voters` on a list that gathers many years of an award to everyone who ever judged it, and from marking a per-year panel average as estimated.

**Architecture:** Text only. One new research bullet in the audit prompt (plus a scoping clause on an existing bullet), and one added passage each in the guidance for penalties 13 and 18. No Ruby code changes; tests assert the copy is present.

**Tech Stack:** ERB prompt (`config/mcp/books/prompts/list_audit.md.erb`), YAML (`config/penalties/guidance.yml`), Minitest.

**Spec:** `docs/superpowers/specs/2026-12-03-list-audit-award-panel-voter-count-design.md`

## Global Constraints

- Work in `/home/shane/dev/the-greatest/.claude/worktrees/award-panel-voter-count` (branch `worktree-award-panel-voter-count`); Rails commands from its `web-app/`. Never commit to `main`; do not push or open a PR without asking Shane.
- Do not change the existing confirmed/estimated wording for single-edition lists; only add the gathered-across-years rule and the one scoping clause in Task 1 Step 3.
- `guidance.yml` values are single-quoted YAML: every apostrophe inside is doubled (`edition''s`).
- Minitest 6: use `assert_includes` / `assert_operator`; no `assert_equal nil`.
- Before done: `bin/rails test` and `bundle exec standardrb` clean, with no new warning lines. No system/E2E test: no page changes.

## Review Focus

1. **A sentence elsewhere in the prompt still invites summing across editions.** Line 19 ("never go below the number of voters the source names"), line 32 ("When the source names every voter … confirmed count") and the rules paragraph ("raise a recorded count that is below the number of voters named") all predate the rule. The new bullet says every such rule applies to one edition, and line 32 gets an explicit clause; Task 1's test pins both.
2. **A single-edition yearly list** (list 635, "100 Notable Books of 2018") must be untouched: the rule is scoped to lists that gather *several* editions. Task 1's test pins "gathers several editions".
3. **Ballot-tallied lists and single polls** keep their full count. Task 1's test pins "None of this applies to a single poll or a list tallied from ballots".
4. **Partial rosters** (National Book Award: 29 named panels of ~77 years, plus "a panel of five" stated): the average uses only the editions whose panel the source gives, and a stated panel size is enough to confirm. Task 1's test pins "only those whose panel it gives".
5. **Jury shortlists, board decides** (every Pulitzer): count the deciding body's voting members. Task 1 and Task 2 tests pin "count that body's voting members".

---

### Task 1: The audit prompt counts one edition's panel

**Files:**
- Modify: `web-app/config/mcp/books/prompts/list_audit.md.erb` (new bullet after line 19, the "How many people picked the books on the list?" bullet; clause added to line 32)
- Modify: `docs/features/list-audits.md` (section "Research rules the prompt enforces", line 98)
- Test: `web-app/test/lib/services/agent_prompts_test.rb` (new test after "list audit prompt states the poetry rule", ~line 491)

**Interfaces:**
- Consumes: `AgentPrompts.for_list_audit(list: nil | list)` (existing), fixture `lists(:books_list)`.
- Produces: nothing other tasks use.

- [ ] **Step 1: Write the failing test**

```ruby
test "list audit prompt counts one edition's panel for a list gathered across years" do
  [AgentPrompts.for_list_audit, AgentPrompts.for_list_audit(list: lists(:books_list))].each do |prompt|
    rule = "**Awards and yearly lists gathered across years.**"
    [
      rule,
      "When our list gathers several editions of a recurring award or yearly list",
      "`number_of_voters` is the size of one edition's panel, never the number of different people who served across all the editions",
      "take the average across the editions the source covers (only those whose panel it gives",
      "rounded to the nearest whole number",
      "when a jury only shortlists and a separate body picks the winner (the Pulitzer Prize Board), count that body's voting members, not the jury",
      "Every rule in this prompt about the voters a source names applies to one edition",
      "The average is confirmed, so `voter_count_estimated` is false, when the source states the panel size or names each edition's panel",
      "panels that vary from year to year do not make it an estimate",
      "Set it true only when the source never says how many people chose",
      "None of this applies to a single poll or a list tallied from ballots",
      "not an estimate (for a list gathered across years, one edition's panel)"
    ].each { |phrase| assert_includes prompt, phrase }
    assert_operator prompt.index("How many people picked the books on the list?"), :<, prompt.index(rule)
    assert_operator prompt.index(rule), :<, prompt.index("**Burden of proof.**")
  end
end
```

- [ ] **Step 2: Run it and confirm it fails**

Run (from `web-app/`): `bin/rails test test/lib/services/agent_prompts_test.rb -n "/gathered across years/"`
Expected: FAIL, `Expected "…" to include "**Awards and yearly lists gathered across years.**"`.

- [ ] **Step 3: Add the rule to the prompt**

Insert this bullet as a new line directly after line 19 (the bullet starting "- How many people picked the books on the list?"), verbatim:

```text
- **Awards and yearly lists gathered across years.** When our list gathers several editions of a recurring award or yearly list (every Booker Prize winner, every year's Pulitzer Prize for Fiction), each winner was chosen by that edition's own panel. `number_of_voters` is the size of one edition's panel, never the number of different people who served across all the editions. When panel sizes vary, take the average across the editions the source covers (only those whose panel it gives, if it does not give every one), rounded to the nearest whole number, and show the working in `voter_details`. Count the people who choose the winner: when a jury only shortlists and a separate body picks the winner (the Pulitzer Prize Board), count that body's voting members, not the jury. Every rule in this prompt about the voters a source names applies to one edition: "names every voter" means one edition's whole panel, and a recorded count is raised only when it is below one edition's panel, never to the names across editions. The average is confirmed, so `voter_count_estimated` is false, when the source states the panel size or names each edition's panel; panels that vary from year to year do not make it an estimate. Set it true only when the source never says how many people chose (a newspaper's "editors"), and then estimate one edition's panel as described here. Keep every edition's roster in `voter_details`. None of this applies to a single poll or a list tallied from ballots, where every voter helped choose the whole list.
```

Then change the bullet that is currently line 32 from
`- When the source names every voter, the number of names is a confirmed count for \`number_of_voters\`, not an estimate.`
to
`- When the source names every voter, the number of names is a confirmed count for \`number_of_voters\`, not an estimate (for a list gathered across years, one edition's panel).`

- [ ] **Step 4: Run the prompt tests and confirm they pass**

Run: `bin/rails test test/lib/services/agent_prompts_test.rb`
Expected: all pass (the new test and the existing list-audit tests, which assert other phrases that must be untouched).

- [ ] **Step 5: Document the rule**

In `docs/features/list-audits.md`, at the end of "## Research rules the prompt enforces" (before "## Burden of proof"), add one paragraph: since 2026-12-03 a list that gathers several editions of an award or yearly list counts one edition's panel (the average across the editions the source gives, rounded), never everyone who served across them; the named-voters rules apply to one edition; the average is confirmed when the source states or names each edition's panel, estimated only when it never gives a number; when a jury shortlists and a board decides, the board's voting members count. Say why in one sentence (audits set Booker to 267, Pulitzer History to 168, International Booker to 55, PEN/E.O. Wilson to 46 and National Book Award Fiction to 2,000) and link the spec.

- [ ] **Step 6: Commit**

```bash
git add web-app/config/mcp/books/prompts/list_audit.md.erb web-app/test/lib/services/agent_prompts_test.rb docs/features/list-audits.md
git commit -m "List audits: a list gathered across years counts one edition's panel"
```
(End the message with the `Co-Authored-By` line from the session's attribution reminder.)

---

### Task 2: Guidance for 13 and 18 says the same, plus the launch step

**Files:**
- Modify: `web-app/config/penalties/guidance.yml` (`id: 13` at line 38, `id: 18` at line 53: append to each `guidance` value)
- Modify: `docs/features/list-audits.md` (the guidance-changes bullets, after the **8** bullet at line 139)
- Modify: `docs/launch-todo.md` (§4 step 12, new sub-step 4 after sub-step 3 "Single-voter location waiver", ~line 337)
- Test: `web-app/test/config/penalty_guidance_file_test.rb` (new test at the end)

**Interfaces:**
- Consumes: nothing from Task 1.
- Produces: nothing other tasks use.

- [ ] **Step 1: Write the failing test**

```ruby
test "13 and 18 count one edition's panel on a list gathered across years, and call it confirmed" do
  by_id = @entries.index_by { |entry| entry["id"] }

  assert_includes by_id[13]["guidance"], "the count is one edition's panel"
  assert_includes by_id[13]["guidance"], "never the different people who served across all of them"
  assert_includes by_id[13]["guidance"], "count that body's voting members"
  assert_includes by_id[18]["guidance"], "the average size of one edition's panel is confirmed, not estimated"
  assert_includes by_id[18]["guidance"], "set this only when the source never says how many people chose"
  [13, 18].each do |id|
    assert_includes by_id[id]["guidance"], "even though panels vary from year to year", "penalty #{id}"
  end
end
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bin/rails test test/config/penalty_guidance_file_test.rb`
Expected: the new test FAILS on "the count is one edition's panel"; the rest pass.

- [ ] **Step 3: Append the passages**

Append to the end of penalty 13's `guidance` (after "…below the number of voters the source names."), as YAML (apostrophes doubled):

```text
 For a list that gathers several editions of a recurring award or yearly list (every Booker Prize winner), the count is one edition''s panel: the average panel size across the editions, rounded, never the different people who served across all of them, and the voters the source names means one edition''s panel. It is confirmed when the source states the panel size or names each edition''s panel, even though panels vary from year to year. When a jury only shortlists and a separate body picks the winner, count that body''s voting members.
```

Append to the end of penalty 18's `guidance` (after "…Still set it when it is true."):

```text
 For a list that gathers several editions of an award or yearly list, the average size of one edition''s panel is confirmed, not estimated, when the source states the panel size or names each edition''s panel, even though panels vary from year to year: set this only when the source never says how many people chose.
```

- [ ] **Step 4: Run the guidance tests and the rake test**

Run: `bin/rails test test/config/penalty_guidance_file_test.rb test/lib/tasks/penalties_rake_test.rb`
Expected: all pass.

- [ ] **Step 5: Document and add the launch step**

`docs/features/list-audits.md`: after the **8** guidance-changes bullet, add a bullet for **13** and **18** (lists gathered across years), 2026-12-03: one edition's panel, averaged and rounded; confirmed when the source states or names each edition's panel; the board's voting members when a jury only shortlists; seven lists fixed by hand the same day, outside an audit (8, 16, 19, 24, 31, 545, 1063); link the spec.

`docs/launch-todo.md` §4 step 12: add sub-step 4 in the style of sub-steps 2 and 3, titled **Award lists count one year's panel**. After the branch deploys: run `bin/rails penalties:load_guidance OVERWRITE=1` (empty `mismatched` and `missing`) so the guidance for 13 and 18 carries the rule. Then Refresh Rankings, which the seven hand-fixed lists (8, 16, 19, 24, 31, 545, 1063) need even if this branch has not deployed yet. Nothing to re-audit. List 32 (Pulitzer Biography, 20 = jurors plus the latest Board) was left alone; counting the Board only it would be about 14 or 15. Design: the spec path.

- [ ] **Step 6: Commit**

```bash
git add web-app/config/penalties/guidance.yml web-app/test/config/penalty_guidance_file_test.rb docs/features/list-audits.md docs/launch-todo.md
git commit -m "Penalty guidance: 13 and 18 count one edition's panel for award lists"
```
(End the message with the `Co-Authored-By` line.)

---

### Task 3: Whole-suite verification

- [ ] **Step 1:** From `web-app/`: `bin/rails test` — expected 0 failures, 0 errors, and no warning lines beyond the two known upstream sources.
- [ ] **Step 2:** `bundle exec standardrb` — expected no offenses.
- [ ] **Step 3:** Read the rendered prompt once end to end (`bin/rails runner 'puts Services::AgentPrompts.for_list_audit'` with `RAILS_ENV=test`) and check no voter-count sentence still invites summing judges across editions (Review Focus 1).
