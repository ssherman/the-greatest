# Fact-check queue

Full design (project). Books only. Drafted 2026-12-01.

Amended by `2026-12-14-fact-check-agent-decides-design.md`: medium corrections and title word changes are written; nothing is held.

## Why

The first list audits that used `request_book` (2026-12-01) created 20 public books. Codex then checked them
against outside sources and found metadata errors on six, although every one of them went through
enrichment without a failure. Shane wants the facts on these books right. He also wants more of the
checking moved onto the agent queues: Codex on his subscription, working through the admin MCP, costs far
less than paid web searches, and he usually has tokens to spare.

His first idea was to put new books on the existing enrichment queues automatically. That would not fix
these errors. Every queue type today fills blanks only, so a queued book whose year is already wrong gets
the agent's correct year recorded and not written.

## What went wrong, and why (measured on production, 2026-12-01)

Read from the `enrichments` ledger and the submission records over SSH and the admin MCP.

| Book | Error | Cause |
|---|---|---|
| 254660 Surprised by Sin | year 1971, first edition 1967 | The `books.goodreads` step filled the blank year from Goodreads' "first published" (1971). The `books.book_facts` step (sourced, high confidence) answered 1967 a minute later and was recorded `already_set`, not written. Open Library's candidate also said 1967. |
| 254652 Krakatit | year 1922, first published 1924 | Goodreads filled 1922 first; the book-facts model, reading the Goodreads evidence, agreed. The only 1924 was on the Open Library finder candidate, which abstained, so it was never written. |
| 254665 Whatever It Takes | title holds the subtitle, and the subtitle field holds it again | Codex typed the full title into `request_book`. `ApplyBookFacts#apply_subtitle` then filled the subtitle without looking at the title. |
| 254664 Confucian China… | `Confucian china and its modern fate, vol. 1: the problem…` | The ISBN lookup took WorldCat's catalogue title, which is in sentence case. |
| 254656 Transit Maps of the World | Mike Ashworth credited as author (he edited it) | Codex typed both names into `request_book`; title-and-authors input is used as typed. |
| 254667 Tibor Kalman: Perverse Optimist | credited to Kalman (the subject); editors Peter Hall and Michael Bierut missing | Same: Codex typed the ballot's credit. |
| Edition 239217 of 254665 | dated 1800 | A placeholder date from an edition import. Out of scope here. |
| 254649 From the Antipodes | no year | No source had one. It is already pending in `books.book_facts`, which is the queue working as designed. |

The pattern is wider than these books:

- Among books whose latest book-facts year answer was refused as `already_set`, the answer differs from
  the stored year for 420 books at high confidence (99 knowledge, 19 research, 163 sourced, 139 agent) and
  about 440 more at medium. **139 of those are agent answers already given through the queue and thrown
  away.** 114 ranked books (primary ranking configuration 8) hold a year that a later high-confidence
  research, sourced or agent answer contradicted. Not every one of those stored years is wrong: some
  answers will be.
- 2,390 books (78 ranked) have a title that ends with their own subtitle.
- 7,111 books were created in the last 30 days. 30 came through book submissions (29 admin requests, one
  reader). The rest came from the legacy sync and its re-import.

## Goals

1. Books that come in through submissions (admin `request_book` and approved reader submissions) get a
   fact check by an agent after enrichment, and wrong facts are corrected, not only recorded.
2. A book whose stored year or original language a confident later answer contradicts is checked the same
   way, wherever the book came from. That includes the 114 ranked books now and any new contradiction later.
3. Every change the check makes can be seen and undone from the admin page.
4. A value a person set is never overwritten.
5. The two source bugs found here stop producing new errors: the duplicated subtitle, and wrong credits
   typed into `request_book`.

## Non-goals

- **Credits in the queue.** The check does not add, remove or re-role authors. Both credit errors came from
  what the requesting agent typed; they are fixed at request time (part 6).
