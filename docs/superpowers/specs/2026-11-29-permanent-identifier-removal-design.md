# Permanent identifier removal for books — design

Date: 2026-11-29

## Why

Codex works the books duplicate queue through the admin MCP. Many dismissed pairs turn out to be
an identifier on the wrong record: an ISBN of one work held by another book, or by one of its
editions. Today Codex can only "flag" most of these in the pair's note, which changes nothing:

- `remove_book_identifier` deletes only rows the Book holds itself. Rows held by an Edition
  (`edition` not null in `get_book_identifiers`) cannot be removed through the MCP at all.
- The duplicates prompt allows deletion only of `legacy`-sourced rows
  (`config/mcp/books/prompts/duplicates.md.erb:26`), so wrong Open Library/WorldCat rows stay.
- Nothing remembers a removal. Writers put the row straight back. Pair 8944 is the proof: Amazon's
  own product record for The Dragon Republic (ASIN 0062662635) lists Tolkien's ISBN 0544273443,
  and `AmazonEditionUpserter#write_identifiers` copies every ISBN in the product onto the edition
  on every refresh, unchecked.

A wrong edition ISBN is not harmless even though the duplicate sweep reads only work-level
identifiers. The reader book-request instant check (`book_submissions/instant_check.rb`) matches
edition ISBNs, so a reader entering Tolkien's ISBN can be offered The Dragon Republic, and the
Bookshop.org buy link is built from an edition's ISBN (`buy_links/bookshop_check.rb`). The dev
database holds 339 edition ISBN rows on 252 books whose value another book holds from Open Library
or WorldCat (not all wrong: omnibus editions overlap legitimately).

There is a second cost. `BookIdentifierWriter` is all-or-nothing: one conflicting value blocks the
whole product. So on every Amazon refresh The Dragon Republic loses its correct Amazon ASIN and
ISBNs because of Tolkien's ISBN in the same product.

**Owner's decision: removals are permanent.** When an admin (or Codex acting as one) removes an
identifier from a book, no automated writer may put it back on that book or any of its editions.

## Goals

- One MCP tool removes a wrong identifier whether the Book or one of its Editions holds it.
- A removal records a rejection: "this value is not this book's", with a note giving the evidence.
- Every automated writer of book and edition identifiers respects rejections, and a run that meets
  a rejected value carries on with the rest of its values.
- A model-level backstop makes a writer that forgets the check fail loudly in tests.
- An admin can see a book's rejections and undo one exactly, restoring every row it removed.
- The duplicates prompt tells Codex to remove a proven-wrong identifier whatever its source.

## Non-goals

- Moving or deleting a whole Edition that belongs to another book. Nothing in this batch of pairs
  needs it (8944's edition really is The Dragon Republic; only one ISBN in Amazon's data is wrong).
  The admin web UI can already delete an edition.
- Authors. Author Wikidata/VIAF links already have their own permanent rejection
  (`Services::Books::Authors::RejectedRecords`, via `reject_match_decision_link`).
- Global bans. A rejection is per book: the same ISBN stays welcome on the book it belongs to.
- Re-working past dismissed pairs. That is operational work for Codex after deploy (see Follow-up).
- Music, games, movies.

## Anti-goals

- A rejected value aborting an Amazon, Open Library, verification, Goodreads or legacy-sync run.
  Writers skip it and continue. Only a writer that forgot the check may raise.
- Silently discarding a write with no trace: a writer that skips a rejected value should log it
  (or count it where the writer already reports counts).
- A rejection that is easy to evade: an ISBN rejected as its 13-digit form must also block its
  10-digit form, its EAN-13, and an ASIN equal to its ISBN-10.

## Approaches considered

**A. Each writer filters.** A shared helper drops rejected values; each writer calls it. Runs never
fail on a rejected value, but a writer added later can forget the check and quietly reintroduce
values.

**B. The Identifier model refuses.** A validation refuses any new row matching a rejection, so no
writer can forget. But the refusal raises, so one bad ISBN aborts a whole run unless every writer
learns to handle it, which is most of A's work anyway.

**C. Both (chosen).** Writers filter as in A, so normal runs never hit the validation. B's
validation stays as a backstop that makes a forgetful writer fail in tests. The owner accepted this
recommendation.

