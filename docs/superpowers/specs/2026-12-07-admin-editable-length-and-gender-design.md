# Admin-editable word count, page range and author gender

Short design (small change). Approved 2026-12-07.

## Why

An agent working the corrections queue through the admin MCP server could not fix
correction #153 (All the King's Men lists 286,000 words; published counts are
214,872 and 217,771). `update_book` has no `word_count`, and a notes-only
correction gives `resolve_correction` no field to write. The admin edit page has
no such field either, so today the only fix is a console. The goal: every data
field a reader sees on a book or author can be set by an admin, by hand or
through the MCP tools, so the queue stops sending such corrections to a human.

## Goals

- Books: `word_count` and `page_range` editable on the admin book edit page,
  `update_book` and shown by `get_admin_book`.
- Authors: `gender` editable on the admin author edit page, `update_author` and
  shown by `get_admin_author`.
- `book_length` stays consistent with whatever word count and page range a book
  ends up with, however they were written.

## Non-goals

- Book-to-book relationships (correction #46, "contains"). The table is empty and
  nothing populates it; that is its own future project.
- MCP parity for editions, credits, buy links or author relationships.
- Making `book_length` itself editable: it is derived.

## Approaches

1. **Extend the shared save path (chosen).** `Services::Books::AdminUpdate`
   (and `Services::Books::Authors::AdminUpdate`) already back both the edit pages
   and the admin API; add the fields to the API `FIELDS`, the edit forms' permitted
   params, and the detail resources. One change reaches the UI, REST API and MCP.
2. **Let `resolve_correction` write fields the reader did not propose.** Rejected:
   it helps only the corrections queue, and the correction's field rows would no
   longer record what the reader actually proposed.

## Design

- **Book fields.** `word_count`: non-negative integer or null (the existing
  `:count_or_null` type in `Api::V1::Admin::FieldUpdate`). `page_range`: string or
  null, a number or a range such as `300` or `250-350`, validated with the same
  format enrichment already uses (`ApplyBookFacts::PAGE_RANGE`).
- **Author field.** `gender`: one of `Books::Author.genders` keys (male, female,
  non_binary, unspecified) or null, refused with a 422 otherwise like `kind`.
- **Length re-derivation (my call).** Move the rule into `Books::Book`: any change
  to `word_count` or `page_range` re-derives `book_length` through
  `Books::BookLength`, replacing the current "only when blank" guard. The
  corrections-specific `correction_applied` hook that blanks `book_length` becomes
  redundant and is removed (or reduced to a no-op if the Correctable concern
  requires the method). Side effect, accepted: an enrichment fill of a blank
  page range on a book that already has a legacy length now re-derives it. Page
  range still wins over word count, as in `BookLength`.
- **Deliberate clears.** Add `word_count` and `page_range` to
  `ClearedField::CLEARABLE["Books::Book"]` so a human clear is recorded and the
  fill-only enrichment (`ApplyBookFacts`, Goodreads enrichment) leaves it blank.
  Gender is not made clearable: enrichment only fills nil/unspecified and never
  replaces a set value, and nil simply means unknown.
- **Agent guidance.** Update `config/mcp/books/prompts/corrections.md.erb`,
  `config/mcp/books/admin_usage.md` and `config/api/v1/admin_openapi.yaml` (the
  MCP tool schemas) so agents know these fields exist.
- **Tests.** Model (re-derivation on change, page range precedence), service,
  API controller (types, 422s, clearing), corrections applier still correct after
  the hook change, and a Playwright E2E for the new edit-page fields.

## Left to the builder

- Exact form controls on the edit pages (number input, text input, select).
- Whether `HumanSetField::SETTABLE` should include the new book fields. Nothing
  overwrites them today (enrichment is fill-only and the fact-check queue does not
  touch them), so leaving them out is fine unless the builder finds a writer that
  replaces existing values.

## Follow-up after deploy

Re-run correction #153 through the queue: set All the King's Men to 216,000 words
with `update_book`, then resolve with a note citing both published counts.
