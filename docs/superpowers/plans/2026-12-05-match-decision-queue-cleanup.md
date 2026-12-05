# Match Decision Queue Cleanup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The books Match Decisions queue holds only what a person needs to check: unsure Wikidata/VIAF links and real failures, not "no match" results, stale decisions or OpenAI rate limits.

**Architecture:** The OpenAI strategy translates a 429 into our own `Services::Ai::RateLimited`, which `BaseTask` marks on its `Result`. The Wikidata and VIAF resolvers raise it instead of recording a fallback, stop flagging unmatched decisions, and call a new `Services::MatchDecisions::Supersede` after recording. The runners and step adapters turn the AI rate limit into a workflow wait. A one-time service plus rake task clears the old rows and re-runs failed authors.

**Tech Stack:** Rails 8, Minitest 6 + Mocha + fixtures, Postgres, the workflow engine in `app/lib/workflows/`.

**Spec:** `docs/superpowers/specs/2026-12-05-match-decision-queue-cleanup-design.md`

## Global Constraints

- Work in `/home/shane/dev/the-greatest/.claude/worktrees/match-decision-queue-cleanup`; run Rails commands from its `web-app/`.
- Services live in `app/lib/services/`, return `Result = Struct.new(:success?, :data, :errors, keyword_init: true)`.
- Scope: only the finders `Services::Books::Authors::ResolveWikidata` and `Services::Books::Authors::ResolveViaf`. The book and author finders, music and games are untouched.
- Clearing a decision means `needs_review: false` (plus `updated_at`). Never set `reviewed_at`, `reviewed_by`, `reviewed_via`, `review_note` or `verdict`.
- A **matched** decision is never unflagged by any code in this plan. Only review takes one out.
- No migrations, no model changes.
- Before each commit: the task's tests pass. Before the last commit: `bin/rails test` green with no new warning lines, and `bundle exec standardrb` clean. Minitest 6: `assert_nil`, never `assert_equal nil`.
- Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Never push.

## Review Focus

1. **Running the one-time command twice, or while its runs are still going,** plans no second run for any author, and the second apply reports 0 re-runs. (Task 5)
2. **A pending matched-but-unsure decision** stays pending through the resolver's supersede and through the command, even when a newer `certain` decision exists for the same author. (Tasks 2, 5)
3. **A reviewed decision** (`reviewed_at` set) is never changed, by supersede or by the command, even when it is unmatched or a fallback. (Tasks 2, 5)
4. **A pending fallback whose author was deleted, or is a placeholder** (`exclude_from_rankings`), does not crash the command and plans no run. (Task 5)
5. **An OpenAI rate limit during a Wikidata run** leaves no `MatchDecision` and no ledger row, and an identifier `RestoreIdentifier` put back this run is taken back off, as for a Wikimedia rate limit. (Task 4)

---

### Task 1: The AI rate-limit signal

**Files:**
- Create: `web-app/app/lib/services/ai/rate_limited.rb`
- Modify: `web-app/app/lib/services/ai/providers/openai_strategy.rb` (`make_api_call`)
- Modify: `web-app/app/lib/services/ai/result.rb`
- Modify: `web-app/app/lib/services/ai/tasks/base_task.rb` (the `rescue => e` in `call`)
- Test: `web-app/test/lib/services/ai/providers/openai_strategy_test.rb`, `web-app/test/lib/services/ai/tasks/base_task_test.rb`, `web-app/test/lib/services/ai/result_test.rb`

**Interfaces:**
- Produces: `Services::Ai::RateLimited < StandardError` (message only; no `retry_after`). `Services::Ai::Result.new(success:, data: nil, error: nil, ai_chat: nil, rate_limited: false)` and `Result#rate_limited? -> Boolean`. Every AI task's failed result carries `rate_limited? == true` when the provider was rate limited.

- [ ] **Step 1: Write the failing tests**

