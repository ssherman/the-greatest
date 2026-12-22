# Books author enrichment

Gives a `Books::Author` the data a person would look up by hand: identifiers, birth and death
years, gender, nationality, alternate names, a Wikipedia link, and a house-style AI description,
resolved through Wikidata first, then through VIAF when Wikidata finds no person, and never by
searching Wikipedia. Every choice of an external record is a recorded decision, visible on the
books admin audit pages, and every value it writes is traceable to the run that wrote it.

Spec: `docs/superpowers/specs/2026-09-27-books-author-importer-design.md` §3-§10, §12, §13, §14. See
also `docs/features/wikimedia-clients.md` for the Wikidata/Wikipedia clients themselves,
`docs/features/viaf-api-client.md` for the VIAF client the VIAF step below consumes, and
`docs/features/import-finder.md` for the audit pages and the `MatchDecision` machinery this
reuses.

## The workflow today

The author steps run as one workflow, `books.author_enrichment`, on the Postgres-backed engine
described in `docs/features/enrichment-workflows.md` (tables, step states, recovery, the admin
"Enrichment runs" card, `workflows:stuck`). The steps are the same services as before; what changed
is that no step enqueues its successor. The coordinator decides what runs next from rows in Postgres,
so a lost Sidekiq message is recovered by the every-minute sweep instead of stranding the chain.

```
Book import (DataImporters::Books::Book::Importer)
  Providers::OpenLibrary, Providers::Authors
      each author through the author importer with BOOK_STEP_PROVIDERS ([:open_library]);
      the ids of authors this import created are collected
  (the book and its book_authors rows are saved)
  Providers::Enrichment         BookEnrichment.start: an author run for each author this import
                                created, and one book run whose book_facts waits on the ones
                                linked to the book
Direct author import (DataImporters::Books::Author::Importer)
  Providers::OpenLibrary, then Providers::Enrichment (plans an author run)

books.author_enrichment         one run per author; one active run at a time
  wikidata             EnrichFromWikidata                                       (author_chain)
  viaf                 EnrichFromViaf        runs on a Wikidata miss, or when the run starts here
  wikidata_via_viaf    EnrichFromWikidata    forced, once, for a QID VIAF found that needs no review
  author_facts         EnrichAuthor          waits on RELEASES of the three above
  author_facts_late    EnrichAuthor          only if the follow-up Wikidata run finished after
                                             author_facts started (fills blanks only)
  author_facts' on_terminal: Books::Authors::EnrichJob.hand_off -- the transitional legacy
                       hand-off of the books waiting for this author, on success and on exhausted
                       retries alike. A later PR removes it.
```

Run options travel with the run, so the choice is made once, at the start. `allow_research` is on
for an import and off for the backfill; `refresh` forces Wikidata (and the VIAF fetch) to ignore
what was already processed; `start_at: "viaf"` plans the Wikidata step as `not_requested`, which is
how the backfill retries a VIAF step that never finished; `skip_ai_if_ran` skips `author_facts` when
the ledger shows the AI step already ran this era (the VIAF retry for an author whose chain was
partly done). The entry points are the author importer's `Providers::Enrichment`,
`Services::Books::Authors::Backfill`, `Identifiers::AdminWrite`, `RejectExternalLink` (which supersedes any active run,
inside its own transaction) and `BookAuthors::Edit.add`, whose first-book trigger (`initiated_by: "first_book_link"`) fires
only for an author with no other books and no run. `WikidataJob`, `ViafJob` and `EnrichJob` survive only as shims that plan
a run from a message already in Sidekiq (`EnrichJob` plans a run with only `author_facts`), and
`EnrichJob.hand_off` is still called by `author_facts`' `on_terminal`.

**VIAF patience.** The chain never waits on VIAF. A VIAF *pause* (a Cloudflare block, VIAF's 429, or
the day's budget running low: `Viaf::Exceptions::Paused`), or a turn in `Viaf::Schedule`'s line more
than `Workflows::Books::Steps::Viaf::CHAIN_PATIENCE` (600 seconds) away, makes the VIAF step answer
`Outcome.wait(..., release: true)`. A released step satisfies the `release` edge `author_facts`
waits on, so the AI step runs now while the VIAF step keeps its place in the line; VIAF's facts land
as fills when its turn comes, and a QID it finds then still triggers `wikidata_via_viaf` and, if the
AI step started before it, `author_facts_late`. A busy pace hit on the step's own turn only delays
that turn. A step not yet in the line joins it whenever anyone is already waiting, without spending
a VIAF call to find that out.

A VIAF match flagged `needs_review` never sends the author back to Wikidata: the stamped id stays
as VIAF's own, flagged fact rather than evidence for a certain Wikidata match.

**The book importer starts the author runs itself.** A book import runs the author importer without
its async provider, collects the authors it created (`ImportResult#created?`), and
`Providers::Enrichment` plans their author runs with `Workflows::Books::BookEnrichment.start`. It runs
after the importer has saved the book and its `book_authors` rows, so the Wikidata and VIAF steps
always see the book among the author's titles. The book run is planned in the same call, so its
`book_facts` step waits on the `author_facts` step of every created author linked to the book from
the first moment; there is no window in which a fast author run could finish before the book's wait
is recorded. `Providers::Enrichment` does nothing, and reports failure, for a book that was never
persisted.

An author an admin has flagged `exclude_from_rankings` is skipped by every step without an
external or model call: a `skipped` ledger row with reason `placeholder`.

**One Unknown author.** A book with no known author is credited to the author named "Unknown"
(`Services::Books::Authors::UnknownAuthor.canonical`: the "Unknown" with the most books). The author
finder maps every placeholder name onto it before any search or AI call: "Unknown", "Unknown Author",
"Anonymous", and "Anon", ignoring case, spacing and a trailing period. So an import never creates a new
"Anonymous" author, and no author run starts for one. Before this, the AI match judge read each
"Anonymous" as a different person, and each one got its own record and an AI biography. "Various"
(anthologies) and place names used as authors ("China" for the I Ching) are not placeholders.
`bin/rails books:authors:merge_unknown` lists the placeholder authors that already exist, and `APPLY=1`
queues `Books::MergeUnknownAuthorsJob` to merge them through `Books::Author::Merger`. It drops the
descriptions they brought, whatever their source, and asks for one author ranking refresh. Their
identifiers (Open Library keys) and any alternate names move onto Unknown, as in any author merge. An
admin Re-check of a placeholder decision runs the full finder and records a decision. It repeats after each legacy sync
(`docs/launch-todo.md` section 3), because the sync brings legacy authors over without the finder.

## Resolution

`Services::Books::Authors::ResolveWikidata.call(author:, refresh: false)` answers one question:
which Wikidata person is this author, or none. It never writes to the author; it only picks a
candidate and records a `MatchDecision`.

**Three candidate stages, with early exit** -- a stage whose rule decides ends the run without
running the later stages:

1. **Held id.** If the author already holds `books_author_wikidata_qid`, that item is fetched and
   checked (identifiers are evidence, not verdicts).
2. **Id bridge.** One `by_statements` query over every identifier the author holds (Open Library
   P648, VIAF P214, ISNI P213, LC P244).
3. **Name search.** `search` on the author's name and up to two alternate names, top 10 each.

**Persons-only filter.** Every candidate found in any stage is fetched and filtered to items
whose P31 (instance of) includes human (Q5), pseudonym (Q61002), collective pseudonym
(Q16017119), or human whose existence is disputed (Q21070568, how Wikidata types Homer). An item's
names are its English label, else its all-languages (`mul`) label, plus its English and `mul`
aliases: Wikidata now keeps many people's names only under `mul` (Victor Hugo's item has no English
label). Everything else -- books, series, lists, movements, fictional characters sharing the
author's name -- is dropped and logged with its own P31, never shown to the AI step.

