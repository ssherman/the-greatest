# Goodreads re-import

Matches every legacy Goodreads CSV row to the exact book it names, from scratch, and moves each reader's
entries there. It replaces stage two of the rebuild (`docs/features/goodreads-rebuild.md`). Design and the
reasons: `docs/superpowers/specs/2026-11-02-goodreads-reimport-design.md`. Production steps:
`docs/launch-todo.md` section 3.2 (a pass) and section 4 (what remains); the first pass is under section 6.

Legacy's importer cut titles at the first colon and guessed authors, so readers sit on the wrong books. This
run ignores legacy's choices (its identifiers never count as evidence) and treats each row as if it had just
been uploaded.

## The gate

Two switches, both off by default, both read from ENV on the server that runs Sidekiq
(`config/initializers/goodreads_reimport.rb`, `config.x.goodreads_reimport`):

- `GOODREADS_REIMPORT_ENABLED` turns the run on. While it is off, the archive, match, decide, apply and
  author-check jobs return without writing, and their rake tasks abort with a message.
- `GOODREADS_REIMPORT_ENRICHMENT` separately allows enrichment of the books the run creates. Keep it off until
  the new enrichment steps (categories, origin) have landed.

The report, snapshot and sample are read-only, so they work with the gate off.

## How it runs

Every step is a Sidekiq job. The rake task only queues it (or prints). Each job can be stopped and run again
safely: it carries on from what is not done yet. Tasks live in `lib/tasks/books/goodreads_reimport.rake`, jobs
in `app/sidekiq/books/goodreads_reimport/`, logic in `app/lib/services/books/goodreads_reimport/`.

| Step | Task | What it does |
|---|---|---|
| Link | `link_legacy_books` | Records on each new replay row the book legacy put it on (`legacy_book_id`), from legacy's own identifiers. Run after `books:goodreads_replay:load`; the survey and decide read it. |
| Archive | `archive_mixed` | Records, for each mixed book, everything on it. Deletes nothing. |
| Match | `match[<count>\|all]` | Finds the book for each Goodreads edition. An AI check looks at every match. |
| Apply | `apply` | Carries out approved verdicts, one apply run at a time; each run picks up where the last stopped. |
| Decide | `decide[<count>\|all]` | Per user: keep, move, copy or add each row. Also queues guesses for mixed books. |
| Snapshot | `snapshot[redo]`, `snapshot[new_pass]` | Saves each affected user's list-item and review counts before the first apply that moves rows. |
| Author check | `check_authors[<count>\|all]` | Checks each import-made book's credited authors against its rows. |
| Report | `report` | Writes the report file. |
| Sample | `sample` | An independent AI check of random rows. |

All tasks are `books:goodreads_reimport:<name>`.

### Mixed books

A mixed book is an import-made record whose readers came from several different books (1,654 in the
survey). They come from the fresh survey's lump classification, so refresh the survey first
(`books:goodreads_rebuild:survey[all,redo]`). Archiving writes an `reimport_mixed` verdict with a copy of
everything on the record, including each image's columns and its stored file's identity (blob id, key, checksum).
The record stays matchable (change 2026-11-03: the survey's mixed rule groups by author and year and ignores
titles, so many "mixed" records are the right English book, and the per-edition AI check decides). The record is
deleted later, once every row on it has moved. Deleting detaches each image's file first, so the stored file is
kept and the archive can re-attach it. Until then its duplicate pairs are kept out of the duplicate queue, and
deleting it closes them (`Services::DuplicateCandidates::BeingRebuilt`; see `docs/features/import-finder.md`).