```ruby
# openai_strategy_test.rb
test "an OpenAI rate limit is raised as Services::Ai::RateLimited with the same message" do
  error = OpenAI::Errors::RateLimitError.new(url: URI("https://api.openai.com/v1/responses"), status: 429,
    headers: {}, body: nil, request: nil, response: nil)
  @mock_responses.stubs(:create).raises(error)

  raised = assert_raises(Services::Ai::RateLimited) do
    @strategy.send_message!(ai_chat: @ai_chat, content: @content, response_format: @response_format, schema: nil)
  end
  assert_equal error.message, raised.message
end

# base_task_test.rb (reuse the mock_chat setup of "a provider failure after the chat is created ...")
test "a rate-limited provider returns a failed result marked rate_limited" do
  # ...same mock_chat stubs...
  @mock_strategy.stubs(:send_message!).raises(Services::Ai::RateLimited, "status=429")
  result = @task.call
  assert_equal [false, true, "status=429"], [result.success?, result.rate_limited?, result.error]
end

test "any other provider failure is not marked rate_limited" do
  # ...same mock_chat stubs...
  @mock_strategy.stubs(:send_message!).raises(StandardError, "provider down")
  assert_equal false, @task.call.rate_limited?
end

# result_test.rb
test "rate_limited defaults to false and is part of equality" do
  assert_equal false, Services::Ai::Result.new(success: false, error: "x").rate_limited?
  assert_not_equal Services::Ai::Result.new(success: false, error: "x"),
    Services::Ai::Result.new(success: false, error: "x", rate_limited: true)
end
```

- [ ] **Step 2: Run them and see them fail**

Run: `bin/rails test test/lib/services/ai/providers/openai_strategy_test.rb test/lib/services/ai/tasks/base_task_test.rb test/lib/services/ai/result_test.rb`
Expected: FAIL (`uninitialized constant Services::Ai::RateLimited`, unknown keyword `rate_limited`).

- [ ] **Step 3: Implement**

`OpenaiStrategy#make_api_call` rescues `::OpenAI::Errors::RateLimitError => e` and raises `Services::Ai::RateLimited, e.message`. It is the only call site of the OpenAI client, so nothing else sees the gem's class. `Result` gains the `rate_limited:` keyword (default `false`), `rate_limited?`, and includes it in `==` and `to_s`. `BaseTask#call`'s rescue passes `rate_limited: e.is_a?(Services::Ai::RateLimited)`.

- [ ] **Step 4: Run the three files again**

Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/app/lib/services/ai web-app/test/lib/services/ai
git commit -m "AI tasks mark a provider rate limit on their failed result"
```

---

### Task 2: `Services::MatchDecisions::Supersede`

**Files:**
- Create: `web-app/app/lib/services/match_decisions/supersede.rb`
- Test: `web-app/test/lib/services/match_decisions/supersede_test.rb`

**Interfaces:**
- Produces:
  - `Supersede.call(decision:) -> Result` with `data: {superseded: Integer}`. Sets `needs_review: false, updated_at: now` on every `MatchDecision` with the same `finder`, `subject_type` and `subject_id` as `decision`, a lower `id`, `outcome: :unmatched`, and in the `needing_review` scope. Returns `superseded: 0` without querying when `decision.subject_id` is nil.
  - `Supersede.stale(finders) -> ActiveRecord::Relation<MatchDecision>`: `needing_review`, `outcome: :unmatched`, `finder: finders`, subject present, and a newer decision (higher `id`) exists with the same finder, subject type and subject id. This is the same rule as `call`, read in bulk; Task 5 uses it.

- [ ] **Step 1: Write the failing tests**

Build rows with a helper `decide(author, finder: WIKIDATA, outcome: :unmatched, decided_by: :ai, confidence: :low, needs_review: true, reviewed_at: nil)` calling `MatchDecision.create!(..., subject: author, verify: false, query: {}, candidates: [])`. Use `books_authors(:tolstoy)` and `books_authors(:king)`.

```ruby
test "a new decision unflags the author's older pending unmatched decisions of the same finder" do
  old_ai = decide(@tolstoy)
  old_fallback = decide(@tolstoy, decided_by: :fallback)
  newest = decide(@tolstoy, outcome: :matched, confidence: :certain, decided_by: :identifier, needs_review: false)

  assert_equal 2, Supersede.call(decision: newest).data[:superseded]
  assert_equal [false, false], [old_ai.reload.needs_review, old_fallback.reload.needs_review]
  assert_nil old_ai.reviewed_at