## Design

### Rejection record

New model `Books::IdentifierRejection` (generated with the Rails generator, annotated):

- `book_id` (FK to `books_books`, required). Scope is the book **and all its editions**.
- `family` and `value`: the rejected identity, normalised so every form of one publication shares a
  key. ISBN-10, ISBN-13, EAN-13 (when it is a valid ISBN-13) and an ISBN-shaped ASIN all become
  family `isbn` with the ISBN-13 as value. Other types map work/edition pairs to one family
  (`books_work_goodreads_id` and `books_edition_goodreads_id` → `goodreads`, the OCLC work id and
  edition number → `oclc`, and so on). A non-ISBN ASIN (`B0…`) is family `asin`. Open Library work
  ids (`…W`) and edition ids (`…M`) are different identities and do not collapse. The exact family
  table is the builder's to finish; the rule is "same publication, same key".
- `note` (required, the evidence), `rejected_by` (the user), `removed_rows` (jsonb snapshot of
  every row the removal deleted: type, value, source, holder Book or Edition id), timestamps.
- Unique on `(book_id, family, value)`.

A small service answers `rejected?(book, identifier_type, value)` and filters a list of pairs,
loading a book's rejections once per call (writers handle one book at a time).

### Removing (the MCP change)

Extend the existing `remove_book_identifier` operation rather than adding a parallel one:

- `identifier_id` may be any row `get_book_identifiers` lists for this book: the book's own or
  one of its editions'. Still 404 for a row belonging to neither.
- New required `note` (the evidence).
- In one transaction it records the rejection and deletes **every** row the rejection covers on
  the book and its editions (all forms), not just the one named, and returns them. The agent no
  longer has to hunt down the ISBN-10/13 twin or the edition copy.
