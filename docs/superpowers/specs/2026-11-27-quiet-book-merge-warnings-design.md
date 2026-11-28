# Quiet book-merge author warnings — design

Small change. Approved in conversation 2026-11-27.

## Why

Shane uses the admin MCP server heavily to merge duplicate books. Almost every book merge comes
back with:

```json
{"code":"book_authors_not_transferred","detail":"1 author(s) did not transfer because the surviving book already has its own."}
```

The server instructions tell the agent to report merge warnings, so every session spends tokens
investigating or explaining a warning that, in the normal case, means nothing was lost.

## Cause

`Books::Book::Merger#merge_book_authors` (`web-app/app/lib/books/book/merger.rb`) transfers authors
only onto a survivor with none (to avoid duplicate-person rows). When the survivor already has
authors it sets `book_authors_not_transferred` to **every** source `book_author`, without checking
whether those authors are already on the survivor. In the usual dupe — same author, often because
the duplicate author was merged first — the count is 1 and the information loss is zero.
`merge_credits` has the same shape.

## Goals

- No warning when every source author (and credit) is already on the survivor.
- When something really was dropped, the warning names it well enough to act on with no
  investigation.
- The admin web UI merge message gets the same fix (it reads the same stat).

## Non-goals / anti-goals

- No change to the gate itself: authors still never transfer onto a book that has its own.
- Don't remove the warning outright — a genuinely missing co-author must still surface.
- Don't fix it only by telling the agent to ignore the warning; the API would stay wrong for other
  callers.

## Approaches

1. **Count only genuinely-dropped records, and name them (chosen).** Compare by `author_id` for
   book_authors and by `(author_id, role)` for credits. Fixes the cause for every caller.
2. Remove the warning entirely. Rejected: hides the real case (a dropped co-author or an unmerged
   duplicate author row).
3. Leave the API, change only the MCP instructions/tool description. Rejected: the web UI and REST
   callers keep the noise, and the agent still sees a misleading message.

## Design

- Merger: `book_authors_not_transferred` / `credits_not_transferred` count only source rows whose
  author (credits: author + role) is not already on the target. Capture those dropped records
  (author id + name; credits also role) in stats alongside the count, before any write — same
  ordering constraint as `capture_gate_state`.
- `Services::Books::AdminMerge#warnings_for`: when the count is zero, no warning. Otherwise the
  detail lists each dropped author by name and id and says it is either a duplicate author row
  (fix: `merge_author`) or a co-author missing from the survivor (fix: `add_book_author`). Codes
  stay `book_authors_not_transferred` / `credits_not_transferred`.
- `Actions::Admin::Books::MergeBook#not_transferred_note`: uses the new count, names the authors.
- `config/api/v1/admin_openapi.yaml` `mergeBook` x-mcp description: describe the warning as
  appearing only when a source author/credit is absent from the survivor. Keep the instruction to
  report warnings — they are now always worth reporting.
- Book-submission merge paths that pass these warnings through keep working unchanged (same codes).

## Left to the builder

- Exact detail wording and whether dropped records also appear as structured fields on the
  warning (beyond the detail string).
- Test updates in `merger_test.rb`, `admin_merge_test.rb`, and the admin merge action tests; add a
  merger case for "same author on both → count 0".