**Rules 1-3, then the AI:**

| Rule | Outcome |
|---|---|
| Held item is a person whose name and years agree | matched, `identifier`, `certain` |
| Exactly one person reached through the id bridge, name and years agree | matched, `identifier`, `certain` |
| Exactly one person named like the author, no year conflict, sharing a work title with ours | matched, `rule`, `high` |
| No person among the candidates at all | unmatched, `rule`, `high` |
| Anything else | the AI selects |

The AI step is `Services::Ai::Tasks::Matching::SelectExternalRecordTask`, the same "select one or
none" shape as the import finder's `SelectCandidateTask`, shown at most 6 candidates ordered by
identifier hits, then shared titles, then exact name, then sitelink count. It is told to select 0
unless the evidence ties the person to writing these books: a matching work, a shared identifier,
or life dates that agree together with a description or occupation that shows a writer. A shared
name alone, or a shared name and matching dates without anything else, is treated as someone else.

**Year conflict**: both sides have a birth year, or both have a death year, and they differ by
more than one. It blocks every rule (1 through 3) and is shown to the AI as a flag on that
candidate.

**Name folding.** A name match compares `NameNormalizer` + `QuoteNormalizer` output, further
folded to remove case and diacritics (NFD, strip combining marks), so "Gabriel Garcia Marquez"
and "Gabriel García Márquez" are the same key.

**A held id that Wikidata has since merged into the matched item** (a redirect) is treated as the
same person, not a conflict -- the current id is stamped beside the old one. Any *other* live
QID the author already holds, that the resolution did not reach as the matched item, is a
conflict: nothing from that run is applied (see "held-QID conflict" below), and the decision is
flagged for review.

**`needs_review`** is set when the decision was decided by the AI fallback (the AI call itself
failed) or when it is a *matched* decision whose confidence is `medium` or `low`. An unsure "no
match" is not flagged: it wrote nothing, so there is nothing to confirm (Shane, 2026-12-05). After
a run records, the author's older pending *unmatched* decisions of the same finder leave the queue
(`Services::MatchDecisions::Supersede`); a matched decision is never superseded, only review takes
one out. An OpenAI rate limit during the AI step raises `Services::Ai::RateLimited` and records
nothing, instead of a fallback; the workflow step then waits 60 s plus jitter and does not use an
attempt. A rule that would otherwise land at `high`
confidence is downgraded to `medium` -- and so, for a matched decision, flagged for review (a
no-match decision downgraded this way stays out of the queue) -- when a source it depended on
(for example the `works` SPARQL query) failed partway through the run. A labels failure is recorded
in the decision's `sources_failed` too (`wikidata_labels`), but it only ever downgrades a
confidence the AI itself saw: the labels a rule-decided run fetches are only for the audit-page
snapshot, built after the rule has already decided, so they come too late to touch its confidence.

The one-time command `bin/rails books:authors:clear_decision_queue` (dry run; `APPLY=1` applies)
cleans up decisions recorded under the old rule (`Services::Books::Authors::ClearDecisionQueue`). It
unflags pending Wikidata and VIAF unmatched decisions that were not a fallback, and fallbacks a
newer decision of the same finder has superseded. It re-runs each author whose latest decision of a
finder is a still-pending fallback (an old pending fallback under a newer decision does not count),
from the Wikidata step, or from the VIAF step when only VIAF's latest decision is a fallback, leaving
out authors with a running enrichment. Wikidata re-runs are paced at `Backfill::SPACING`; VIAF re-runs
start at once and wait their turn on the VIAF line. It never touches a matched or reviewed decision, and
is safe to repeat.

Every run, whatever it decides, writes one `MatchDecision` (`finder` =
`Services::Books::Authors::ResolveWikidata`) and is visible on the books admin audit pages as a
**Wikidata link** decision. It is registered as a `DataImporters::FinderRegistry` entry of kind
`:external_link`: same audit trail as an import finder, but with no `ImportQuery`, no merge
action, and no re-check button, because it is not deciding "is this in our catalog" -- it is
linking an existing record to an outside source.

## What gets filled

`Services::Books::Authors::ApplyWikidata` fills blanks only. It never writes `name` or `kind`,
and nothing overwrites a populated field -- a disagreement is recorded as a conflict on the
ledger and left alone.

| From Wikidata | Written to | Notes |
|---|---|---|
| Item id, P214 (VIAF), P213 (ISNI), P244 (LC), P648 (Open Library), P2963 (Goodreads), P7400 (LibraryThing) | `identifiers` | Every best-rank Open Library value is stamped, since Wikidata often carries several for one person and each helps the import finder. The other identifier types are single-valued: a stored value that disagrees with Wikidata's is recorded as a conflict, not overwritten. |
| P569 / P570 | `birth_year` / `death_year` | Only at year precision (9) or finer; decade/century precision, disagreeing best-rank values, `somevalue`, and BCE dates are recorded but not applied. |
| P21 | `gender` | male, female, trans woman -> female, trans man -> male, non-binary; anything else recorded, not applied. The legacy AI's `unspecified` counts as blank, so Wikidata can fill it. |
| Label (English, else `mul`), English and `mul` aliases, P1559 (native name), P742 (pseudonym) | `alternate_names` | Union after normalization, author's own name excluded, capped at 20 *added* per run. |
| P27 (citizenship) | `books_author_countries` | Through `CountryLookup` (below); fills only when the author has no countries at all yet -- it is an all-or-nothing gate, not per-country. |
| English sitelink | `external_links` | See "Wikipedia" below. |

**Only best-rank statements count**, everywhere a fact comes from Wikidata: the preferred-rank
statement when the item has one, otherwise the normal-rank ones, never a deprecated one. This is
`Wikidata::Distiller#best`, applied before any of the rows above are even considered. A deprecated
Open Library key never reaches `ApplyWikidata` at all, so it is neither stamped on an author nor
usable as evidence that a candidate shares an identifier with ours (§Resolution) -- Tolstoy's
`OL7555476A` is a real example of a deprecated-rank Open Library key on Wikidata that this
filtering excludes on both sides.

**Alternate names are compared case-folded only, not diacritic-folded.** `ApplyWikidata` runs each
candidate name through the same normalizer the app uses when saving any name (quote folding first,
then NFKC -- quote folding has to come first because NFKC turns a stray U+00B4 acute accent into a
space plus a combining accent) and then folds case for the *comparison* against names already
stored -- so "García" and
"Garcia" are treated as different spellings and both can end up in `alternate_names`. Diacritic
folding only happens in the resolver's own name matching (`ResolveWikidata`'s `name_key`, used to
decide whether a Wikidata label *is* the author's name), never here. Whatever a run actually adds
to `alternate_names` is recorded in the ledger's `alternate_names` fact in that same
normalized-but-accented form -- the ledger and the column never disagree about what was written.

