# Import finder

Every `DataImporters::<Domain>::<Model>::Finder` answers "is this thing already in our
catalog?" with a `DataImporters::Match`, and records that answer as a `MatchDecision` row.
Design: `docs/superpowers/specs/2026-09-22-import-finder-redesign-design.md`.

## The contract

`Finder#call(query:, verify: false, subject: nil, exclude: nil) -> Match`

| Field | Meaning |
|---|---|
| `outcome` | `:matched` or `:unmatched` (the spec calls the latter "new") |
| `record` | the local record, nil when unmatched |
| `confidence` | `:certain`, `:high`, `:medium`, `:low` |
| `decided_by` | `:identifier`, `:rule`, `:ai`, `:fallback` |
| `reason` | one sentence |
| `candidates` | every `Candidate` considered, in the order the AI saw them |
| `external` | the best external candidate to hydrate from when unmatched |
| `external_resolution` | a whole external response a source kept for the provider |
| `decision` | the persisted `MatchDecision` |
| `sources_failed` | names of sources that raised |
| `ai_calls` | how many AI calls the finder made for this answer (the finder's own AI call and the author list call, each when made; 0 when neither was) |
| `needs_review?` | medium or low confidence, or a fallback |

`verify: true` disables every early exit (identifier hits become evidence, every source
runs). `subject:` is what the caller was resolving for (a list item) and is stored on the
decision and used as the AI chat's parent. `exclude:` drops one record from every source,
which is how a record is resolved against the rest of the catalog.

The finder never creates or mutates catalog records and is not transactional. `ImporterBase`
reads `match.record`, hands the match to every provider (`populate(item, query:, match: nil)`),
and points the decision at a record it creates.

## The four stages (`FinderBase#call`)

Books add one step between the AI and Record, the author list check (below). `FinderBase#call` runs it through the `second_look` hook, which does nothing for other finders.

1. **Gather.** Each source in `candidate_sources(query)` is called; results are unioned by
   `CandidateSet` (merged by local record or by external key). A source that raises adds
   nothing and is named in `sources_failed`; an `ActiveRecord::ActiveRecordError` propagates
   instead, because our own database failing is not a missing candidate. Gathering stops early
   at a decisive candidate (a `:legacy` hit, or a corroborated identifier hit or external
   accept) unless `verify`. `Search::Shared::Utils.normalize_search_text`, which every
   OpenSearch source builds its query text through, now keeps non-ASCII letters instead of
   stripping them (Ruby's `\w` is ASCII-only, so an accented query used to match nothing);
   every domain's search gained this fix on this branch.
2. **Rules** (`Decider`): 0 legacy hit → matched certain; 1 corroborated identifier hit →
   matched certain (several: ranked, then most lists, then oldest; the rest flagged as
   `identifier_collision` pairs); 2 external accept on a locally held key, corroborated →
   matched certain; 3 no candidates → unmatched high; 4 exactly one local candidate that
   matches exactly, and no other local candidate carrying an identifier hit → matched high
   (other, non-exact locals do not block it; an identifier hit on another record sends the
   case to the AI); 5 no local candidates and an accepted external → unmatched high with
   `external`; else the AI. Rule 2
   also picks among several local candidates holding the accepted key with the same
   ranked/most-lists/oldest preference and flags the rest as
   `external_key_collision` pairs; that pick is medium, not certain, so it needs review
   (authors included: the `Decider` is shared). The pick must also pass the finder's
   `external_accept_corroborated?`, which defaults to `corroborated?`. Books override it to
   require the title to agree (title or an alternate title): our stored Open Library work keys
   came from old matching code, and some point at another book by the same author, which an
   author-only agreement would settle as certain. A holder that fails it is left to rule 4
   and the AI, but still counts among the "rest", so a title-agreeing pick beside it is medium.
   Rules 0–2 never fire under `verify`. Any two local candidates sharing an external key,
   or one holding a key the source calls a duplicate of the other's
   (`evidence[:external_duplicate_of]`), are flagged as `external_key_collision` whatever
   the rules decide.
3. **AI** (`Services::Ai::Tasks::Matching::SelectCandidateTask`, one call on the `fast` role): the
   incoming item and at most six candidate lines, select one or 0, with confidence,
   reasoning and `same_entity_groups`. `AiSelection` turns that into a decision: a ranked
   record wins a same-entity group over an unranked pick; every group of two local records
   becomes a duplicate pair. A failed call falls back to unmatched, low, `:fallback`.
   **Author list check** (books only, `Finder#second_look`, between the AI and Record). A translation shares
   no words with the book we hold, so every source finds nothing and the answer would be "new". Before
   that answer stands, the finder asks an AI whether the incoming book is one of the books we already hold
   by its author. It runs only when the answer so far is unmatched and was not a failed AI call, and
   never under `verify` (the Goodreads replay, rebuild and re-import tools, and the admin Re-check). It makes no call when the
   query has no title (an identifier-only query), when we hold no person author with a matching name
   key (placeholder and place authors do not count), or when no book of that author is left once the ones the finder's AI already turned down are taken out.
   `Services::Books::AuthorDuplicates::IncomingBook` finds the authors (at most 30, the ones with the
   most books) and their books (at most 400, ranked first, leaving out the books the finder's own AI was
   shown and turned down) and asks `SameWorkInListTask`. If the AI names a book, the derivative-work check
   (`incompatible?`: an adaptation or a guide is a different book) runs first: a book it turns down is not
   added to the candidates at any confidence, and the answer stays "new". Otherwise the answer is:
   - **high**: matched, high, decided by the AI, with the reason `Same work as a book we hold by this author: ...`
     (the constant `Finder::AUTHOR_LIST_REASON`). The book is added to the candidates, or, when a source had already
     found it, that candidate gains the author list's evidence and `author_list` among its sources. When the finder's own
     AI had answered "none", the reason ends with `(the finder's own answer: ...)`. If that earlier "none" was
     medium or low, the match is recorded at medium, so it stays flagged for review.
     **The year rule:** when both first publication years are known and more than 2 apart (the finder's year-conflict rule), the answer is shown as a
     candidate (`author_list_year_conflict` in its evidence) and never matched, whatever the confidence.
   - **medium or low**: the book is added to the candidates and the decision stays unmatched, so the audit
     page shows it and nothing else changes. For a list wizard row that a rule decided with no
     candidates, the candidate makes the row's flag reason "The finder was not sure" where it read "No match found".
   - **none named**: nothing changes.
   - **the call fails, or the check raises**: the decision becomes a fallback (unmatched, low, `:fallback`, so the finder's answer needs review) and
     the book is not created. An error from our own database is not turned into a fallback: it still raises. The Goodreads import and the book request take that decision out of the
     review queue when the run fails (`ResolveEdition#supersede`, `ProcessSubmission` clearing flags), so do
     not look for failed checks under "Needs review" for those two. The list wizard does not clear them: its failed checks stay flagged. A member's Goodreads import retries the edition after 10 minutes, 2 hours
     and 22 hours, then sets it aside as "could not be matched". A reader's book request retries within
     its window and then fails. The list wizard flags the row "The finder was not sure"; a row the rules found no candidates for carries that reason and "No match found".

   **What it compares against.** Only catalog books of catalog authors (`Books::Book.catalog`, `Books::Author.catalog`).
   That is stricter than the finder's own sources: a reader's unapproved (provisional) book is never the match target.

   **The switch.** `BOOKS_IMPORT_AUTHOR_LIST_CHECK` (`config.x.author_duplicates.import_check_enabled`) is off unless it is `1` or
   `true` (any case), and it is off in production for good since 2026-12-22: on live imports most of its matches
   were wrong (`docs/data-quality/author-duplicate-checks.md`, "What happened in production"). When it is off, `second_look` returns at once: no call, no candidate, and `ai_calls` is unchanged.

   **Seeing what it matched.** A wrong match shares no title words with the book, is recorded at high confidence so
   no agent sees it, and is reused for every later import of the same Goodreads edition (the edition cache in
   `ResolveEdition`). No tool moves an edition to another book yet. The only way to see these matches is
   `bin/rails "books:author_duplicates:import_matches[<days>,<how many>]"` (7 days and the newest 200 by default; it prints the whole count and says when it shows fewer; `Services::Books::AuthorDuplicates::ImportMatches`).
   It prints one block per match: the incoming title, authors and year, the book it was matched to, the
   subject and the reason. `books:author_duplicates:status` ends with a count of them.

   A high answer recorded while another source failed is capped at medium like any other high answer, so it is flagged for review.
   A book created after an unmatched answer makes its author due for the author check (below),
   which is what raises the pair if the book turns out to repeat one we hold.
   Every call counts in `Match#ai_calls`; the Goodreads import adds that to its AI call count.
4. **Record.** A `MatchDecision` is always written (a failed source caps a `high` confidence
   at `medium` so the decision is reviewed; a `certain` decision stands. A Postgres error
   inside a source raises instead of counting as a failed source.). Pairs go through
   `Services::DuplicateCandidates::Flag`. The record stage also flags every pair of local candidates
   sharing an `(external_source, external_key)`, whatever the rules decided, de-duplicated
   against the decision's own pairs.

**Corroboration**: an identifier hit or an external accept is trusted only when the record
agrees with the query on its title (or an alternate title) or on a creator (or an alternate
name), or when the query carried nothing to compare. **Exact match** (rule 4): equal
normalized title, agreeing creators where the domain has them, no year conflict (both
present and more than two apart). For books, titles also agree when the *whole* titles are equal
("Andrew Johnson: A Biography" against our `Andrew Johnson` / `A Biography`), whichever side is
split, and a closing series or format note ("(American Presidents Book 17)", "(Kindle Edition)") is not part of the
title (`DataImporters::Books::Book::TitleForms`). A bracket that may say which book this is ("(Volume 2)",
"(Graphic Novel)", "(Classics Illustrated)") is never dropped, and sharing only the part before the
colon is never agreement: it is often a series. For books authors, names compare by
`Services::Text::PersonNameKey`: the same normalization, plus single-letter initials folded, so
`J.D.`, `J. D.` and `J D` are one spelling. Every other word must still match. There is no
surname-only matching. That shortcut is what gave the legacy books app its wrong authors.

## Sources (`DataImporters::Sources`)

Each has `#name` and `#call -> [Candidate]`. `Identifiers` (Postgres, never decisive on its
own), `Exact` (one relation the finder builds; the `lower(title)` expression index and, for
books authors, the GIN-indexed `books_authors.name_keys` serve it), `OpenSearch` (the domain's title-plus-creators query, top five), and
`Legacy` (increment 1 only: the pre-redesign lookup as a single decisive source). A source
that responds to `#resolution` after `#call` has it copied onto the match. `CandidateSet`
keeps a local candidate apart from another local record's candidate that merely shares its
external key (a suspected duplicate), and folds an external-only candidate into the local
record that holds its key.

## Author name keys

`books_authors.name_keys` holds the `PersonNameKey` of an author's name and each alternate name,
GIN-indexed. `Books::Author` sets it on every save, and the migration that added it filled it in
place. Both books finders' exact sources match on it (`name_keys && ARRAY[...]`). Their creator
and name agreement, the list wizard's created-since-Match re-check and the Open Library
backfill's author-key step compute the same `PersonNameKey` in Ruby.
`bin/rails books:refresh_author_name_keys` recomputes the column and writes only rows that
differ. Run it, after restarting the worker, once after the deploy that added the column: the
worker does not wait for the migration, so a worker process can cache the old column list and
an author written during the migration can miss its keys. After that it is needed only if the
key rule changes. Bare run-together initials (`JD`) and hyphenated ones (`J.-P.`) are not folded.
Existing authors that differ only in their initials are left to
`bin/rails books:goodreads_replay:duplicates`.

## Tables

`match_decisions`: one row per finder call — finder, polymorphic record and subject,
outcome/confidence/decided_by enums, `verify`, `query` and `candidates` jsonb snapshots,
`selected_index` (1-based), `reason`, `ai_chat_id`, `sources_failed`, and the audit columns
`needs_review`, `reviewed_at`, `reviewed_by_id`, `review_note`, `verdict`.

`duplicate_candidates`: one row per unordered pair of local records (`item_a_id <
item_b_id`, unique with `item_type`), `source` (identifier_collision, external_key_collision,
ai, human, bulk_verify, ol_backfill, agent, author_check), `status` (pending, merged, not_duplicate), `evidence`,
`occurrences`, the first `match_decision_id`, and the resolution columns.
`Services::DuplicateCandidates::Flag` never reopens a `merged` or `not_duplicate` row; a
pending one gains an occurrence and evidence. Every merger calls
`Services::DuplicateCandidates::RecordMerge` inside its transaction: the pair becomes
merged, other pending pairs naming the source re-key onto the target, and decisions that
named the source now name the target.

Pairs naming a record being rebuilt are left out of the queue (`Services::DuplicateCandidates::BeingRebuilt`):
today, a book the Goodreads re-import is emptying (an approved, current, unapplied, not kept `reimport_mixed`
verdict). Such a record holds readers of several books, so "is it the same as X?" has no answer yet. The admin
page hides them from the pending tab and count, with a notice and a "Show them" link (`rebuilding=1`); the admin
API's list hides them unless `include_rebuilding=true` and counts them in `meta.hidden_being_rebuilt`; each pair
carries `being_rebuilt`; and a claim and the agent prompt's counts leave them out. When the re-import deletes the book, its
pending pairs are closed as `not_duplicate` with a note saying why. A mixed book the re-import keeps stops being
one, and its pairs return to the queue.

## State by increment

Increment 1 wrapped every legacy lookup; **increment 2 (books)** replaced the books finder's
sources with `Sources::Identifiers` (Open Library key, ISBN-13, ISBN-10, ASIN, Goodreads),
`Sources::Exact` (normalized title, joined to an author's name or alternate name when the
query has authors; then also the title's other forms, whole-title matches first), `Sources::OpenSearch` over `Search::Books::Search::BookByTitleAndAuthors`
(title or alternate title required; authors and a year within one as boosts; a higher minimum
score without authors; a second search, when the query has authors, asks for the part before the
colon with no closing brackets and keeps only books whose author agrees, because the first needs
every word of the title in our title column, which holds no subtitle), and `DataImporters::Books::Book::OpenLibrarySource` (`POST /resolve`,
limit 5; one candidate per local holder of the work key or an old key that redirects to it
(`redirect_sources`); on an accept, one more per local holder of a `decision.duplicates` key
or an old key of one, under the key it holds and never counted as accepted; the whole
`Resolution` on `match.external_resolution`, which the provider reuses for a new book). Music
and games still run their legacy lookups until increments 5 and 6. The audit UI (increment 3) is
described below.

**Increment 4 (authors)** added `DataImporters::Books::Author::Finder`: `Sources::Identifiers` (the
query's Open Library author key), `Sources::Exact` (normalized name or alternate name against stored
names and alternate names), `Sources::OpenSearch` over `Search::Books::Search::AuthorByName` (name or
alternate name required; the query's alternate names as boosts), and
`DataImporters::Books::Author::OpenLibrarySource` (`GET /authors/{key}`, treated as an accept; one
candidate per local holder of the key or a key it redirects from; a 404 is no candidates). Rule 4 adds
a death-year conflict check to the birth-year one. The book importer's author step links authors on an
Open Library accept and otherwise imports the query's names (`Providers::Authors`). Games is increment
5 and music is increment 6.

## Audit UI (increment 3)

Two pages per admin domain, under **Match Decisions** and **Duplicates** in the sidebar:
`/admin/match_decisions` and `/admin/duplicate_candidates` on each admin host. Both are shared
base controllers (`Admin::MatchDecisionsBaseController`, `Admin::DuplicateCandidatesBaseController`)
subclassed per domain in three lines (`domain`, `route_prefix`), the same shape as reviews.
Everything they show is scoped by `DataImporters::FinderRegistry`, which names, for every
finder class stored in `match_decisions.finder`: its admin domain, its model, its ImportQuery,
what to preload for a summary, how the model is merged (the `Actions::Admin::*` merge action,
the field it reads the source id from, the record's `execute_action` route) and whether
Re-check is offered. A finder with no entry is on no page; the registry test fails if a
`finder.rb` exists without one.

Not every registry entry is an import finder. An **external-link entry** (`kind: :external_link`)
puts a *linking* service's decisions on the same audit pages without any of a finder's other
machinery -- no `ImportQuery`, no merge action, and no Re-check -- because it is not answering "is
this already in our catalog" but "which outside record describes this one." Its `MatchDecision`
rows still show up under **Match Decisions**, filterable by entity like any other. The first is
`Services::Books::Authors::ResolveWikidata` (registered under the label "Wikidata link"), which
links a `Books::Author` to a Wikidata person, and the second `Services::Books::Authors::ResolveViaf` ("VIAF
link"). Those two services flag only matched-but-unsure decisions and real AI failures, and a newer
decision takes the author's older pending unmatched ones out of the queue; a matched decision is
never superseded. See `docs/features/books-author-enrichment.md`. An entry naming a `reject_service` --
both author link entries do, `Services::Books::Authors::RejectExternalLink` -- gets Reject link
on its decisions.

**Match decisions** opens on decisions needing review and not yet reviewed and not waiting for a
person, with `verify: true` rows hidden -- the retired sweep wrote one per ranked book. Filters: entity, outcome, confidence,
decided by, review state (`pending`, shown as "Needs review"; `needs_human`, shown as "Needs a person" with its count; `reviewed`; `all`), verify runs (`hide` / `include`);
`?page=N` pagination like every admin index. The entity filter resolves against the whole
registry rather than the current domain, so a valid label from another domain (say `entity=album`
on the books host) yields an empty page, while an unknown value is ignored. The show page lists
the stored query, every candidate (local or external, creators, year, ranked position, sources,
scores, identifiers shared with the query) with the selected row marked, the reasoning, the
person's verdict (confirmed or rejected, blank until one is set), and the AI chat's messages
inline, linked to the domain's AI Chats page. Actions for writers: **Mark reviewed** with a note;
**Re-check**, which runs the finder again synchronously with `verify: true` (every source, no
early exit) and redirects to the new decision with the original beside it -- offered only where
the registry says the finder's real sources have landed (books today); **Merge into candidate
N**, offered when the decision was unmatched, carries the record the importer created, and
candidate N is a local record of the same model; **Reject link**, for a matched Wikidata or VIAF
link decision, to users who can delete in the domain (the merge action's gate), asking for
confirmation; it undoes what the link wrote and runs the author's steps again (see
`docs/features/books-author-enrichment.md`). Re-check excludes the decision's subject when the
subject is a record of the finder's model (a decision of the retired sweep re-resolved that book against the
rest), else the created record of an unmatched import (or it would match itself), else nothing.
A re-check's own row is written with `verify: true`, so it appears in the queue only under
`verify=include`; the admin is redirected to it, and the original stays in the queue until reviewed.

**Needs a person.** An agent that cannot settle a decision skips it with a reason, and one that
three agents let lapse is given up on (see "Match decisions: the third queue" in
`docs/features/work-queue.md`). Either way it stays open and moves from "Needs review" to the
"Needs a person" filter, which only the books page has, because music and games have no agent
queue. In that view each row shows the agent's reason; the decision's own page shows a "Needs a
person" notice with the reason and, for a writer, a **Return to queue** button. Return to queue
clears the claim count so agents are handed the decision again, and keeps the reason, so the next
agent reads what was already tried. A decision an agent holds right now says so, with the lease's
end. Review, Re-check, Merge and Reject link all still work on a waiting decision.

The agent queue hands out less than "Needs review" lists. It leaves out Wikidata and VIAF decisions
whose AI call failed (decided by fallback), which research cannot settle: the author's link step has
to run again, which `bin/rails books:authors:clear_decision_queue` does. It also leaves out decisions
to create a new record whose record does not exist yet, until the record appears. Both still show on
the page.

**Duplicates** opens on pending pairs, newest first, 100 to a page, each record summarized live
through `FinderBase#summarize_all` (title, creators, year, ranked position, list count,
identifiers; the ranked positions and list counts are one query each for the whole page) with
the evidence reason, source, occurrence count and a link to the raising decision. Tabs for
merged and dismissed pairs. On books there is also a **Needs a person** tab between Pending and
Merged, with its own count: the pending pairs agents handed over, by skipping them or by letting
three leases lapse (see "Duplicate pairs: the fourth queue" in `docs/features/work-queue.md`).
Those pairs are left out of the Pending tab and its count. Each shows a notice with the date and
the agent's reason, and a writer gets **Return to queue**, which puts the pair back in the
agents' queue, keeping the reason for the next agent. A pair an agent holds right now shows a
notice with the time its lease runs out and who claimed it. Music and games have no agent queue,
so they keep the three status tabs and no Return to queue. A merge elsewhere that re-points a
pending pair onto the surviving record puts it back in the queue: it clears the hand-over, the
reason and the claim count, because the pair asks a different question now. Actions for writers: **Not a duplicate** with a note (the pair
becomes `not_duplicate`, which `Flag` never reopens and the rules never merge); **Merge A into
B** and **Merge B into A**. A record that no longer exists shows as missing and the pair offers
dismissal only.

The match decisions page's merge form posts to the domain's `execute_action` endpoint and lands
on the surviving record. The duplicates page merges in place instead: its forms post to the
page's own `merge` action, which runs the same `Actions::Admin::<Domain>::Merge*` action behind
the same delete gate (`authorize source, :destroy?`) and required confirm checkbox, so the
merger's `RecordMerge` hook applies unchanged. Each form names the source and target ids it
displayed, and the action refuses when they no longer match the pair: `RecordMerge` re-keys
every pending pair naming a merged source onto its survivor in place, so a stale page could
otherwise merge a record its admin never saw. Merge and dismiss both redirect to the exact index
URL the form was posted from (`return_to`, accepted only when it is this domain's index). Turbo
treats a redirect to the current URL as a page refresh, and the index declares
`turbo_refreshes_with method: :morph, scroll: :preserve`, so the resolved pair drops out, cards a
merge re-keyed come back current, and the scroll position stays put. A page past the end (the
last page's final pair resolved) redirects to the new last page. `Games::Company` has no merge
action and offers dismissal and review only.

Reading needs domain access; review, re-check, dismiss and merge need write access
(`require_domain_write!`); the merge forms render only for users with delete permission, which
is what a merge requires (`authorize :destroy?`).

E2E: `e2e/tests/books/admin/import-finder-audit.spec.ts` (which also checks the Needs a person tab, its notice and Return to queue) seeds one decision and one pair with
`bin/rails e2e:import_finder_seed` (idempotent; `E2E_PAIR_NEEDS_HUMAN=1` seeds the pair as one agents handed to a person; `E2E_BOOK_A` / `E2E_BOOK_B` override the
default `nightmare-abbey` + `war-and-peace`), drives filters, review, both merge forms to the
confirm gate, and dismissal, then runs `e2e:import_finder_cleanup`. It never merges, so the
in-place return is checked on dismissal, which shares merge's redirect: the URL keeps its query
string, and a JS property set on the heading survives (a morph keeps the element; a full page
replace would not). Both rake
tasks share one marker, `IMPORT_FINDER_MARKER = "E2E import finder audit seed"` in
`lib/tasks/e2e.rake`; cleanup deletes only rows whose `match_decisions.reason` or
`duplicate_candidates.evidence->>'reason'` equals that marker, so a run never touches decisions
or pairs the retired sweep or a real reviewer produced.

### Who resolved a pair, and through what

`duplicate_candidates.resolved_via` (`admin_ui` or `api`) records the surface that resolved a pair, next to `resolved_by`, `resolved_at` and `resolution_note`. `Admin::BaseController` and `Api::V1::Admin::Books::BaseController` set `Current.acting_user` and `Current.acting_via`; `Services::DuplicateCandidates::RecordMerge` reads them when the merger marks the pair, so a merge stamps the pair the same way whichever surface ran it. Dismissals from the page set `resolved_via: admin_ui`.

The API path is `/api/v1/admin/duplicate_candidates` (list, show, `merge`, `dismiss`), exposed as MCP tools. `merge` takes `target_id` and `source_id` and `dismiss` takes `record_ids`; both must be exactly the pair's two ids or they answer 422 (a merge elsewhere re-keys pending pairs in place, the same reason the page's merge form posts both ids). A pair that is already merged or dismissed is a 409, and so is one another agent holds, or one whose `lease_token` does not match. The API also has `claim` and `skip` for the agent queue (`POST /api/v1/admin/duplicate_candidates/claims` and `.../:id/skip`), and the list takes `status=needs_human`. The page also has a Copy prompt button. See "The duplicate queue" in `docs/features/mcp-server.md`. The page and the API share `Services::DuplicateCandidates::PairRecords` to load each pair's records and summaries. On the resolved tabs the page takes a `via` filter (`admin_ui` or `api`, links All / Admin page / API); it has no effect on Pending.

### Who reviewed a decision, and through what

`match_decisions.reviewed_via` (`admin_ui` or `api`) records the surface that reviewed a decision, next to `reviewed_by_id`. `MatchDecision#review!` reads `Current.acting_via`, so the decisions a reject cascades to are stamped the same way. The page's "Reviewed via" filter (All / Admin page / API) applies to reviewed decisions only.

The API path is `/api/v1/admin/match_decisions` (list, show, `claim`, `skip`, `review`, `reject_link`), exposed as MCP tools; the page and the API share `Services::MatchDecisions::Filter`. The page also has a Copy prompt button. A confident AI "none of these" on a book is not flagged. `bin/rails books:match_decisions:unflag_confident_creates` (dry run; `APPLY=1` writes) clears the flag on pending high-confidence AI "none of these" book-finder decisions already in the queue, without marking them reviewed. See "The match decisions queue and identifiers" in `docs/features/mcp-server.md`.

## Author duplicate checks

An AI compares each author's whole book list and raises the books that look like one work as pairs
on the duplicate queue. It replaces the old sweep, which covered only the top 100 books. The check merges nothing and
edits nothing: it only raises pairs, and an agent or a person works them from `/admin/duplicate_candidates`. The import finder
also asks the same kind of question before it creates a book (the author list check, in "The four stages").

**What a check does** (`Services::Books::AuthorDuplicates::CheckAuthor`, run by
`Books::AuthorDuplicates::CheckAuthorJob` on the `author_duplicates` queue):

1. A name with no Latin letter gets a Latin spelling from the AI (`LatinNameTask`), kept on the
   author's `books_author_duplicate_checks` row as `latin_key`.
2. `Group` finds the other author records that may be the same person: those sharing a name key
   or the Latin key (at most 30 records including the author itself, the ones with the most books), skipping places, placeholders and
   pairs already dismissed. If there are any, the AI (`GroupSameAuthorsTask`) says which are the
   same person, and the author records it is sure of are raised as `Books::Author` pairs.
3. `BookList` gathers every catalog book those records hold (none being rebuilt), ranked ones
   first. `Hints` adds evidence the AI sees beside the list: the same title, the same ISBN or ASIN,
   the same Goodreads work. `CompareBooks` asks the AI (`GroupSameBooksTask`) which books are one
   work. A list over 100 books is asked about in parts of 100, each focused on one slice, with the
   whole list in every call.
4. `RaisePairs` raises each group through `DuplicateCandidates::Flag`, source `author_check`. Only
   `high` and `medium` confidence groups are raised. `low` ones are kept on the check row
   (`low_confidence`) and not queued. Each group is walked in preference order and each member is
   paired with the first earlier member it was not ruled "not a duplicate" with. `Flag` never
   reopens a merged or dismissed pair. The AI's reason, its confidence and the hint kinds go in
   the pair's `evidence`.

A failed AI call leaves the author due and raises in the job, so Sidekiq retries it (twice; the scheduler tries again after 6 hours). A
check takes about 26 seconds of AI time on average on the test cases.

**When an author is due** (`DueAuthors`). A never-checked author is due when it holds at least
two books, counting the books of records sharing its name, or when its name has no Latin letter.
A checked author is due again when it holds a book its last check did not see, or shares a name
with a record the last check did not see. Losing a book does not make an author due. The snapshot
is taken before the lists are read, so a book that arrives during the check leaves the author due.
An author whose last attempt did not finish is held back for 6 hours. The due query takes about
3.5 seconds on production (24,611 due authors on 2026-12-16); keep its shape (see the comment in
the file). Best first: ranked authors by rank, then authors with a ranked book, then the most
books.

**Failure brake** (`FailureBrake`). When 20 or more checks were attempted in the last hour and did
not finish, the scheduler queues nothing, queued jobs skip their author (it stays due) and the rake
`check` command queues nothing. `status` prints the count as `checks failing in the last hour`.

**Goodreads works.** `GoodreadsWorksJob` runs daily (06:40) and raises books Goodreads files as
one work under different authors, as `medium` pairs decided by a rule, not the AI. The query takes
about 6 seconds on production. A pair already on the queue in any state is left alone.

**Settings and commands.** `BOOKS_AUTHOR_DUPLICATE_CHECKS_ENABLED` (`1` or `true`) turns on
`SchedulerJob` and the Goodreads job. Both do nothing without it. The scheduler runs every five
minutes and, once the queue holds fewer than 100 jobs (`low_water`), queues the 300 best due
authors (`batch_size`). Both are in `config/initializers/author_duplicates.rb`. There is no limit
on how many pairs may wait on the queue: it is meant to fill. The rake commands work with the
setting off:

- `bin/rails "books:author_duplicates:check[<count>]"` queues the best `<count>` due authors;
  `check[<author slug>]` queues one author.
- `bin/rails books:author_duplicates:status` prints authors checked, authors due, and the pairs
  raised, by state, with the share of resolved pairs that were dismissed (pairs a rule raised from
  Goodreads data get their own line), and the checks failing in the last hour.
- `bin/rails "books:author_duplicates:import_matches[<days>,<how many>]"` lists the imports the author list check matched to a book
  we hold (see "The four stages").
- `bin/rails books:author_duplicates:evaluate` scores the check against the saved cases with real
  AI calls (`SET=sample` or `SET=dismissed` for one set). It is a tool for tuning the prompt.

`match_decisions` rows with `verify: true` written by the retired sweep are history and stay; the
audit page hides them by default. Rollout steps: `docs/launch-todo.md`, section 4, step 40.

Stored names still matter to the importer: its exact source compares a normalized query against
the stored value, so a row not yet normalized is invisible to it. Run
`bin/rails books:normalize_names:apply` (see "Stored-name normalization" below) before relying on
that source. The checks do not wait for it: they compare author name keys, which are computed with
the same normalizer, and normalized title forms.

## Stored-name normalization

`Services::Books::NormalizeStoredNames` rewrites every stored book title and author name the
save-time normalizer (`QuoteNormalizer` then `NameNormalizer`) would still change, so the exact
source's `lower(title)` comparison can see rows written before that normalizer existed (author
names no longer depend on it: `name_keys` run the same normalizer when they are computed); it also rewrites `alternate_names`/`alternate_titles` entries the same way and saves a
row whose only defect is in one of those lists, which the report's counts do not include.
`bin/rails books:normalize_names:report` is read-only; `bin/rails books:normalize_names:apply`
saves the changed rows through the model callbacks and flags a `bulk_verify` pair for an author
whose folded name (or a folded alternate name that only now changed) equals another author's, for
a book whose folded title, or a folded alternate title that only now changed, equals another book's
**by an author of the same name** (a book with no authors is never checked), and for a book
whose authors were only made equal by an author rename, checked against the rest of the catalog
without the book itself being saved. Only values the run changed are checked, because the finder
counts alternate titles and alternate names as agreement. The report's "whitespace only" bucket also holds the
handful of rows whose only change is a quote fold (for example the `U+00B4` rows; any row whose
only defect was a curly quote lands there too), because the report classifies each row as
NFKC-or-not and `QuoteNormalizer` folds these before the NFKC step runs. See
`docs/data-quality/books-normalizer-effect.md` for the measured counts.

After deploying the redesign, run `ANALYZE` on the seven tables carrying `lower()` expression
indexes (`books_books`, `books_authors`, `music_albums`, `music_artists`, `music_songs`,
`games_games`, `games_companies`) -- they have no statistics until the first analyze, and
without them the planner can pick a full scan over the expression index regardless of the
query shape below. Confirm with `EXPLAIN` that the exact source's query uses
`index_books_books_on_lower_title`:

```ruby
sql = Books::Book.where("LOWER(books_books.title) = ?", "war and peace").distinct.select(:id).to_sql
ActiveRecord::Base.connection.execute("EXPLAIN (ANALYZE, BUFFERS) #{sql}").each { |r| puts r["QUERY PLAN"] }
```

## Adding a domain

Subclass `FinderBase`, implement `model_class` and `candidate_sources(query)`, and override
the hooks the rules and the prompt need: `ranking_configuration_class`, `creators_required?`,
`query_title`, `query_creators`, `query_year`, `record_creators`,
`record_creator_alternate_names`, `record_year`, `record_extra_evidence`, and
`domain_guidance` (prompt text). `describe_query` and `describe_candidate` have sensible
defaults built from those hooks.