- Scope and permission stay as today (`books:admin:merge`, owner may delete the book).
- **Buy links (builder check; designer's call).** When the removal deleted an ASIN or ISBN, it runs
  `Services::Books::BuyLinks::Sync` for the book after the transaction commits (enqueued, following
  the long-work-in-Sidekiq rule). The sync already leaves pinned and hidden links alone, so it
  only rebuilds links that were built from the removed value.

The REST endpoint and OpenAPI description change with it; the MCP tool is generated from the
OpenAPI `x-mcp` block (`app/lib/mcp/catalog.rb`), so the tool description in
`config/api/v1/admin_openapi.yaml` is what Codex reads.

### Seeing and undoing

- New read operation `list_book_identifier_rejections` (`GET /api/v1/admin/books/:id/identifier_rejections`,
  `books:admin:read`): the book's rejections with family, value, note, who, when, removed rows.
- Undo (owner's decision, after the builder check): a new `restore_book_identifier_rejection`
  operation (`DELETE /api/v1/admin/books/:id/identifier_rejections/:rejection_id`,
  `books:admin:write`) deletes the rejection and puts every row in `removed_rows` back on its
  original holder with its original type, value and source. A holder that no longer exists (an
  edition deleted since) is skipped and reported; one that moved to another book through a merge
  is restored on that edition only if it still belongs to this book, else skipped and reported.
  Already-present rows are left as they are. `removed_rows` is therefore restore data, not just an
  audit record.
- `add_book_identifier` with a value a rejection covers is **refused** (422), naming the rejection
  id and pointing at `restore_book_identifier_rejection`. This matches the author side, where an
  add of a rejected record is refused. (This replaces the earlier "add clears it" idea, which could
  not restore edition rows or edition-only types.)

### Writers that must filter

Each skips rejected values and carries on (logging, or counting where it already reports counts):

| Writer | File |
|---|---|
| Amazon edition writer: skip rejected ISBNs/EANs. If the product's **own ASIN** is rejected for the book, skip the product entirely (no edition, link or image) | `app/lib/services/books/amazon_edition_upserter.rb`, `amazon_product_service.rb#persist_match` |
| Book-level check for Amazon and Goodreads: drop rejected pairs **before** the collision check, so the remaining good values still write | `app/lib/services/books/book_identifier_writer.rb` |
| Open Library import provider and query stamp | `app/lib/data_importers/books/book/providers/open_library.rb`, `query_identifiers.rb` |
| Verification pass (Open Library/WorldCat keys and stamps), its reverts and the alternate-title undo, which restore rows | `app/lib/services/books/verification/{apply_book,stamp,revert,revert_second_chance}.rb`, `alternate_titles/undo_findings.rb` |
| Wikidata work lookup | `app/lib/services/books/evidence/resolve_wikidata_work.rb` |
| Goodreads replay strip/relink adds | `app/lib/services/books/goodreads_replay/apply/strip_identifier.rb` |
| Legacy sync identifier migrators. In sync mode they redirect a legacy book's identifiers onto the existing book it was merged into, so a rejected value can come back this way | `app/lib/services/books_migration/*identifier_migrator.rb` |
| `IdentifierService.add` and series/merge paths if they write book or edition identifiers | `app/lib/identifier_service.rb`, others the builder finds |

The list came from a grep for identifier writes. The builder should re-grep
(`identifiers.(find_or_*|create|build|new)`, `Identifier.(create|new|insert_all|upsert_all|find_or_*)`)
and treat any book/edition writer missing here as in scope.

### Backstop

A validation on `Identifier` create, when `identifiable` is a `Books::Book` or `Books::Edition`
(resolve the edition's book), refuses a row a rejection covers. The admin add path refuses a rejected
value before it creates, and the restore path deletes the rejection first, so neither trips this. `insert_all`/`upsert_all` bypass validations;
the only such book writers (`EditionIdentifierBackfill`, the migrators' bulk paths if any) write
for newly created books, which cannot have rejections yet. The builder should confirm that and
filter them anyway if it is not true.

### Merges

`Books::Book::Merger` (`app/lib/books/book/merger.rb`) moves the source book's rejections to the
survivor (dedupe on the unique key). Editions already move with their book, so book-scoped
rejections keep covering them. The `book_submissions/merge.rb` and Goodreads replay merge paths go
through the same merger or must do the same.

**A merge where a rejection meets its own value (builder check; designer's call).** A rejection on
A usually means "X belongs to B". If A and B are later merged, the merge itself says they are one
work, so the rejection is moot: **the identifier rows win and the conflicting rejection is
dropped**, in both directions (survivor rejects X and the source holds X; source rejects X and the
survivor holds X). The merger reports each dropped rejection in its warnings so the person
merging sees it. The merger moves rows with `update!`, so the backstop must also run when an
existing book/edition row's `identifiable_id`, `identifiable_type` or `value` changes, not only
on create. The merger drops the conflicting rejections before it moves the rows, so its own update
never trips the backstop.

### Prompt and docs

- `config/mcp/books/prompts/duplicates.md.erb:26`: remove an identifier, from any source, when
  independent evidence proves it belongs to a different work, whether the book or an edition holds
  it, with the evidence in the note. Leave it and say so in the note when ownership is uncertain.
- `config/mcp/books/admin_usage.md`: list the new tool and the changed permanence of
  `remove_book_identifier`.
- Update `docs/features/identifier-provenance.md` (and `mcp-server.md` where it lists tools) with
  the rejection rule.

## Testing

Minitest per house rules: the rejection service (every family and form, including the ASIN that
equals an ISBN-10), the extended remove endpoint (edition-held row, twin forms removed, 404s, note
required), the list endpoint, restore (rows back on their original holders, missing holders skipped), add refused for a rejected value, merger carries and drops rejections as described, buy-link sync enqueued, the backstop
validation, and one test per writer showing a rejected value is skipped **and** the run's other
values still write. For `BookIdentifierWriter`, the 8944 shape: a product with one rejected ISBN
now writes its other identifiers instead of flagging. No UI, so no Playwright test.

## Left to the builder

- The exact family table and value normalisation per type.
- Table and column names, and whether `rejected_by` is a user FK or the principal's email.
- Log vs count for each writer's skips, following what each writer already reports.
- Whether the backstop validation lives on `Identifier` or a books-only concern.

## Follow-up (not in this build)

After deploy, Codex re-works the dismissed pairs whose notes say "flagged" (8955, 8954, 8944, 8941,
8939, 8936, 8935, 8934, 8933, 8932 and earlier ones) with the new tool and rule.