end

test "never touches a matched decision, a reviewed one, another finder's, or another author's" do
  matched = decide(@tolstoy, outcome: :matched, confidence: :medium)
  reviewed = decide(@tolstoy, reviewed_at: 1.day.ago)
  viaf = decide(@tolstoy, finder: VIAF)
  other_author = decide(@king)
  newest = decide(@tolstoy, outcome: :matched, confidence: :certain, decided_by: :identifier, needs_review: false)

  Supersede.call(decision: newest)

  assert_equal [true, true, true, true], [matched, reviewed, viaf, other_author].map { |d| d.reload.needs_review }
end

test "superseding from an older decision leaves the newer ones alone" do
  first = decide(@tolstoy)
  second = decide(@tolstoy)
  Supersede.call(decision: first)
  assert second.reload.needs_review
end

test "a decision with no subject supersedes nothing" do
  assert_equal 0, Supersede.call(decision: MatchDecision.new(finder: WIKIDATA)).data[:superseded]
end

test "stale lists exactly the pending unmatched decisions a newer one of the same finder and author replaced" do
  stale = decide(@tolstoy, decided_by: :fallback)
  matched_old = decide(@tolstoy, outcome: :matched, confidence: :medium)
  latest = decide(@tolstoy, decided_by: :fallback)

  assert_equal [stale.id], Supersede.stale([WIKIDATA, VIAF]).pluck(:id)
end
```

(`WIKIDATA` and `VIAF` are the two finder class names as strings, defined at the top of the test class.)

- [ ] **Step 2: Run and see it fail**

Run: `bin/rails test test/lib/services/match_decisions/supersede_test.rb`
Expected: FAIL (`uninitialized constant Services::MatchDecisions::Supersede`).

- [ ] **Step 3: Implement `Supersede` in `app/lib/services/match_decisions/supersede.rb`**

`call` uses one `update_all`. `stale` uses a correlated `EXISTS` on `match_decisions` (alias `newer`) matching `finder`, `subject_type`, `subject_id` with `newer.id > match_decisions.id`. The `(subject_type, subject_id)` index serves it. The class header says why matched decisions are excluded (spec, "Supersede").

- [ ] **Step 4: Run again**

Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/app/lib/services/match_decisions/supersede.rb web-app/test/lib/services/match_decisions/supersede_test.rb
git commit -m "A newer link decision takes the author's older unmatched ones out of the queue"
```

---

### Task 3: The resolvers' flag rule, supersede, and AI rate limit