**Identifier collisions become duplicate pairs.** If a value Wikidata offers is already held by a
*different* author, nothing is stamped on the current author; instead
`Services::DuplicateCandidates::Flag` raises an `external_key_collision` pair between the two
authors, the same mechanism the import finder itself uses.

**A held-QID conflict applies nothing.** If the author already holds a Wikidata id other than the
one this run matched (and it isn't one Wikidata has since redirected into the matched item), the
whole apply step stops after recording that one conflict -- no identifiers, years, gender,
alternate names, or countries are written for that run, and the decision is flagged
`needs_review`.

Every fact -- applied or not -- is recorded in the ledger (see below), including the reason it
was not applied: `already_set`, `conflict`, `null`, `no_match`, `held_by_other`,
`held_qid_conflict`.

## Wikipedia

`Services::Books::Authors::LinkWikipedia` only runs for a matched item, and only reads the
matched item's own English sitelink -- never a search. Wikidata permits at most one article per
item per wiki, so an item's sitelink is, by construction, about that item.

1. Fetch the lead through `WikipediaLead.fetch` (read-through `external_records`).
2. **Item-back check.** The fetched page must report the same `wikibase_item` back. If it names a
   different item, the link is not used.
3. **Disambiguation check.** A page carrying a `disambiguation` pageprop is not used either.
4. On success, add an `ExternalLink` (`source: wikipedia`, `name: "Wikipedia"`) to the author,
   found or created by URL.
5. The lead's plain-text extract is kept as evidence for the future AI description step
   (`external_records`, source `wikipedia`, keyed `en:<page id>` so a page rename does not break
   the cache) and is **never displayed on the site**.

## Legacy Wikipedia cleanup

`Services::Books::Authors::CleanLegacyWikipedia` checks any existing `wikipedia`-source,
non-deprecated description on the author whenever a Wikidata run completes (matched or not):

- **Kept** when its `source_url` resolves (by page-props lookup, following redirects, in
  whatever language the URL names) to the same Wikidata item the author was just matched to.
- **Deprecated** (rank set to `deprecated`, not deleted -- reversible) when the item differs, when
  the URL cannot be parsed, or when the author could not be matched to any Wikidata item at all.

This exists because the legacy descriptions came from a text search and are frequently the wrong
page (see `docs/features/wikimedia-clients.md`). It only ever touches descriptions that already
exist -- a freshly created author has none, so this logic runs but does nothing until the
backfill (increment 6) walks the existing 71k authors. Checked against the current development
database: all 8,218 legacy Wikipedia descriptions on authors are ordinary
`en.wikipedia.org/wiki/...` URLs (548 percent-encoded), at most one per author, and none is
displayed today (every one of those authors has a higher-priority description already).

A description deprecated only because an earlier run matched no one (`author_unmatched`) is judged
again when a later run matches. That later run is usually the forced one after VIAF found the
item. If the page is the matched item's article, the description goes back to normal rank (verdict
`restored`); otherwise it stays (`left_deprecated`). Rejecting that match deprecates a restored
description again.

## VIAF

`Services::Books::Authors::ResolveViaf.call(author:, refresh: false)` runs only after a Wikidata
run ends `unmatched` -- a matched author gets its VIAF id from Wikidata's P214 and VIAF is never
called at all. It answers the same question as `ResolveWikidata`: which VIAF person is this
author, or none.

**Two stages, the first that decides ends the run:**

1. **Held id.** Every `books_author_viaf` identifier the author already holds is fetched. A held
   cluster whose name and years agree with ours matches, `identifier`, `certain` -- the same shape
   as Wikidata's held-item stage.
2. **Search.** One `Viaf::Client#suggest` call on the author's name. VIAF's AutoSuggest answers
   with several rows per cluster -- a plain heading, one carrying dates, one carrying a
   description, translated forms -- so `ResolveViaf` groups rows by VIAF id into one candidate
   each before judging anything (see `docs/features/viaf-api-client.md`).

**The rule**: exactly one candidate has a heading equal to the author's name (or an alternate
name) *and* a birth year within one year of the author's own. Its cluster is then fetched and must
still be a person carrying one of the author's names, with no year conflict -- `matched`, `rule`,
`high`. The name is checked again because the match so far rests on an AutoSuggest row, and a stale
suggestion or a redirected id can lead to someone else. No person at all among the
candidates is `unmatched`, `rule`, `high` -- whether because none of the AutoSuggest rows names a
person to begin with, or because every one of the (up to three) fetched clusters turns out not to
be one. Anything else fetches up to three clusters (`MAX_FETCHED`), ordered by held id first, then
a matching heading, then no year conflict, then the most contributing libraries, and hands them to
`SelectExternalRecordTask`, whose guidance also covers VIAF's duplicate-cluster problem: VIAF often
holds the same person as two clusters (one heavily catalogued, one nearly empty), and the AI is
told to prefer the more-catalogued one rather than treat that as a tie.

**A cluster naming a rejected Wikidata item.** A cluster found only by name search whose own
Wikidata link is a Wikidata item rejected for this author is dropped as the same rejected person. The
author's held VIAF id is exempt, whatever its source: a wrong Wikidata item reached through the held
cluster's pointer says the pointer or the item is wrong, not the VIAF record, so a Wikidata reject (or a
VIAF restore) does not make the next forced run lose the VIAF evidence. Only the VIAF id's own reject
drops a held cluster (spec 2026-12-21-author-link-reject-fixes-design.md). A VIAF restore
(`RestoreExternalLink`) starts its re-run at the VIAF step (`start_at: "viaf"`): a run from the top
skips VIAF whenever the Wikidata step matches, so the VIAF facts the reject reverted would never come back.

**A cluster VIAF no longer serves** (a 404, or a withdrawn/abandoned record) is dropped as a
candidate rather than ending the run; it is recorded on the candidate and in `sources_failed`,
which caps what would otherwise be a `high`-confidence verdict (matched or unmatched) at `medium`
-- and so flags a matched decision `needs_review`; an unmatched decision capped at `medium` is not
flagged and stays out of the queue -- the same downgrade Wikidata applies when a source it
depended on fails partway through a run.

A VIAF decision is flagged `needs_review` by the same rule as Wikidata's: an AI fallback, or a match
at `medium` or `low` confidence. A no-match is otherwise not flagged. After a run records,
`Services::MatchDecisions::Supersede` takes the author's older pending unmatched VIAF decisions out
of the queue. An OpenAI rate limit raises `Services::Ai::RateLimited` and records nothing; the VIAF
step then waits 60 s plus jitter, keeps its place and does not release the AI step.

Every run, whatever it decides, writes one `MatchDecision` (`finder` =
`Services::Books::Authors::ResolveViaf`), visible on the audit pages as a **VIAF link** decision,
registered the same way as the Wikidata link (`DataImporters::FinderRegistry`, kind
`:external_link`).

**`Services::Books::Authors::ApplyViaf`** fills blanks only, through the same `FactSheet` the
Wikidata step uses:

| From the VIAF cluster | Written to | Notes |
|---|---|---|
| VIAF id, ISNI, LC, a Wikidata id (a bare `Q`-number) from the cluster's sources | `identifiers` | |
| Birth/death date | `birth_year` / `death_year` | Only when `dateType` is `lived` (a "flourished" span is not a birth or death) and the year is not BCE. VIAF's unknown markers -- `deathDate: 0`, the string `"0"`, and a partial date such as `"18XX"` -- are read as no year at all by `Viaf::Person#year_from`, so they are recorded `null`, never as a conflicting `0`. A cluster that names a Wikidata item leaves the years to the Wikidata run that follows (`wikidata_linked`): VIAF can merge two people, as Sarah Morgan's cluster carried another Sarah Morgan's 1948–2013. A death year more than two years before one of the author's own books first appeared is recorded as `before_books`, not applied. |
| Gender code `a`/`b` | `gender` | `u` (unspecified) is left unmapped, so it fills nothing -- the same "record, don't apply" treatment as any code `ApplyViaf` does not recognise. |
| Nationality codes | `books_author_countries` | Through `CountryLookup#from_iso` (an instance method). Fills only when the author has no countries at all yet -- the same all-or-nothing `FactSheet#countries` gate every source shares, not a rule specific to this one. |
| Main headings, inverted to natural order at the comma | `alternate_names` | Only a heading entered under a surname (`surname_first == true`, see `docs/features/viaf-api-client.md` for where that flag comes from) is turned into an alternate name at all -- "Willingham, Stacy" becomes "Stacy Willingham". A forename heading ("Marcus Aurelius, Emperor of Rome") is skipped here entirely, since inverting it would be wrong -- `ResolveViaf` shows it to the AI as written, but `ApplyViaf` never adds it as an alternate name. A heading with no entry-order indicator at all (nil -- BnF's UNIMARC style, for example) is skipped the same way, and so is a surname-entered heading with no comma in it ("Willingham Stacy"): there is no inversion to perform, so `ViafNames.natural` returns nil and it is dropped too. The Wikidata-built heading (source `WKP`) is skipped, and so is any heading that only reorders a name the author already has ("Mo, Yan" is Mo Yan, not "Yan Mo"). Latin script only, at most 10 added per run. |

**A held VIAF id that differs from the matched cluster applies nothing.** The whole apply step
stops after recording that one conflict (reason `held_viaf_conflict`) -- no identifiers, years,
gender, alternate names or countries are written for that run -- and the decision is flagged
`needs_review`, mirroring Wikidata's `held_qid_conflict`.

**When the cluster names a Wikidata item `ApplyViaf` newly stamps, and the VIAF decision itself
does not need review**, the workflow's `wikidata_via_viaf` step runs -- a forced (`refresh`)
Wikidata run, because the earlier Wikidata miss already counts as processed, and it is a step with
no VIAF successor, so a second miss cannot send the author back to VIAF. An id the author already held, one another
author holds, or one that conflicts sends nothing. A VIAF match `needs_review` (a match at `medium` or
`low` confidence, whether chosen by the AI or capped by a failed cluster) also sends nothing: a Wikidata run at that
id's held-id stage would treat the stamped id as independent evidence and record a `certain`
match, turning an uncertain VIAF pick into a certain Wikidata one. The stamped id stays as VIAF's
own, flagged fact.

**Pacing.** `Viaf::Client` is what `ResolveViaf` calls through: `suggest` (AutoSuggest, cached a
day) and `cluster` (the VIAF cluster fetch, itself cached in `external_records` regardless of
outcome), both behind `Viaf::Gate`. The gate closes every VIAF call -- held-id fetches included --
for one hour after a Cloudflare block, doubling on each repeat up to a day; a real VIAF answer
(one carrying budget headers) resets that doubling. It also closes for an hour whenever fewer than
50 of the day's requests are left, and for an hour on an HTTP 429 (VIAF's own rate limit, distinct
from the Cloudflare block), on the same clock as the low-budget pause so a 429 never shortens a
longer block already running. Either way `Viaf::Client#get` raises
`Viaf::Exceptions::RateLimited` -- a 429 reschedules the same way rather than being recorded as a
`viaf_error` failure. A job not yet in `Viaf::Schedule`'s line joins it whenever anyone is already
waiting (`Schedule#horizon`), without spending a VIAF call to find that out. The line is a Redis
hash shared by every worker, and each new start is `SLOT_SECONDS` (300, sized to VIAF's daily
budget rather than its per-minute pace) after the last one handed out, and never earlier than the
wait VIAF itself asked for -- the floor that pushes the whole line out past a pause. A pause (the
gate closed, or a 429) sends the job to the back of the line. A busy pace hit on the job's own turn
(`in_line`) only delays that turn, by VIAF's `retry_after` plus jitter, and resumes from the
suggestions and clusters already stored rather than losing the author's place in the line -- one
author can need more requests than a minute's pace allows. A backlog of waiting authors therefore
each gets one turn, in order, instead of every job retrying on the same short delay. When VIAF is
paused, or a step's turn is more than `Workflows::Books::Steps::Viaf::CHAIN_PATIENCE` (600 seconds)
away, the step releases itself and the AI step runs at once (see "The workflow today"); VIAF's
facts land as fills whenever that turn comes. The line logic itself lives in that step now, moved
from `ViafJob` unchanged. A redirect hop is the one
exception to all of this: resolving a merged cluster, it waits for its own pace slot instead of
raising, for up to about a minute, since a hop that has already spent its 301 cannot be rescheduled
without just repeating it.

**A rescheduled run repeats nothing it does not have to.** AutoSuggest answers are cached a day,
so a re-run's `suggest` call is free the same day. An ordinary (`refresh: false`) run also reads
every cluster it already stored from `external_records` -- `Viaf::Cluster` keeps *every* cluster
it reads, chosen or not, unlike Wikidata's resolver, which stores only the item it ends up
selecting -- so a run interrupted partway through resumes from where it left off, spending a
request only on the cluster it had not yet fetched. A forced (`refresh: true`) run would otherwise
refetch a cluster on every attempt regardless of whether it already has it: `Viaf::Client#cluster`
downgrades `refresh` to `false` for any cluster fetched within the last day (`REFRESH_WINDOW`), so
its rescheduled attempts read what an earlier attempt of the same run already fetched and spend
their share of the pace on the cluster still missing, rather than refetching the same one or two
clusters forever (see `docs/features/viaf-api-client.md`'s Caching section).

At 1-4 requests for a held id (the cluster plus any redirect hops) and, for a search, 1 `suggest`
plus 0-3 cluster fetches (each with its own possible redirect hops) -- about 3-5 requests on
average -- the roughly-1,000-a-day budget covers about 200-300 authors a day -- ample for imports,
with the backfill's VIAF share running in the background over months.

## The AI step

`Services::Books::Authors::EnrichAuthor.call(author:, allow_research: true)` (spec §9), run by the
workflow's `author_facts` and `author_facts_late` steps (`Workflows::Books::Steps::AuthorFacts`).

**Skips.** A placeholder author, and an author with nothing left to fill: an AI or manual
description, a birth year, a gender other than `unspecified`, and at least one country. There is
no "already processed" check; the data rule already stops a run that could fill nothing.

**Input.** `Services::Ai::Tasks::Books::AuthorFactsTask` (the `standard` role) gets the name,
alternate names, what we already hold, up to 10 of our books (ranked first, with years), and the
records the author steps matched, read by `MatchedRecords` from the latest processed ledger row of
each step and its decision's selected candidate:
- Wikidata: description line, years, occupations, citizenships, works
- VIAF: headings, years (marked "active" when not a life span), nationality codes, occupations,
  works, contributing libraries
- the matched item's English Wikipedia lead (up to 8,000 characters), for facts only

A held identifier alone is never evidence; only a decision is. An author nothing matched gets a
line saying so, telling the model not to assume a better-known namesake.

**Research.** Web search (the `research` role) runs only when neither Wikidata nor VIAF matched,
`allow_research` is true, and the model did not recognize the author or knew them poorly. It
counts against the shared `config.x.ai.research_daily_cap`. A low-confidence knowledge answer
about to be researched is recorded as `deferred`, not applied.

**Applying** (`ApplyAuthorFacts`, fills blanks only through `FactSheet`):
- `birth_year`, `death_year`: Common Era, no later than this year, and checked against the *other*
  year -- the one already stored, or else the one the model itself reported -- so death cannot
  land before birth; a self-contradictory pair leaves both years out. A `low`-confidence year is
  caught before that check runs, so `low_confidence` takes precedence over `invalid`. A death year
  more than two years before one of the author's own books first appeared (`FactSheet#death_year`,
  `AuthorProfile#latest_published_year`) is recorded as `before_books`, not applied.