If any reader is headed to the mixed record, `decide` marks the verdict `kept`. "Headed to" is read from the
database, not from the record's own rows: any current, non-rejected, non-superseded `reimport_row` verdict (of any
reader, from any book) whose destination is the record, or any current, non-rejected `reimport_match` that matched an
edition to it. A kept record gets no guesses, its earlier unapplied guesses are superseded, there is no redirect, and
`apply` closes it with "kept: readers matched this book" without deleting anything. `apply` re-checks the same
condition under the book's lock, so a delete never races a new match. If nothing heads there any more, the next
`decide` flips it back and reopens it. When a kept record closes, `apply` also removes the copy originals of users whose
rows were copied away from it (recorded in the verdict's `deleted`), except the items a row heading to the record
accounts for, so the record holds exactly what its readers' rows say; it waits while such a copy is unapplied. Guesses already applied before the record turned out to be kept are not
undone; the report lists them for hand review. When a record is deleted, `apply` writes every image's columns and its
stored file's identity into the verdict (`deleted_images`), covering images added after the archive.

Entries a user added by hand to a mixed book (not from a CSV row) cannot be matched. They go to the record's
most-read book and are marked as guesses (`reimport_guess`). `decide` queues these, but a book whose rows are
not all decided yet answers "waiting", so run `decide[all]` a second time after the first pass has finished.

## The verdict kinds (the audit record)

Everything is written to `books_repair_verdicts` before it happens. Admin, Repair verdicts shows them.

- `reimport_mixed`: a mixed book, archived and later deleted.
- `reimport_match`: one Goodreads edition matched to a book.
- `reimport_row`: one CSV row, with an action: keep (already right), move, copy (legacy put two editions on one
  book) or add (the row had no entry). A new book is made by a `reimport_match` with outcome create, not a row action.
  The CSV's rating wins: when the row that carries the review (`review: true`) has a rating above 0 and the
  reader's review on the destination has a different one, apply sets the review's rating to the CSV's, for keeps
  and adds as well as moves and copies (a keep with a differing rating is applied, otherwise it stays a final no-op). A CSV
  rating of 0 means "not rated" and changes nothing; title and body are never touched. The old rating is kept in
  the verdict's `moved.rating_before`, and the report prints "ratings set from the CSV".
  A copy leaves the reader's original items on the old book. On any book that is not a mixed book, once every current
  row of the reader that touches it (as from-book or destination, followed through merges) is approved and settled
  (applied, or closed as a final no-op), and no CSV row of theirs that touches it is still without a verdict, `apply`
  removes the reader's items there that no row heading to the book says they have. A row says it by its CSV shelves
  (the same shelf-to-list mapping `write_row` uses) on any keep, copy, add or move that heads to the book, plus
  anything it recorded writing or moving there; Favorites and custom-list items stay while any such row exists. A
  rejected, proposed, undecided or unapplied row means nothing is swept. Reviews and other readers' items are never
  touched. The removed items are recorded on the verdict that settled last as `leftovers_removed` before they are
  destroyed, and the report prints "leftover entries removed from books a reader's rows left". It runs after any
  settled outcome of a row, under the reader's lock, is idempotent, and a row settled later runs it again. Mixed books
  keep their own path (Apply::Mixed, above), which shares this code (`Apply::Leftovers`).
- `reimport_guess`: a hand-added entry from a mixed book, moved to its most-read book.
- `reimport_strip`: a legacy identifier removed from a book. Applying a match records one for every OTHER book that
  holds the edition's own Goodreads id, ISBN-13 or ISBN-10 (from the CSV) as a legacy-sourced identifier; apply removes
  only legacy-sourced ones.
- `reimport_author`: a correction to a book's credited authors. Always proposed, never approved by itself: the
  2026-11-20 production sample showed a confident AI still credits typos and duplicate records. The check compares
  the credits with the editions' most common primary author only (other editions' primary names are typos,
  translations or narrators), and a verdict that would change nothing is an agreement. Confidence is high only on an
  import-made book where every name was settled with confidence. Review them in Admin, Repair verdicts, filtered to
  `reimport_author`; that view's Copy prompt (`config/mcp/books/prompts/author_verdicts.md.erb`) has an admin agent
  approve, reject, or reject and fix the book by hand.

A status says what happens next: approved ones are carried out by `apply`; proposed ones wait for Shane;
rejected ones are never carried out.

## Reviewing proposed matches