**Files:**
- Modify: `web-app/app/lib/services/books/authors/resolve_wikidata.rb` (`ask_ai`, `record`)
- Modify: `web-app/app/lib/services/books/authors/resolve_viaf.rb` (`select_with_ai`, `record`)
- Modify: `docs/features/books-author-enrichment.md` (the `needs_review` paragraph near line 153 and the VIAF paragraph near line 318), `docs/features/import-finder.md` (the Audit UI paragraph about linking services' decisions, near line 185)
- Test: `web-app/test/lib/services/books/authors/resolve_wikidata_test.rb`, `web-app/test/lib/services/books/authors/resolve_viaf_test.rb`

**Interfaces:**
- Consumes: `Services::Ai::Result#rate_limited?` and `Services::Ai::RateLimited` (Task 1); `Services::MatchDecisions::Supersede.call(decision:)` (Task 2).
- Produces: both resolvers raise `Services::Ai::RateLimited` (recording nothing) when the AI result is rate limited. `needs_review` on their decisions is `decided_by == :fallback || (outcome matched && confidence in [:medium, :low])`.

- [ ] **Step 1: Write the failing tests (each file gets the same four)**

`client` is the one each file's existing AI tests build: in the Wikidata file the client of "a same-name person with no shared title goes to the AI"; in the VIAF file the client of "an AI choice of none is unmatched, and a medium one needs review".

```ruby
test "an unsure AI answer of no match is not flagged for review" do
  ai_selects(0, confidence: "low")
  decision = resolve(client).data[:decision]
  assert_equal ["unmatched", "low", false], [decision.outcome, decision.confidence, decision.needs_review]
end

test "a rate-limited AI call raises and records nothing" do
  task = mock("task")
  task.stubs(:call).returns(Services::Ai::Result.new(success: false, error: "status=429", rate_limited: true))
  Services::Ai::Tasks::Matching::SelectExternalRecordTask.stubs(:new).returns(task)
  assert_no_difference -> { ::MatchDecision.count } do
    assert_raises(Services::Ai::RateLimited) { resolve(client) }
  end
end

test "a new decision unflags the author's older pending fallback" do
  old = ::MatchDecision.create!(finder: ResolveWikidata.name, subject: @author, outcome: :unmatched, confidence: :low,
    decided_by: :fallback, needs_review: true, verify: false, query: {}, candidates: [])
  ai_selects(1)
  resolve(client)
  assert_equal false, old.reload.needs_review
end

test "a new decision leaves the author's older pending matched decision in the queue" do
  # as above, with outcome: :matched, confidence: :medium, decided_by: :ai
  assert old.reload.needs_review
end
```

Keep the existing "an AI failure records a fallback decision for review" (Wikidata) and "a failed AI call records a failed run for review" (VIAF) tests as they are: a non-rate-limit failure still records a flagged fallback.

- [ ] **Step 2: Run and see the new ones fail**

Run: `bin/rails test test/lib/services/books/authors/resolve_wikidata_test.rb test/lib/services/books/authors/resolve_viaf_test.rb`
Expected: the 8 new tests FAIL (flagged unmatched, fallback recorded instead of a raise, old fallback still flagged).

- [ ] **Step 3: Implement**

In each resolver's AI method, `raise ::Services::Ai::RateLimited, result.error if result.rate_limited?` before `ai_failed`. Let it through the method's catch-all `rescue => e` (Wikidata: add it to the existing `rescue ::Wikimedia::Exceptions::RateLimited` re-raise clause; VIAF: add a re-raise clause above `rescue => e`). In each `record`, change `needs_review:` to the rule above. After `MatchDecision.create!`, call `::Services::MatchDecisions::Supersede.call(decision: decision)`. Update the two docs' rules in the same words as the Interfaces line, including that an unsure "no match" is not flagged (Shane, 2026-12-05) and that a matched decision is never superseded.

- [ ] **Step 4: Run both files, then the dependents**

Run: `bin/rails test test/lib/services/books/authors/ test/lib/workflows/books/ test/lib/services/agent_prompts_test.rb test/controllers/api/v1/admin/books/match_decisions_controller_test.rb`
Expected: PASS. A pre-existing test that asserted an unmatched AI decision is flagged is now wrong. Change its expectation to `false`, not the code.

- [ ] **Step 5: Commit**

```bash
git add web-app/app/lib/services/books/authors/resolve_wikidata.rb web-app/app/lib/services/books/authors/resolve_viaf.rb web-app/test docs/features
git commit -m "Wikidata and VIAF stop flagging no-match decisions; a rate-limited AI call raises"
```

---

### Task 4: Runners and step adapters wait on an AI rate limit

**Files:**
- Modify: `web-app/app/lib/services/books/authors/enrich_from_wikidata.rb` (its `rescue ::Wikimedia::Exceptions::RateLimited` clause)
- Modify: `web-app/app/lib/services/books/authors/enrich_from_viaf.rb` (its `rescue ::Viaf::Exceptions::RateLimited` clause)
- Modify: `web-app/app/lib/workflows/books/steps/wikidata.rb`, `web-app/app/lib/workflows/books/steps/viaf.rb`
- Test: `web-app/test/lib/services/books/authors/enrich_from_wikidata_test.rb`, `web-app/test/lib/services/books/authors/enrich_from_viaf_test.rb`, `web-app/test/lib/workflows/books/steps/wikidata_test.rb`, `web-app/test/lib/workflows/books/steps/viaf_test.rb`

**Interfaces:**
- Consumes: `Services::Ai::RateLimited` raised by `ResolveWikidata.call` / `ResolveViaf.call` (Task 3).
- Produces: `Steps::Wikidata::AI_RATE_LIMIT_WAIT = 60` and `Steps::Viaf::AI_RATE_LIMIT_WAIT = 60` (seconds). On `Services::Ai::RateLimited` each adapter returns `Workflows::Outcome.wait(Time.current + AI_RATE_LIMIT_WAIT + rand(RESCHEDULE_JITTER))`. The VIAF adapter also passes `result: {"in_line" => in_line}` and `release: false`.

- [ ] **Step 1: Write the failing tests**

```ruby
# enrich_from_wikidata_test.rb
test "an AI rate limit propagates and writes no row" do
  ResolveWikidata.stubs(:call).raises(::Services::Ai::RateLimited, "status=429")
  assert_no_difference -> { @author.enrichments.count } do
    assert_raises(::Services::Ai::RateLimited) { enrich }
  end
end

test "an AI rate limit before the decision takes a restored id back off" do
  # set up a re-migrated author as in the existing
  # "a rate limit before the decision takes a restored id back off ..." test,
  # with ResolveWikidata.stubs(:call).raises(::Services::Ai::RateLimited, "status=429")
  assert_not @author.identifiers.where(identifier_type: :books_author_wikidata_qid).exists?
end

# enrich_from_viaf_test.rb: the same two, with ResolveViaf and :books_author_viaf.

# steps/wikidata_test.rb
test "an AI rate limit waits a minute plus jitter without releasing" do
  ::Services::Books::Authors::EnrichFromWikidata.stubs(:call).raises(::Services::Ai::RateLimited, "status=429")
  adapter = Wikidata.new(refresh_from: :options)
  adapter.stubs(:rand).returns(7)
  result = call(adapter, author_run)
  assert_equal [:wait, 67.seconds.from_now, false], [result.kind, result.run_after, result.release]
end

# steps/viaf_test.rb
test "an AI rate limit waits a minute plus jitter and keeps the step's place in the line" do
  ::Services::Books::Authors::EnrichFromViaf.stubs(:call).raises(::Services::Ai::RateLimited, "status=429")
  result = call(in_line: true)
  assert_equal [:wait, 67.seconds.from_now, false, {"in_line" => true}],
    [result.kind, result.run_after, result.release, result.result]
end
```

- [ ] **Step 2: Run and see them fail**

Run: `bin/rails test test/lib/services/books/authors/enrich_from_wikidata_test.rb test/lib/services/books/authors/enrich_from_viaf_test.rb test/lib/workflows/books/steps/wikidata_test.rb test/lib/workflows/books/steps/viaf_test.rb`
Expected: the new tests FAIL (the runners' catch-all writes a failed row; the adapters do not rescue).

- [ ] **Step 3: Implement**

Add `::Services::Ai::RateLimited` to each runner's existing rate-limit rescue clause, so it shares that clause's body (`EnrichFromWikidata`: failed row only if `@decision`, else `take_back_restore`; `EnrichFromViaf`: `take_back_restore`; both re-raise). Extend each clause's comment by one line. Add a separate `rescue ::Services::Ai::RateLimited` to each adapter. The VIAF one must not enter the line logic (`take_turn`).

- [ ] **Step 4: Run the four files again**

Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add web-app/app/lib/services/books/authors/enrich_from_*.rb web-app/app/lib/workflows/books/steps web-app/test
git commit -m "An OpenAI rate limit makes the author's Wikidata or VIAF step wait, not fail"
```

---

### Task 5: The one-time clear command, prompt and launch step

**Files:**
- Create: `web-app/app/lib/services/books/authors/clear_decision_queue.rb`
- Modify: `web-app/lib/tasks/books/authors.rake` (new task `clear_decision_queue`)
- Modify: `web-app/config/mcp/books/prompts/match_decisions.md.erb` (the "Wikidata link or VIAF link, unmatched" bullet)
- Modify: `docs/launch-todo.md` (a new last step in section 4), `docs/features/books-author-enrichment.md` (one paragraph naming the command)
- Test: `web-app/test/lib/services/books/authors/clear_decision_queue_test.rb`, `web-app/test/lib/tasks/books_authors_rake_test.rb`, `web-app/test/lib/services/agent_prompts_test.rb`

**Interfaces:**
- Consumes: `Services::MatchDecisions::Supersede.stale(finders)` (Task 2); `Workflows::Books::AuthorEnrichment.start(author, initiated_by:, options:, start_after:)`; `Services::Books::Authors::Backfill::SPACING` (2).
- Produces: `Services::Books::Authors::ClearDecisionQueue.call(apply: false) -> Result` with `data: {no_match: Integer, superseded: Integer, rerun_wikidata: Integer, rerun_viaf: Integer, already_running: Integer}`. Counts are the same in a dry run and an apply. `FINDERS = [ResolveWikidata.name, ResolveViaf.name]`, `INITIATED_BY = "decision_queue_clear"`.

Selection:
- `no_match`: `needing_review`, `FINDERS`, `outcome: :unmatched`, `decided_by` not `fallback`.
- `superseded`: `Supersede.stale(FINDERS).where(decided_by: :fallback)`. The non-fallback stale rows are already in `no_match`, so nothing is counted twice.
- Re-run authors: the subject of each pending `fallback` decision of `FINDERS` that is its author's **latest** decision of that finder. Only existing `Books::Author` rows with `exclude_from_rankings: false`. Authors with a running `AuthorEnrichment` run (`WorkflowRun.running`, as `Backfill#active_run_author_ids`) are left out and counted in `already_running`. An author in the Wikidata set is not also in the VIAF set.
- Apply: unflag `no_match` and `superseded` (one `update_all` each: `needs_review: false, updated_at: now`). Start re-runs in author id order. Start Wikidata re-runs with `options: {refresh: true, allow_research: false, skip_ai_if_ran: true}`, `start_after: (index * SPACING).seconds.from_now`. Start VIAF re-runs with `options: {refresh: true, allow_research: false, skip_ai_if_ran: true, start_at: "viaf"}`, unspaced (the VIAF line paces itself, as in `Backfill`).

- [ ] **Step 1: Write the failing service tests**

Set up with `stub_workflow_dispatch` and a `decide(...)` helper like Task 2's.

```ruby
test "a dry run counts and changes nothing" do
  decide(@tolstoy) # unmatched AI
  decide(@king, decided_by: :fallback)
  data = ClearDecisionQueue.call.data
  assert_equal [1, 0, 1, 0, 0], data.values_at(:no_match, :superseded, :rerun_wikidata, :rerun_viaf, :already_running)
  assert_equal 2, MatchDecision.needing_review.where(finder: ClearDecisionQueue::FINDERS).count
  assert_equal 0, WorkflowRun.where(initiated_by: "decision_queue_clear").count
end

test "apply unflags no-match and superseded fallbacks, never matched or reviewed ones" do
  no_match = decide(@tolstoy)
  old_fallback = decide(@tolstoy, decided_by: :fallback)
  matched = decide(@tolstoy, outcome: :matched, confidence: :medium) # latest
  reviewed = decide(@king, reviewed_at: 1.day.ago)
  ClearDecisionQueue.call(apply: true)
  assert_equal [false, false, true, true], [no_match, old_fallback, matched, reviewed].map { |d| d.reload.needs_review }
  assert_nil no_match.reviewed_at
end

test "apply re-runs an author whose latest Wikidata decision is a fallback, from the Wikidata step, spaced" do
  decide(@tolstoy, decided_by: :fallback)
  decide(@king, decided_by: :fallback)
  ClearDecisionQueue.call(apply: true)
  runs = WorkflowRun.where(initiated_by: "decision_queue_clear").order(:id).to_a
  assert_equal [@tolstoy.id, @king.id].sort, runs.map(&:enrichable_id)
  assert_equal({"refresh" => true, "allow_research" => false, "skip_ai_if_ran" => true}, runs.first.options)
  gap = runs.second.step(:wikidata).run_after - runs.first.step(:wikidata).run_after
  assert_in_delta Backfill::SPACING, gap, 1
end

test "a VIAF fallback re-runs from the VIAF step; an author in both sets runs once, from Wikidata" do
  decide(@tolstoy, finder: VIAF, decided_by: :fallback)
  decide(@king, decided_by: :fallback)
  decide(@king, finder: VIAF, decided_by: :fallback)
  data = ClearDecisionQueue.call(apply: true).data
  assert_equal [1, 1], data.values_at(:rerun_wikidata, :rerun_viaf)
  assert_equal "viaf", WorkflowRun.find_by(enrichable: @tolstoy).options["start_at"]
end

test "a fallback followed by a newer decision is not re-run" do
  decide(@tolstoy, decided_by: :fallback)
  decide(@tolstoy, outcome: :matched, confidence: :certain, decided_by: :identifier, needs_review: false)
  assert_equal 0, ClearDecisionQueue.call.data[:rerun_wikidata]
end

test "a second apply plans no new run and reports the first's runs as already running" do
  decide(@tolstoy, decided_by: :fallback)
  ClearDecisionQueue.call(apply: true)
  data = ClearDecisionQueue.call(apply: true).data
  assert_equal [0, 1], data.values_at(:rerun_wikidata, :already_running)
  assert_equal 1, WorkflowRun.where(initiated_by: "decision_queue_clear").count
end

test "a fallback for a deleted author or a placeholder plans no run and does not raise" do
  ghost = decide(@tolstoy, decided_by: :fallback)
  ghost.update_columns(subject_id: ::Books::Author.maximum(:id) + 1)
  @king.update_columns(exclude_from_rankings: true)
  decide(@king, decided_by: :fallback)
  assert_equal 0, ClearDecisionQueue.call(apply: true).data[:rerun_wikidata]
end

test "decisions of other finders are untouched" do
  other = MatchDecision.create!(finder: "DataImporters::Books::Author::Finder", outcome: :unmatched, confidence: :low,
    decided_by: :ai, needs_review: true, verify: false, query: {}, candidates: [])
  ClearDecisionQueue.call(apply: true)
  assert other.reload.needs_review
end
```

- [ ] **Step 2: Run and see it fail**

Run: `bin/rails test test/lib/services/books/authors/clear_decision_queue_test.rb`
Expected: FAIL (`uninitialized constant ...ClearDecisionQueue`).

- [ ] **Step 3: Implement `ClearDecisionQueue`**

Follow the Selection list above. The class header says it is a one-time cleanup for decisions recorded under the old flag rule, and that it is safe to repeat. The latest-decision test is a `NOT EXISTS` on a newer row of the same finder and subject.

- [ ] **Step 4: Run it again**

Expected: PASS.

- [ ] **Step 5: The rake task, test first**

Add to `books_authors_rake_test.rb` (also load-guard `books:authors:clear_decision_queue` in its setup):

```ruby
test "clear_decision_queue is a dry run unless APPLY=1, and prints every count" do
  data = {no_match: 11378, superseded: 4, rerun_wikidata: 1402, rerun_viaf: 9, already_running: 0}
  ok = ::Services::Books::Authors::ClearDecisionQueue::Result.new(success?: true, errors: [], data: data)
  ::Services::Books::Authors::ClearDecisionQueue.expects(:call).with(apply: false).returns(ok)
  task = Rake::Task["books:authors:clear_decision_queue"]
  task.reenable
  out, _err = capture_io { task.invoke }
  ["11378", "1402", "APPLY=1"].each { |text| assert_includes out, text }
end

test "clear_decision_queue applies with APPLY=1" do
  ok = ::Services::Books::Authors::ClearDecisionQueue::Result.new(success?: true, errors: [],
    data: {no_match: 0, superseded: 0, rerun_wikidata: 0, rerun_viaf: 0, already_running: 0})
  ::Services::Books::Authors::ClearDecisionQueue.expects(:call).with(apply: true).returns(ok)
  task = Rake::Task["books:authors:clear_decision_queue"]
  task.reenable
  with_env("APPLY" => "1") { capture_io { task.invoke } }
end
```

(If the test helpers have no `with_env`, set and restore `ENV["APPLY"]` in an `ensure`.)

Then the task: `desc "Clear the Wikidata/VIAF review queue of no-match and superseded decisions and re-run failed authors. Dry run unless APPLY=1"`. One line per count, then `Dry run. Re-run with APPLY=1 to apply.` or `Applied.` Run `bin/rails test test/lib/tasks/books_authors_rake_test.rb`. Expected: PASS.

- [ ] **Step 6: Prompt, test first**

In `agent_prompts_test.rb`, add: the rendered `:match_decisions` prompt includes `"Skip them"` and does not include `"look for the right entity"`. Then replace the "Wikidata link or VIAF link, unmatched" bullet with:

`- Wikidata link or VIAF link, unmatched: only runs whose AI call failed reach the queue (decided by fallback, the reason starts "AI selection failed"). Skip them: the author's next run replaces them, and bin/rails books:authors:clear_decision_queue re-runs them. Reviewing one takes it out of that re-run.`

Run `bin/rails test test/lib/services/agent_prompts_test.rb`. Expected: PASS.

- [ ] **Step 7: Docs**

`docs/launch-todo.md`: a new last numbered step in section 4: "**Clear the match decision queue (once, after the queue-cleanup PR deploys).** `bin/rails books:authors:clear_decision_queue` is a dry run; check the counts, then run it with `APPLY=1`. It unflags old no-match and superseded Wikidata/VIAF decisions and re-runs failed authors, one every 2 s. It shares the Wikimedia pace with `books:authors:enrich` and `books:categorize:backfill`. Safe to repeat." Add that rake task to the section 4 "Wikimedia pace" bullet. `docs/features/books-author-enrichment.md`: one paragraph after the `needs_review` paragraph naming the command and what it selects.

- [ ] **Step 8: Full verification**

Run: `bin/rails test` then `bundle exec standardrb`
Expected: 0 failures, 0 errors, no warning lines beyond the two known upstream sources; standardrb no offenses.

- [ ] **Step 9: Commit**

```bash
git add web-app/app/lib/services/books/authors/clear_decision_queue.rb web-app/lib/tasks/books/authors.rake web-app/config/mcp/books/prompts/match_decisions.md.erb web-app/test docs
git commit -m "One-time command clears the old Wikidata/VIAF review queue and re-runs failed authors"
```