- `gender`: male, female or non_binary; `unspecified` counts as blank
- countries, from the reported nationalities through `CountryLookup.from_text`, only when the
  author has none
- the description, as `ai_generated`, only when the author has no AI description yet
- any other fact the model gave `low` confidence is recorded as `low_confidence`, not applied

**The description.** One paragraph of at most 110 words in the house style, only as long as the
facts support -- as few as 20 for an author little is known about, never padded -- not opening with
the author's name, at most one major prize, and never mentioning its sources or what is unknown
(the reviewer flags both as `meta_narration`, and padding as `repetition`).
`Services::Books::DescriptionCheck` runs the same em-dash, double-hyphen, URL, markdown-citation and
word-count checks it runs for a book, with a 20-word floor instead of 40 (`min_words:`), and, on top of
those, a copy check against the Wikipedia lead: words are letters, combining marks and digits (so
case, punctuation and quote styles cannot hide a copy), and a run of 8 consecutive words shared
with the lead fails as `copied`. A work title of at least 4 words (`MIN_EXEMPT_WORDS`) may appear
in both the draft and the lead without counting as copying (`exempt_phrases:`) -- `EnrichAuthor`
passes the author's own titles and the matched records' works as exempt phrases, since naming a
book is not copying. A description the model gave `low` confidence skips the review entirely and
is recorded as `low_confidence`, not reviewed. Otherwise, `AuthorDescriptionReviewTask` (the
`fast` role) reviews it for copied phrasing, an opening name, marketing and the style flags, is
told what the code check found, and rewrites it once. The rewrite is checked again; a second
failure is recorded as `rejected` and not written.

## Handing books on

When a book import creates an author and links it, the book's `book_facts` step waits on that
author's `author_facts` step (`Workflows::Books::BookEnrichment.start`), so the book's origin country
can come from its author's stored nationality. New imports no longer write the
`deferred_to_authors` deferral (`Services::Books::DeferredEnrichment`); the rows already written
by earlier imports are still handed on as below until a later PR removes the hand-off.

The `author_facts` step's `on_terminal` calls `Books::Authors::EnrichJob.hand_off`, which queues
`EnrichBookJob` for each of the author's books whose latest `books.book_facts` row is that
deferral, whether the step succeeded or failed for good. (`on_terminal` fires only when a worker
finishes or fails the step, so a step skipped by `skip_ai_if_ran` does not hand off; the AI step
ran in an earlier era and handed its books on then.) This is transitional: the book workflow now
waits on the author step directly (new imports plan that wait and write no deferral), so the hand-off
only serves deferral rows already in the database and goes away in a later PR. Only books that waited are handed on this way; the author's other books never are (Shane,
2026-09-30), so a bulk author run does not become a catalogue-wide book enrichment.

**A stuck chain (superseded).** This section used to describe how a chain of Sidekiq jobs could
strand a book: a job that exhausted its retries never reached `EnrichJob`, and a rate-limited job
waiting in Scheduled looked like a chain still running, so `books:enrich_missing` could not be
trusted until every `Books::Authors::*` job had drained. The workflow removes the cause. The state
is rows in Postgres, not messages in Sidekiq: a step whose message is lost stays `ready` and the
every-minute sweep dispatches it again; a worker that dies mid-step loses its lease and the sweep
reclaims it; a step that runs out of attempts is `failed` and released, so the AI step and its
`on_terminal` hand-off still run; a deleted or merged-away author has its run cancelled
(`target_gone`). What is left for a person is a step that is `failed`, or one even the sweep could
not move, and `bin/rails workflows:stuck` lists exactly those (`docs/features/enrichment-workflows.md`).

Two things from the old advice still hold. A book left behind is still found by
`books:enrich_missing`, which counts a deferral-only book as missing whatever descriptions it
already has (the Open Library provider can write one onto a brand-new book before a deferral was
ever recorded). And running it while an author run is still legitimately in flight enriches the
book before its new authors have countries; check for an active run first
(`WorkflowRun.running.where(workflow: "books.author_enrichment")`, the admin Workflows page, or the
"Enrichment runs" card) instead of Sidekiq's queues. A `WikidataJob` or `ViafJob` message still sitting in Scheduled
or Retry from before the workflow shipped only plans a run when it fires, so it no longer needs to
drain first.

## Countries

**`books_author_countries`** is a plain join table: `author_id`, `country_id`, a unique pair, two
foreign keys. `Books::Author has_many :author_countries` and `:countries` (through). A merge
carries the source author's rows onto the target (`Books::Author::Merger#merge_author_countries`,
find-or-create so a shared country never raises a uniqueness error mid-merge). The same merger
also carries the enrichment ledger (`#merge_enrichments`, repointing every row's `enrichable_id`),
so a survivor that absorbed an already-enriched duplicate counts as processed too -- see "The
ledger" below, for the Wikidata and VIAF ledgers alike. Every `MatchDecision` naming the author
moves with it too (`#merge_decision_subjects`) -- Wikidata's and VIAF's both, since neither names a
`record`, only the author as `subject`, which the shared `RecordMerge` step (it follows
`record_id`) never reaches, so the merger repoints `subject_id` itself directly
(`app/lib/books/author/merger.rb`).

**`Services::Books::CountryLookup`** is shared by books and authors (it replaced the old
`find_country` inline in `ApplyBookFacts`):

- `from_text(names)` -- an alias map for spellings that differ from what `Books::Country` already
  holds (the table's own duplicate names, plus a handful of `countries`-gem nationalities that
  differ from our spelling), then a case-insensitive name match.
- `from_iso(codes)` -- ISO code through the `countries` gem's nationality, then the text path
  (used by VIAF, increment 3).
- `from_wikidata(item_ids)` -- P297 (country code) through the gem, then the text path. States
  with no usable ISO code go through a small, explicit map of historical-state Wikidata items
  (Russian Empire, Soviet Union, Austria-Hungary, several defunct German and Chinese states, and
  so on), sized from a sample of 2,000 authors' Open Library-linked citizenship values (117 of
  883 had no ISO code). A handful of genuinely ambiguous states are deliberately left unmapped
  (Czechoslovakia, Cisleithania, Austrian Empire, Dutch East Indies) rather than guessed at.