- **Editions.** The 1800 placeholder and other edition-level dates are not touched.
- **Matching.** The Sillabario n. 1 request matched volume two (15688). That is a finder problem, separate
  from this.
- **Reader corrections.** Shane wants an agent to work the pending `Correction` rows one day. This queue is
  shaped so they could become another feed, but that is a later spec.
- **A paid path.** The type has no paid worker (`paid_research?` false). The point is the subscription.
- **Re-checking.** A book is fact-checked once. A prompt change does not re-check books already checked;
  a manual Re-queue does.
- **Blanks-only stays for every other type.** Book facts, author facts, origin and categories are unchanged.
- The Codex pass over ~2,000 ambiguous bracket titles (see the import-titles work) is not part of this,
  though it could become a later feed of this queue.

## Anti-goals (would make this a failure even if it works)

- An agent overwriting a value a person set or cleared.
- The queue flooded with legacy-sync books, so the books that need a look are buried.
- A title changed into a *different* title (a translation, another edition's title, a series name). Titles
  drive matching and list rows; the check fixes how a title is written, never which title it is.
- A check that reads a half-enriched record, so blanks filled after it by unchecked sources slip through.
- Changes nobody can see or reverse.

## Constraints

- The queue engine and its five admin tools stay as they are (`docs/features/enrichment-queue.md`). A
  new type is one class under `Services::Books::QueueTypes`, added to `Registry::TYPE_NAMES`, with a Copy
  prompt file. The admin MCP tool count does not change.
- One `enrichment_requests` row per book and kind, enforced by the unique index.
- `EnrichmentRequest::REASONS` is validated; new reasons must be added there.
- **Titles are never split at the colon by rule** (measured and rejected 2026-11-25: a split "Dune" / "A
  Whisper of Caladan Seas" lets a later plain "Dune" match it). The check may only remove a duplicated
  subtitle or fix capitalisation and stray catalogue noise, by an agent's judgment, never by a rule.
- Slugs are kept when a title changes (as the 2026-11-25 title repair did).
- Any migration is additive. A failing migration is an outage, and merging deploys.
- Ledger rows for agent answers use mode `agent`, provider `"agent"`, and the `LedgerEntries` shape for
  non-fact keys, like the existing fact types.

## Approaches considered

**A. A new `books.fact_check` type on the existing queue engine (chosen by Shane, 2026-12-01).** It is
worked with the same claim, submit and skip tools and Copy prompt as the other queues. Fed by books from
submissions and by recorded contradictions. The agent confirms or corrects each field with sources, and a
confident correction overwrites. This covers new books, the 114 and future contradictions, and it reuses
the queue Shane already works with Codex.

**B. A disputes queue in the repair-verdicts style.** A row only where sources disagree, and the agent picks
one of the values they gave. Safer, since the agent cannot introduce a value, but it misses errors where
every stored source agrees (Krakatit's 1924 was never stored), it misses title problems, it does not check
new books, and it needs its own tools.

**C. Prompt only.** The auditing agent checks each book after `added` and fixes it with `update_book`. No
code, but no ledger, no help for the 114, and its edits would be recorded as a person's, so they would be
protected from later checks.

**Credits.** Shane first agreed to a small `request_book` change so an agent could name editors. Recon then
showed the admin MCP can already fix credits (`update_book_author` changes a role, `create_admin_author` and
`add_book_author` add an editor, `remove_book_author` removes a wrong credit), so this design changes the
list-audit prompt instead and leaves `request_book` alone. Shane chose A after being told this.

## Design

### 1. The `books.fact_check` type

`Services::Books::QueueTypes::FactCheck`, `VERSION = 1`, label "Fact check", target `Books::Book`, uses
`BookScope` (so provisional books and books with a running `books.book_enrichment` or `books.book_categorize`
run are never candidates).

**Fields checked:** `first_published_year`, `original_language`, `title`, `subtitle`.

**Candidates** (`candidates(scope:)`): books in `BookScope` that have **not been fact-checked** (no
`books.fact_check` ledger row that is not failed), have **no open `books.book_facts` row** (`pending`,
`claimed` or `submitted`), and meet either of:

- **Submission book.** A `books_book_submissions` row names the book with `created_book: true`, and is
  either `origin: admin` or `review_status: approved`. A request that matched a book already in the
  catalogue (`created_book: false`, like the Sillabario request that landed on 15688) is left out: its
  submission describes a different book from the one it names, and the agent would be told to trust it.
  When a created book is later merged, its admin row follows it to the survivor (`Merger#merge_submissions`;
  admin rows stay `not_needed`), so the survivor stays a candidate. That is accepted: a merge says the two
  are the same work, so the request's source still describes it. A reader row that moved in a merge is
  `merged`, not `approved`, so it drops out. Reason `new_book`.
- **Contradicted.** The book's latest `books.book_facts` ledger row recorded `first_published_year` or
  `original_language` with reason `already_set`, confidence `high`, and a value different from the book's
  current value. Any mode counts: the contradiction is only a trigger, and the agent does the verifying.
  Reason `conflict`. Medium-confidence contradictions are left out for now (about 440); widening is a
  one-line change if the first runs go well.

The queue row's `reason` stays `missing`: `Fill` writes that for every inserted row and reads candidates
only as `(id, priority)` pairs, and the engine is not changed for this. `new_book` or `conflict` is
worked out per book in `payload` at claim time (`new_book` wins when both hold). `EnrichmentRequest::REASONS`
is unchanged. (Call.)

**Waiting for book facts.** A book with an open `books.book_facts` row is not offered until that row
closes. In queue mode (`AI_RESEARCH_VIA=queue`, on in production) an obscure new book often finishes its
enrichment run with its research handed to `books.book_facts` ("From the Antipodes" did), so "the run
finished" does not mean the facts are settled. Without the wait two agents would research the same year,
and the later book-facts answer would fill blanks after the check. This follows Shane's rule for the queues
(2026-11-17): an agent never redoes work already done. The cost is that such a book is checked only after
someone works `books.book_facts`. A row already queued is not held back if a book-facts row opens later; that
case is rare and harmless.

**How books get in: a scheduled fill (Call).** An hourly `EnrichmentQueue::FillJob` for `books.fact_check`
with scope `all`, in `config/schedule.yml`. There are no hooks in the workflow coordinator or the appliers.
Because `BookScope` leaves out books with a running enrichment run, and the candidate rule leaves out books
with open book-facts research, a new book is offered only once its facts are settled. That meets the
"check the finished record" requirement without a completion hook.
A contradiction is picked up at the next hour. The fill is already idempotent, inserts only missing rows and
refreshes priorities. The first scheduled fill also brings in the 114 ranked books and every book already made by an admin
request (29 so far, including the 20 from the 2026-12-01 audits). Admin Fill and `enrichment_queue:fill[books.fact_check,all]` work as for any type.

Reason for the call: one candidate rule serves every feed, nothing has to know about the queue, and a delay
of up to an hour does not matter for a queue Shane works in batches. If the builder finds the fill too
expensive to run hourly (it reads the ledger's JSON), every few hours is fine.

**Priority:** the standard `BookScope` one, the rank first and 1,000,000 for unranked books. So the ranked
contradicted books go first.

**`still_needed?`:** the book is public, and nothing else. `Claim` closes a row as `no_longer_needed` when
this is false, so if it also asked "not fact-checked yet", a Re-queue of a checked book would be closed at
claim time and never reach an agent. There is one row per book, so the fill cannot queue a checked book twice.

**Payload** (per item):

- `book_id`, `record` (the dossier's view, as book facts sends), `reason` (`new_book` or `conflict`).
- `fields`: for each of the four fields, the stored value, `written_by` (the ledger kind and mode that
  filled it when the ledger knows, else `"unknown"`, which is the case for legacy data), and `protected`:
  true when a person set or cleared it (part 2). The agent is told to leave protected fields alone; the
  server refuses to change them anyway.
- `claims`: what each source said about the year and original language: the Goodreads page's year, the
  book-facts answers (mode, value, confidence), the Open Library finder candidate's year when the book came
  from a submission whose decision had one, and the stored Wikidata, Wikipedia and WorldCat evidence.
- `submission`, for `new_book`: the request's method and input as typed, the list and position it was
  requested for, so the agent can look at the source the book came from.

**Answer schema** (an `OpenAI::BaseModel` subclass, like the other types' schemas):

```
recognized: boolean            # false: the agent cannot identify this book; nothing is written
fields:
  first_published_year | original_language | title | subtitle:
    verdict: confirmed | corrected | unsure
    value: the corrected value (corrected only; null clears, allowed only for subtitle)
    confidence: high | medium | low
    sources: [url]             # the pages that settle this field
note: string (optional)
```

The engine's required top-level `sources` is the union of the per-field sources.

**Apply** (`Services::Books::FactCheck::RecordAnswer` or similar, called from the type's `apply`). Per field:

| Case | Result |
|---|---|
| `protected` (part 2) | not written, reason `human_set` |
| `confirmed` or `unsure` | not written; recorded |
| `corrected`, stored value present, confidence `high`, at least one source | **written**; old value kept |
| `corrected`, stored value present, confidence `medium` or `low` | not written, reason `held`; shown on the change list |
| `corrected`, stored value blank, confidence `high` or `medium` | written (the book-facts rule for blanks) |
| title correction that is not the same title (see the title rules) | not written, reason `different_title` |
| `recognized: false` | outcome `unrecognized`, nothing written |

Writes go straight to the columns (as `ApplyBookFacts` does), never through `Services::Books::AdminUpdate`,
so they are not recorded as a person's edit. Search reindexing follows the normal callbacks. Slugs are kept.
The old title is not added to `alternate_titles` (the ledger keeps it).

**Title rules the server enforces** (the prompt states them too). A title correction is written only when
the new title equals the old one once both are compared case-insensitively with punctuation and whitespace
normalised. So the server accepts capitalisation, punctuation and spacing fixes and refuses everything else
as `different_title`, including a title cut at a colon. A title that already contains its subtitle is fixed
by **clearing the subtitle** (a `corrected` subtitle with value null) and keeping the title whole, as the
matching work requires. (Call. Bracketed catalogue notes such as `[戦前篇]` stay for the separate
bracket-title pass.)

**Ledger:** one `enrichments` row, kind `books.fact_check`, mode `agent`, provider `"agent"`, citations the
sources. `facts` holds one entry per field, `{"old", "value", "verdict", "confidence", "sources", "applied",
"reason"}`, plus `context` and `queue_request_id` in the `LedgerEntries` shape. Outcome `applied` when any
field was written, else `nothing_to_apply` (or `unrecognized`). That ledger row is what "fact-checked"
means for the candidate rule.

**Copy prompt:** `config/mcp/books/prompts/enrichment/fact_check.md.erb`, built like the others (the loop,
409/422 handling, the stop signal, what to report). It carries:

- `BookFactsTask::FACT_RULES` for the meaning of each fact, through `prompt_locals`, so "first published
  year" means the same thing as everywhere else: the year the work was first published in any language,
  under any title.
- Use the source in `submission` first when there is one.
- Title rules as above, said plainly: fix how the title is written, never which title it is. Keep the
  title in the language the catalogue holds it in. Never cut a title at a colon; if the subtitle repeats
  the end of the title, clear the subtitle.
- High means a source the agent read states the fact for this work (not for an edition or reprint).
  Publisher pages, national library catalogues and the author's own bibliography beat Goodreads and
  retailer pages, whose "first published" is often a later edition.
- Skip a book it cannot identify, with a reason.

**Re-check and version:** a done row is never re-opened by a fill: the candidate rule leaves out checked
books, so a version bump only re-opens skipped rows. Re-queue on the admin page re-checks one book.

**Merges (known and accepted).** `CarryOver` moves the queue row, and `Merger#merge_enrichments` moves every
ledger row to the survivor. So a survivor can inherit a source's fact-check row and count as checked; its
Changes lines then name the survivor; and a moved `books.book_facts` row can become its latest in the
contradiction test. All three are accepted. A merge says the two are the same work. Revert only acts when
the field still holds the value the check wrote. A contradiction is only a trigger for a check. Re-queue
re-checks a survivor.

### 2. Protecting what a person set

Today we record when a person *clears* a field (`cleared_fields`, from the admin page and API) and when a
reader correction is applied (`correction_fields`). We do not record when an admin *types a new value*. An
overwriting check needs that.

- From now on, `Services::Books::AdminUpdate` records a field as **set by a person** when it changes
  `title`, `subtitle`, `first_published_year` or `original_language_id` to a non-blank value. That covers the
  edit page and the admin API, including `update_book` from an agent working for Shane, which is a
  deliberate admin edit. A later clear replaces it, and a later set refreshes it. It is stored in a **new
  table**, not as a `kind` on `cleared_fields`. Every current reader of `cleared_fields` treats a row as a
  clear (`HumanClearedFields.for` and `not_cleared_sql`, the merger's `fill_blank_fields` and
  `reconcile_first_published_year`, `AdminUpdate`'s `delete_all`), and renaming the table is not additive.
  (Call.)
- **Protected** for the fact check means: cleared by a person, set by a person, or set or cleared by an
  applied reader correction (any `correction_fields` row with status `applied` for that field, blank or not).
- Values set before this ships are not known and are not protected. Most stored years came from the legacy
  site or enrichment; the agent sees `written_by: "unknown"` for them. (Call: protecting every unknown
  value would protect almost the whole catalogue, including the 114.)
- Mergers carry the set-by-a-person record the way `ClearedField.carry_over` does (only when the survivor's
  field holds the same value).
- Only fact check reads the set-by-a-person record. Every other type is blanks-only and does not need it.

### 3. The change list and Revert

On the fact check type's admin page, a **Changes** tab beside the status tabs. It has one line per field the
check wrote or held: book link, field, old → new, confidence, sources, when, and the queue row link. Filters
are written and held. 50 to a page, newest first.

- **Revert** on a written line puts the old value back, but only if the field still holds the value the
  check wrote. Otherwise it is refused with a message saying the field has changed since. A revert counts as
  a person's decision: the field is then protected (part 2). The line shows as reverted, with who and when.
  Needs the domain write permission, like Re-queue.
- Held lines have no button. An admin who agrees edits the book on its own page, and that edit is a person's
  set.
- The page's existing done tab and outcome filter work unchanged for the row-level view.

### 4. Source fix: the duplicated subtitle

- Every subtitle fill (`ApplyBookFacts#apply_subtitle` and the Open Library provider's fill; the Goodreads
  apply writes no subtitle today) skips a subtitle the title already ends with, compared case-insensitively
  with punctuation normalised. It records reason `in_title`.
- A one-off repair task, `books:titles:clear_duplicate_subtitles` (dry run by default, `apply` to write),
  clears the subtitle on books whose title ends with `": " + subtitle`. That is about 2,390 books today.
  Protected subtitles are skipped. It writes no `cleared_fields` row, since it is not a person's clear, and
  after the fill fix enrichment will not put the subtitle back. The dry run prints the count and a sample.
  It goes in `docs/launch-todo.md` as a step for Shane. (Call: clear the subtitle rather than cut the title,
  to keep titles whole as the matching work requires.)

### 5. Admin page and docs

- The existing enrichment queues index shows the new type with its Copy prompt, as it does for any
  registered type.
- `docs/features/enrichment-queue.md` gains a "books.fact_check" section: the fields, the candidate rule
  and feeds, the write rules, protection, the change list and Revert, the scheduled fill. Its "Blanks only is
  provisional" line is updated to say fact check is the one type that overwrites.
- `docs/features/user-added-books.md` gets one line saying that submission books are fact-checked after
  enrichment.
- `docs/launch-todo.md`: the subtitle repair (dry run, then apply), and working the fact check queue once
  after the first scheduled fill.

### 6. List-audit prompt: credits

In `config/mcp/books/prompts/list_audit.md.erb`, after the `request_book` bullets:

- When a request reaches `added`, read the book (`get_admin_book`) and compare its authors with the source.
- Someone credited as author who edited the book: `update_book_author` with `role: editor`. A credited
  editor missing: find them with `search_admin_authors`, create them with `create_admin_author` only if the
  search finds nobody, then `add_book_author` with `role: editor`. Someone credited who neither wrote nor
  edited the book (a book's subject): `remove_book_author`. The site has only author and editor roles, so
  leave translators and illustrators off.
- If the request matched a different book than the one asked for, remove the row (as the agent already did
  for Sillabario) and say so in the note.
- Say in the note which credits were changed.

The tools section of the prompt names the four author tools.

## Decided by Shane (2026-12-01)

- Move checking onto the agent queues: the subscription is cheaper than paid web searches.
- Scope: fields on the book only (year, original language, title, subtitle). Credits are handled when the
  agent requests the book.
- Approach A, a new queue type on the existing engine.
- A correction overwrites a stored value when the agent is highly confident and cites a source. The old
  value is kept so it can be undone. Nothing a person cleared or set through an applied correction is
  touched, and admin edits start being recorded so they are protected too.
- Feeds: submission books, the contradicted books (114 ranked today), and future contradictions. Not every
  new book: the legacy sync would flood it.
- A list of what changed on the admin page for spot-checking.

## Calls made in this document (Shane has not confirmed each)

- A scheduled hourly fill instead of hooks in the workflow coordinator and appliers.
- High-confidence contradictions only, in any mode. Medium left out for now.
- Medium and low corrections of a stored value are held and shown, not written.
- Values with no known writer, which is most legacy data, are not protected.
- Title corrections limited by a server-side same-title check; the old title is not added to alternate
  titles; slugs kept.
- Duplicated subtitles are fixed by clearing the subtitle, not cutting the title.
- No paid worker for this type.
- A book is fact-checked once; a prompt change does not re-check checked books.
- Revert makes the restored value protected.
- Only books the request created (`created_book: true`) are checked as submission books; merge survivors
  stay candidates.
- A book waits while its `books.book_facts` research is open (following Shane's "never redo work" rule).
- The queue row keeps reason `missing`; `new_book` / `conflict` is in the payload, so the engine is unchanged.
- Title corrections are limited to capitalisation, punctuation and spacing; no title is ever cut.
- `still_needed?` is "the book is public", so Re-queue works.
- Set-by-a-person records go in a new table.
- Credits fixed through the audit prompt with existing tools instead of a `request_book` change.

## Left to the builder

- The exact SQL of the contradiction candidate rule and its cost; the fill interval if hourly is too
  expensive.
- Where the `claims` values are read from (ledger rows, the submission's match decision, the dossier).
- The answer schema's class and naming, and how the Changes tab is built (a query over
  `books.fact_check` ledger rows is enough; no new table is needed unless Revert's record needs one).
- Any other subtitle writer the builder finds (importer seeding, rebuild paths) that needs the same guard.
- Tests per `AGENTS.md`: the type, the applier's write table, protection, Revert, the fill guard, the repair
  task. Add an E2E for the Changes tab and Revert in `e2e/tests/books/admin/` (extend
  `enrichment-queues.spec.ts`).