Before a match says "create a new book", it takes a second look for an English edition. The finder searches an
English catalog, so a translated edition that legacy never put on a book (*Der talentierte Mr. Ripley*) finds
nothing. The AI names the English edition's title, the finder searches with it, and any books it finds go to the
same-work check again; the English search's own pick is the one an AI "high" may confirm by itself. The suggestion is
stored on the verdict as `english_title`. `recheck_creates` re-runs this for create verdicts recorded before it existed.

The AI always sees the book the reader is on today as one of its choices, even when the finder missed it (a
translated title finds nothing in an English catalog). When the AI confirms the finder's match with high
confidence, it is approved by itself; so is the reader's current book when the finder found nothing and that
book is not a mixed book, and a new book when the AI says "none of these" with high confidence and no candidate
is a trusted book (pre-import, new-app, or on a curated list). A "none" beside a trusted book is proposed: a wrong
one would duplicate a book readers know. When they disagree or the AI doubts it, the match is proposed. Review them in Admin, Repair verdicts, filtered to `reimport_match`:

- Approve a match that is right; `apply` then writes it.
- **Correct** one that is wrong: give the right book's id, or create a new book (the verdict page's "Correct this
  match", `Services::Books::GoodreadsReimport::CorrectMatch`). The correction becomes the approved answer; the AI's pick
  stays in `payload["ai"]` and what the verdict said before in `payload["corrected"]`. Any unapplied match can be
  corrected, a rejected one included.
- Reject only when no book should be matched. A rejected match is final: it is never matched again and its rows
  **wait**: they are not moved, and the report lists them under "rejected matches". Correcting it is the way out.
  Rows the same reader had on the same legacy book wait with them (a row with no edition does the same), because
  copy versus move and the review's owner depend on every row of that book: nothing of the group moves until
  all of it can.

An admin agent can do the same review over the admin MCP server: `list_repair_verdicts`, `get_repair_verdict`,
`approve_repair_verdict`, `correct_repair_verdict`, `reject_repair_verdict` and `bulk_approve_repair_verdicts`
(see "Repair verdicts" in `docs/features/mcp-server.md`). The page's Copy prompt button gives the agent a starting prompt.

The report's "AI agreement" line shows how many matches were approved without anyone looking. A low rate means
the AI and the finder disagree a lot and most of the review falls to Shane.

## Reviewing proposed row moves

A `reimport_row` is approved by itself unless it is a move off a trusted book (`DecideRow#settle`,
`GoodreadsRebuild::Cohort.trusted?`: pre-import, new-app, or on a curated list). A reader has at most one entry per
book per list, so such a move always takes their only one there. The usual cause is that the old site's importer
guessed the trusted book for the row and stamped this edition's Goodreads id onto it, so the move is a fix. The risk
is a reader who really does have the trusted book.

Review them in Admin, Repair verdicts, filtered to `reimport_row`. The verdict page's "Source rows" table (and
`source_rows` in `get_repair_verdict`) shows the reader's CSV row: title and author from the export, ISBN-13 and
Goodreads id from the edition. `books` holds the from-book and the to-book.

- Approve when the CSV row's title and author name the to-book and clearly not the from-book. `apply` then moves the
  reader's entry from the from-book to the to-book.
- Reject when the CSV row actually is the from-book, or when it is unclear. The move never happens and the reader
  stays where they are, which is the right outcome for a wrong move.
- An approved move takes every entry the reader has on the from-book (`Apply::Row.move`). So when any other row of
  the same reader heads to the from-book (an add, or a move or copy off another book), `DecideRow` records a copy
  instead, and the leftover sweep later removes only what none of the reader's rows explains. Before this rule
  (2026-11-28), whichever of the two rows applied first decided whether the reader kept the book: 7 readers of the
  first pass lost one, and were repaired by hand (`repair_2026_11_28` on each move verdict). One case remains: the
  copy still carries the from-book's review, so a rating the other row skipped because a review was already there,
  having applied first, can still be lost. The entries are not.