**It never creates a `Books::Country`.** The table already carries junk from the legacy app's
`find_or_create_by!` ("Krakatoa", "Kaddish" are real rows). An unmatched value is returned as
unmatched and recorded on the ledger, never inserted.

**`data_migration:author_countries`** (`Services::BooksMigration::AuthorCountryMigrator`, runs
inside `data_migration:all` immediately after `:countries`) reads
`LegacyBooks::Author#nationality_text` (33,678 authors, 655 distinct strings), splits compound
values on `-`/`/` (`"Russian-American"` -> Russian + American) except a keep-whole list
(`"Austro-Hungarian"`), maps each part through `from_text`, and idempotently upserts the join
rows. A compound row already sitting in `Books::Country` (`"British-American"`) is never linked
to an author, on purpose -- the migrator always splits. A read-only dry run against the real
legacy data (2026-09-27): 33,678 authors -> 34,400 join rows, 0 missing authors, 288 authors
(0.86%) with at least one unmapped part (185 distinct unmapped parts). It is a repeating
migration step, not a one-off: production's books data is truncated and re-migrated more than
once before launch, and this task has to run every time, right after `:countries`.

## Rejecting a link

`Services::Books::Authors::RejectExternalLink.call(decision:, user:)` is the Reject link action on
a `ResolveWikidata` or `ResolveViaf` decision's audit page (spec §12), behind the same
authorization as the merge action's delete gate -- a reject removes data. It refuses an unmatched
decision, a decision from any other finder, and one already rejected, changing and queuing nothing.

**Rejected together.** A reject is about the person, not one record or one decision: every other
decision of the same finder that selected the same record for this author, and isn't rejected yet, is
rejected with it -- otherwise an older or newer decision for the same record would keep feeding it to
the AI step as evidence. A rejected VIAF run also takes every Wikidata decision that matched the
Wikidata id the VIAF run stamped, whether that decision's own selected key is that id directly or a
Wikidata merge later moved it on and the ledger recorded the original as `redirected_from` -- a
decision pulled in this way is rejected regardless of when it was recorded, since once the record is
banned for this author (`RejectedRecords`) every decision that ever chose it has to go. It does not
run the other way: rejecting a Wikidata decision leaves every VIAF decision alone, because a Wikidata
link reached through the VIAF record that turns out wrong says the Wikidata item is wrong, not the VIAF
record (spec 2026-12-21-author-link-reject-fixes-design.md). A swept-in decision's own run is reverted
just as if it had been rejected directly.

**What is removed.** For each rejected run, `RevertFacts` undoes what its ledger row recorded:
identifiers it stamped, years and gender still holding the value it wrote, alternate names and
countries it added, and legacy Wikipedia descriptions it deprecated, back to normal rank -- and a
legacy description the run restored (an `author_unmatched` deprecation a later match confirmed) is
deprecated again. A value changed since is a person's, and stays. On top of that, the record's own
id (the QID for Wikidata, the VIAF id for VIAF) and the Wikipedia article link it named are removed
whoever added them -- even when the run found them already set, since they name the rejected
record itself rather than something it merely filled in. A Wikidata run reached through a merge
keeps the superseded id `ApplyWikidata` found already held, alongside the canonical one it stamps
(recorded as `redirected_from`); that superseded id is removed the same way, since it still names
the rejected item.

**The AI step.** A `books.author_facts` run that used a rejected record as evidence is reverted too:
its applied years, gender and countries go when unchanged since, the same as any other run, because
those values came from the wrong person's records. When one of the influenced runs wrote the
author's current AI description, that description is deprecated rather than deleted, the same as a
legacy Wikipedia description.

