# Refuse a Goodreads upload with no usable rows

**Status:** approved by Shane 2026-12-24 (design agreed in conversation).

## Why

On 2026-12-23 a member uploaded a CSV with the Goodreads headers but an empty `Book Id` on all 508 rows, probably
converted from another app. The upload check only looks for the headers and at least one row, so the file was accepted.
Every row failed, the import finished as complete in two seconds, was approved automatically, and the member was emailed
"Your Goodreads import is done". Its page blamed each row for being "blank or damaged".

A member whose file we cannot use should find out at the upload, with the real reason.

## What changes

1. **The upload is refused when no row is usable** (`ExportRow#valid?`). The message shows on the upload page like the
   existing ones.
   - Every row lacks a Book Id: "None of the books in that file has a Goodreads Book Id, so we can't tell which books they are. Upload the CSV file Goodreads gives you, without changing it."
   - Anything else, mixed reasons included: "We couldn't read any of the books in that file. Upload the CSV file Goodreads gives you, without changing it."

   As with the other refusals, there is no import row, no email, and nothing counted toward the daily limit.
2. **A row whose only fault is the missing id says so** on the import page: "This row has no Goodreads Book Id". Rows
   with other faults keep "This row in the file was blank or damaged". The reason is read from the error already
   stored on the row, so past imports are corrected too.

A file with at least one usable row is imported as it is today.

## Not in scope

- Matching by title and author when the id is missing. No book is ever created from the export alone.
- Any change to parsing, matching, approval, the emails or the legacy replay.
- A browser test: this is one more message on an existing form, covered by service and controller tests.

## Approaches

- **Refuse at the upload (picked).** The upload already parses every row, so the answer is there before anything is stored.
- **Fail the import once it runs.** The member waits, and gets an email, for an answer we already had.
- **Also refuse files that are mostly bad.** Blocks books we could import. Of 850 production imports on 2026-12-24, 5 had
  no usable row and only 2 were partly bad.