There is no correct: `correct_repair_verdict` takes only `reimport_match`. That view's Copy prompt
(`config/mcp/books/prompts/row_moves.md.erb`) gives an admin agent this rule.

## The report

`books:goodreads_reimport:report` queues a job. It writes
`storage/goodreads_reimport/report-<UTC time>.md` (for example `report-20261105T140000Z.md`), a plain-text file,
and logs the path in the Sidekiq log. The worker writes it into the shared storage volume, which is mounted in both web and worker, so you can
read it from either container and it survives a deploy. It lists:

- counts per kind and status, and per row action;
- proposed verdicts waiting for Shane;
- mixed books stuck waiting (rows not yet decided), rejected matches, and verdicts closed because there was nothing left to do
  (nothing left to do, each with its reason);
- verdicts with an error;
- a random sample of each kind;
- the acceptance queries, each of which should print 0:
  - rows whose book's title differs from the CSV title with no approved verdict explaining it;
  - users with a list item or review held at the snapshot that is gone, compared by id: it is explained only when
    its own id is recorded as destroyed (a destroy from a collision, a leftover removed from a book a row left, or a mixed book's deleted original is listed separately as explained);
  - mixed books still present (kept ones are counted on their own line and are not a failure).

If a deploy interrupts the job, run the task again. The snapshot (`counts.json` in the same folder) is what
the "count dropped" query compares against. Take it before the first apply that moves rows. `snapshot` leaves an existing
snapshot alone (any `counts*.json`); `snapshot[redo]` replaces it, which you should only do before any apply that moves rows,
because a snapshot taken afterwards would hide every loss.

A later, smaller pass (a re-import of legacy imports made since) takes its own snapshot right before its apply with
`snapshot[new_pass]`. It writes `counts-<UTC time>.json` beside the first and never touches an existing file, so the first
pass's `counts.json` stays as it was. The report compares against the newest snapshot by its `taken_at`. The loss check is
meant for right after an apply: a later sync's legitimate deletions show up in it as drops.

## The sample check

`books:goodreads_reimport:sample` queues a job that asks an AI reviewer, independent of the matcher's
verdicts, whether each sampled row's final book is the work the CSV row names. It checks 300 random applied
rows plus the rows of 20 former mixed books. It writes **no file**: the result is in the Sidekiq log, on the
line "Goodreads re-import sample check:". It prints how many rows were answered no (each listed) and how many
could not be checked. It makes hundreds of AI calls, so it takes a while. If a deploy interrupted it, enqueue it
again; nothing is saved part-way.

**Any "no" stops the run** until its cause is fixed (spec section 6).

## The weekly legacy sync

`data_migration:sync` makes legacy users' lists and reviews match legacy. Legacy still holds the old importer's
guesses, so before 2026-11-26 a sync would have undone every moved, copied and added row and sent a deleted mixed
book's readers to one book. The sync now leaves alone every reader/book pair this run changed: both books of each
`reimport_row` and `reimport_guess` that recorded a change (applied or not, current or superseded), and each item a
`reimport_mixed` verdict deleted. A list the reader deletes on legacy is still deleted, re-imported items included.
The held counts are printed by `sync` and `sync_report`. How the pairs are built, and why a deleted mixed book's
redirect is not followed: `docs/features/books-legacy-sync.md`, "The Goodreads re-import hold". The sync also no
longer copies new legacy identifiers onto books we already have (same doc, "Identifiers"), so the old importer's
wrong Goodreads ids and ISBNs stop arriving.

A sync can still bring over legacy Goodreads imports made since the last re-import pass. Their rows are the old
importer's guesses until a further pass covers them: `books:goodreads_replay:load` picks up the new imports, then
the same steps run again (survey, archive, match, decide, review), with `snapshot[new_pass]` right before that pass's
apply. Each step only takes work not done yet. The order is in `docs/launch-todo.md`.

The loss check in the report compares against the newest snapshot. Read it right after a pass's apply: a sync run
after the snapshot deletes what readers removed on legacy, and those deletions show up as drops.