**The re-run.** Rejecting plans an author workflow run with `refresh: true`, which carries the
refresh down to VIAF on a miss the same as any other forced re-run. It **supersedes** any run already
active for the author (that run's unfinished steps are skipped `superseded`), because refusing would
block a reject for as long as a VIAF turn takes, and a second reject is refused as already
rejected. The plan rows are written inside the reject's transaction, last, with the Wikidata step's
`run_after` ten seconds out (`RERUN_DELAY`); only the dispatch waits for the commit. A reject
therefore never commits without its re-run, and a Redis outage can no longer fail the reject: a
dispatch that is lost is picked up by the recovery sweep.

**Never again.** `RejectedRecords` means a rejected record is never offered as a candidate by either
resolver, and `FactSheet#stamp` refuses to put its id back on the author, so the forced re-run cannot
re-select or re-stamp the record it just lost. A rejected Wikidata record is its key plus every id
Wikidata merged into it that the author's own runs recorded, so none of them is stamped or selected
again either -- otherwise VIAF could still hand the author the superseded id, or an older decision
could still name it, and a later correct match would see it as a held conflict rather than a blank to
fill. The gap runs in reverse too: if Wikidata later merges a *rejected* item into another one after
the reject, the surviving id was never recorded as anything of ours, so it is not banned, and a name
search can hand the author that surviving id again. The admin rejects it again. `MatchedRecords`
ignores a rejected decision too, so no rejected evidence reaches the AI step. A deprecated AI
description no longer counts as present, so the AI step's completeness check runs it again.

**A run whose decision was rejected stops counting as "processed" -- but a re-run can still stall
before reaching VIAF.** The `viaf` step runs only when this run's own Wikidata outcome is
`unmatched` (or the run starts at VIAF); a `skipped` or `failed` outcome skips it and goes straight to
the AI step. So after a VIAF reject, if the forced re-run fails, the author's earlier Wikidata miss
still counts as processed, so ordinary (non-forced) runs skip Wikidata and never reach VIAF again;
recover with a forced run, `Workflows::Books::AuthorEnrichment.start(author, initiated_by: "manual",
options: {refresh: true}, supersede: true)`.

**A known gap with VIAF merges.** `Viaf::Client` reports the id that was requested, even across
VIAF's own redirects (see `docs/features/viaf-api-client.md`, "merged clusters"), so a rejected VIAF
cluster that VIAF later merges into another one can come back to this author under its other id. The
admin rejects it again.

**A running chain can race the reject.** A chain already mid-run for the author when the reject
happens -- an `EnrichJob` reading the soon-to-be-rejected evidence, say -- can still write after the
reject completes, and that write is not reverted. Recovery is the same: reject again, or correct the
author by hand.

## The ledger

Every Wikidata run writes at most one `Enrichment` row, kind `books.author_wikidata`, provider
`wikidata`, linked to the `MatchDecision` it produced via `enrichments.match_decision_id` --
skips and failures included, once a decision exists (see the rate-limit case below, which can
write none). `mode` stays at its default and `model` is blank; this step makes no
AI-facts call of its own (the AI selection inside `ResolveWikidata` writes to the decision, not
the ledger, the same as every other `SelectCandidateTask`-style finder).

**"Processed"** means a `books.author_wikidata` row *newer than the author row* with outcome
`applied`, `nothing_to_apply`, or `unrecognized`. A `skipped` or `failed` row does not count, so
the author is tried again next time. This definition is deliberate: after the pre-launch
production re-migration truncates and re-creates the books tables (author ids preserved), every
old ledger row becomes older than the freshly created author row it now points at, so "processed"
compares against that re-created row and a re-run of the chain processes everyone again rather
than treating stale history as done. A merge can count too: `Books::Author::Merger` carries the
source author's ledger rows onto the survivor (`#merge_enrichments`), so a survivor that absorbed
an already-processed duplicate is processed without a run of its own *provided* the carried row is
newer than the survivor's own `created_at` -- the same "newer than the author row" check applies
here, and it is not guaranteed: a survivor created after the absorbed author's Wikidata run is not
covered by it and still gets picked up.

The rule lives in one place, `Services::Books::Authors::LedgerRun`. Both record steps include it,
and the backfill selects with `LedgerRun.processed(kind)`. An error none of a step's rescues
expected (a bug, a constraint) writes one `failed` row with reason `unexpected_error`. It's tied to
the decision if one was recorded, and the chain goes on to the AI step. Before increment 6 such an
error raised and left the decision with no ledger row.

**A run that fails after already applying some Wikidata facts still records those facts** on its
`failed` row (the facts hash captured before the exception, not lost). `Wikimedia::Exceptions::Error`
(`app/lib/wikimedia/exceptions.rb`: network, timeout, HTTP, parse, and API-error responses) is
caught and written as a `failed` row with `reason: "wikimedia_error"`. `RateLimited` is
deliberately defined *outside* `Error` -- it is not a failure but a request to wait.
`EnrichFromWikidata` rescues it too: if a decision was already recorded this run (`ResolveWikidata`
had already decided a match or non-match before the wait hit -- from `CountryLookup` inside
`ApplyWikidata`, from `LinkWikipedia`, or from `CleanLegacyWikipedia`), it writes a `failed` row
with `reason: "rate_limited"` carrying whatever facts were applied before the wait, then re-raises;
a rate limit hit during resolution itself, before any decision exists, writes nothing -- there is
no decision yet to tie a row to. Either way the exception still propagates, and the
`wikidata` step catches it separately and answers `Outcome.wait(retry_after + jitter)`, which holds
the step in `waiting` without using an attempt until the recovery sweep wakes it. A
`rate_limited` row does not count as processed (see above), so the rescheduled run still runs.

**A re-run is only cheap in the cases that decide early.** `ResolveWikidata` stores just the
*chosen* item in `external_records` (spec §3); a candidate that was fetched and considered but not
selected is never written there, so it is fetched fresh again on every later run that meets it.
That means a held-id run, or a run that resolves at the id-bridge stage, stays cheap on a re-run
-- the one entity it needs was the one a previous run chose and stored, so `entities` costs no
network call, even though the bridge search itself (`by_statements`) still runs live every time.
A run that falls through to the name-search stage is not cheap to repeat: every candidate the
searches turn up is fetched again, in one entities call for all of the author's search names,
regardless of whether it was seen before, and the `works` SPARQL query (`attach_titles`) is never
cached at all, so it re-runs in full for every person-candidate each time that stage is reached.
This is worth sizing correctly before the increment-6 backfill: authors who resolve by identifier
stay cheap to re-touch, but the long tail that reaches AI selection costs close to a fresh run
every time.

**VIAF writes the same way.** Every VIAF run, matched or not, writes at most one `Enrichment` row,
kind `books.author_viaf`, provider `viaf`, linked to its own `MatchDecision` *once a decision
exists* -- a `placeholder` or `already_processed` skip writes before `ResolveViaf` ever runs, and a
`viaf_error` raised while resolving (before `ResolveViaf` reaches its own `record` step) writes
before a decision exists either, so both leave their row with no `MatchDecision` at all. The same
"processed" rule applies -- a `books.author_viaf` row newer than the author row, with outcome
`applied`,
`nothing_to_apply` or `unrecognized`, counts as done. Its own reasons: `resolve_failed` (the
resolver itself could not decide -- the AI selection call errored), `viaf_error` (a
`Viaf::Exceptions::Error`: network, timeout, HTTP, or parse), and `held_viaf_conflict` (a held
VIAF id disagreed with the matched cluster; recorded as `nothing_to_apply`, not `failed`, since
`ApplyViaf` did decide a match, it just applied none of it). A `RateLimited` run writes no row at
all: every VIAF call happens before `EnrichFromViaf` records anything, so an interrupted run
leaves nothing behind for the reschedule to un-see.

**The AI step writes `books.author_facts`.** One row per task run (knowledge, then research when it
runs), skips included, with `mode`, `model`, `provider` and `ai_chat` from the chat, as
`books.book_facts` does. Each fact records its value, confidence, whether it was applied and why.
Every row that called the model carries a `sources` fact listing the records in its input
(`[{"source" => "wikidata", "source_id" => "Q7243"}, {"source" => "wikipedia", "source_id" =>
"en:12345"}, {"source" => "viaf", "source_id" => "…"}]`), so a rejected link can find the
descriptions it influenced.

**A filled `countries` fact now also carries `country_ids`**, so reverting it removes the exact rows
it added rather than matching by the country's name.

## Operating

Run one author by hand:

```ruby
Services::Books::Authors::EnrichFromWikidata.call(author: Books::Author.find(id))
# or plan the whole workflow run (returns the author's active run if it has one):
Workflows::Books::AuthorEnrichment.start(Books::Author.find(id), initiated_by: "manual")
```

Force a refresh (ignore `external_records` and the "already processed" check, refetch
everything), replacing any active run:

```ruby
Workflows::Books::AuthorEnrichment.start(Books::Author.find(id), initiated_by: "manual",
  options: {refresh: true}, supersede: true)
```

Run one VIAF pass by hand (only meaningful after a Wikidata miss):

```ruby
Services::Books::Authors::EnrichFromViaf.call(author: Books::Author.find(id))
# or a run that starts at the VIAF step:
Workflows::Books::AuthorEnrichment.start(Books::Author.find(id), initiated_by: "manual",
  options: {start_at: "viaf"})
```

Check whether VIAF is currently paused, and what the last call reported for budget:

```ruby
Viaf::Gate.new.wait_seconds  # seconds until VIAF may be called again, or nil if it may now

c = Viaf::Client.new
c.suggest("Stacy Willingham")
c.last_rate_limit  # nil on a fresh instance, and nil above too if that suggest was cached today
```

Run the AI step by hand (writes a ledger row; a real model call):

```ruby
Services::Books::Authors::EnrichAuthor.call(author: Books::Author.find(id))
# or through the workflow, which also hands on any books waiting for this author:
Workflows::Books::AuthorEnrichment.start(Books::Author.find(id), initiated_by: "console",
  options: {only: ["author_facts"]})
```

Where to look:

- The books admin **Match Decisions** audit page, filtered to the "Wikidata link" entity, or to
  "VIAF link" for the VIAF step.
- `Enrichment.for_kind("books.author_wikidata")` / `Enrichment.for_kind("books.author_viaf")` --
  every run, its outcome, and its facts.
- `author.enrichments.for_kind("books.author_wikidata")` (or `"books.author_viaf"`) for one
  author's history.

Before running `books:enrich_missing`, check for active author runs
(`WorkflowRun.running.where(workflow: "books.author_enrichment")`) -- see "A stuck chain
(superseded)" above. A VIAF step waiting weeks for its turn during a backfill's tail does not
count against that check once its `author_facts` step has run: the AI step does not wait for VIAF.
`bin/rails workflows:stuck` lists runs that need attention; the admin Workflows page (`/admin/workflows`) shows
the backfill's progress, its end time and the same list.

### The backfill

`bin/rails "books:authors:enrich[100]"` (or `[all]`) plans author runs for authors the Wikidata step
has not processed (`LedgerRun.processed`; placeholders never are, so they are left out): ranked
authors first by rank under the primary authors configuration, then the rest by how many books they
wrote. Each run's Wikidata step starts `Backfill::SPACING` (2) seconds after the one before
(`start_after`), with research off for the whole run. It was 6 while Wikidata was the live service;
Wikidata is now the local copy (`docs/features/wikidata-data-service.md`), so the pace left is
Wikipedia's shared one request a second, about two requests per matched author. A limit is required; `all` is the decision to
run wide.

It also plans a run that starts at the VIAF step (`start_at: "viaf"`) for any author whose Wikidata
step missed and whose VIAF step never finished. Those runs set `skip_ai_if_ran`: the `author_facts`
step skips itself when a `books.author_facts` ledger row newer than the author row shows its AI
step already ran this era, and an author whose chain was lost (no facts row) runs it. It leaves out
every author with an active run, and any author with a chain job from before the workflow still in
Sidekiq (`QueuedChain`), so a second backfill while the first is still going plans almost no one
twice.

It prints the counts, when the last Wikidata job starts, and the report command:
`bin/rails "books:authors:enrich_report[<time the batch was queued>]"`. The report gives:
- how many authors the Wikidata step ran and matched, and how many an hour;
- each step's decisions split by outcome and how they were decided, and how many need review;
- the ledger outcomes and failure reasons;
- AI tokens and an estimated cost per model, at list prices;
- the cost and Wikidata time extrapolated to the authors still unprocessed;
- what is still waiting in Sidekiq, and when the VIAF line runs out.

Run `[100]` first and read the report before `[all]` (spec §13). Wikidata alone for ~71k authors is
about five days at this pace. VIAF serves 200-300 authors a day, so its share of the misses runs on
for weeks to months after that (see "VIAF" above); the AI step does not wait for it. Run
`data_migration:author_countries` before measuring any batch -- without it the AI step treats
nearly every author as incomplete and the cost figure overstates production.

The Wikidata and VIAF clients cache labels, country codes and AutoSuggest answers in
`config.x.external_api_cache`, a Redis store (namespace `external-api`). It survives deploys, which
a multi-day run spans; `Rails.cache` in production is a per-container file store.

**Launch sequence.** Superseded on 2026-10-09: there is no pre-launch truncate any more. The legacy
sync keeps this database's catalog from the switch-over on (`docs/features/books-legacy-sync.md`),
so the truncate-list warnings below only matter for a development rebuild.

The original note: Production's books data is a rehearsal copy: it gets truncated and
re-migrated more than once before launch (spec §14). The pre-launch truncate has to include
`books_author_countries` -- it carries foreign keys to both `books_authors` and
`books_countries`, so a truncate that forgets it either fails outright on the constraint or, if
run with `CASCADE`, silently drops rows that were never in the truncate list to begin with.
`data_migration:author_countries` then runs inside `data_migration:all` immediately after
`:countries`.

`external_records`, the enrichment ledger, and `MatchDecision` history all survive a re-migration
**by design** (spec §14): none of those tables are truncated, and they are keyed by external ids
and by author id rather than by anything the truncate reaches. What does *not* survive is
everything a previous run stamped onto the author row itself. `AuthorIdentifierMigrator` only
re-creates `books_author_openlibrary_id` from the legacy data, so if the truncate clears the
authors' identifiers along with the author rows, `books_author_wikidata_qid`, VIAF, ISNI, LC,
Goodreads and LibraryThing -- plus any alternate names, years, gender, or countries either a
Wikidata run or a VIAF run had filled in -- go with them. For an author with no carried-over
decision (below), that means the held-id stage (§Resolution) cannot fire on the first pass after a
re-migration, since there is no held QID left to check and none was restored; that author falls
through to the id-bridge or name-search stage instead. The Open Library key does survive, so the
bridge stage can still fire for the authors it reaches.

**Ids come back from the decisions.** Before resolving, each record step calls
`RestoreIdentifier`. When the author holds no Wikidata (or VIAF) id, it puts back the id its step's
latest decision chose, provided that decision:
- is older than the author row (an earlier era);
- matched;
- is not rejected;
- was never flagged for review, or was reviewed since.

The id must also be neither rejected for this author nor held by another author. The held-id
stage then finds it and the stored record answers, so a re-migrated author whose earlier match
stands costs no search, no AI selection and none of VIAF's daily budget. The run's ledger row
records it as the fact `restored_identifier`. A run a rate limit stops before its resolver decides
writes no row, so it takes the restored id back off (`LedgerRun#take_back_restore`); the
rescheduled run puts it back and records it.

A restored id the held stage cannot corroborate -- names or years disagree, or the cluster is gone
-- stays on the author regardless, and the run falls through to the bridge (Wikidata only; VIAF has
no bridge stage) or search stage. A later match there, naming a different item or cluster, meets
the restored id as a held conflict when applied (`held_qid_conflict` / `held_viaf_conflict`):
nothing from that run is applied, and the decision is flagged for review -- the same outcome as the
earlier era, when the author held that id outright.

The launch order after the final data migration is: `data_migration:all` (which runs
`:author_countries`), then `bin/rails "books:authors:enrich[all]"`.

Every author runs again regardless: "processed" (above) compares a ledger row's timestamp against
the *re-created* author row, and every pre-migration row is now older than it, so nothing counts as
done -- `LedgerRun.processed` and `Backfill.unprocessed` read the same rule, so every re-created
author is selected whether or not a decision carried over. What that re-run actually costs is the
story told above under "a re-run is only cheap in the cases that decide early" -- not "already
paid". For an author with no carried-over decision, losing the held QIDs pushes it into the
name-search path that costs close to a fresh run; one whose earlier match stands runs cheaply
instead ("Ids come back from the decisions," above).

**VIAF identifiers are lost the same way, and are cheaper to re-fetch.** `books_author_viaf`, ISNI
and LC on the author row do not survive a truncate and re-migration either, for the same reason as
the Wikidata id above -- `AuthorIdentifierMigrator` only re-creates the Open Library key. But
`external_records` rows for VIAF survive untouched (they carry no foreign key into the books
tables at all), and `Viaf::Cluster` keeps every cluster it ever reads, chosen or not (see "VIAF"
above) -- so a post-migration re-run reads every cluster a previous run already fetched straight
from the cache, spending none of the day's VIAF budget on it. For an author with no carried-over
VIAF decision, what does repeat is the cheap part: one `Viaf::Client#suggest` call (itself cached a
day, so a same-day re-run of the same name is free too), and the AI selection where resolution
reaches it. An author whose earlier VIAF match does carry over skips even that -- the same
restored-id path as Wikidata's, above.
